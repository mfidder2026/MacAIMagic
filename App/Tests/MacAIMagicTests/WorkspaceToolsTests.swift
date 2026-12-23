import XCTest
@testable import MacAIMagic

@MainActor
final class WorkspaceToolsTests: XCTestCase {
    private var dir: URL!
    private var saved = ""

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("mds-ws-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        saved = Settings.shared.workspace
        Settings.shared.workspace = dir.path
    }

    override func tearDown() async throws {
        Settings.shared.workspace = saved
        try? FileManager.default.removeItem(at: dir)
    }

    private func call(_ name: String, _ args: [String: Any]) async -> String {
        let json = String(decoding: try! JSONSerialization.data(withJSONObject: args), as: UTF8.self)
        return await WorkspaceTools.run(ToolCall(id: "t", name: name, arguments: json))
    }

    func testStaysInsideTheWorkspace() async throws {
        XCTAssertThrowsError(try WorkspaceTools.resolve("../escape.txt"))
        XCTAssertThrowsError(try WorkspaceTools.resolve("/etc/passwd"))
        XCTAssertThrowsError(try WorkspaceTools.resolve("sub/../../escape.txt"))
        // a symlink inside the workspace that points outside must not work either
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("link"), withDestinationURL: URL(fileURLWithPath: "/etc"))
        XCTAssertThrowsError(try WorkspaceTools.resolve("link/passwd"))
        let out = await call("read_file", ["path": "link/passwd"])
        XCTAssertTrue(out.hasPrefix("Error:"), out)
        XCTAssertNoThrow(try WorkspaceTools.resolve("new/deeper/file.txt"))
        // a path that does not exist yet behind that link: resolvingSymlinksInPath left the link alone, and write_file
        // created the folders outside the work folder
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("mds-outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("uit"), withDestinationURL: outside)
        XCTAssertThrowsError(try WorkspaceTools.resolve("uit/nieuw/diep/a.txt"))
        let w = await call("write_file", ["path": "uit/nieuw/diep/a.txt", "content": "x"])
        XCTAssertTrue(w.hasPrefix("Error:"), w)
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("nieuw").path))
    }

    /// A negative tail or limit was a fatal error in Swift (suffix(-50)): the whole app stopped.
    func testANegativeTailOrLimitDoesNotStopTheApp() async throws {
        _ = await call("write_file", ["path": "log.txt", "content": "een\ntwee\ndrie\n"])
        let t = await call("read_file", ["path": "log.txt", "tail": -50])
        XCTAssertTrue(t.contains("een") && t.contains("drie"), t)
        let l = await call("read_file", ["path": "log.txt", "limit": -1])
        XCTAssertTrue(l.contains("1\teen"), l)
    }

    func testWriteReadEditList() async throws {
        let w = await call("write_file", ["path": "src/hello.py", "content": "print('hallo')\nprint('wereld')\n"])
        XCTAssertTrue(w.contains("Wrote"), w)
        let r = await call("read_file", ["path": "src/hello.py"])
        XCTAssertTrue(r.contains("1\tprint('hallo')"), r)
        let e = await call("edit_file", ["path": "src/hello.py", "old_text": "wereld", "new_text": "Mac"])
        XCTAssertTrue(e.contains("Edited"), e)
        let l = await call("list_dir", ["path": "src"])
        XCTAssertTrue(l.contains("hello.py"), l)
        let bad = await call("edit_file", ["path": "src/hello.py", "old_text": "print", "new_text": "x"])
        XCTAssertTrue(bad.contains("2 times"), bad)
    }

    func testBinaryWriteForAPrg() async throws {
        // a C64 BASIC program: load address $0801, then 10 PRINT"HI"
        let bytes: [UInt8] = [0x01, 0x08, 0x0B, 0x08, 0x0A, 0x00, 0x99, 0x22, 0x48, 0x49, 0x22, 0x00, 0x00, 0x00]
        let w = await call("write_file", ["path": "hi.prg", "content": Data(bytes).base64EncodedString(), "encoding": "base64"])
        XCTAssertTrue(w.contains("14 bytes"), w)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("hi.prg")), Data(bytes))
        let r = await call("read_file", ["path": "hi.prg"])
        XCTAssertTrue(r.contains("binary"), r)
    }

    func testRunCommandAndTailALog() async throws {
        _ = await call("write_file", ["path": "run.sh", "content": "for i in $(seq 1 50); do echo \"regel $i\"; done > app.log\necho klaar\nexit 3\n"])
        let out = await call("run_command", ["command": "bash run.sh"])
        XCTAssertTrue(out.contains("klaar"), out)
        XCTAssertTrue(out.contains("exit code 3"), out)
        let tail = await call("read_file", ["path": "app.log", "tail": 2])
        XCTAssertTrue(tail.contains("regel 50") && !tail.contains("regel 48"), tail)
        let pwd = await call("run_command", ["command": "pwd"])
        XCTAssertTrue(pwd.contains(dir.resolvingSymlinksInPath().path), pwd)
        let slow = await call("run_command", ["command": "sleep 5", "timeout": 1])
        XCTAssertTrue(slow.contains("timeout"), slow)
    }

    /// The error of a long build stands at the end of its output; only the first 400 kB used to be kept.
    func testTheEndOfALongOutputIsKept() async throws {
        let out = await call("run_command", ["command": "echo BEGIN; seq 1 400000; echo 'fout: EINDE'"])
        XCTAssertTrue(out.hasPrefix("BEGIN") && out.contains("fout: EINDE") && out.contains("400000\n"), out.suffix(200).description)
        XCTAssertLessThan(out.count, 25_000)
        let cut = try XCTUnwrap(out.firstMatch(of: #/\((\d+) characters cut\)/#).flatMap { Int($0.1) })
        XCTAssertEqual(cut, 6 + 2_688_895 + 12 - 24_000, accuracy: 10, "it says how much is missing")
    }

    func testAShortCommandIsOverAtOnce() async throws {
        var times: [TimeInterval] = []
        for n in 0..<8 {
            let start = Date()
            let out = await WorkspaceTools.runShell("", in: dir, timeout: 10, executable: "/bin/echo", arguments: ["ja \(n)"])
            times.append(Date().timeIntervalSince(start))
            XCTAssertEqual(out, "ja \(n)\n\n[exit code 0]")
        }
        print("COMMAND", times.sorted()[4])
        XCTAssertLessThan(times.sorted()[4], 0.15)
        // a program that closed its output and works on: no result before it is done
        let start = Date()
        let quiet = await call("run_command", ["command": "exec >/dev/null 2>&1; sleep 1; exit 4"])
        XCTAssertTrue(quiet.contains("[exit code 4]"), quiet)
        XCTAssertGreaterThan(Date().timeIntervalSince(start), 0.9)
    }

    /// A log of more than 2 MB: from any line, and the last lines with their real numbers.
    func testReadsInALargeFile() async throws {
        let lines = (1...300_000).map { "regel \($0)" }.joined(separator: "\n")
        try lines.write(to: dir.appendingPathComponent("groot.log"), atomically: true, encoding: .utf8)
        let middle = await call("read_file", ["path": "groot.log", "offset": 250_000, "limit": 2])
        XCTAssertEqual(middle, "250000\tregel 250000\n250001\tregel 250001")
        let first = await call("read_file", ["path": "groot.log", "limit": 1])
        XCTAssertEqual(first, "1\tregel 1")
        let end = await call("read_file", ["path": "groot.log", "tail": 2])
        XCTAssertEqual(end, "299999\tregel 299999\n300000\tregel 300000")
        let past = await call("read_file", ["path": "groot.log", "offset": 400_000])
        XCTAssertTrue(past.contains("has 300000 lines"), past)
        let all = await call("read_file", ["path": "groot.log"])
        XCTAssertTrue(all.contains("larger than 2 MB"), all)
        _ = await call("write_file", ["path": "klein.txt", "content": "a\nb"])
        let small = await call("read_file", ["path": "klein.txt", "offset": 9])
        XCTAssertTrue(small.contains("has 2 lines"), small)
    }

    /// Reading a pipe waited for good, and the conversation with it.
    func testAPipeIsNotRead() async throws {
        XCTAssertEqual(mkfifo(dir.appendingPathComponent("pijp").path, 0o600), 0)
        let out = await call("read_file", ["path": "pijp"])
        XCTAssertTrue(out.contains("not a file"), out)
    }

    func testEditSaysWhatIsWrongAndKeepsTheRights() async throws {
        _ = await call("run_command", ["command": "printf 'echo een\\n' > s.sh; chmod 755 s.sh"])
        let no = await call("edit_file", ["path": "s.sh", "old_text": "echo twee", "new_text": "x"])
        XCTAssertTrue(no.contains("is not in the file"), no)
        _ = await call("edit_file", ["path": "s.sh", "old_text": "een", "new_text": "drie"])
        let run = await call("run_command", ["command": "./s.sh"])
        XCTAssertTrue(run.hasPrefix("drie"), run)
    }

    /// The card shows the start of a long file, and says that there is more.
    func testTheApprovalCardSaysWhatItLeavesOut() {
        func card(_ n: Int) -> String {
            let json = try! JSONSerialization.data(withJSONObject: ["path": "a", "content": String(repeating: "a", count: n)])
            return WorkspaceTools.approvalText(for: ToolCall(id: "1", name: "write_file", arguments: String(decoding: json, as: UTF8.self))).detail
        }
        XCTAssertEqual(card(1500).count, 1500)
        XCTAssertTrue(card(1512).contains("… ") && card(1512).contains("12"))
    }

    /// Each conversation has its own folder: what one chat writes, the other does not see.
    func testEachChatHasItsOwnFolder() async throws {
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("mds-ws2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: other) }
        _ = await WorkspaceTools.$current.withValue(dir.path) { await call("write_file", ["path": "a.txt", "content": "chat A"]) }
        let list = await WorkspaceTools.$current.withValue(other.path) { await call("list_dir", ["path": "."]) }
        XCTAssertFalse(list.contains("a.txt"), list)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("a.txt").path))
        // a chat without a folder has no file tools
        let none = await WorkspaceTools.$current.withValue("") { await call("list_dir", ["path": "."]) }
        XCTAssertTrue(none.contains("No workspace"), none)
    }
}

final class RightsTests: XCTestCase {
    /// Each workspace tool falls under one right: read, write or run.
    func testToolsMapToRights() {
        XCTAssertEqual(WorkspaceTools.right(for: "list_dir"), .read)
        XCTAssertEqual(WorkspaceTools.right(for: "read_file"), .read)
        XCTAssertEqual(WorkspaceTools.right(for: "write_file"), .write)
        XCTAssertEqual(WorkspaceTools.right(for: "edit_file"), .write)
        XCTAssertEqual(WorkspaceTools.right(for: "run_command"), .run)
        XCTAssertEqual(Set(WorkspaceTools.Right.allCases.map(\.letter)).count, 3, "three different letters in every language")
    }
}
