import Foundation
import Network

/// The only way out for a conversation of the shared chat page (its browser and fetch_url): a small proxy on this Mac that
/// looks every name up itself and connects only to the very addresses it checked. A check beforehand is not enough: a name
/// can point to a shop when it is checked and to the router a moment later, and a page can ask for frames, pictures and
/// sockets that no check of ours sees. After WinAIMagic's GuestRelay (aa98729).
final class GuestRelay: @unchecked Sendable {
    static let shared = GuestRelay()

    /// Makes the connection with an address that was checked; the tests play the internet here.
    nonisolated(unsafe) static var dial: ([UInt8], NWEndpoint.Port) -> NWConnection = { address, port in
        let host: NWEndpoint.Host? = address.count == 4 ? IPv4Address(Data(address)).map { .ipv4($0) } : IPv6Address(Data(address)).map { .ipv6($0) }
        return NWConnection(host: host ?? .ipv4(.any), port: port, using: .tcp)
    }

    struct Closed: LocalizedError { var errorDescription: String? { "The connection for shared conversations could not be made ready." } }

    private let queue = DispatchQueue(label: "MacAIMagic.guest-relay")
    private let lock = NSLock()
    private var listener: NWListener?
    private var refused: [String: Date] = [:]
    /// Another program on this Mac (a command in the fence, which has no internet) must not get out through here.
    private let password = UUID().uuidString + UUID().uuidString
    private static let user = "gast"

    /// How a web session goes through the relay. It throws when the relay is not there: then nothing goes out.
    func proxy() async throws -> ProxyConfiguration {
        let port = try await self.port()
        var p = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: .ipv4(.loopback), port: port))
        p.applyCredential(username: Self.user, password: password)
        p.allowFailover = false
        return p
    }

    /// The name was refused a moment ago, because it leads into the owner's network.
    func didRefuse(_ host: String?) -> Bool {
        lock.withLock { refused[host?.lowercased() ?? ""].map { Date().timeIntervalSince($0) < 60 } ?? false }
    }

    func port() async throws -> NWEndpoint.Port {
        for _ in 0..<100 {
            let l: NWListener = try lock.withLock {
                if let listener { return listener }
                let how = NWParameters.tcp
                how.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
                let l = try NWListener(using: how)
                l.newConnectionHandler = { [weak self] c in
                    guard let self else { return c.cancel() }
                    c.start(queue: self.queue)
                    Task { await self.serve(c) }
                }
                l.stateUpdateHandler = { [weak self, weak l] state in
                    // after a failure the next one who asks gets a new listener
                    if case .failed = state { l?.cancel(); self?.lock.withLock { if self?.listener === l { self?.listener = nil } } }
                }
                l.start(queue: queue)
                listener = l
                return l
            }
            if case .ready = l.state, let port = l.port, port != .any { return port }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Closed()
    }

    // MARK: one connection

    private func serve(_ client: NWConnection) async {
        defer { client.cancel() }
        // a client that says nothing does not stay
        let late = DispatchWorkItem { client.cancel() }
        queue.asyncAfter(deadline: .now() + 20, execute: late)
        guard let (head, rest) = await Self.head(client) else { return }
        late.cancel()
        let lines = head.components(separatedBy: "\r\n"), first = lines[0].split(separator: " ")
        // only tunnels: also a plain http page comes as one, so there is nothing to read or to change in it here
        guard first.count == 3, first[0] == "CONNECT", let colon = first[1].lastIndex(of: ":"),
              let number = UInt16(first[1][first[1].index(after: colon)...]), let port = NWEndpoint.Port(rawValue: number), number > 0 else {
            return await Self.say(client, "400 Bad Request")
        }
        let key = "basic " + Data("\(Self.user):\(password)".utf8).base64EncodedString()
        let given = lines.dropFirst().first { $0.lowercased().hasPrefix("proxy-authorization:") }?.dropFirst(20).trimmingCharacters(in: .whitespaces) ?? ""
        guard given.count == key.count, given.dropFirst(6) == key.dropFirst(6) else {
            return await Self.say(client, "407 Proxy Authentication Required", "Proxy-Authenticate: Basic realm=\"MacAIMagic\"\r\n")
        }
        let host = first[1][..<colon].trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let all = await WebTools.addresses(host)
        guard !all.isEmpty else { return await Self.say(client, "502 Bad Gateway") }
        let own = WebTools.ownNetworks()
        guard !WebTools.isOwnName(host), !all.contains(where: { WebTools.isPrivate($0, own: own) }) else {
            lock.withLock {
                refused = refused.filter { Date().timeIntervalSince($0.value) < 60 }
                refused[host.lowercased()] = Date()
            }
            AppLog.info("delen", "a shared conversation asked for \(host), which is in the own network; not opened")
            return await Self.say(client, "403 Forbidden")
        }
        for (i, address) in all.enumerated() {
            let server = Self.dial(address, port)
            guard await Self.connect(server, queue, seconds: i == all.count - 1 ? 15 : 5) else { server.cancel(); continue }
            defer { server.cancel() }
            guard await Self.send(client, Data("HTTP/1.1 200 Connection established\r\n\r\n".utf8)) else { return }
            if !rest.isEmpty { guard await Self.send(server, rest) else { return } }
            await withTaskGroup(of: Void.self) { g in
                // one side has nothing more to say: the other may still finish
                g.addTask { await Self.pump(client, server) }
                g.addTask { await Self.pump(server, client) }
            }
            return
        }
        await Self.say(client, "502 Bad Gateway")
    }

    private static func head(_ c: NWConnection) async -> (String, Data)? {
        var all = Data()
        while all.count < 64 << 10 {
            guard let (d, over) = await receive(c) else { return nil }
            all += d
            if let end = all.range(of: Data("\r\n\r\n".utf8)) {
                return (String(decoding: all[..<end.lowerBound], as: UTF8.self), Data(all[end.upperBound...]))
            }
            if over { return nil }
        }
        return nil
    }

    private static func say(_ c: NWConnection, _ status: String, _ more: String = "") async {
        _ = await send(c, Data("HTTP/1.1 \(status)\r\n\(more)Content-Length: 0\r\nConnection: close\r\n\r\n".utf8))
    }

    private static func pump(_ from: NWConnection, _ to: NWConnection) async {
        while let (d, over) = await receive(from) {
            if !d.isEmpty { guard await send(to, d) else { break } }
            if over { return await finish(to) }
        }
        // broken: nothing is left to finish
        from.cancel(); to.cancel()
    }

    private static func receive(_ c: NWConnection) async -> (Data, Bool)? {
        await withCheckedContinuation { cont in
            c.receive(minimumIncompleteLength: 1, maximumLength: 64 << 10) { d, _, over, error in
                cont.resume(returning: error != nil && d == nil ? nil : (d ?? Data(), over))
            }
        }
    }

    private static func send(_ c: NWConnection, _ d: Data) async -> Bool {
        await withCheckedContinuation { cont in c.send(content: d, completion: .contentProcessed { cont.resume(returning: $0 == nil) }) }
    }

    private static func finish(_ c: NWConnection) async {
        await withCheckedContinuation { cont in
            c.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in cont.resume() })
        }
    }

    private static func connect(_ c: NWConnection, _ queue: DispatchQueue, seconds: Double) async -> Bool {
        await withCheckedContinuation { cont in
            // (everything of this on one queue, so it answers once)
            var done = false
            let answer: (Bool) -> Void = { if !done { done = true; cont.resume(returning: $0) } }
            c.stateUpdateHandler = { state in
                switch state {
                case .ready: answer(true)
                case .failed, .cancelled, .waiting: answer(false)
                default: break
                }
            }
            c.start(queue: queue)
            queue.asyncAfter(deadline: .now() + seconds) { answer(false) }
        }
    }
}
