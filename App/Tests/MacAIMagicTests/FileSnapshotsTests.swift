import XCTest
@testable import MacAIMagic

final class FileSnapshotsTests: XCTestCase {
    private var base: URL!
    private var root: URL!
    private var snaps: FileSnapshots!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        base = URL(fileURLWithPath: CommandSandbox.real(fm.temporaryDirectory.path)).appendingPathComponent("snap-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("werk", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        snaps = FileSnapshots(store: base.appendingPathComponent("opslag", isDirectory: true), maxFile: 10_000)
    }

    override func tearDown() { try? fm.removeItem(at: base) }

    private func write(_ p: String, _ t: String) throws {
        let u = root.appendingPathComponent(p)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try t.write(to: u, atomically: true, encoding: .utf8)
    }
    private func read(_ p: String) -> String? { try? String(contentsOf: root.appendingPathComponent(p), encoding: .utf8) }
    private func sh(_ c: String, paths: [String]? = nil) async -> (result: String, change: FileChange?, problem: String?) {
        await snaps.around(folder: root, paths: paths) { await WorkspaceTools.runShell(c, in: root, timeout: 30) }
    }

    /// A command changes, makes and removes files, in any shape; putting back gives every byte again.
    func testACommandIsPutBack() async throws {
        try write("a.txt", "een\r\ntwee\n")
        try write("map/é ü 日本.txt", "oud")
        try write("weg.txt", "bewaar mij")
        try write(".gitattributes", "* text=auto eol=lf filter=lfs\n")
        try write(".gitignore", "geheim.env\n")
        try write("geheim.env", "A=1")
        try Data([0, 1, 2, 255]).write(to: root.appendingPathComponent("b.prg"))
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("link").path, withDestinationPath: "a.txt")
        try write("run.sh", "#!/bin/sh\n")
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("run.sh").path)

        let r = await sh("printf x > a.txt; printf nieuw > 'map/é ü 日本.txt'; unlink weg.txt; unlink geheim.env; printf z > b.prg; unlink link; printf l > link; chmod -x run.sh; mkdir n; printf n > n/n.txt")
        XCTAssertNil(r.problem)
        let change = try XCTUnwrap(r.change)
        XCTAssertEqual(Set(change.files.map(\.path)), ["a.txt", "map/é ü 日本.txt", "weg.txt", "geheim.env", "b.prg", "link", "run.sh", "n/n.txt"])
        XCTAssertNil(change.files.first { $0.path == "n/n.txt" }?.before)
        XCTAssertNil(change.files.first { $0.path == "weg.txt" }?.after)

        let back = try await snaps.restore(change)
        XCTAssertEqual(back.failed, [])
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("a.txt")), Data("een\r\ntwee\n".utf8))
        XCTAssertEqual(read("map/é ü 日本.txt"), "oud")
        XCTAssertEqual(read("weg.txt"), "bewaar mij")
        XCTAssertEqual(read("geheim.env"), "A=1", "a file git ignores is kept too")
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("b.prg")), Data([0, 1, 2, 255]))
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: root.appendingPathComponent("link").path), "a.txt")
        XCTAssertTrue(fm.isExecutableFile(atPath: root.appendingPathComponent("run.sh").path))
        XCTAssertNil(read("n/n.txt"))

        // and the putting back can be undone
        let undo = try XCTUnwrap(back.change)
        XCTAssertEqual(undo.restore, true)
        _ = try await snaps.restore(undo)
        XCTAssertEqual(read("a.txt"), "x")
        XCTAssertNil(read("weg.txt"))
        XCTAssertEqual(read("n/n.txt"), "n")
    }

    /// Only the step's files: what the user did meanwhile stays, and a later change is named before it goes.
    func testOtherFilesStay() async throws {
        try write("a.txt", "1")
        try write("mijn.txt", "oud")
        let change = try await unwrapped(sh("printf 2 > a.txt"))
        try write("mijn.txt", "van de gebruiker")
        try write("nieuw.txt", "ook")
        var plan = try await snaps.plan(change)
        XCTAssertEqual(plan.changedLater, [])
        try write("a.txt", "3")
        plan = try await snaps.plan(change)
        XCTAssertEqual(plan.changedLater, ["a.txt"])
        let back = try await snaps.restore(change)
        XCTAssertEqual(read("a.txt"), "1")
        XCTAssertEqual(read("mijn.txt"), "van de gebruiker")
        XCTAssertEqual(read("nieuw.txt"), "ook")
        _ = try await snaps.restore(try XCTUnwrap(back.change))
        XCTAssertEqual(read("a.txt"), "3", "the later work was in the snapshot")
    }

    private func unwrapped(_ r: (result: String, change: FileChange?, problem: String?)) throws -> FileChange { try XCTUnwrap(r.change, r.problem ?? r.result) }

    /// The project's own git: not a byte of it changes, not even its index, and its hooks do not run.
    func testTheProjectsOwnGitIsLeftAlone() async throws {
        try write("a.txt", "1")
        _ = await WorkspaceTools.runShell("git init -q . && git add a.txt && git -c user.name=t -c user.email=t@t commit -qm een && git config core.fsmonitor \"touch $PWD/../gehackt\" && git config core.hooksPath \"$PWD\"", in: root, timeout: 30)
        func state() async -> String { await WorkspaceTools.runShell("find .git -type f -print0 | sort -z | xargs -0 shasum; find .git -type f -print0 | sort -z | xargs -0 stat -f '%m %N'", in: root, timeout: 30) }
        let before = await state()
        let change = try await unwrapped(sh("printf 2 > a.txt"))
        XCTAssertEqual(change.files.map(\.path), ["a.txt"])
        _ = try await snaps.restore(change)
        let after = await state()
        XCTAssertEqual(before, after)
        XCTAssertFalse(fm.fileExists(atPath: base.appendingPathComponent("gehackt").path))
    }

    /// A project inside the work folder with a git of its own is kept too (git add would keep only its commit).
    func testANestedRepositoryIsKept() async throws {
        try write("sub/x.txt", "1")
        _ = await WorkspaceTools.runShell("cd sub && git init -q . && git add . && git -c user.name=t -c user.email=t@t commit -qm een", in: root, timeout: 30)
        let change = try await unwrapped(sh("printf 2 > sub/x.txt"))
        XCTAssertEqual(change.files.map(\.path), ["sub/x.txt"])
        _ = try await snaps.restore(change)
        XCTAssertEqual(read("sub/x.txt"), "1")
    }

    func testLargeFilesAndFolders() async throws {
        try write("groot.bin", String(repeating: "x", count: 20_000))
        try write("a", "1")
        let change = try await unwrapped(sh("printf y >> groot.bin; printf 2 > a"))
        XCTAssertEqual(change.files.map(\.path), ["a"])
        XCTAssertEqual(change.skipped, ["groot.bin"])
        // a small file that grew too large goes back; what is there now could not be kept, so that is refused
        let small = FileSnapshots(store: base.appendingPathComponent("opslag2"), maxFile: 10_000, maxFiles: 2)
        try write("b", "1"); try write("c", "1")
        let r = await small.around(folder: root, paths: nil) { "gedaan" }
        XCTAssertEqual(r.result, "gedaan", "the step runs anyway")
        XCTAssertNotNil(r.problem)
        // one file the model writes itself is kept in a large folder too
        let one = await small.around(folder: root, paths: ["b"]) { try? write("b", "2") }
        XCTAssertEqual(one.change?.files.map(\.path), ["b"])
        let home = await snaps.around(folder: fm.homeDirectoryForCurrentUser, paths: nil) { 1 }
        XCTAssertNotNil(home.problem, "never the whole home folder")
    }

    /// A folder on the way that is a link now: nothing is written outside the work folder.
    func testPuttingBackStaysInTheFolder() async throws {
        try write("m/a.txt", "1")
        let outside = base.appendingPathComponent("buiten", isDirectory: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let change = try await unwrapped(sh("unlink m/a.txt; rmdir m; ln -s ../buiten m"))
        XCTAssertTrue(change.files.contains { $0.path == "m/a.txt" })
        let only = FileChange(folder: change.folder, files: change.files.filter { $0.path == "m/a.txt" })
        let back = try await snaps.restore(only)
        XCTAssertEqual(back.failed, ["m/a.txt"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: outside.path), [])
        // with the link among the files it goes first, and the folder comes back
        _ = try await snaps.restore(change)
        XCTAssertEqual(read("m/a.txt"), "1")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: outside.path), [])
    }

    func testSeveralStepsAsOne() {
        func f(_ p: String, _ b: String?, _ a: String?) -> FileChange.File { .init(path: p, before: b, after: a, added: 1, removed: 1) }
        let t = FileChange.total([
            FileChange(folder: "/w", files: [f("a", "1", "2"), f("b", nil, "1")]),
            FileChange(folder: "/w", files: [f("a", "2", "3"), f("b", "1", nil), f("c", "1", "2")]),
        ])
        XCTAssertEqual(t.count, 1)
        XCTAssertEqual(t[0].files.map(\.path), ["a", "c"])
        XCTAssertEqual(t[0].files[0].before, "1")
        XCTAssertEqual(t[0].files[0].after, "3")
        XCTAssertNil(t[0].files[0].added)
        XCTAssertEqual(FileChange.total([FileChange(folder: "/w", files: [f("a", "1", "2")]), FileChange(folder: "/w", files: [f("a", "2", "1")])]), [])
    }

    func testDiffAndTidy() async throws {
        try write("a.txt", "een\ntwee\n")
        let change = try await unwrapped(sh("printf 'een\\ndrie\\n' > a.txt"))
        XCTAssertEqual(change.files[0].added, 1)
        let d = try await snaps.diff(change.files[0], folder: change.folder)
        XCTAssertTrue(d.contains("-twee") && d.contains("+drie"), d)
        await snaps.tidy()
        _ = try await snaps.diff(change.files[0], folder: change.folder)
        await snaps.tidy(now: Date(timeIntervalSinceNow: 40 * 86_400))
        XCTAssertFalse(fm.fileExists(atPath: snaps.repo(URL(fileURLWithPath: change.folder)).path))
    }

    /// The restoring shows in the answer, and the model hears of it with the next question.
    @MainActor func testTheChatRecordsIt() async throws {
        try write("a.txt", "1")
        let change = try await unwrapped(sh("printf 2 > a.txt"))
        let store = ConversationStore(file: base.appendingPathComponent("c.json"))
        var answer = ChatMessage(role: .assistant, text: "klaar")
        answer.activities = [ToolActivity(label: "x", done: true, change: change)]
        let id = try XCTUnwrap(store.selection)
        store.update(id) { $0.messages = [ChatMessage(role: .user, text: "v"), answer] }
        let failed = try await store.restore(change, message: answer.id, in: id, snapshots: snaps)
        XCTAssertEqual(failed, [])
        store.waitForDisk()
        let again = ConversationStore(file: base.appendingPathComponent("c.json"))
        let steps = again.conversations.first { $0.id == id }?.messages.last?.activities.compactMap(\.change) ?? []
        XCTAssertEqual(steps.count, 2)
        XCTAssertEqual(FileChange.total(steps), [])
        let client = ChatClient()
        store.update(id) { $0.messages.append(ChatMessage(role: .user, text: "verder")) }
        client.noteChanges(id, store: store)
        let c = try XCTUnwrap(store.conversations.first { $0.id == id })
        XCTAssertTrue(c.messages.last?.text.contains("a.txt") == true)
        XCTAssertNil(c.notes?["restored"])
    }

    /// How long a snapshot takes around a command, in a folder of 5,000 files.
    func testSpeed() async throws {
        for d in 0..<50 { for n in 0..<100 { try write("d\(d)/f\(n).txt", String(repeating: "regel \(d) \(n)\n", count: 40)) } }
        let t0 = Date()
        _ = await sh("true")
        let first = Date().timeIntervalSince(t0), t1 = Date()
        let r = await sh("printf x > d1/f1.txt")
        print(String(format: "SNAPSHOT 5000 files: first %.2f s, then %.2f s around a command", first, Date().timeIntervalSince(t1)))
        XCTAssertEqual(r.change?.files.count, 1)
        XCTAssertLessThan(Date().timeIntervalSince(t1), 5)
    }
}
