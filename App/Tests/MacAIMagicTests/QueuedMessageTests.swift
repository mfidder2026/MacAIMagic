import XCTest
@testable import MacAIMagic

/// Typing while the model works, as in Claude (the owner's request, 2026-12-08): the message waits, goes to the model
/// with its next step or as the next question, "Nu sturen" stops the model for it, and a stop gives it back.
@MainActor
final class QueuedMessageTests: XCTestCase {
    private var server: Process?
    private var port = 0
    private var dir: URL!
    private var saved: (tools: Bool, write: String, learn: Bool)!
    private var url: URL { URL(string: "http://127.0.0.1:\(port)")! }

    override func setUp() async throws {
        port = Int.random(in: 48_100...49_900)
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("wacht-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-I", URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/fake_engine.py").path, String(port)]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        server = p
        XCTAssertTrue(String(decoding: out.fileHandleForReading.availableData, as: UTF8.self).contains("READY"))
        saved = (Settings.shared.workspaceTools, Settings.shared.rightWrite, Settings.shared.learnFromChats)
        Settings.shared.workspaceTools = true
        Settings.shared.rightWrite = "ask"
        Settings.shared.learnFromChats = false
    }

    override func tearDown() async throws {
        server?.terminate()
        (Settings.shared.workspaceTools, Settings.shared.rightWrite, Settings.shared.learnFromChats) = saved
        try? FileManager.default.removeItem(at: dir)
    }

    private func conversation(folder: Bool) -> (ConversationStore, Conversation) {
        let store = ConversationStore(file: dir.appendingPathComponent(UUID().uuidString + ".json"))
        var c = Conversation()
        if folder { c.workspace = dir.resolvingSymlinksInPath().path }
        store.conversations = [c]
        return (store, c)
    }

    private func visible(_ store: ConversationStore) -> [String] {
        (store.conversations.first?.messages ?? []).filter { $0.automatic != true && $0.role != .tool && !$0.text.isEmpty }
            .map { "\($0.role == .user ? "vraag" : "antwoord"): \($0.text)" }
    }

    /// Typed while a step waits: the model reads it with that step's result, in the same run.
    func testAMessageGoesWithTheNextStep() async throws {
        let (store, c) = conversation(folder: true)
        let chat = ChatClient()
        chat.send(text: "SCHRIJF een bestand", attachments: [], in: c.id, store: store, baseURL: url)
        try await waitUntil { chat.approvals[c.id] != nil }
        chat.queue(text: "kun je er ook een titel boven zetten?", attachments: [], in: c.id)
        XCTAssertEqual(chat.queued[c.id]?.count, 1)
        chat.answer(try XCTUnwrap(chat.approvals[c.id]), allow: true)
        try await waitUntil { !chat.isBusy(c.id) }

        XCTAssertNil(chat.queued[c.id], "the model took it")
        let messages = try XCTUnwrap(store.conversations.first?.messages)
        let roles = messages.map(\.role)
        let tool = try XCTUnwrap(roles.firstIndex(of: .tool))
        XCTAssertEqual(messages[tool + 1].role, .user, "right after the step's result: \(roles)")
        XCTAssertEqual(messages[tool + 1].text, "kun je er ook een titel boven zetten?")
        XCTAssertEqual(visible(store).last, "antwoord: Antwoord op: kun je er ook een titel boven zetten?")
    }

    /// Typed while the last words were written: the next question, without the user sending again.
    func testAMessageAfterTheAnswerIsTheNextQuestion() async throws {
        let (store, c) = conversation(folder: false)
        let chat = ChatClient()
        chat.send(text: "hallo", attachments: [], in: c.id, store: store, baseURL: url)
        chat.queue(text: "en nog iets", attachments: [], in: c.id)
        chat.queue(text: "en dit", attachments: [], in: c.id)
        try await waitUntil { !chat.isBusy(c.id) }
        XCTAssertEqual(visible(store), ["vraag: hallo", "antwoord: Antwoord op: hallo",
                                        "vraag: en nog iets\n\nen dit", "antwoord: Antwoord op: en nog iets\n\nen dit"],
                       "two waiting messages go as one question")
    }

    /// "Nu sturen" stops the model where it is and asks at once.
    func testSendNowStopsTheModelAndSends() async throws {
        let (store, c) = conversation(folder: true)
        let chat = ChatClient()
        chat.send(text: "SCHRIJF een bestand", attachments: [], in: c.id, store: store, baseURL: url)
        try await waitUntil { chat.approvals[c.id] != nil }
        chat.queue(text: "laat maar, wat is 2+2?", attachments: [], in: c.id)
        chat.sendNow(c.id)
        try await waitUntil { (store.conversations.first?.messages.last?.text ?? "").contains("2+2") && !chat.isBusy(c.id) }
        XCTAssertNil(chat.approvals[c.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("x.txt").path), "the step it waited for did not run")
        XCTAssertEqual(visible(store).suffix(2), ["vraag: laat maar, wat is 2+2?", "antwoord: Antwoord op: laat maar, wat is 2+2?"])
        let messages = try XCTUnwrap(store.conversations.first?.messages)
        XCTAssertEqual(messages.filter { $0.role == .tool }.count, 1, "the stopped call still has its answer for the model")
    }

    /// Stop: nothing is sent, and what waited stays for the input field to take back.
    func testAStopKeepsWhatWaits() async throws {
        let (store, c) = conversation(folder: true)
        let chat = ChatClient()
        chat.send(text: "SCHRIJF een bestand", attachments: [], in: c.id, store: store, baseURL: url)
        try await waitUntil { chat.approvals[c.id] != nil }
        chat.queue(text: "toch niet", attachments: [], in: c.id)
        chat.stop(c.id)
        try await waitUntil { !chat.isBusy(c.id) }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertFalse(chat.isBusy(c.id), "nothing was sent")
        XCTAssertFalse(visible(store).contains("vraag: toch niet"))
        XCTAssertEqual(chat.takeQueued(c.id).map(\.text), ["toch niet"])
    }

    func testTakingOneBack() {
        let chat = ChatClient()
        let id = UUID()
        chat.queue(text: "een", attachments: [], in: id)
        chat.queue(text: "twee", attachments: [], in: id)
        let first = try? XCTUnwrap(chat.queued[id]?.first)
        XCTAssertEqual(chat.unqueue(first!.id, in: id)?.text, "een")
        XCTAssertEqual(chat.queued[id]?.map(\.text), ["twee"])
        XCTAssertNotNil(chat.unqueue(chat.queued[id]![0].id, in: id))
        XCTAssertNil(chat.queued[id], "an empty queue is gone")
    }
}
