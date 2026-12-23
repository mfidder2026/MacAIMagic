import XCTest
@testable import MacAIMagic

/// A long answer is written to disk while it runs, not only at its end. The Terminator intro (Qwen3.8, 11 Nov 2026)
/// ran for two hours in one answer, and all its steps were in memory only.
@MainActor
final class SaveOnTheWayTests: XCTestCase {
    private var server: Process?
    private var port = 0
    private var dir: URL!

    override func setUp() async throws {
        port = Int.random(in: 48_100...49_900)
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("onderweg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-I", URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/fake_engine.py").path, String(port), dir.path]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        server = p
        XCTAssertTrue(String(decoding: out.fileHandleForReading.availableData, as: UTF8.self).contains("READY"))
    }

    override func tearDown() async throws {
        server?.terminate()
        try? FileManager.default.removeItem(at: dir)
    }

    func testALongAnswerIsOnDiskWhileItRuns() async throws {
        let saved = (Settings.shared.workspaceTools, Settings.shared.learnFromChats, Settings.shared.rightRun, ConversationStore.saveEvery)
        Settings.shared.workspaceTools = true
        Settings.shared.learnFromChats = false
        Settings.shared.rightRun = "allow"
        ConversationStore.saveEvery = 0
        defer { (Settings.shared.workspaceTools, Settings.shared.learnFromChats, Settings.shared.rightRun, ConversationStore.saveEvery) = saved }
        let file = dir.appendingPathComponent("gesprekken.json")
        let store = ConversationStore(file: file)
        var a = Conversation()
        a.workspace = dir.path
        store.conversations = [a]
        let chat = ChatClient()
        // four rounds of a failing build, then the answer ends
        chat.send(text: "BOUWFOUT", attachments: [], in: a.id, store: store, baseURL: URL(string: "http://127.0.0.1:\(port)")!)

        var resultsOnDisk: [Int] = []
        let until = Date().addingTimeInterval(30)
        while chat.isBusy(a.id) && Date() < until {
            if let data = try? Data(contentsOf: file),
               let messages = try? JSONDecoder().decode([Conversation].self, from: data).first?.messages {
                let results = messages.filter { $0.role == .tool }.count
                if resultsOnDisk.last != results {
                    resultsOnDisk.append(results)
                    // saved where a round is complete: each call has its result, and no step is still busy
                    XCTAssertEqual(messages.last?.role, results == 0 ? .user : .tool, "\(results)")
                    XCTAssertTrue(messages.flatMap(\.activities).allSatisfy(\.done), "\(results)")
                }
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(chat.isBusy(a.id))
        XCTAssertTrue(resultsOnDisk.contains { $0 >= 2 }, "rounds were on disk before the answer ended: \(resultsOnDisk)")
    }

    func testOnTheWayItSavesAtMostOnceInAWhile() throws {
        let saved = ConversationStore.saveEvery
        ConversationStore.saveEvery = 3600
        defer { ConversationStore.saveEvery = saved }
        let file = dir.appendingPathComponent("gesprekken.json")
        let store = ConversationStore(file: file)
        store.saveOnTheWay(); store.waitForDisk()
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "the first time it saves")
        try FileManager.default.removeItem(at: file)
        store.saveOnTheWay(); store.waitForDisk()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "not again within the interval")
        store.saveNow()
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "a save at the end of an answer always writes")
    }

    func testAFullDiskIsTold() async throws {
        let folder = dir.appendingPathComponent("weg")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = ConversationStore(file: folder.appendingPathComponent("gesprekken.json"))
        try FileManager.default.removeItem(at: folder)      // stands for a disk that takes nothing
        store.saveNow()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNotNil(store.saveProblem)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store.saveNow()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(store.saveProblem)
    }

    /// The newest state wins, however fast the saves follow each other, and the main thread does not wait for the disk.
    func testManySavesKeepTheLast() throws {
        let store = ConversationStore(file: dir.appendingPathComponent("veel.json"))
        var c = Conversation()
        c.messages = (0..<3000).map { ChatMessage(role: .user, text: String(repeating: "woord \($0) ", count: 300)) }
        store.conversations = [c]
        store.saveNow()
        let start = Date()
        for n in 1...20 { store.conversations[0].title = "stand \(n)"; store.save() }
        let main = Date().timeIntervalSince(start)
        store.waitForDisk()
        let whole = Date().timeIntervalSince(start)
        XCTAssertEqual(ConversationStore(file: store.file).conversations.first?.title, "stand 20")
        let size = (try FileManager.default.attributesOfItem(atPath: store.file.path)[.size] as? Int) ?? 0
        print("SAVE \(size / 1_000_000) MB: main \(main), on disk \(whole)")
        XCTAssertLessThan(main, whole)
    }

    func testAFileThatCannotBeReadIsKept() throws {
        let file = dir.appendingPathComponent("stuk.json")
        for n in 1...2 {
            try "stuk \(n)".write(to: file, atomically: true, encoding: .utf8)
            XCTAssertNotNil(ConversationStore(file: file).loadProblem)
        }
        XCTAssertEqual(try String(contentsOf: file.appendingPathExtension("bad"), encoding: .utf8), "stuk 1")
        XCTAssertEqual(try String(contentsOf: file.appendingPathExtension("2.bad"), encoding: .utf8), "stuk 2")
        let tasks = dir.appendingPathComponent("taken.json")
        try "stuk".write(to: tasks, atomically: true, encoding: .utf8)
        _ = TaskStore(file: tasks)
        XCTAssertEqual(try String(contentsOf: tasks.appendingPathExtension("bad"), encoding: .utf8), "stuk")
    }
}
