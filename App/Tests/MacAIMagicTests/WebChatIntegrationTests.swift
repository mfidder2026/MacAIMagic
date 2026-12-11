import XCTest
@testable import MacAIMagic

/// A colleague's conversation from the chat page, end to end with a real model: the share server, the app's own chat
/// client, a shared folder and an approval answered through the page's API. Set
///   MACAIMAGIC_WEBCHAT_MODEL=<model id> MACAIMAGIC_DATA=<a data folder of its own, with models/ linked to the app's>
///   MACAIMAGIC_WEBCHAT_DIR=<a folder to share> (MACAIMAGIC_WEBCHAT_MINUTES: keep serving afterwards, for a look)
/// The engine uses port 8110 and the page 8190, so an installed app on 8080 and 8090 is left alone.
@MainActor
final class WebChatIntegrationTests: XCTestCase {
    func testAColleagueWritesAFileAfterApproval() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let model = env["MACAIMAGIC_WEBCHAT_MODEL"], let dir = env["MACAIMAGIC_WEBCHAT_DIR"] else { throw XCTSkip("no model") }
        let s = Settings.shared
        s.port = 8110
        s.workspaceTools = true
        s.webSearch = true
        s.rightRead = "allow"; s.rightWrite = "allow"; s.rightRun = "allow"   // the owner allows all: the page must still ask
        s.contextSize = 32_768
        s.shareEnabled = true
        s.sharePort = 8190
        s.shareCode = "TEST-WEBC-HATS"
        s.shareName = "Testbureau"
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        s.shareFolders = folder.path
        let app = AppState()
        app.selectedModelID = model
        app.share.apply()
        defer { app.share.stop(); app.engine.stop() }
        for _ in 0..<50 where !app.share.running { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(app.share.running)

        let base = "http://127.0.0.1:8190"
        func call(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
            var r = URLRequest(url: URL(string: base + path)!)
            r.httpMethod = method
            r.setValue("Bearer TEST-WEBC-HATS", forHTTPHeaderField: "Authorization")
            r.setValue("integration-test-client", forHTTPHeaderField: "X-Client")
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let body { r.httpBody = try JSONSerialization.data(withJSONObject: body) }
            r.timeoutInterval = 60
            let (d, _) = try await URLSession.shared.data(for: r)
            return (try JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
        }
        let made = try await call("POST", "/api/chats", ["folder": folder.path])
        let id = try XCTUnwrap(made["id"] as? String)
        let outside = try await call("POST", "/api/chats", ["folder": "/etc"])
        XCTAssertNotNil(outside["error"], "a folder that is not shared is refused")
        _ = try await call("POST", "/api/chats/\(id)/send", ["text": "Schrijf met write_file een bestand groet.txt met daarin precies de tekst: Hallo van de chatpagina. Zeg daarna alleen 'klaar'."])

        // wait for the card, answer it through the page's API, then wait for the answer
        var approved = false
        var state: [String: Any] = [:]
        let end = Date().addingTimeInterval(900)
        var v = ""
        while Date() < end {
            state = try await call("GET", "/api/chats/\(id)?v=\(v.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")")
            v = state["v"] as? String ?? ""
            if let a = state["approval"] as? [String: Any], !approved {
                XCTAssertEqual(a["admin"] as? Bool, false)
                _ = try await call("POST", "/api/chats/\(id)/approve", ["approval": a["id"] as? String ?? "", "allow": true])
                approved = true
            }
            if approved, state["busy"] as? Bool == false, state["approval"] == nil { break }
        }
        XCTAssertTrue(approved, "the write was asked on the page, although the owner allows writing")
        let written = try? String(contentsOf: folder.appendingPathComponent("groet.txt"), encoding: .utf8)
        XCTAssertEqual(written?.trimmingCharacters(in: .whitespacesAndNewlines), "Hallo van de chatpagina.")
        let conv = app.store.conversations.first { $0.id.uuidString == id }
        XCTAssertEqual(conv?.web, "integration-test-client")
        // another browser does not see it
        var other = URLRequest(url: URL(string: base + "/api/chats/\(id)")!)
        other.setValue("Bearer TEST-WEBC-HATS", forHTTPHeaderField: "Authorization")
        other.setValue("another-browser-0001", forHTTPHeaderField: "X-Client")
        let (_, resp) = try await URLSession.shared.data(for: other)
        XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 404)
        print("WEBCHAT state:", (state["messages"] as? [[String: Any]])?.map { ($0["role"] as? String ?? "") + ": " + String(($0["text"] as? String ?? "").prefix(200)) + " steps=" + String(($0["steps"] as? [Any])?.count ?? 0) } ?? [])

        if let minutes = Double(env["MACAIMAGIC_WEBCHAT_MINUTES"] ?? ""), minutes > 0 {
            print("WEBCHAT serving \(base) for \(minutes) minutes")
            try await Task.sleep(for: .seconds(minutes * 60))
        }
    }
}
