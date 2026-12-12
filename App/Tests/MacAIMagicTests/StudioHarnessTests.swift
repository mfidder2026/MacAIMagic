import XCTest
@testable import MacAIMagic

/// The Studio's harness: lessons, the fixed check, attempts in git worktrees and the board the screen reads.
final class StudioHarnessTests: XCTestCase {
    private var dirs: [URL] = []

    override func tearDown() {
        for d in dirs { try? FileManager.default.removeItem(at: d) }
    }

    private func folder() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("harness-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        dirs.append(d)
        return d.resolvingSymlinksInPath()
    }

    func testLessonsAreAddedOnceAndGoWithATask() throws {
        let dir = try folder()
        let global = dir.appendingPathComponent("global/LESSONS.md")
        let file = StudioLessons.file(in: dir)
        XCTAssertTrue(StudioLessons.add("lda HEART_CHAR zonder # leest zero page, niet het teken: schrijf lda #HEART_CHAR", by: "reviewer-1", to: file, title: "Lessen"))
        XCTAssertFalse(StudioLessons.add("LDA HEART_CHAR zonder # leest zero page, niet het teken: schrijf lda #HEART_CHAR", by: "tester-1", to: file, title: "Lessen"),
                       "the same lesson twice")
        XCTAssertFalse(StudioLessons.add("kort", by: "x", to: file, title: "Lessen"), "too short to be a lesson")
        XCTAssertTrue(StudioLessons.add("Kick Assembler schrijft .byte, niet !byte", by: "regisseur", to: global, title: "Alles"))
        XCTAssertEqual(StudioLessons.read(file), ["lda HEART_CHAR zonder # leest zero page, niet het teken: schrijf lda #HEART_CHAR"],
                       "read without the agent's name")
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("_(reviewer-1)_"))
        let task = StudioLessons.forTask(folder: dir, global: global)
        XCTAssertTrue(task.contains("HEART_CHAR") && task.contains(".byte"), task)
        XCTAssertEqual(StudioLessons.forTask(folder: try folder(), global: dir.appendingPathComponent("none.md")), "")
    }

    func testTheCheckPassesOnlyOnExitCodeZero() async throws {
        let dir = try folder()
        let ok = await StudioCheck.run("echo gebouwd", in: dir)
        XCTAssertTrue(ok.passed)
        let bad = await StudioCheck.run("echo 'fout: label ontbreekt' >&2; exit 2", in: dir)
        XCTAssertFalse(bad.passed)
        XCTAssertTrue(bad.output.contains("label ontbreekt"))
        XCTAssertTrue(StudioCheck.report(bad, command: "./build.sh").contains("FAILED"))
        XCTAssertFalse(StudioCheck.report(ok, command: "./build.sh").contains("```"), "a passed check needs no output")
    }

    func testTheBoardReadsDesignTestReportAndGit() async throws {
        let design = """
        # Ontwerp
        ## Klaar als
        1. `./build.sh` bouwt zonder fouten
        2. **De speler** loopt naar rechts met --joy right
        3) Het scherm toont 3 harten
        ## Rondes
        1. Iets anders
        """
        XCTAssertEqual(StudioBoard.checks(design: design).map(\.0), [1, 2, 3])
        XCTAssertEqual(StudioBoard.checks(design: design)[1].1, "De speler loopt naar rechts met --joy right")
        let report = """
        | # | Controle | Uitslag |
        |---|---|---|
        | 1 | build | PASS |
        | 2 | x van $90 naar 144 | FAIL |
        3. PASS: drie harten op $0400
        Controle 2: PASS na de reparatie
        """
        XCTAssertEqual(StudioBoard.results(report: report), [1: true, 2: true, 3: true])
        XCTAssertEqual(StudioBoard.results(report: "- 2: FAIL (speler blijft op 0.5 s)"), [2: false])

        let dir = try folder()
        try design.write(to: dir.appendingPathComponent("DESIGN.md"), atomically: true, encoding: .utf8)
        try "1 PASS\n2 FAIL\n".write(to: dir.appendingPathComponent("TESTREPORT.md"), atomically: true, encoding: .utf8)
        _ = await StudioAttempts.git(["init", "-q"], in: dir)
        _ = await StudioAttempts.git(["add", "-A"], in: dir)
        _ = await StudioAttempts.git(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "Ronde 0: start"], in: dir)
        let board = await StudioBoard.load(dir)
        XCTAssertEqual(board.checks.map(\.passed), [true, false, nil])
        XCTAssertEqual(board.passed, 1)
        XCTAssertEqual(board.commits.first?.subject, "Ronde 0: start")
    }

    func testTwoAttemptsAndTheChosenOneIsMerged() async throws {
        let dir = try folder()
        func git(_ a: [String], _ d: URL? = nil) async -> (ok: Bool, out: String) { await StudioAttempts.git(a, in: d ?? dir) }
        // not a repository yet
        let refusal = await StudioAttempts.refusal(dir)
        XCTAssertNotNil(refusal)
        _ = await git(["init", "-q"])
        try "1\n".write(to: dir.appendingPathComponent("main.txt"), atomically: true, encoding: .utf8)
        _ = await git(["add", "-A"])
        _ = await git(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "start"])
        let clean = await StudioAttempts.refusal(dir)
        XCTAssertNil(clean)
        try "x".write(to: dir.appendingPathComponent("los.txt"), atomically: true, encoding: .utf8)
        let dirty = await StudioAttempts.refusal(dir)
        XCTAssertTrue(dirty?.contains("los.txt") == true, "uncommitted work would be missing from the attempts")
        try FileManager.default.removeItem(at: dir.appendingPathComponent("los.txt"))

        let project = "test-\(UUID().uuidString.prefix(6))"
        defer { try? FileManager.default.removeItem(at: StudioAttempts.root.appendingPathComponent(project)) }
        let a = try await StudioAttempts.create(dir, project: project, name: "programmeur-1a")
        let b = try await StudioAttempts.create(dir, project: project, name: "programmeur-1b")
        XCTAssertTrue(FileManager.default.fileExists(atPath: a.path.appendingPathComponent("main.txt").path))
        try "1\nA\n".write(to: a.path.appendingPathComponent("main.txt"), atomically: true, encoding: .utf8)
        try "1\nB\n".write(to: b.path.appendingPathComponent("main.txt"), atomically: true, encoding: .utf8)
        let statA = await StudioAttempts.commit(a.path, name: "programmeur-1a")
        XCTAssertTrue(statA.contains("main.txt"), statA)
        _ = await StudioAttempts.commit(b.path, name: "programmeur-1b")
        // b is chosen: its work is in the project, a is gone
        let merged = await StudioAttempts.merge(dir, branch: b.branch, name: "programmeur-1b")
        XCTAssertNil(merged)
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("main.txt"), encoding: .utf8), "1\nB\n")
        await StudioAttempts.remove(dir, path: a.path, branch: a.branch)
        await StudioAttempts.remove(dir, path: b.path, branch: b.branch)
        XCTAssertFalse(FileManager.default.fileExists(atPath: a.path.path))
        let branches = await git(["branch", "--list", "studio/*"])
        XCTAssertEqual(branches.out, "")
        let log = await git(["log", "--oneline", "-n", "1"])
        XCTAssertTrue(log.out.contains("programmeur-1b chosen"), log.out)
    }

    func testAnAttemptsGroup() {
        XCTAssertEqual(StudioAttempts.group(of: "programmeur-3a"), "programmeur-3")
        XCTAssertEqual(StudioAttempts.group(of: "programmeur-3b"), "programmeur-3")
        XCTAssertEqual(StudioAttempts.group(of: "programmeur-3"), "programmeur-3")
        XCTAssertEqual(StudioAttempts.group(of: "vormgever-12c"), "vormgever-12")
    }
}
