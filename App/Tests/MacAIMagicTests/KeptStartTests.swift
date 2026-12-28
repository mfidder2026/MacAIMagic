import XCTest
@testable import MacAIMagic

/// The start of a new conversation (instructions and tools) is read once and kept (SlotKeeper.Start), so a first question
/// does not wait for it again, also after a restart. Against a stand-in for llama-server.
@MainActor
final class KeptStartTests: XCTestCase {
    private var server: Process!
    private var port = 0
    private var dir: URL!
    private var saved: (Bool, Bool, String) = (true, true, "")

    override func setUp() async throws {
        let s = Settings.shared
        saved = (s.keepEngineMemory, s.learnFromChats, s.workspace)
        (s.keepEngineMemory, s.learnFromChats, s.workspace) = (true, false, "")
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("start-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        port = Int.random(in: 20_000...40_000)
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/fake_engine.py")
        server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = [script.path, String(port), dir.path]
        try server.run()
        for _ in 0..<50 {
            if (try? await URLSession.shared.data(from: url.appendingPathComponent("stats"))) != nil { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("the stand-in did not start")
    }

    override func tearDown() async throws {
        server?.terminate()
        let s = Settings.shared
        (s.keepEngineMemory, s.learnFromChats, s.workspace) = saved
        try? FileManager.default.removeItem(at: dir)
    }

    private var url: URL { URL(string: "http://127.0.0.1:\(port)")! }

    private func chat(_ keeper: SlotKeeper, _ store: ConversationStore) -> ChatClient {
        keeper.started(baseURL: url, key: "model-c65536-v1-s0")
        let c = ChatClient()
        c.slots = keeper
        c.runStore = store
        return c
    }

    private func store(_ n: Int) -> ConversationStore {
        let s = ConversationStore(file: dir.appendingPathComponent(UUID().uuidString + ".json"))
        s.conversations = (0..<n).map { _ in Conversation() }
        return s
    }

    private func ask(_ c: ChatClient, _ s: ConversationStore, _ i: Int, _ text: String = "hallo") async throws {
        let id = s.conversations[i].id
        c.send(text: text, attachments: [], in: id, store: s, baseURL: url)
        try await waitUntil { !c.isBusy(id) }
    }

    /// Right after loading the start is read and kept; the first question of a new conversation gets it back. The start
    /// worked out beforehand must be the very start of that question, else it is of no use.
    func testTheStartReadAfterLoadingFitsTheFirstQuestion() async throws {
        let s = store(2), keeper = SlotKeeper(folder: dir), c = chat(keeper, s)
        c.prepareStart()
        try await waitUntil { keeper.log == ["save start"] && c.gate.holder == nil }
        try await ask(c, s, 0)
        XCTAssertEqual(keeper.log, ["save start", "restore start", "save " + s.conversations[0].id.uuidString])
        // the next question of that conversation uses its own state, a new conversation the start again
        try await ask(c, s, 0, "verder")
        try await ask(c, s, 1)
        XCTAssertEqual(keeper.log.filter { $0 == "restore start" }.count, 2)

        // the engine started again: nothing is read, the kept start comes back
        let again = SlotKeeper(folder: dir), s2 = store(1), c2 = chat(again, s2)
        c2.prepareStart()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(again.log, [], "kept already")
        try await ask(c2, s2, 0)
        XCTAssertEqual(again.log.first, "restore start")
    }

    /// A start nobody read beforehand (another folder, other tools) is kept after the first answer, and the conversation
    /// that was in the engine is saved first.
    func testAStartThatIsNotThereYetIsKeptAfterTheAnswer() async throws {
        let s = store(2), keeper = SlotKeeper(folder: dir), c = chat(keeper, s)
        try await ask(c, s, 0)
        try await waitUntil { keeper.log.contains("save start") && c.gate.holder == nil }
        let a = s.conversations[0].id.uuidString
        XCTAssertEqual(keeper.log, ["save " + a, "save start"])
        try await ask(c, s, 0, "verder")
        XCTAssertEqual(keeper.log.suffix(2), ["restore " + a, "save " + a], "the conversation comes back from its own file")
        try await ask(c, s, 1)
        XCTAssertTrue(keeper.log.contains("restore start"))
    }

    /// Another setting that changes the instructions or the tools is another start; the question itself is not part of it.
    func testTheStartFollowsTheInstructionsNotTheQuestion() throws {
        func start(_ system: String, _ question: String, _ kwargs: [String: Any] = ["enable_thinking": true]) throws -> SlotKeeper.Start {
            try XCTUnwrap(ChatClient.promptStart(of: ["messages": [["role": "system", "content": system], ["role": "user", "content": question]],
                                                      "chat_template_kwargs": kwargs, "temperature": 0.5]))
        }
        let a = try start("regels", "hoe laat is het")
        XCTAssertEqual(a.id, try start("regels", "iets anders").id)
        XCTAssertNotEqual(a.id, try start("andere regels", "hoe laat is het").id)
        XCTAssertNotEqual(a.id, try start("regels", "hoe laat is het", ["enable_thinking": false]).id)
        XCTAssertFalse(String(decoding: a.body, as: UTF8.self).contains("hoe laat"), "no question of the user in it")
        XCTAssertNil(ChatClient.promptStart(of: ["messages": [["role": "user", "content": "hoi"]]]))
    }

    /// On Splash, which keeps shared starts itself, the start is only read: no slots are asked for.
    func testOnSplashTheStartIsOnlyRead() async throws {
        let s = store(1), keeper = SlotKeeper(folder: dir), c = chat(keeper, s)
        keeper.reads(baseURL: url)
        c.prepareStart()
        try await waitUntil { keeper.log == ["read start"] && c.gate.holder == nil }
        try await ask(c, s, 0)
        XCTAssertEqual(keeper.log, ["read start"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".bin") }, [])
    }

    /// The setting off: nothing is read beforehand and nothing is kept.
    func testNothingIsKeptWithTheSettingOff() async throws {
        Settings.shared.keepEngineMemory = false
        let s = store(1), keeper = SlotKeeper(folder: dir), c = chat(keeper, s)
        c.prepareStart()
        try await ask(c, s, 0)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(keeper.log, [])
    }

    /// Only the newest starts stay, none older than a week; conversations are not touched by that.
    func testOldStartsGo() throws {
        let keeper = SlotKeeper(folder: dir)
        func put(_ name: String, daysAgo: Double) throws {
            let f = dir.appendingPathComponent(name)
            try Data(count: 10).write(to: f)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-daysAgo * 86_400)], ofItemAtPath: f.path)
        }
        for i in 0..<8 { try put(SlotKeeper.startName(key: "m", start: "s\(i)"), daysAgo: Double(i) * 0.1) }
        try put(SlotKeeper.startName(key: "m", start: "oud"), daysAgo: 8)
        let conversation = SlotKeeper.fileName(key: "m", conversation: UUID())
        try put(conversation, daysAgo: 30)
        keeper.prune(limit: 1_000_000)
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".bin") }
        XCTAssertEqual(left.filter { $0.contains("--start-") }.sorted(), (0..<6).map { SlotKeeper.startName(key: "m", start: "s\($0)") })
        XCTAssertTrue(left.contains(conversation))
    }
}
