import Foundation
import AppKit
import Network

/// The chat page's conversations are real MacAIMagic conversations (marked `web`, a globe in the sidebar): the app's
/// own chat client runs them, with the web, the browser and a folder the owner allows (Instellingen → Delen), and asks
/// every change on an approval card in the browser. Each browser sees only its own conversations. The owner's own phone
/// (`owner`, OwnerPhone.swift) sees the owner's conversations instead, as in the sidebar, with every tool.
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

    func webAPI(_ r: HTTPRequest, path: String, on conn: NWConnection, owner: Bool = false) async {
        guard let app else { return }
        let client = (r.headers["x-client"] ?? "").trimmingCharacters(in: .whitespaces)
        guard (8...64).contains(client.count), client.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else {
            await HTTPResponse.json(conn, status: 400, ["error": ["message": "X-Client ontbreekt."]]); return
        }
        let query = Self.query(r.path)
        let body = (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any] ?? [:]
        let parts = path.split(separator: "/").map(String.init)   // ["api", "chats", id, action]

        // the owner may work in any folder of their own; a colleague only in the shared ones
        let roots = owner ? [FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()] : Self.sharedFolders
        if path == "/api/folders" {
            await HTTPResponse.json(conn, status: 200, Self.folders(query["path"], roots: roots))
            return
        }
        let store = app.store, chat = app.chat
        // the owner's conversations as the sidebar shows them (not a colleague's, not a Studio agent's); a colleague's own
        let mine: (Conversation) -> Bool = owner ? { $0.web == nil && $0.hidden != true && $0.studioLead == nil } : { $0.web == client }
        if parts.count == 2 {
            if r.method == "GET" {
                let list = store.conversations.filter(mine).sorted { $0.updated > $1.updated }.prefix(owner ? 300 : .max).map { c -> [String: Any] in
                    ["id": c.id.uuidString, "title": c.displayTitle, "updated": c.updated.timeIntervalSince1970 * 1000,
                     "folder": c.workspace ?? "", "busy": chat.isBusy(c.id), "studio": c.studioRole != nil]
                }
                await HTTPResponse.json(conn, status: 200, ["chats": Array(list), "folders": owner || !Self.sharedFolders.isEmpty])
            } else if r.method == "POST" {
                var c = Conversation()
                if !owner { c.web = client }
                if let f = body["folder"] as? String, !f.isEmpty {
                    guard let ok = Self.allowedFolder(f, roots: roots) else { await HTTPResponse.json(conn, status: 403, ["error": ["message": "Deze map is niet gedeeld."]]); return }
                    c.workspace = ok.path
                }
                store.conversations.insert(c, at: 0)
                store.save()
                await HTTPResponse.json(conn, status: 200, ["id": c.id.uuidString])
            } else { await HTTPResponse.json(conn, status: 405, [:]) }
            return
        }
        // the phone may also open a Studio agent's conversation (not listed), never a colleague's
        guard parts.count >= 3, let id = UUID(uuidString: parts[2]),
              let c = store.conversations.first(where: { $0.id == id }), owner ? c.web == nil : c.web == client else {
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
            await HTTPResponse.json(conn, status: 200, Self.state(id, app, owner: owner, limit: Int(query["n"] ?? "") ?? Self.ownerShown,
                                                                  after: query["after"]))
        case ("GET", "image") where owner:
            // a picture of the conversation by itself: the state names it instead of carrying it on every change
            guard let m = c.messages.first(where: { $0.id.uuidString == query["m"] }), let i = Int(query["i"] ?? ""),
                  m.attachments.indices.contains(i) else { await HTTPResponse.send(conn, status: 404, body: Data()); return }
            await HTTPResponse.send(conn, status: 200, headers: ["Content-Type": "image/jpeg", "Cache-Control": "private, max-age=86400"],
                                    body: m.attachments[i].jpeg)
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
            if owner {
                if !attachments.isEmpty && !chat.seesImages && app.engine.state.isRunning { attachments = [] }
                let queued = chat.isBusy(id)
                await HTTPResponse.json(conn, status: 200, ["ok": true, "queued": queued])
                AppLog.info("Delen", "gesprek \(id.uuidString.prefix(8)): vraag van je telefoon")
                ownerSend(prompt, attachments: attachments, in: id)
                return
            }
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
            else if let ok = Self.allowedFolder(f, roots: roots) { store.update(id) { $0.workspace = ok.path } }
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

    /// How many messages the phone gets at first; it asks for more when the owner scrolls back.
    nonisolated static let ownerShown = 60

    /// What the page shows of a conversation. For the owner's phone (long conversations, over a mobile network): the
    /// last `limit` messages, with the number left out (`earlier`) and in all (`total`), pictures by address and shorter
    /// step output. While it follows a conversation the phone names a message it already has (`after`): then only the
    /// messages after it come, as the older ones do not change. The app's own messages with pictures (a screenshot it
    /// looked at) show as pictures.
    static func state(_ id: UUID, _ app: AppState, owner: Bool = false, limit: Int = ownerShown, after: String? = nil) -> [String: Any] {
        guard let c = app.store.conversations.first(where: { $0.id == id }) else { return ["gone": true] }
        let visible = c.messages.filter { !$0.isHidden && ($0.automatic != true || (owner && !$0.attachments.isEmpty)) }
        var start = 0, anchored = false
        if owner {
            if let after, !after.isEmpty, let i = visible.firstIndex(where: { $0.id.uuidString == after }) { start = i + 1; anchored = true }
            else { start = max(0, visible.count - max(1, limit)) }
        }
        var messages: [[String: Any]] = []
        for m in visible[start...] {
            var o: [String: Any] = ["id": m.id.uuidString, "role": m.automatic == true ? "assistant" : m.role.rawValue,
                                    "text": m.automatic == true ? "" : m.text]
            if !m.reasoning.isEmpty { o["reasoning"] = m.reasoning }
            if !m.attachments.isEmpty {
                o["images"] = owner ? m.attachments.indices.map { "img:\(m.id.uuidString):\($0)" }
                    : m.attachments.map { "data:image/jpeg;base64," + $0.jpeg.base64EncodedString() }
            }
            if !m.activities.isEmpty {
                o["steps"] = m.activities.map { a -> [String: Any] in
                    var s: [String: Any] = ["label": a.label, "done": a.done]
                    if a.denied == true { s["denied"] = true }
                    if let out = a.output, !out.isEmpty { s["output"] = String(out.prefix(owner ? 1500 : 4000)) }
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
                                  "busy": app.chat.isBusy(id), "messages": messages, "v": version(id, app), "earlier": start]
        if owner {
            out["total"] = visible.count
            if anchored { out["after"] = after }
            if c.studioRole != nil { out["studio"] = true }
        }
        if let steps = c.steps, !steps.isEmpty { out["plan"] = steps.map { ["title": $0.title, "status": $0.status] } }
        if let a = app.chat.approvals[id] {
            out["approval"] = ["id": a.id.uuidString, "title": a.title, "detail": a.detail,   // all of it: the yes is for all of it
                              
                               "warnings": a.warnings, "admin": a.admin, "everyTime": a.everyTime] as [String: Any]
        }
        return out
    }

    /// The shared folders, or the folders inside one of them.
    nonisolated static func folders(_ path: String?, roots: [URL] = sharedFolders) -> [String: Any] {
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
