import Foundation
import AppKit
import Network

/// The chat page's conversations are real MacAIMagic conversations (marked `web`, a globe in the sidebar): the app's
/// own chat client runs them, with the web, the browser and a folder the owner allows (Instellingen → Delen), and asks
/// every change on an approval card in the browser. Each browser sees only its own conversations.
extension ShareServer {
    /// The folders the owner shares; a web conversation works in one of them or in a folder inside one.
    nonisolated static var sharedFolders: [URL] {
        (UserDefaults.standard.string(forKey: "shareFolders") ?? "")
            .split(separator: "\n").map { URL(fileURLWithPath: String($0), isDirectory: true).resolvingSymlinksInPath() }
    }

    /// The folder itself when it lies in a shared folder (after resolving links), else nil.
    nonisolated static func allowedFolder(_ path: String, roots: [URL] = sharedFolders) -> URL? {
        guard !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true).resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return nil }
        let p = url.standardizedFileURL.path
        return roots.contains { r in let rp = r.standardizedFileURL.path; return p == rp || p.hasPrefix(rp.hasSuffix("/") ? rp : rp + "/") } ? url : nil
    }

    func webAPI(_ r: HTTPRequest, path: String, on conn: NWConnection) async {
        guard let app else { return }
        let client = (r.headers["x-client"] ?? "").trimmingCharacters(in: .whitespaces)
        guard (8...64).contains(client.count), client.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else {
            await HTTPResponse.json(conn, status: 400, ["error": ["message": "X-Client ontbreekt."]]); return
        }
        let query = Self.query(r.path)
        let body = (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any] ?? [:]
        let parts = path.split(separator: "/").map(String.init)   // ["api", "chats", id, action]

        if path == "/api/folders" {
            await HTTPResponse.json(conn, status: 200, Self.folders(query["path"]))
            return
        }
        let store = app.store, chat = app.chat
        if parts.count == 2 {
            if r.method == "GET" {
                let list = store.conversations.filter { $0.web == client }.sorted { $0.updated > $1.updated }.map { c -> [String: Any] in
                    ["id": c.id.uuidString, "title": c.displayTitle, "updated": c.updated.timeIntervalSince1970 * 1000,
                     "folder": c.workspace ?? "", "busy": chat.isBusy(c.id)]
                }
                await HTTPResponse.json(conn, status: 200, ["chats": list, "folders": !Self.sharedFolders.isEmpty])
            } else if r.method == "POST" {
                var c = Conversation()
                c.web = client
                if let f = body["folder"] as? String, !f.isEmpty {
                    guard let ok = Self.allowedFolder(f) else { await HTTPResponse.json(conn, status: 403, ["error": ["message": "Deze map is niet gedeeld."]]); return }
                    c.workspace = ok.path
                }
                store.conversations.insert(c, at: 0)
                store.save()
                await HTTPResponse.json(conn, status: 200, ["id": c.id.uuidString])
            } else { await HTTPResponse.json(conn, status: 405, [:]) }
            return
        }
        guard parts.count >= 3, let id = UUID(uuidString: parts[2]),
              let c = store.conversations.first(where: { $0.id == id }), c.web == client else {
            await HTTPResponse.json(conn, status: 404, ["error": ["message": "Dit gesprek bestaat niet (meer)."]]); return
        }
        let action = parts.count > 3 ? parts[3] : ""
        switch (r.method, action) {
        case ("GET", ""):
            // long poll: wait until something changed, at most 20 seconds
            let since = query["v"] ?? ""
            let end = Date().addingTimeInterval(20)
            while Self.version(id, app) == since && Date() < end {
                try? await Task.sleep(for: .milliseconds(150))
            }
            await HTTPResponse.json(conn, status: 200, Self.state(id, app))
        case ("POST", "send"):
            let text = (body["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var attachments: [Attachment] = []
            var texts: [String] = []
            for f in body["files"] as? [[String: Any]] ?? [] {
                let name = f["name"] as? String ?? "bestand"
                if let t = f["text"] as? String { texts.append("--- \(name) ---\n\(t)") }
                if let url = f["image"] as? String, let comma = url.firstIndex(of: ","),
                   let data = Data(base64Encoded: String(url[url.index(after: comma)...])), let img = NSImage(data: data),
                   let a = ImageAttachment.make(from: img, name: name) { attachments.append(a) }
            }
            let prompt = ([text] + texts).filter { !$0.isEmpty }.joined(separator: "\n\n")
            guard !prompt.isEmpty || !attachments.isEmpty else { await HTTPResponse.json(conn, status: 400, ["error": ["message": "Leeg bericht."]]); return }
            guard !chat.isBusy(id) else { await HTTPResponse.json(conn, status: 409, ["error": ["message": "Het model is nog bezig met dit gesprek."]]); return }
            if !attachments.isEmpty && !chat.seesImages && app.engine.state.isRunning { attachments = [] }
            await HTTPResponse.json(conn, status: 200, ["ok": true])
            AppLog.info("Delen", "gesprek \(id.uuidString.prefix(8)): vraag van \(lastClient ?? "?")")
            Task { @MainActor in
                if !app.engine.state.isRunning {
                    let byTasks = app.modelStartedByTasks
                    let ready = await app.ensureModel()
                    if !byTasks { app.modelStartedByTasks = false }
                    guard ready else {
                        store.update(id) { c in
                            c.messages.append(ChatMessage(role: .user, text: prompt))
                            var m = ChatMessage(role: .assistant, text: "")
                            m.error = L("Het model kon niet starten op de Mac.")
                            c.messages.append(m)
                        }
                        return
                    }
                }
                chat.send(text: prompt, attachments: attachments, in: id, store: store, baseURL: app.engine.baseURL)
            }
        case ("POST", "stop"):
            chat.stop(id)
            await HTTPResponse.json(conn, status: 200, ["ok": true])
        case ("POST", "approve"):
            guard let a = chat.approvals[id], a.id.uuidString == body["approval"] as? String else {
                await HTTPResponse.json(conn, status: 409, ["error": ["message": "Deze vraag is al beantwoord."]]); return
            }
            if a.admin { await HTTPResponse.json(conn, status: 403, ["error": ["message": "Dit vraagt beheerdersrechten en kan alleen op de Mac."]]); return }
            let allow = body["allow"] as? Bool ?? false
            chat.answer(a, allow: allow, always: allow && (body["always"] as? Bool ?? false) && !a.everyTime)
            AppLog.info("Delen", "gesprek \(id.uuidString.prefix(8)): \(a.title) \(allow ? "toegestaan" : "geweigerd")")
            await HTTPResponse.json(conn, status: 200, ["ok": true])
        case ("POST", "rename"):
            let t = (body["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { store.update(id) { $0.title = String(t.prefix(80)) }; store.save() }
            await HTTPResponse.json(conn, status: 200, ["ok": true])
        case ("POST", "folder"):
            guard !chat.isBusy(id) else { await HTTPResponse.json(conn, status: 409, ["error": ["message": "Wacht tot het model klaar is."]]); return }
            let f = body["folder"] as? String ?? ""
            if f.isEmpty { store.update(id) { $0.workspace = nil } }
            else if let ok = Self.allowedFolder(f) { store.update(id) { $0.workspace = ok.path } }
            else { await HTTPResponse.json(conn, status: 403, ["error": ["message": "Deze map is niet gedeeld."]]); return }
            store.save()
            await HTTPResponse.json(conn, status: 200, ["ok": true])
        case ("DELETE", ""):
            chat.stop(id)
            store.delete(id)
            await HTTPResponse.json(conn, status: 200, ["ok": true])
        default:
            await HTTPResponse.json(conn, status: 404, ["error": ["message": "Onbekend verzoek."]])
        }
    }

    // MARK: - what the page sees

    /// Changes whenever something the page shows changes; the page asks again with it.
    static func version(_ id: UUID, _ app: AppState) -> String {
        guard let c = app.store.conversations.first(where: { $0.id == id }) else { return "gone" }
        let last = c.messages.last
        return [String(c.messages.count), String(last?.text.count ?? 0), String(last?.reasoning.count ?? 0),
                String(c.messages.reduce(0) { $0 + $1.activities.count + $1.activities.filter(\.done).count }),
                last?.preparing ?? "", last?.error ?? "", app.chat.isBusy(id) ? "b" : "",
                app.chat.approvals[id]?.id.uuidString ?? "", c.title, c.workspace ?? "",
                (c.steps ?? []).map { $0.title + $0.status }.joined()].joined(separator: "|")
    }

    static func state(_ id: UUID, _ app: AppState) -> [String: Any] {
        guard let c = app.store.conversations.first(where: { $0.id == id }) else { return ["gone": true] }
        var messages: [[String: Any]] = []
        for m in c.messages where !m.isHidden && m.automatic != true {
            var o: [String: Any] = ["id": m.id.uuidString, "role": m.role.rawValue, "text": m.text]
            if !m.reasoning.isEmpty { o["reasoning"] = m.reasoning }
            if !m.attachments.isEmpty {
                o["images"] = m.attachments.map { "data:image/jpeg;base64," + $0.jpeg.base64EncodedString() }
            }
            if !m.activities.isEmpty {
                o["steps"] = m.activities.map { a -> [String: Any] in
                    var s: [String: Any] = ["label": a.label, "done": a.done]
                    if a.denied == true { s["denied"] = true }
                    if let out = a.output, !out.isEmpty { s["output"] = String(out.prefix(4000)) }
                    return s
                }
            }
            if !m.sources.isEmpty { o["sources"] = m.sources.map { ["title": $0.title, "url": $0.url] } }
            if let t = m.tokensPerSecond { o["tps"] = Int(t.rounded()) }
            if let e = m.error { o["error"] = e }
            if let p = m.preparing { o["preparing"] = p }
            messages.append(o)
        }
        var out: [String: Any] = ["id": c.id.uuidString, "title": c.displayTitle, "folder": c.workspace ?? "",
                                  "busy": app.chat.isBusy(id), "messages": messages, "v": version(id, app)]
        if let steps = c.steps, !steps.isEmpty { out["plan"] = steps.map { ["title": $0.title, "status": $0.status] } }
        if let a = app.chat.approvals[id] {
            out["approval"] = ["id": a.id.uuidString, "title": a.title, "detail": String(a.detail.prefix(6000)),
                               "warnings": a.warnings, "admin": a.admin, "everyTime": a.everyTime] as [String: Any]
        }
        return out
    }

    /// The shared folders, or the folders inside one of them.
    nonisolated static func folders(_ path: String?) -> [String: Any] {
        let roots = sharedFolders
        guard let path, !path.isEmpty else {
            return ["roots": roots.map { ["name": $0.lastPathComponent, "path": $0.path] }]
        }
        guard let dir = allowedFolder(path, roots: roots) else { return ["error": ["message": "Deze map is niet gedeeld."]] }
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        let subs = items.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && $0.pathExtension != "app" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .prefix(500).map { ["name": $0.lastPathComponent, "path": $0.path] }
        let isRoot = roots.contains { $0.standardizedFileURL.path == dir.standardizedFileURL.path }
        return ["path": dir.path, "name": dir.lastPathComponent, "folders": Array(subs),
                "parent": isRoot ? "" : dir.deletingLastPathComponent().path]
    }

    nonisolated static func query(_ path: String) -> [String: String] {
        var out: [String: String] = [:]
        for item in URLComponents(string: "http://x" + path)?.queryItems ?? [] { out[item.name] = item.value ?? "" }
        return out
    }
}
