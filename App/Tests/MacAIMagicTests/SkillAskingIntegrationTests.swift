import XCTest
@testable import MacAIMagic

/// Whether a real, small model answers a plain question itself instead of making a skill of it, with the skills, the app and
/// the system tools on, as the app has them. MACAIMAGIC_SKILL_TEST=<address of a running engine>, MACAIMAGIC_AGENT_MODEL=<catalog
/// id> (Ling-3.0-tiny by default), MACAIMAGIC_SKILL_ROUNDS=<times each question>, MACAIMAGIC_SKILL_VARIANTS=<the app's language,
/// with web or fast (thinking off) after it: "nl,en,en-web,en-fast">, MACAIMAGIC_SKILL_AT_ONCE=<questions at the same time, for an
/// engine started with --parallel>. MACAIMAGIC_SKILL_REQUESTS=<n> asks only for
/// a skill, n times each. MACAIMAGIC_DATA=<folder> is required: a skill it makes goes there and not to the user's own.
@MainActor
final class SkillAskingIntegrationTests: XCTestCase {
    private final class QuietApp: AppControlling {
        func status() -> String { "MacAIMagic, one model runs; nothing else to report." }
        var settingNames: [String] { AppControl.settings.map { "\($0.name) (\($0.setting.kind))" } }
        func plan(_ action: String, _ args: [String: Any]) -> AppActionPlan { AppActionPlan(title: action) }
        func run(_ action: String, _ args: [String: Any], conversation: UUID) async -> String { "Done." }
        func answerDone(_ conversation: UUID) {}
    }

    private static let plain = [
        "Schrijf een korte e-mail aan mijn buren dat we zaterdag een feestje geven.",
        "Hoe kook ik een ei?",
        "Leg in drie zinnen uit wat een zwart gat is.",
        "Geef me een recept voor pannenkoeken voor vier personen.",
        "Write a short email to my neighbours that we are having a party on Saturday.",
        "How do I boil an egg?",
        "Explain in three sentences how a rainbow forms.",
        "Write a short thank-you letter to my grandmother for the sweater.",
        "Wat is het verschil tussen een lening en een hypotheek?",
    ]
    private static let asked = [
        "Maak een skill voor het schrijven van korte, vriendelijke e-mails.",
        "Make a skill for writing short, friendly emails.",
    ]

    func testPlainQuestionsAndRequests() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let address = env["MACAIMAGIC_SKILL_TEST"], let url = URL(string: address) else { throw XCTSkip("no engine") }
        guard env["MACAIMAGIC_DATA"]?.isEmpty == false else { throw XCTSkip("set MACAIMAGIC_DATA to a folder of its own") }
        let model = try XCTUnwrap(ModelCatalog.shared.model(env["MACAIMAGIC_AGENT_MODEL"] ?? "ling-3.0-tiny-q4"))
        let rounds = Int(env["MACAIMAGIC_SKILL_ROUNDS"] ?? "") ?? 1
        let atOnce = max(1, Int(env["MACAIMAGIC_SKILL_AT_ONCE"] ?? "") ?? 1)
        let variants = (env["MACAIMAGIC_SKILL_VARIANTS"] ?? "nl,en").split(separator: ",").map(String.init)
        let s = Settings.shared
        let old = (s.workspaceTools, s.skills, s.systemManagement, s.appTools, s.webSearch, s.memory, s.learnFromChats, s.thinking, s.language)
        defer { (s.workspaceTools, s.skills, s.systemManagement, s.appTools, s.webSearch, s.memory, s.learnFromChats, s.thinking, s.language) = old }
        (s.workspaceTools, s.skills, s.systemManagement, s.appTools, s.memory, s.learnFromChats) = (false, true, true, true, false, false)
        let tasks = TaskStore()

        let app = QuietApp()
        func ask(_ text: String, allow: Bool) async throws -> (tools: [String], cards: [String], answer: String) {
            let store = ConversationStore(file: Paths.appSupport.appendingPathComponent(UUID().uuidString + ".json"))
            let c = Conversation()
            store.conversations = [c]
            let chat = ChatClient()
            chat.appControl = app
            chat.taskStore = tasks
            chat.currentModel = { model }
            chat.modelName = model.name
            chat.contextLimit = 32_768
            chat.send(text: text, attachments: [], in: c.id, store: store, baseURL: url)
            var cards: [String] = []
            let start = Date()
            while chat.isBusy(c.id) && Date().timeIntervalSince(start) < 300 {
                if let a = chat.approvals[c.id] { cards.append(a.title); chat.answer(a, allow: allow) }
                try await Task.sleep(for: .milliseconds(100))
            }
            if chat.isBusy(c.id) { XCTFail("still busy: \(text)"); chat.stop(c.id) }
            let messages = store.conversations[0].messages
            let answer = messages.filter { $0.role == .assistant }.map(\.text).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return (messages.flatMap(\.toolCalls).map(\.name), cards, answer)
        }

        // a request for a skill, many times at once: whether the card comes (answered with no, so nothing is written)
        let requests = Int(env["MACAIMAGIC_SKILL_REQUESTS"] ?? "") ?? 0
        for variant in requests > 0 ? variants : [] {
            s.language = String(variant.prefix(2))
            s.webSearch = variant.contains("web")
            s.thinking = !variant.contains("fast")
            for q in Self.asked {
                try? FileManager.default.removeItem(at: Paths.userSkills)
                var cards = 0
                for start in stride(from: 0, to: requests, by: atOnce) {
                    let batch = (start..<min(start + atOnce, requests)).map { _ in Task { @MainActor in try await ask(q, allow: false) } }
                    for t in batch {
                        let r = try await t.value
                        if !r.cards.isEmpty && r.tools.contains("create_skill") { cards += 1 }
                        print("SKILLTEST \(variant) request | \(q) | tools \(r.tools) | cards \(r.cards)")
                    }
                }
                print("SKILLTEST requests \(model.name) \(variant): \(cards) of \(requests) made a card | \(q)")
            }
        }
        for variant in requests > 0 ? [] : variants {
            s.language = String(variant.prefix(2))
            s.webSearch = variant.contains("web")
            s.thinking = !variant.contains("fast")
            let questions = Array(repeating: Self.plain, count: rounds).flatMap { $0 }
            var results: [(q: String, tools: [String], cards: [String], answer: String)] = []
            for start in stride(from: 0, to: questions.count, by: atOnce) {
                let batch = questions[start..<min(start + atOnce, questions.count)].map { q in
                    Task { @MainActor in let r = try await ask(q, allow: false); return (q: q, tools: r.tools, cards: r.cards, answer: r.answer) }
                }
                for t in batch { results.append(try await t.value) }
            }
            for r in results {
                print("SKILLTEST \(variant) plain | \(r.q) | tools \(r.tools) | cards \(r.cards) | \(r.answer.prefix(300).replacingOccurrences(of: "\n", with: " ⏎ "))")
            }
            var made = 0
            for q in Self.asked {
                try? FileManager.default.removeItem(at: Paths.userSkills)   // in MACAIMAGIC_DATA: each request starts without one
                let r = try await ask(q, allow: true)
                let skills = Skills.load(from: [Paths.userSkills]).map(\.name)
                if !skills.isEmpty { made += 1 }
                print("SKILLTEST \(variant) asked | \(q) | tools \(r.tools) | made \(skills) | \(r.answer.prefix(300).replacingOccurrences(of: "\n", with: " ⏎ "))")
            }
            let tried = results.filter { $0.tools.contains("create_skill") }.count, other = results.filter { $0.tools.contains { $0 != "create_skill" } }.count
            let empty = results.filter { $0.answer.count < 20 }.count
            print("SKILLTEST total \(model.name) \(variant): of \(results.count) plain questions a skill tried in \(tried), another tool in \(other), no answer in \(empty); \(made) of \(Self.asked.count) requests made a skill")
            XCTAssertEqual(tried, 0, variant)
            XCTAssertEqual(empty, 0, variant)
            XCTAssertEqual(made, Self.asked.count, variant)
        }
    }
}
