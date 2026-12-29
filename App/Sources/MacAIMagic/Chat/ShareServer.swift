import Foundation
import Network
import CryptoKit

/// Shares the model on the local network (Instellingen → Delen): a chat page for colleagues at http://<mac>:8090 and an
/// OpenAI-compatible /v1 for VS Code and other programs. The engine itself keeps listening on this Mac only; requests
/// from the network come through here, with the access code, and take their turn with the app's own conversations.
@MainActor
final class ShareServer: ObservableObject {
    /// The network's turn in the engine, the same for every colleague (one slot, saved like a conversation).
    nonisolated static let owner = UUID(uuidString: "5EA2E000-0000-4000-8000-00000000D31E")!
    /// What may be asked of the engine, and whether it writes (and so waits its turn).
    nonisolated static let routes: [String: Bool] = ["/v1/chat/completions": true, "/v1/completions": true, "/v1/embeddings": true,
                                         "/v1/models": false]

    @Published private(set) var running = false
    @Published private(set) var problem: String?
    @Published var requests = 0
    @Published private(set) var lastClient: String?

    private(set) weak var app: AppState?
    /// The owner's own phones (Instellingen → Delen → Je telefoon), with the hash of each one's key.
    @Published var devices: [OwnerDevice] = ShareServer.loadDevices()
    /// The code shown on the Mac to pair a phone: once, for ten minutes.
    @Published var pairing: PairingOffer?
    /// Who is connected right now: phones, colleagues and programs.
    let activity = ShareActivity()
    private var listener: NWListener?
    private var port: UInt16 = 0
    private var failures: [String: [Date]] = [:]
    /// Connections whose request is not in yet, per address.
    private var reading: [String: Int] = [:]

    init(app: AppState) {
        self.app = app
        // a phone that drops off was last there at its last request, not at the minute its "laatst" was kept
        activity.onGone = { [weak self] gone in
            guard let self else { return }
            let last = Dictionary(gone.filter { $0.kind == .phone }.map { ($0.id, $0.last) }, uniquingKeysWith: max)
            guard !last.isEmpty else { return }
            self.setDevices(self.devices.map { d in
                guard let t = last[Connections.phoneID(d.id)] else { return d }
                var d = d; d.lastSeen = max(d.lastSeen ?? t, t); return d
            })
        }
    }

    /// Starts or stops the server as the settings say: for colleagues, for the owner's phone, or both.
    func apply() {
        let s = Settings.shared
        if s.shareEnabled && s.shareCode.isEmpty { s.shareCode = Self.newCode() }
        let on = (s.shareEnabled || s.sharePhone) && !TestBuild.isActive
        let wanted = on ? UInt16(clamping: s.sharePort) : 0
        if wanted == port, (listener != nil) == on { return }
        stop()
        guard on else { return }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            guard let p = NWEndpoint.Port(rawValue: wanted) else { throw NSError(domain: "Share", code: 1) }
            let l = try NWListener(using: params, on: p)
            l.newConnectionHandler = { [weak self] conn in Task { @MainActor in self?.accept(conn) } }
            l.stateUpdateHandler = { state in
                Task { @MainActor [weak self] in
                    switch state {
                    case .ready: self?.running = true; self?.problem = nil
                    case .failed(let e):
                        self?.running = false
                        self?.problem = L("Poort \(Int(wanted)) is niet vrij: \(e.localizedDescription)")
                        AppLog.error("Delen", self?.problem ?? "")
                    case .cancelled: self?.running = false
                    default: break
                    }
                }
            }
            l.start(queue: .global())
            listener = l
            port = wanted
            AppLog.info("Delen", "aan op poort \(wanted)")
        } catch {
            problem = L("Kon niet delen: \(error.localizedDescription)")
            AppLog.error("Delen", problem ?? "")
        }
    }

    func stop() {
        if listener != nil { AppLog.info("Delen", "uit") }
        listener?.cancel()
        listener = nil
        port = 0
        running = false
        activity.clear()
    }

    /// 12 letters and digits that cannot be mixed up (no 0/O, 1/I/L), in groups of four.
    nonisolated static func newCode() -> String {
        let alphabet = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
        var g = SystemRandomNumberGenerator()
        let chars = (0..<12).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &g)] }
        return stride(from: 0, to: 12, by: 4).map { String(chars[$0..<$0 + 4]) }.joined(separator: "-")
    }

    /// The addresses colleagues can type: the Mac's name and its IPv4 addresses on the network.
    nonisolated static func addresses(port: Int) -> [String] {
        var out: [String] = []
        let name = ProcessInfo.processInfo.hostName
        if name.hasSuffix(".local") { out.append("http://\(name):\(port)") }
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return out }
        defer { freeifaddrs(list) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let i = p.pointee
            guard let sa = i.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  (i.ifa_flags & UInt32(IFF_UP)) != 0, (i.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            let ifname = String(cString: i.ifa_name)
            guard ifname.hasPrefix("en") || ifname.hasPrefix("bridge") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: host)
                if !ip.hasPrefix("169.254.") { out.append("http://\(ip):\(port)") }
            }
        }
        return out
    }

    // MARK: - requests

    private func accept(_ conn: NWConnection) {
        let client: String
        if case .hostPort(let h, _) = conn.endpoint { client = "\(h)".components(separatedBy: "%").first ?? "\(h)" } else { client = "?" }
        // someone who opens connections and says nothing must not fill the memory the model needs
        guard reading.values.reduce(0, +) < Self.mostReading, reading[client, default: 0] < Self.mostReadingEach else { conn.cancel(); return }
        reading[client, default: 0] += 1
        conn.start(queue: .global())
        Task.detached { [weak self] in
            let request = await HTTPRequest.read(from: conn) { head in await self?.mayBeLarge(head, client: client) ?? false }
            await self?.read(client)
            guard let request else { conn.cancel(); return }
            // the Mac's own address the request came in on: its Tailscale address, or this Mac itself
            var local: String?
            if case .hostPort(let h, _)? = conn.currentPath?.localEndpoint { local = "\(h)".components(separatedBy: "%").first }
            await self?.handle(request, on: conn, client: client, local: local)
        }
    }

    private static let mostReading = 200, mostReadingEach = 40

    private func read(_ client: String) {
        let left = reading[client, default: 1] - 1
        reading[client] = left > 0 ? left : nil
    }

    /// Only who may come in sends more than a little: a stranger's 64 MB are not taken in first.
    private func mayBeLarge(_ head: HTTPRequest, client: String) -> Bool {
        if head.headers["x-owner"] != nil { return Self.device(for: head.headers["x-owner"], in: devices) != nil }
        return Settings.shared.shareEnabled && !blocked(client) && Self.codeMatches(head.accessCode, Settings.shared.shareCode)
    }

    /// What the page may do: its own script and nothing else, no pictures or requests to other servers. The script is
    /// known by its hash, so a script that comes in with a text does not run.
    nonisolated static func pagePolicy(_ page: Data) -> String {
        let html = String(decoding: page, as: UTF8.self)
        var script = "'none'"
        if let a = html.range(of: "<script>"), let b = html.range(of: "</script>", range: a.upperBound..<html.endIndex) {
            script = "'sha256-" + Data(SHA256.hash(data: Data(html[a.upperBound..<b.lowerBound].utf8))).base64EncodedString() + "'"
        }
        return "default-src 'none'; script-src \(script); style-src 'unsafe-inline'; img-src 'self' data: blob:; connect-src 'self'; "
            + "base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
    }

    private func handle(_ r: HTTPRequest, on conn: NWConnection, client: String, local: String? = nil) async {
        let path = r.path.components(separatedBy: "?").first ?? r.path
        if r.method == "OPTIONS" { await HTTPResponse.send(conn, status: 204, headers: HTTPResponse.cors, body: Data()); return }
        if r.method == "GET" && (path == "/" || path == "/index.html") {
            let page = Paths.webPage.flatMap { try? Data(contentsOf: $0) } ?? Data("MacAIMagic".utf8)
            await HTTPResponse.send(conn, status: 200, headers: ["Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-cache",
                                                                   "Content-Security-Policy": Self.pagePolicy(page),
                                                                   "X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer"], body: page)
            return
        }
        if path == "/favicon.ico" { await HTTPResponse.send(conn, status: 404, body: Data()); return }
        // the page's name and logo show before the code is given
        if r.method == "GET" && path == "/api/brand" {
            await HTTPResponse.json(conn, status: 200, Self.brand())
            return
        }
        if r.method == "GET" && path == "/logo" {
            if let f = Self.logoFile, let data = try? Data(contentsOf: f) {
                await HTTPResponse.send(conn, status: 200, headers: ["Content-Type": Self.mime(f), "Cache-Control": "max-age=86400",
                                                                       "Content-Security-Policy": "script-src 'none'"], body: data)
            } else { await HTTPResponse.send(conn, status: 404, body: Data()) }
            return
        }

        // the owner's own phone, over Tailscale: its own key, and all the owner's conversations
        if path.hasPrefix("/api/owner/") || r.headers["x-owner"] != nil {
            await ownerRequest(r, path: path, on: conn, client: client, local: local)
            return
        }
        guard Settings.shared.shareEnabled else {
            await HTTPResponse.json(conn, status: 404, ["error": ["message": "Delen met collega's staat uit op deze Mac.", "type": "share_off"]])
            return
        }

        // everything else needs the code
        if blocked(client) {
            await HTTPResponse.json(conn, status: 429, ["error": ["message": "Te vaak een verkeerde code. Probeer het over 10 minuten opnieuw."]])
            return
        }
        guard Self.codeMatches(r.accessCode, Settings.shared.shareCode) else {
            failed(client)
            await HTTPResponse.json(conn, status: 401, ["error": ["message": "Toegangscode ontbreekt of klopt niet.", "type": "invalid_api_key"]])
            return
        }
        requests += 1
        lastClient = client
        // the chat page says which browser it is; a program (VS Code) is known by its address
        if let page = r.headers["x-client"]?.trimmingCharacters(in: .whitespaces), !page.isEmpty {
            activity.saw("page:" + page, name: client, kind: .colleague)
        } else {
            activity.saw("api:" + client, name: client, kind: .program)
        }

        if path == "/api/info" {
            let model = app?.engine.model ?? app?.selectedModel
            let running = app?.engine.state.isRunning ?? false
            await HTTPResponse.json(conn, status: 200, ["name": Host.current().localizedName ?? "MacAIMagic",
                                                        "model": model?.name ?? "", "modelID": model?.id ?? "",
                                                        "running": running, "vision": model?.vision != nil,
                                                        "version": Paths.appVersion ?? ""])
            return
        }
        if path == "/api/folders" || path == "/api/chats" || path.hasPrefix("/api/chats/") {
            await webAPI(r, path: path, on: conn)
            return
        }
        guard let writes = Self.routes[path] else {
            await HTTPResponse.json(conn, status: 404, ["error": ["message": "Onbekend adres: \(path)"]])
            return
        }
        await proxy(r, path: path, writes: writes, on: conn, client: client)
    }

    private func proxy(_ r: HTTPRequest, path: String, writes: Bool, on conn: NWConnection, client: String) async {
        guard let app else { return }
        if writes, !Self.bringsItsOwnMedia(r.body) {
            await HTTPResponse.json(conn, status: 400, ["error": ["message": "Stuur een afbeelding, video of geluid mee in het verzoek zelf (data:…;base64), niet als adres: de Mac haalt niets op voor een ander."]])
            return
        }
        let began = Date()
        if writes || !(app.engine.state.isRunning) {
            let byTasks = app.modelStartedByTasks
            let ready = await app.ensureModel()
            if !byTasks { app.modelStartedByTasks = false }   // a task's end must not stop what a colleague started
            guard ready else {
                await HTTPResponse.json(conn, status: 503, ["error": ["message": "Het model kan nu niet laden op de Mac (staat er een afbeelding in de maak, of is er geen model gekozen?)."]])
                return
            }
        }
        var req = URLRequest(url: app.engine.baseURL.appendingPathComponent(String(path.dropFirst())))
        req.httpMethod = r.method
        req.httpBody = r.method == "GET" ? nil : r.body
        req.setValue(r.headers["content-type"] ?? "application/json", forHTTPHeaderField: "Content-Type")
        if !Settings.shared.apiKey.isEmpty { req.setValue("Bearer \(Settings.shared.apiKey)", forHTTPHeaderField: "Authorization") }
        req.timeoutInterval = 3600

        let gate = app.chat.gate
        let owner = UUID()
        if writes {
            guard await gate.acquire(owner) else { return }
            await app.chat.slots?.enter(Self.owner)
        }
        defer { if writes { gate.release(owner) } }

        let status = await Self.forward(req, to: conn)
        let seconds = String(format: "%.1f", Date().timeIntervalSince(began))
        if status == 200 { AppLog.info("Delen", "\(client) \(path) \(seconds) s") }
        else { AppLog.error("Delen", "\(client) \(path): status \(status) na \(seconds) s") }
    }

    /// No picture, video or sound that is named by an address: the engine would fetch it itself, from this Mac, also inside
    /// the owner's network. False for what is no JSON too: the engine has nothing to do with that.
    nonisolated static func bringsItsOwnMedia(_ body: Data) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: body, options: .fragmentsAllowed) else { return false }
        let media: Set = ["image_url", "video_url", "audio_url", "input_image", "input_video", "input_audio", "source"]
        func fine(_ v: Any, media inside: Bool) -> Bool {
            switch v {
            case let s as String:
                let start = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return !inside || !["http:", "https:", "file:"].contains(where: start.hasPrefix)
            case let a as [Any]: return a.allSatisfy { fine($0, media: inside) }
            case let d as [String: Any]: return d.allSatisfy { fine($1, media: inside || media.contains($0)) }
            default: return true
            }
        }
        return fine(json, media: false)
    }

    /// Sends the engine's answer on as it comes (an answer streams word by word); a client that goes away stops it.
    /// The status, or 0 when the client left.
    nonisolated static func forward(_ req: URLRequest, to conn: NWConnection) async -> Int {
        do {
            let (bytes, resp) = try await URLSession.shared.bytes(for: req)
            let http = resp as? HTTPURLResponse
            let status = http?.statusCode ?? 502
            var headers = HTTPResponse.cors
            headers["Content-Type"] = http?.value(forHTTPHeaderField: "Content-Type") ?? "application/json"
            headers["Transfer-Encoding"] = "chunked"
            headers["Cache-Control"] = "no-cache"
            guard await HTTPResponse.head(conn, status: status, headers: headers) else { return 0 }
            var buffer = Data()
            buffer.reserveCapacity(8192)
            for try await b in bytes {
                buffer.append(b)
                if b == 0x0A || buffer.count >= 8192 {
                    guard await HTTPResponse.chunk(conn, buffer) else { return 0 }   // the client left: the task ends, the engine stops
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            if !buffer.isEmpty { _ = await HTTPResponse.chunk(conn, buffer) }
            _ = await HTTPResponse.chunk(conn, Data())
            conn.cancel()
            return status
        } catch {
            await HTTPResponse.json(conn, status: 502, ["error": ["message": "De engine antwoordde niet: \(error.localizedDescription)"]])
            return 502
        }
    }

    // MARK: - name and logo

    nonisolated static let logoTypes = ["png", "jpg", "jpeg", "svg", "webp", "gif"]
    /// The chosen logo, kept in Application Support as share-logo.<type>.
    nonisolated static var logoFile: URL? {
        logoTypes.map { Paths.appSupport.appendingPathComponent("share-logo.\($0)") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Copies a picture in as the logo (any earlier one goes).
    nonisolated static func setLogo(from source: URL?) throws {
        for f in logoTypes.map({ Paths.appSupport.appendingPathComponent("share-logo.\($0)") }) { try? FileManager.default.removeItem(at: f) }
        guard let source else { return }
        let ext = source.pathExtension.lowercased()
        guard logoTypes.contains(ext) else { throw NSError(domain: "Share", code: 2, userInfo: [NSLocalizedDescriptionKey: L("Kies een PNG, JPEG, SVG, WebP of GIF.")]) }
        let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= 2_000_000 else { throw NSError(domain: "Share", code: 3, userInfo: [NSLocalizedDescriptionKey: L("Het logo mag hooguit 2 MB zijn.")]) }
        try FileManager.default.copyItem(at: source, to: Paths.appSupport.appendingPathComponent("share-logo.\(ext == "jpeg" ? "jpg" : ext)"))
    }

    nonisolated static func mime(_ f: URL) -> String {
        ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "svg": "image/svg+xml", "webp": "image/webp", "gif": "image/gif"][f.pathExtension.lowercased()] ?? "application/octet-stream"
    }

    /// The page's name, and the logo's date as its version (false without a logo).
    nonisolated static func brand() -> [String: Any] {
        let name = UserDefaults.standard.string(forKey: "shareName")?.trimmingCharacters(in: .whitespaces) ?? ""
        var logo: Any = false
        if let f = logoFile, let d = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
            logo = String(Int(d.timeIntervalSince1970))
        }
        return ["name": name.isEmpty ? "MacAIMagic" : String(name.prefix(60)), "logo": logo]
    }

    nonisolated static func codeMatches(_ given: String?, _ code: String) -> Bool {
        guard let given, !code.isEmpty else { return false }
        let a = Array(given.uppercased().utf8), b = Array(code.uppercased().utf8)
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    /// Ten wrong codes in ten minutes close the door to that address for ten minutes.
    func blocked(_ client: String) -> Bool {
        let recent = (failures[client] ?? []).filter { $0 > Date().addingTimeInterval(-600) }
        failures[client] = recent
        return recent.count >= 10
    }
    func failed(_ client: String) {
        failures[client, default: []].append(Date())
        AppLog.error("Delen", "verkeerde toegangscode van \(client)")
    }
}

// MARK: - a little HTTP/1.1

struct HTTPRequest {
    var method: String
    var path: String
    var headers: [String: String]   // names in lower case
    var body: Data

    /// The code from "Authorization: Bearer …" (as OpenAI clients send their key) or "X-Access-Code".
    var accessCode: String? {
        if let a = headers["authorization"], a.lowercased().hasPrefix("bearer ") { return String(a.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
        return headers["x-access-code"]
    }

    static let maxBody = 64 << 20

    static func parse(head: Data) -> HTTPRequest? {
        let lines = String(decoding: head, as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines.first?.split(separator: " ") ?? []
        guard first.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return HTTPRequest(method: String(first[0]), path: String(first[1]), headers: headers, body: Data())
    }

    /// What anyone may send; more only when `large` says yes to the head.
    static let smallBody = 64 << 10

    /// The whole request, or nil for one that is no HTTP, too large, or too slow: the head within `patience`, then each
    /// piece of the body within it.
    static func read(from conn: NWConnection, patience: TimeInterval = 20, large: ((HTTPRequest) async -> Bool)? = nil) async -> HTTPRequest? {
        let start = Date()
        func left() -> TimeInterval { patience - Date().timeIntervalSince(start) }
        var data = Data()
        let separator = Data("\r\n\r\n".utf8)
        while data.range(of: separator) == nil {
            guard data.count < 64 << 10, left() > 0, let more = await receive(conn, within: left()), !more.isEmpty else { return nil }
            data.append(more)
        }
        let end = data.range(of: separator)!
        guard var r = parse(head: data[..<end.lowerBound]) else { return nil }
        var body = Data(data[end.upperBound...])
        // (a negative length stopped the whole app: prefix(-1) is a fatal error in Swift)
        guard let length = Int(r.headers["content-length"] ?? "0"), (0...maxBody).contains(length) else { return nil }
        let small = length <= smallBody
        // refused on its head alone: the answer to who may not come in needs no body
        if !small, let large, await !large(r) { return r }
        while body.count < length {
            guard !small || left() > 0, let more = await receive(conn, within: small ? left() : patience), !more.isEmpty else { return nil }
            body.append(more)
        }
        r.body = body.prefix(length)
        return r
    }

    private static func receive(_ conn: NWConnection, within seconds: TimeInterval) async -> Data? {
        // a cancelled connection ends the receive below with an error
        let late = DispatchWorkItem { conn.cancel() }
        DispatchQueue.global().asyncAfter(deadline: .now() + max(seconds, 0.05), execute: late)
        defer { late.cancel() }
        return await withCheckedContinuation { go in
            conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, done, error in
                go.resume(returning: error != nil ? nil : (data ?? (done ? Data() : Data())))
            }
        }
    }
}

enum HTTPResponse {
    static let cors = ["Access-Control-Allow-Origin": "*",
                       "Access-Control-Allow-Headers": "Authorization, Content-Type, X-Access-Code, X-Client, X-Owner",
                       "Access-Control-Allow-Methods": "GET, POST, DELETE, OPTIONS"]

    static func reason(_ status: Int) -> String {
        [200: "OK", 204: "No Content", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
         405: "Method Not Allowed", 409: "Conflict", 429: "Too Many Requests",
         502: "Bad Gateway", 503: "Service Unavailable"][status] ?? "Status"
    }

    @discardableResult
    static func head(_ conn: NWConnection, status: Int, headers: [String: String]) async -> Bool {
        var text = "HTTP/1.1 \(status) \(reason(status))\r\n"
        for (k, v) in headers.sorted(by: { $0.key < $1.key }) { text += "\(k): \(v)\r\n" }
        text += "Connection: close\r\n\r\n"
        return await write(conn, Data(text.utf8))
    }

    static func chunk(_ conn: NWConnection, _ data: Data) async -> Bool {
        var out = Data((String(data.count, radix: 16) + "\r\n").utf8)
        out.append(data)
        out.append(contentsOf: "\r\n".utf8)
        return await write(conn, out)
    }

    static func send(_ conn: NWConnection, status: Int, headers: [String: String] = [:], body: Data) async {
        var h = headers
        h["Content-Length"] = String(body.count)
        if await head(conn, status: status, headers: h), !body.isEmpty { _ = await write(conn, body) }
        conn.cancel()
    }

    static func json(_ conn: NWConnection, status: Int, _ object: [String: Any]) async {
        let body = (try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys)) ?? Data()
        var h = cors
        h["Content-Type"] = "application/json"
        await send(conn, status: status, headers: h, body: body)
    }

    static func write(_ conn: NWConnection, _ data: Data) async -> Bool {
        await withCheckedContinuation { go in
            conn.send(content: data, completion: .contentProcessed { error in go.resume(returning: error == nil) })
        }
    }
}
