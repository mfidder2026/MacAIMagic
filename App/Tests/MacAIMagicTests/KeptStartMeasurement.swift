import XCTest
@testable import MacAIMagic

/// The test program's settings as they were, given back after a run that changes many of them (other tests count on theirs).
struct SettingsBefore {
    private let domain = Bundle.main.bundleIdentifier ?? "xctest"
    private let values: [String: Any]
    init() { values = UserDefaults.standard.persistentDomain(forName: domain) ?? [:] }
    func restore() { UserDefaults.standard.setPersistentDomain(values, forName: domain) }
}

/// How long the first question of a new conversation waits for its first word, without and with the kept start of the
/// prompt, on the app's own engine or on Splash (which keeps the start itself: empty its Library folder for a first time). With the app's whole prompt and tools and a work folder:
///   MACAIMAGIC_START_MODEL=<model id> MACAIMAGIC_DATA=<a data folder of its own, with models/ cloned from the app's>
///   (MACAIMAGIC_START_ONLY=yes or no: only with or only without; MACAIMAGIC_START_SPLASH=1: on Splash, which must be in that folder; MACAIMAGIC_START_ROUNDS, 3)
@MainActor
final class KeptStartMeasurement: XCTestCase {
    func testMeasureTheFirstWord() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let model = env["MACAIMAGIC_START_MODEL"], let data = env["MACAIMAGIC_DATA"] else { throw XCTSkip("no model") }
        let splash = env["MACAIMAGIC_START_SPLASH"] == "1"
        let before = SettingsBefore()
        defer { before.restore() }
        let s = Settings.shared
        s.port = 8110
        s.splash = splash
        s.keepEngineMemory = true
        s.learnFromChats = false
        s.contextSize = 65_536
        s.temperature = 0
        s.thinking = true
        s.thinkingBudget = 150
        let folder = URL(fileURLWithPath: data).appendingPathComponent("werkmap")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        s.workspace = folder.path
        let app = AppState()
        app.selectedModelID = model
        for _ in 0..<100 where !app.canStart { try await Task.sleep(for: .milliseconds(100)) }
        defer { app.engine.stop(); ChatClient.keepsStarts = true }

        /// Seconds until the first word (thinking or answer), and the tokens the engine read for it.
        func ask(_ id: Conversation.ID, _ text: String) async throws -> (seconds: Double, answer: String) {
            let t = Date()
            app.chat.send(text: text, attachments: [], in: id, store: app.store, baseURL: app.engine.baseURL)
            var first: Double?
            while app.chat.isBusy(id) {
                if first == nil, let m = app.store.conversations.first(where: { $0.id == id })?.messages.last, m.role == .assistant,
                   !(m.text + m.reasoning).isEmpty { first = Date().timeIntervalSince(t) }
                try await Task.sleep(for: .milliseconds(10))
            }
            let m = app.store.conversations.first { $0.id == id }?.messages.last
            XCTAssertNil(m?.error)
            return (try XCTUnwrap(first, "no answer"), (m?.reasoning ?? "") + "|" + (m?.text ?? ""))
        }
        func new() -> Conversation.ID {
            var c = Conversation()
            c.workspace = folder.path
            app.store.conversations.insert(c, at: 0)
            return c.id
        }
        var answers: [Bool: [String]] = [:]
        let rounds = Int(env["MACAIMAGIC_START_ROUNDS"] ?? "") ?? 3
        for keep in [false, true] where env["MACAIMAGIC_START_ONLY"].map({ $0 == (keep ? "yes" : "no") }) ?? true {
            ChatClient.keepsStarts = keep
            for round in 1...rounds {
                app.startEngine()
                try await waitUntil(300) { app.engine.state == .running }
                var ready = 0.0
                if keep {
                    // reading beforehand is part of what it costs
                    let t = Date()
                    try await Task.sleep(for: .milliseconds(300))
                    try await waitUntil(120) { app.chat.gate.holder == nil }
                    ready = Date().timeIntervalSince(t)
                } else {
                    try await Task.sleep(for: .seconds(1))
                }
                let a = new()
                let one = try await ask(a, "Noem drie vruchten, alleen de namen.")
                let two = try await ask(a, "Noem er nog drie.")
                _ = try await ask(a, "En drie groenten.")
                _ = try await ask(a, "En drie kruiden.")
                try await waitUntil(60) { app.chat.gate.holder == nil }
                let b = new()
                let other = try await ask(b, "Wat is de hoofdstad van Peru? Alleen de naam.")
                answers[keep, default: []].append(one.answer + " / " + other.answer)
                print(String(format: "START %@ %@ keep=%@ round %d: beforehand %.2f s, first question after loading %.2f s, second %.2f s, new conversation %.2f s",
                             model, splash ? "splash" : "own", keep ? "yes" : "no", round, ready, one.seconds, two.seconds, other.seconds))
                await app.engine.stopAndWait()
            }
        }
        for (k, v) in answers { print("START answers keep=\(k): \(Set(v).count) different; \(v[0].suffix(200))") }
        if let old = answers[false]?.last, let new = answers[true]?.last { print("START same text without and with: \(old == new)") }
    }
}
