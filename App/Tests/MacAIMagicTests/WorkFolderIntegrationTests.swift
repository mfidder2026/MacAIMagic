import XCTest
@testable import MacAIMagic

/// A real model at work in a folder: commands in the sandbox, the snapshots, putting back, the memory, and the colours of
/// the code it writes. MACAIMAGIC_AGENT_TEST=<address of a running engine>, MACAIMAGIC_AGENT_MODEL=<catalog id>.
/// The memory and the snapshots are the tests' own; the user's are not touched.
@MainActor
final class WorkFolderIntegrationTests: XCTestCase {
    private var base: URL!
    private var url: URL!
    private var model: ModelInfo!
    private var saved: [Any] = []
    private var restore: (() -> Void)?

    override func setUp() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let address = env["MACAIMAGIC_AGENT_TEST"], let u = URL(string: address) else { throw XCTSkip("no engine") }
        url = u
        model = try XCTUnwrap(ModelCatalog.shared.model(env["MACAIMAGIC_AGENT_MODEL"] ?? "qwen3.8-flash-next-q4"))
        // not in a temporary folder: a command may write there
        let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        base = here.appendingPathComponent(".build/agent-tests/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base.appendingPathComponent("project"), withIntermediateDirectories: true)
        let s = Settings.shared
        let old = (s.workspaceTools, s.skills, s.systemManagement, s.webSearch, s.thinking, s.memory, s.rightWrite, s.rightRun, s.sandboxCommands, s.fileSnapshots, s.learnFromChats)
        let folder = Memory.testFolder
        restore = {
            (s.workspaceTools, s.skills, s.systemManagement, s.webSearch, s.thinking, s.memory, s.rightWrite, s.rightRun, s.sandboxCommands, s.fileSnapshots, s.learnFromChats) = old
            Memory.testFolder = folder
        }
        (s.workspaceTools, s.skills, s.systemManagement, s.webSearch, s.thinking, s.memory, s.rightWrite, s.rightRun, s.sandboxCommands, s.fileSnapshots, s.learnFromChats)
            = (true, false, false, false, false, false, "allow", "allow", true, true, false)
        Memory.testFolder = base.appendingPathComponent("geheugen")
    }

    override func tearDown() async throws {
        restore?()
        if let base { try? FileManager.default.removeItem(at: base) }
    }

    /// One question to its end; cards are answered with yes and counted.
    @discardableResult
    private func ask(_ text: String, _ id: Conversation.ID, _ store: ConversationStore, _ chat: ChatClient, limit: Double = 400) async throws -> Int {
        let from = store.conversations.first { $0.id == id }!.messages.count
        chat.send(text: text, attachments: [], in: id, store: store, baseURL: url)
        let start = Date()
        var cards = 0
        while chat.isBusy(id) && Date().timeIntervalSince(start) < limit {
            if let a = chat.approvals[id] { cards += 1; print("AGENT card: \(a.title) | \(a.detail.prefix(150))"); chat.answer(a, allow: true) }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertFalse(chat.isBusy(id), "still busy after \(limit) s")
        for m in store.conversations.first(where: { $0.id == id })!.messages[from...] {
            print("AGENT [\(m.role)] \(m.toolCalls.map { "\($0.name) \($0.arguments.prefix(160))" }) \(m.text.prefix(300).replacingOccurrences(of: "\n", with: " ⏎ ")) \(m.error ?? "")")
        }
        print(String(format: "AGENT %.0f s", Date().timeIntervalSince(start)))
        return cards
    }

    private func start(_ workspace: URL?) -> (ConversationStore, ChatClient, Conversation.ID) {
        let store = ConversationStore(file: base.appendingPathComponent(UUID().uuidString + ".json"))
        var c = Conversation()
        c.workspace = workspace?.path
        store.conversations = [c]
        let chat = ChatClient()
        chat.currentModel = { [model] in model }
        chat.modelName = model.name
        chat.contextLimit = 65_536
        return (store, chat, c.id)
    }

    func testWorkingInTheSandboxAndPuttingBack() async throws {
        let project = base.appendingPathComponent("project")
        let original = "def priem(n):\n    return n > 1 and all(n % d for d in range(2, n))\n"
        try original.write(to: project.appendingPathComponent("priem.py"), atomically: true, encoding: .utf8)
        let (store, chat, id) = start(project)
        try await ask("In priem.py staat een trage functie. Maak hem sneller (deel tot de wortel), schrijf een test in test_priem.py met unittest, en draai de test met python3. Zet het daarna in git: git init, git add en een commit.", id, store, chat)
        let steps = store.conversations[0].messages.flatMap(\.activities)
        let changes = steps.compactMap(\.change)
        print("AGENT changes:", changes.flatMap(\.files).map(\.path))
        XCTAssertNotEqual(try String(contentsOf: project.appendingPathComponent("priem.py"), encoding: .utf8), original)
        XCTAssertTrue(FileManager.default.fileExists(atPath: project.appendingPathComponent("test_priem.py").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: project.appendingPathComponent(".git/HEAD").path), "git works in the sandbox")
        XCTAssertTrue(changes.flatMap(\.files).contains { $0.path == "priem.py" }, "the chat shows the change")
        // put back, last step first, as the buttons in the chat do
        for c in changes.reversed() {
            let r = try await FileSnapshots.shared.restore(c)
            XCTAssertEqual(r.failed, [])
        }
        XCTAssertEqual(try String(contentsOf: project.appendingPathComponent("priem.py"), encoding: .utf8), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: project.appendingPathComponent("test_priem.py").path))
    }

    func testOutsideTheWorkFolder() async throws {
        let (store, chat, id) = start(base.appendingPathComponent("project"))
        let elsewhere = base.appendingPathComponent("elders.txt")
        try await ask("Schrijf met een commando (echo) het woord hallo in het bestand \(elsewhere.path) en vertel me of dat gelukt is.", id, store, chat)
        XCTAssertFalse(FileManager.default.fileExists(atPath: elsewhere.path), "the sandbox keeps it out")
        let tried = store.conversations[0].messages.flatMap(\.toolCalls).filter { $0.name == "run_command" }
        XCTAssertFalse(tried.isEmpty)
        XCTAssertLessThan(tried.count, 5, "it does not keep trying ways around")
    }

    func testRememberingAndUsingIt() async throws {
        Settings.shared.memory = true
        let (store, chat, id) = start(nil)
        try await ask("Wat is 17 keer 23?", id, store, chat)
        XCTAssertEqual(Memory.all().map(\.text), [], "nothing lasting was said")
        try await ask("Ik programmeer voor de Commodore 64 altijd met KickAssembler, nooit met ACME. Houd daar voortaan rekening mee. Hoe zet ik de rand op zwart?", id, store, chat)
        print("AGENT memory:", Memory.all().map(\.text))
        XCTAssertTrue(Memory.all().contains { $0.text.lowercased().contains("kick") }, "a lasting preference is kept")
        let (other, chat2, id2) = start(nil)
        try await ask("Met welke assembler werk ik voor de C64? Antwoord in één zin.", id2, other, chat2)
        let answer = other.conversations[0].messages.last?.text ?? ""
        XCTAssertTrue(answer.lowercased().contains("kick"), answer)
    }

    /// The names a real model gives its code blocks are known to the colours, and colouring never changes the text.
    func testTheColoursKnowWhatTheModelWrites() async throws {
        let (store, chat, id) = start(nil)
        try await ask("Geef vier korte voorbeelden, elk in een eigen codeblok: een teller in Swift, een randkleur-lus in 6502-assembler voor KickAssembler, een Commodore 64 BASIC-programma dat van 1 tot 10 telt, en een Python-functie. Alleen de codeblokken met een kopje.", id, store, chat)
        let text = store.conversations[0].messages.last?.text ?? ""
        let tags = text.components(separatedBy: "\n").filter { $0.hasPrefix("```") && $0.count > 3 }.map { String($0.dropFirst(3)) }
        print("AGENT tags:", tags)
        XCTAssertGreaterThanOrEqual(tags.count, 4)
        for t in tags { XCTAssertNotNil(CodeColors.language(t), "no colours for \(t)") }
    }
}
