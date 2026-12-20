import XCTest
import SwiftUI
import AppKit
@testable import MacAIMagic

/// An engine that reads a long conversation the way Splash 1.9.0 does: its first chunk carries the role, then a
/// progress chunk after each part it read, and while a part takes longer than about two seconds a chunk with an empty
/// delta that only keeps the connection open (docs/api.md of Splash, "keepalive"). Then the answer.
final class ReadingEngine: URLProtocol {
    /// Seconds between two progress chunks, and after how long a keepalive comes between them (nil: none).
    nonisolated(unsafe) static var every: Double = 2.5
    nonisolated(unsafe) static var keepalive: Double? = 2.0
    nonisolated(unsafe) static var parts = 8

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix(".reading.test") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard request.url?.path.hasSuffix("/v1/chat/completions") == true else {
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!,
                                cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        let client = client, me = self
        let (every, keepalive, parts) = (Self.every, Self.keepalive, Self.parts)
        DispatchQueue.global().async {
            func send(_ chunk: [String: Any]) {
                let line = "data: " + String(decoding: try! JSONSerialization.data(withJSONObject: chunk), as: UTF8.self) + "\n\n"
                client?.urlProtocol(me, didLoad: Data(line.utf8))
            }
            let total = 202_073
            send(["choices": [["index": 0, "delta": ["role": "assistant", "content": ""]]]])
            for k in 0..<parts {
                send(["choices": [["index": 0, "delta": [String: Any]()]],
                      "prompt_progress": ["total": total, "cache": 0, "processed": k * total / parts, "time_ms": Double(k) * every * 1000]])
                if let keepalive {
                    Thread.sleep(forTimeInterval: keepalive)
                    send(["choices": [["index": 0, "delta": [String: Any]()]]])
                    Thread.sleep(forTimeInterval: every - keepalive)
                } else {
                    Thread.sleep(forTimeInterval: every)
                }
            }
            for word in ["Het ", "gesprek ", "is ", "gelezen."] {
                send(["choices": [["index": 0, "delta": ["content": word]]]])
                Thread.sleep(forTimeInterval: 0.1)
            }
            send(["choices": [["index": 0, "delta": [String: Any](), "finish_reason": "stop"]]])
            client?.urlProtocol(me, didLoad: Data("data: [DONE]\n\n".utf8))
            client?.urlProtocolDidFinishLoading(me)
        }
    }
}

final class ReadingLineTests: XCTestCase {
    private func chunk(_ json: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
    }

    /// Splash sends a chunk with an empty delta while it reads (a keepalive, about every two seconds). The line
    /// "Leest het gesprek…" went away at each one, "Bezig…" came, and the line came back at the next progress: the
    /// chat changed its last line every second or two while a long conversation was read (seen with Qwen4 on Splash
    /// 1.9.0, 2026-12-20). Only what the model writes ends the reading.
    func testAKeepaliveWhileReadingKeepsTheLine() {
        let progress = chunk(#"{"choices":[{"index":0,"delta":{}}],"prompt_progress":{"total":202073,"cache":0,"processed":50000,"time_ms":34000}}"#)
        guard case .show(let text) = ChatClient.readingUpdate(progress, reading: false) else { return XCTFail("no line") }
        XCTAssertTrue(text.contains("24%"), text)
        // Splash's keepalive, and its first chunk with the role
        XCTAssertEqual(ChatClient.readingUpdate(chunk(#"{"choices":[{"index":0,"delta":{}}]}"#), reading: true), ChatClient.ReadingUpdate.none)
        XCTAssertEqual(ChatClient.readingUpdate(chunk(#"{"choices":[{"index":0,"delta":{"role":"assistant","content":""}}]}"#), reading: true), ChatClient.ReadingUpdate.none)
        // llama-server's progress chunk has an empty list of choices
        XCTAssertEqual(ChatClient.readingUpdate(chunk(#"{"choices":[]}"#), reading: true), ChatClient.ReadingUpdate.none)
        // the first thinking, text or tool call ends it
        XCTAssertEqual(ChatClient.readingUpdate(chunk(#"{"choices":[{"index":0,"delta":{"reasoning_content":"De"}}]}"#), reading: true), .clear)
        XCTAssertEqual(ChatClient.readingUpdate(chunk(#"{"choices":[{"index":0,"delta":{"content":"Het"}}]}"#), reading: true), .clear)
        XCTAssertEqual(ChatClient.readingUpdate(chunk(#"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"name":"web_search"}}]}}]}"#), reading: true), .clear)
        XCTAssertEqual(ChatClient.readingUpdate(chunk(#"{"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}"#), reading: true), .clear)
        // all read: the line goes; and no line at all when nothing was shown
        XCTAssertEqual(ChatClient.readingUpdate(chunk(#"{"choices":[],"prompt_progress":{"total":202073,"cache":0,"processed":202073,"time_ms":136000}}"#), reading: true), .clear)
        XCTAssertEqual(ChatClient.readingUpdate(chunk(#"{"choices":[{"index":0,"delta":{"content":"Het"}}]}"#), reading: false), ChatClient.ReadingUpdate.none)
    }
}

/// Measures how far the chat moves while a long conversation is read, in a real window with the app's own ChatView and
/// ChatClient against `ReadingEngine`. MACAIMAGIC_READING_JITTER=<file> writes every sample there (and runs it).
/// Set MACAIMAGIC_DATA to a folder of its own: the conversation is saved.
@MainActor
final class ReadingJitterTests: XCTestCase {
    func testTheChatStandsStillWhileTheConversationIsRead() throws {
        guard let out = ProcessInfo.processInfo.environment["MACAIMAGIC_READING_JITTER"] else { throw XCTSkip("set MACAIMAGIC_READING_JITTER") }
        guard ProcessInfo.processInfo.environment["MACAIMAGIC_DATA"] != nil else { throw XCTSkip("set MACAIMAGIC_DATA to a folder of its own") }
        URLProtocol.registerClass(ReadingEngine.self)
        defer { URLProtocol.unregisterClass(ReadingEngine.self) }
        Settings.shared.language = "nl"
        var log = ""
        for width in [1180.0, 760.0] {
            let app = AppState()
            var c = Conversation(title: "Lang gesprek")
            // a long task, as the owner's (200,000 tokens): questions, answers with code, and rounds with steps
            let exchanges = Int(ProcessInfo.processInfo.environment["MACAIMAGIC_READING_EXCHANGES"] ?? "") ?? 120
            for i in 1...exchanges {
                c.messages.append(ChatMessage(role: .user, text: "Vraag \(i): hoe werkt stap \(i) van het plan?"))
                c.messages.append(ChatMessage(role: .assistant, text: "", reasoning: String(repeating: "Ik denk na over stap \(i). ", count: 8),
                                              activities: (1...(i % 4 + 1)).map { ToolActivity(label: "Uitvoeren: stap \(i).\($0)", done: true, output: "ok") }))
                c.messages.append(ChatMessage(role: .assistant, text: String(repeating: "Stap \(i) gaat zo: eerst dit, dan dat, en dan het volgende. ", count: i % 5 + 2)
                                              + (i % 3 == 0 ? "\n```swift\nlet stap = \(i)\nprint(stap)\n```\n" : ""), tokensPerSecond: 80))
            }
            app.store.conversations = [c]
            app.store.selection = c.id
            let size = NSSize(width: width, height: 760)
            let root = ZStack { AuroraBackground(); ChatView(conversationID: c.id, scrollToEnd: true) }
                .environmentObject(app).environmentObject(app.engine).environmentObject(app.models)
                .environmentObject(app.store).environmentObject(app.chat).environmentObject(Settings.shared)
                .environmentObject(app.metrics).environmentObject(app.bench).environmentObject(app.cluster).environmentObject(app.check)
                .environmentObject(app.documents).environmentObject(app.images)
                .frame(width: size.width, height: size.height)
            let host = NSHostingView(rootView: root)
            // shown, so it lays out and draws as on screen, but far outside every screen: the owner saw it appear
            // ("Lang gesprek") while the test ran. A borderless window is not pulled back onto a screen.
            let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -30_000, y: -30_000), size: size), styleMask: [.borderless],
                                  backing: .buffered, defer: false)
            window.contentView = host
            window.orderBack(nil)
            window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
            RunLoop.main.run(until: Date().addingTimeInterval(1.5))

            app.chat.send(text: "Lees alles nog eens en vat het samen.", attachments: [], in: c.id, store: app.store,
                          baseURL: URL(string: "http://splash.reading.test")!)
            func scrollView(_ v: NSView) -> NSScrollView? {
                if let s = v as? NSScrollView, (s.documentView?.frame.height ?? 0) > 1000 { return s }
                for sub in v.subviews { if let s = scrollView(sub) { return s } }
                return nil
            }
            let start = Date()
            var samples: [(t: Double, y: Double, h: Double, view: Double, line: String)] = []
            // and 2 s after the answer, as it settles
            var done: Date?
            while Date().timeIntervalSince(done ?? .distantFuture) < 2 && Date().timeIntervalSince(start) < 60 {
                if done == nil && !app.chat.busy { done = Date() }
                // llama-server writes a line to its log for each part it read: the engine changes with each one
                if samples.count % 15 == 0 { app.engine.writeLog("slot update_slots: prompt processing progress, \(samples.count)") }
                RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 60))
                guard let s = scrollView(host) else { continue }
                let line = app.store.conversations.first?.messages.last?.preparing ?? "-"
                samples.append((Date().timeIntervalSince(start), Double(s.contentView.bounds.origin.y), Double(s.documentView?.frame.height ?? 0),
                                 Double(s.contentView.bounds.height), line))
            }
            // the content above the answer, on screen: it moves when the scroll position moves while the content above stays
            let reading = samples.filter { $0.line != "-" || $0.t < 0.3 }
            let ys = samples.map(\.y), hs = samples.map(\.h)
            var moves = 0
            for i in 1..<max(1, samples.count) where abs(samples[i].y - samples[i - 1].y) > 0.25 { moves += 1 }
            let lines = Set(samples.map(\.line)).count
            log += "width \(Int(width)): \(samples.count) samples, scroll y \(ys.min() ?? 0)…\(ys.max() ?? 0), height \(hs.min() ?? 0)…\(hs.max() ?? 0), "
            // where the end of the conversation is on screen (its distance from the top of the view): the answer that
            // is being read moves when this changes
            var endMoves = 0, largest = 0.0
            for i in 1..<max(1, samples.count) {
                // past the end, or short of it: the end is not at the bottom of the view
                let d = abs((samples[i].h - samples[i].y - samples[i].view) - (samples[i - 1].h - samples[i - 1].y - samples[i - 1].view))
                if d > 0.25 { endMoves += 1; largest = max(largest, d) }
            }
            log += "\(moves) moves, end moved \(endMoves) times (at most \(largest) points), \(lines) different last lines, \(reading.count) samples while reading\n"
            for s in samples { log += String(format: "%.3f\t%.1f\t%.1f\t%.1f\t%@\n", s.t, s.y, s.h, s.h - s.y - s.view, s.line) }
            window.orderOut(nil)
        }
        try log.write(toFile: out, atomically: true, encoding: .utf8)
    }
}
