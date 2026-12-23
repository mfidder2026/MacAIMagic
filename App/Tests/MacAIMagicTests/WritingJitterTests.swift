import AppKit
import SwiftUI
import XCTest
@testable import MacAIMagic

/// An engine that works as a model does: each round it thinks (short, long and empty lines), says something and lists the
/// folder; the last round answers.
final class WritingEngine: URLProtocol {
    static let rounds = 4
    static let thought = ["De gebruiker wil weten wat er in de map staat.", "", "Kort.",
        "Een lange regel waarin het model van alles overweegt: eerst de bestanden, dan de tests, dan de vraag of het wel klopt wat er in de vorige stap uit kwam, en of dat nog eens moet.",
        "", "- punt een", "- punt twee", "Dus.",
        "Nog een lange regel, want zo denkt een model nu eenmaal: het herhaalt wat het al wist, het telt nog eens na, en het besluit dan toch om verder te gaan met de volgende stap.",
        "Goed.", "", "Verder met de map."].joined(separator: "\n")

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix(".writing.test") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let chat = request.url?.path.hasSuffix("/v1/chat/completions") == true
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: chat ? 200 : 404, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        guard chat else { client?.urlProtocolDidFinishLoading(self); return }
        var data = request.httpBody ?? Data()
        if data.isEmpty, let s = request.httpBodyStream {
            s.open()
            var buffer = [UInt8](repeating: 0, count: 1 << 16)
            while case let n = s.read(&buffer, maxLength: buffer.count), n > 0 { data.append(contentsOf: buffer[..<n]) }
        }
        let messages = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["messages"] as? [[String: Any]] ?? []
        let round = messages.filter { $0["role"] as? String == "tool" }.count
        let client = client, me = self
        DispatchQueue.global().async {
            func send(_ delta: [String: Any], finish: String? = nil) {
                var choice: [String: Any] = ["index": 0, "delta": delta]
                if let finish { choice["finish_reason"] = finish }
                client?.urlProtocol(me, didLoad: Data("data: ".utf8) + (try! JSONSerialization.data(withJSONObject: ["choices": [choice]])) + Data("\n\n".utf8))
            }
            func write(_ key: String, _ text: String) {
                var rest = Substring(text)
                while !rest.isEmpty { send([key: String(rest.prefix(5))]); rest = rest.dropFirst(5); Thread.sleep(forTimeInterval: 0.025) }
            }
            Thread.sleep(forTimeInterval: 0.2)
            write("reasoning_content", Self.thought)
            if round < Self.rounds {
                write("content", "Ik kijk in de map, ronde \(round + 1).")
                send(["tool_calls": [["index": 0, "id": "c\(round)", "type": "function", "function": ["name": "list_dir", "arguments": "{\"path\":\".\(String(repeating: "/", count: round))\"}"]]]], finish: "tool_calls")
            } else {
                write("content", String(repeating: "Dit staat er in de map, en dat is wat het betekent. ", count: 6))
                send([:], finish: "stop")
            }
            client?.urlProtocol(me, didLoad: Data("data: [DONE]\n\n".utf8))
            client?.urlProtocolDidFinishLoading(me)
        }
    }
}

/// How often the chat falls back down while the model thinks, uses tools and writes, in a real window outside every screen.
/// MACAIMAGIC_WRITING_JITTER=1, with MACAIMAGIC_DATA set to a folder of its own.
@MainActor
final class WritingJitterTests: XCTestCase {
    func testTheChatDoesNotFallBackWhileTheModelWorks() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["MACAIMAGIC_WRITING_JITTER"] != nil, env["MACAIMAGIC_DATA"] != nil else { throw XCTSkip("set MACAIMAGIC_WRITING_JITTER and MACAIMAGIC_DATA") }
        URLProtocol.registerClass(WritingEngine.self)
        defer { URLProtocol.unregisterClass(WritingEngine.self) }
        Settings.shared.language = "nl"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "x".write(to: dir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = AppState()
        var c = Conversation(title: "Schrijven")
        for i in 1...20 {
            c.messages.append(ChatMessage(role: .user, text: "Vraag \(i)"))
            c.messages.append(ChatMessage(role: .assistant, text: String(repeating: "Een eerder antwoord. ", count: 20)))
        }
        c.workspace = dir.path
        app.store.conversations = [c]
        app.store.selection = c.id
        let width = Double(env["MACAIMAGIC_WRITING_WIDTH"] ?? "") ?? 1000
        let size = NSSize(width: width, height: 760)
        let host = NSHostingView(rootView: ChatView(conversationID: c.id, scrollToEnd: true)
            .environmentObject(app).environmentObject(app.engine).environmentObject(app.models)
            .environmentObject(app.store).environmentObject(app.chat).environmentObject(Settings.shared)
            .environmentObject(app.metrics).environmentObject(app.bench).environmentObject(app.cluster).environmentObject(app.check)
            .environmentObject(app.documents).environmentObject(app.images)
            .frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -30_000, y: -30_000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        defer { window.orderOut(nil) }
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        app.chat.send(text: "Wat staat er in de map?", attachments: [], in: c.id, store: app.store, baseURL: URL(string: "http://een.writing.test")!)
        // where the answer is on screen, by the ring around its mark. Not the scroll position: that also changes, unseen,
        // when the lazy stack guesses the height of older messages again
        func ring(_ v: NSView) -> NSView? {
            if String(describing: type(of: v)).contains("PulseView") { return v }
            for sub in v.subviews { if let s = ring(sub) { return s } }
            return nil
        }
        func place() -> Double? { ring(host).map { Double($0.convert($0.bounds, to: nil).maxY) } }
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))      // the question itself comes in
        let start = Date()
        var last = place(), falls = 0, fallen = 0.0, largest = 0.0, turns = 0, up = true, samples = 0
        while app.chat.busy && Date().timeIntervalSince(start) < 90 {
            RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 60))
            let y = place(), d = (y ?? 0) - (last ?? y ?? 0)
            last = y
            if y == nil { continue }
            samples += 1
            // the end: the work folds into one line above the answer, which stays where it is
            if !app.chat.busy { break }
            if [350, 500].contains(samples), let folder = env["MACAIMAGIC_SNAPSHOT"], let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("writing-\(Int(width))-\(samples).png"))
            }
            guard abs(d) > 0.5 else { continue }
            if d < 0 { falls += 1; fallen -= d; largest = max(largest, -d); print("FALL \(String(format: "%.2f", Date().timeIntervalSince(start))) s: \(-d) points") }
            if (d > 0) != up { turns += 1; up = d > 0 }
        }
        let steps = app.store.conversations.first?.messages.filter { $0.role == .tool }.count ?? 0
        print("JITTER width \(Int(width)): \(samples) samples, \(steps) tool steps, fell back \(falls) times, \(Int(fallen)) points in all, at most \(Int(largest)); changed direction \(turns) times")
        XCTAssertEqual(steps, WritingEngine.rounds)
        if env["MACAIMAGIC_WRITING_JITTER"] != "measure" { XCTAssertLessThanOrEqual(fallen, 2, "the chat fell back") }
    }
}
