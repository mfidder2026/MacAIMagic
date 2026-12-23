import XCTest
import Network
@testable import MacAIMagic

final class ShareServerTests: XCTestCase {
    func testTheCodeIsTwelveCharactersThatCannotBeMixedUp() {
        let code = ShareServer.newCode()
        XCTAssertEqual(code.count, 14)
        XCTAssertEqual(code.split(separator: "-").count, 3)
        XCTAssertNil(code.rangeOfCharacter(from: CharacterSet(charactersIn: "0O1IL")))
        XCTAssertNotEqual(code, ShareServer.newCode())
    }

    func testTheCodeMatchesWhateverTheCaseAndNeverWhenEmpty() {
        XCTAssertTrue(ShareServer.codeMatches("abcd-efgh-jkmn", "ABCD-EFGH-JKMN"))
        XCTAssertFalse(ShareServer.codeMatches("ABCD-EFGH-JKMP", "ABCD-EFGH-JKMN"))
        XCTAssertFalse(ShareServer.codeMatches("ABCD", "ABCD-EFGH-JKMN"))
        XCTAssertFalse(ShareServer.codeMatches(nil, "ABCD-EFGH-JKMN"))
        XCTAssertFalse(ShareServer.codeMatches("", ""))
    }

    func testARequestGivesItsCodeAsBearerOrHeader() {
        let head = "POST /v1/chat/completions HTTP/1.1\r\nHost: mac\r\nAuthorization: Bearer ABCD-EFGH-JKMN\r\nContent-Length: 2"
        let r = HTTPRequest.parse(head: Data(head.utf8))
        XCTAssertEqual(r?.method, "POST")
        XCTAssertEqual(r?.path, "/v1/chat/completions")
        XCTAssertEqual(r?.headers["content-length"], "2")
        XCTAssertEqual(r?.accessCode, "ABCD-EFGH-JKMN")
        let other = HTTPRequest.parse(head: Data("GET /api/info HTTP/1.1\r\nX-Access-Code: XYZ".utf8))
        XCTAssertEqual(other?.accessCode, "XYZ")
        XCTAssertNil(HTTPRequest.parse(head: Data("nonsense".utf8)))
    }

    func testAWebChatWorksOnlyInASharedFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("shared-\(UUID().uuidString)", isDirectory: true)
        let inner = root.appendingPathComponent("project", isDirectory: true)
        let beside = FileManager.default.temporaryDirectory.appendingPathComponent("\(root.lastPathComponent)-other", isDirectory: true)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: beside, withIntermediateDirectories: true)
        let link = root.appendingPathComponent("escape")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: beside)
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: beside) }
        let roots = [root.resolvingSymlinksInPath()]
        XCTAssertNotNil(ShareServer.allowedFolder(root.path, roots: roots))
        XCTAssertNotNil(ShareServer.allowedFolder(inner.path, roots: roots))
        XCTAssertNil(ShareServer.allowedFolder(beside.path, roots: roots), "a folder whose name starts the same is not inside")
        XCTAssertNil(ShareServer.allowedFolder(link.path, roots: roots), "a link out of the shared folder is followed and refused")
        XCTAssertNil(ShareServer.allowedFolder(inner.path + "/../../", roots: roots))
        XCTAssertNil(ShareServer.allowedFolder("/etc", roots: roots))
        XCTAssertNil(ShareServer.allowedFolder("", roots: roots))
    }

    func testOnlyTheModelsAddressesGoToTheEngine() {
        XCTAssertEqual(ShareServer.routes["/v1/chat/completions"], true)
        XCTAssertEqual(ShareServer.routes["/v1/models"], false)
        XCTAssertNil(ShareServer.routes["/slots"])
        XCTAssertNil(ShareServer.routes["/props"])
    }

    /// A stand-in engine that streams three SSE lines slowly; the answer must reach the client as it comes, whole.
    func testAStreamedAnswerIsPassedOnWhole() async throws {
        let engine = try Listener { conn, _ in
            let lines = ["data: {\"a\":1}\n\n", "data: {\"a\":2}\n\n", "data: [DONE]\n\n"]
            _ = await HTTPResponse.head(conn, status: 200, headers: ["Content-Type": "text/event-stream", "Transfer-Encoding": "chunked"])
            for l in lines { _ = await HTTPResponse.chunk(conn, Data(l.utf8)); try? await Task.sleep(for: .milliseconds(50)) }
            _ = await HTTPResponse.chunk(conn, Data())
            conn.cancel()
        }
        let front = try Listener { conn, request in
            var req = URLRequest(url: URL(string: "http://127.0.0.1:\(engine.port)\(request.path)")!)
            req.httpMethod = request.method
            req.httpBody = request.body
            _ = await ShareServer.forward(req, to: conn)
        }
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(front.port)/v1/chat/completions")!)
        req.httpMethod = "POST"
        req.httpBody = Data("{\"stream\":true}".utf8)
        let (data, resp) = try await URLSession.shared.data(for: req)
        XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual((resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type"), "text/event-stream")
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "data: {\"a\":1}\n\ndata: {\"a\":2}\n\ndata: [DONE]\n\n")
    }

    /// `Content-Length: -1` stopped the whole app, before any code was asked for.
    func testANegativeLengthIsNoRequest() async throws {
        let front = try Listener { conn, _ in await HTTPResponse.json(conn, status: 200, ["ok": true]) }
        for length in ["-1", "9999999999999999999999", "abc", "\(HTTPRequest.maxBody + 1)"] {
            let answer = await Self.raw(front.port, "POST /x HTTP/1.1\r\nContent-Length: \(length)\r\n\r\nhoi")
            XCTAssertEqual(answer, "", length)
        }
        let fine = await Self.raw(front.port, "POST /x HTTP/1.1\r\nContent-Length: 3\r\n\r\nhoi")
        XCTAssertTrue(fine.hasPrefix("HTTP/1.1 200"), fine)
    }

    /// Who opens a connection and says nothing, or half, is let go; who may not come in is refused on the head alone.
    func testASlowOrUnknownVisitorTakesNoRoom() async throws {
        let front = try Listener(patience: 1, large: { $0.accessCode == "GOED" }) { conn, r in
            await HTTPResponse.json(conn, status: 200, ["body": r.body.count])
        }
        for part in ["", "GET / HT", "POST /x HTTP/1.1\r\nContent-Length: 10\r\n\r\nabc"] {
            let start = Date()
            let answer = await Self.raw(front.port, part)
            XCTAssertEqual(answer, "")
            XCTAssertLessThan(Date().timeIntervalSince(start), 4)
        }
        let start = Date()
        let stranger = await Self.raw(front.port, "POST /x HTTP/1.1\r\nContent-Length: 60000000\r\n\r\nabc")
        XCTAssertTrue(stranger.contains("\"body\":0"), stranger)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.9, "answered without waiting for the 60 MB")
    }

    private static func raw(_ port: UInt16, _ text: String) async -> String {
        await Task.detached {
            let s = socket(AF_INET, SOCK_STREAM, 0)
            defer { close(s) }
            var a = sockaddr_in()
            a.sin_family = sa_family_t(AF_INET); a.sin_port = port.bigEndian; a.sin_addr.s_addr = inet_addr("127.0.0.1")
            guard withUnsafePointer(to: &a, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }) == 0 else { return "no connection" }
            _ = text.withCString { send(s, $0, strlen($0), 0) }
            var out = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while case let n = recv(s, &buffer, buffer.count, 0), n > 0 { out.append(contentsOf: buffer[..<n]) }
            return String(decoding: out, as: UTF8.self)
        }.value
    }

    /// The page's own script runs, and nothing a text brings in.
    func testThePageAllowsOnlyItsOwnScript() throws {
        let page = try Data(contentsOf: XCTUnwrap(Paths.webPage))
        let policy = ShareServer.pagePolicy(page)
        XCTAssertTrue(policy.contains("script-src 'sha256-"), policy)
        XCTAssertFalse(policy.contains("script-src 'unsafe"))
        XCTAssertEqual(String(decoding: page, as: UTF8.self).components(separatedBy: "<script").count, 2, "one script: the policy knows one hash")
        XCTAssertNil(String(decoding: page, as: UTF8.self).range(of: #"<[^>]+\son(click|load|error|input)="#, options: .regularExpression))
        XCTAssertTrue(ShareServer.pagePolicy(Data("x".utf8)).contains("script-src 'none'"))
    }

    func testABodyLongerThanOnePacketIsReadWhole() async throws {
        let got = Box()
        let front = try Listener { conn, request in
            got.value = request.body.count
            await HTTPResponse.json(conn, status: 200, ["ok": true])
        }
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(front.port)/x")!)
        req.httpMethod = "POST"
        req.httpBody = Data(repeating: 65, count: 3_000_000)
        let (_, resp) = try await URLSession.shared.data(for: req)
        XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(got.value, 3_000_000)
    }
}

private final class Box: @unchecked Sendable { var value = 0 }

/// A one-route HTTP server on a free port of this Mac, with the share server's request reader.
private final class Listener: @unchecked Sendable {
    let listener: NWListener
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    init(patience: TimeInterval = 20, large: (@Sendable (HTTPRequest) async -> Bool)? = nil, _ handle: @escaping @Sendable (NWConnection, HTTPRequest) async -> Void) throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: params)
        listener.newConnectionHandler = { conn in
            conn.start(queue: .global())
            Task { if let r = await HTTPRequest.read(from: conn, patience: patience, large: large) { await handle(conn, r) } else { conn.cancel() } }
        }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.start(queue: .global())
        _ = ready.wait(timeout: .now() + 5)
    }
    deinit { listener.cancel() }
}

/// The real server in the app, on a free test port, without an engine: the page, the code and the door.
@MainActor
final class ShareServerAppTests: XCTestCase {
    func testThePageIsOpenAndTheRestNeedsTheCode() async throws {
        let s = Settings.shared
        let before = (s.shareEnabled, s.sharePort, s.shareCode, s.shareName)
        defer { s.shareEnabled = before.0; s.sharePort = before.1; s.shareCode = before.2; s.shareName = before.3 }
        s.shareName = "Fidder AI"
        let app = AppState()
        s.shareCode = "ABCD-EFGH-JKMN"
        s.sharePort = Int.random(in: 20000..<40000)
        s.shareEnabled = true
        app.share.apply()
        defer { app.share.stop() }
        for _ in 0..<50 where !app.share.running { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(app.share.running, app.share.problem ?? "")
        let base = "http://127.0.0.1:\(s.sharePort)"

        func get(_ path: String, code: String? = nil) async throws -> (Int, String) {
            var r = URLRequest(url: URL(string: base + path)!)
            if let code { r.setValue("Bearer \(code)", forHTTPHeaderField: "Authorization") }
            let (d, resp) = try await URLSession.shared.data(for: r)
            return ((resp as! HTTPURLResponse).statusCode, String(decoding: d, as: UTF8.self))
        }
        let page = try await get("/")
        XCTAssertEqual(page.0, 200)
        XCTAssertTrue(page.1.contains("MacAIMagic"))
        let brand = try await get("/api/brand")
        XCTAssertEqual(brand.0, 200, "the name shows before the code")
        XCTAssertTrue(brand.1.contains("\"name\":\"Fidder AI\""), brand.1)
        let noCode = try await get("/api/info").0
        XCTAssertEqual(noCode, 401)
        let info = try await get("/api/info", code: "abcd-efgh-jkmn")
        XCTAssertEqual(info.0, 200)
        XCTAssertTrue(info.1.contains("\"running\":false"), info.1)
        let other = try await get("/slots", code: s.shareCode).0
        XCTAssertEqual(other, 404)
        for _ in 0..<9 { _ = try await get("/api/info", code: "WRONG") }
        let shut = try await get("/api/info", code: s.shareCode).0
        XCTAssertEqual(shut, 429, "ten wrong codes close the door, also to the right one")
    }
}
