import XCTest
import Network
@testable import MacAIMagic

/// A colleague's conversation does not get into the owner's network, also not when a name points somewhere else at the
/// moment of connecting. One web server on this Mac plays both the internet (names ending in .example, through
/// GuestRelay.dial) and the own network (asked for as 127.0.0.1). It writes down what it was asked.
@MainActor
final class GuestRelayTests: XCTestCase {
    private var server: Process!, port = 0, log: URL!
    private let dial = GuestRelay.dial, lookup = WebTools.lookup

    override func setUp() async throws {
        log = FileManager.default.temporaryDirectory.appendingPathComponent("two-worlds-\(UUID().uuidString).txt")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let script = """
        import sys
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
        class H(BaseHTTPRequestHandler):
            def do_GET(self):
                open(sys.argv[1], 'a').write(self.path + '\\n')
                own = '127.0.0.1:%d' % self.server.server_port
                name = 'http://%s.example:' + str(self.server.server_port)
                to = {'/door': 'http://' + own + '/geheim-omleiding', '/nas': name % 'nas' + '/geheim-nas', '/verhuisd': '/gewoon'}.get(self.path)
                self.send_response(302 if to else 200)
                if to: self.send_header('Location', to)
                self.send_header('Content-Type', 'text/html')
                self.send_header('Access-Control-Allow-Origin', '*')
                body = b'<title>GEHEIM</title><p>GEHEIM</p>'
                if self.path == '/gewoon': body = b'<title>Winkel</title><body>Fietsen</body>'
                if self.path == '/': body = ('''<title>Winkel</title><p>Welkom</p><p id="uit">bezig</p><p id="rtc"></p>
                    <iframe src="http://OWN/geheim-frame"></iframe><img src="http://localhost:PORT/geheim-plaatje">
                    <iframe src="NAS/geheim-nas"></iframe><video src="http://OWN/geheim-film.mp4" autoplay muted></video>
                    <video src="http://OWN/geheim-film.m3u8" autoplay muted></video><img src="http://192.168.1.9:PORT/geheim-ip"><img src="/door"><img src="http://a.localhost:PORT/geheim-naam">
                    <script src="http://2130706433:PORT/geheim-getal"></script><img src="http://[::1]:PORT/geheim-zes">
                    <script>
                    document.getElementById("rtc").textContent = "rtc " + typeof RTCPeerConnection;
                    try { new WebSocket("ws://OWN/geheim-socket"); } catch (e) {}
                    navigator.sendBeacon("http://OWN/geheim-baken");
                    fetch("http://OWN/geheim-fetch").then(r => r.text()).then(t => document.getElementById("uit").textContent = "gelezen " + t,
                        () => document.getElementById("uit").textContent = "dicht");
                    </script>'''.replace('OWN', own).replace('PORT', str(self.server.server_port)).replace('NAS', name % 'nas')).encode()
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            do_POST = do_GET
            def log_message(self, *a): pass
        s = ThreadingHTTPServer(('127.0.0.1', 0), H)
        print(s.server_port, flush=True)
        s.serve_forever()
        """
        server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = ["-I", "-c", script, log.path]
        let out = Pipe()
        server.standardOutput = out
        try server.run()
        port = try XCTUnwrap(Int(String(decoding: out.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
        let real = NWEndpoint.Port(rawValue: UInt16(port))!
        GuestRelay.dial = { _, _ in NWConnection(host: .ipv4(.loopback), port: real, using: .tcp) }
        let asked = Counter()
        let before = lookup
        WebTools.lookup = { name in
            switch name {
            case "nas.example": return [[192, 168, 1, 9]]
            case "half.example": return [[1, 1, 1, 1], [10, 0, 0, 1]]
            // the shop when it is checked, the router a moment later
            case "wissel.example": return asked.next() == 1 ? [[1, 1, 1, 1]] : [[192, 168, 1, 1]]
            case "weg.example": return []
            default: return name.hasSuffix(".example") ? [[1, 1, 1, 1]] : before(name)
            }
        }
    }
    override func tearDown() async throws {
        server.terminate()
        GuestRelay.dial = dial
        WebTools.lookup = lookup
        try? FileManager.default.removeItem(at: log)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock(); private var n = 0
        func next() -> Int { lock.withLock { n += 1; return n } }
    }
    private var asked: [String] { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    private func call(_ name: String, _ args: String = "{}") -> ToolCall { ToolCall(id: UUID().uuidString, name: name, arguments: args) }
    private func fetch(_ url: String) async -> Result<String, Error> {
        await ChatClient.$runWeb.withValue(true) { do { return .success(try await WebTools.fetch(url).0) } catch { return .failure(error) } }
    }

    func testANameThatChangesIsRefusedAtTheConnection() async throws {
        func site(_ n: String, _ path: String) -> String { "http://\(n).example:\(port)\(path)" }
        for path in ["/gewoon", "/verhuisd"] {
            let r = await fetch(site("winkel", path))
            XCTAssertEqual(try r.get(), "Winkel", path)
        }
        for url in [site("wissel", "/geheim"), site("winkel", "/door"), site("winkel", "/nas"), site("nas", "/geheim"), site("half", "/geheim"),
                    "http://127.0.0.1:\(port)/geheim", "http://2130706433:\(port)/geheim", "http://a.localhost:\(port)/geheim"] {
            if case .failure(let e) = await fetch(url) { XCTAssertTrue(e is WebTools.PrivateAddress, "\(url): \(e)") } else { XCTFail(url) }
        }
        if case .success = await fetch(site("weg", "/geheim")) { XCTFail("a name nobody knows") }
        XCTAssertFalse(asked.contains { $0.contains("geheim") }, "\(asked)")
    }

    /// The real window: frames, pictures, film, sockets and scripts of a page all want into the network.
    func testTheGuestsBrowserReachesNothing() async throws {
        let b = BrowserTools(guest: true)
        b.forTests = true
        var page = await b.run(call("browser_open", #"{"url":"http://winkel.example:\#(port)/"}"#))
        XCTAssertTrue(page.contains("Title: Winkel"), page)
        for _ in 0..<50 where page.contains("bezig") { try await Task.sleep(for: .milliseconds(100)); page = await b.run(call("browser_read")) }
        XCTAssertTrue(page.contains("dicht"), page)
        XCTAssertTrue(page.contains("rtc undefined"), page)
        try await Task.sleep(for: .seconds(1))
        // past the tool's own check
        for url in ["http://winkel.example:\(port)/door", "http://127.0.0.1:\(port)/geheim", "http://wissel.example:\(port)/geheim", "http://half.example:\(port)/geheim"] {
            let next = await b.run(call("browser_open", #"{"url":"\#(url)"}"#))
            XCTAssertFalse(next.contains("GEHEIM"), next)
        }
        XCTAssertTrue(asked.contains("/"))
        XCTAssertTrue(GuestRelay.shared.didRefuse("192.168.1.9"), "a device in the network goes to the relay, and no further")
        XCTAssertFalse(asked.contains { $0.contains("geheim") }, "\(asked)")
    }

    /// A command in the fence has no internet but does reach this Mac: it must not get out through the relay.
    func testTheRelayIsNotForOtherPrograms() async throws {
        let at = try await GuestRelay.shared.port()
        for (user, target) in [("", "winkel.example:80"), ("-U gast:raad", "winkel.example:80")] {
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            p.arguments = ["-s", "-m", "5", "-p", "-x", "http://127.0.0.1:\(at)", "-o", "/dev/null", "-w", "%{http_connect}"] + user.split(separator: " ").map(String.init) + ["http://\(target)/geheim"]
            p.standardOutput = out
            try p.run()
            let said = await Task.detached { String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) }.value
            XCTAssertEqual(said, "407")
        }
        XCTAssertEqual(asked, [])
    }

    func testAddressesOfTheOwnNetwork() async {
        for a in ["http://127.1/", "http://0x7f.1/", "http://[::1]/", "http://[::ffff:192.168.1.1]/", "http://[64:ff9b::c0a8:101]/", "http://[2002:c0a8:101::1]/",
                  "http://[fe80::1]/", "http://[fec0::1]/", "http://[fd12::1]/", "http://[ff02::1]/", "http://172.20.1.1/", "http://100.100.1.1/", "http://169.254.169.254/",
                  "http://LOCALHOST./", "http://mac.local./", "http://nas.example/", "http://half.example/"] {
            let own = await WebTools.isPrivate(URL(string: a)!)
            XCTAssertTrue(own, a)
        }
        for a in ["http://1.1.1.1/", "http://172.32.0.1/", "http://[2606:4700::1111]/", "http://[64:ff9b::101:101]/", "http://winkel.example/", "http://weg.example/"] {
            let own = await WebTools.isPrivate(URL(string: a)!)
            XCTAssertFalse(own, a)
        }
    }
}
