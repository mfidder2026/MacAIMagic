import XCTest
@testable import MacAIMagic

/// A command that starts a program with & (an emulator) leaves it running: the app remembers it and stops it, so
/// the Studio's agents no longer leave ten emulators open.
final class BackgroundProgramsTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory

    private func pid(_ out: String) -> pid_t? {
        out.split(separator: "\n").compactMap { pid_t($0.trimmingCharacters(in: .whitespaces)) }.first
    }

    private func running(_ p: pid_t) -> Bool { kill(p, 0) == 0 }

    func testTheNextBackgroundProgramStopsTheOneBefore() async throws {
        let owner = UUID()
        let first = await WorkspaceTools.runShell("sleep 60 & echo $!", in: folder, timeout: 10, owner: owner, studio: true)
        XCTAssertTrue(first.hasSuffix("[exit code 0]"), first)
        XCTAssertTrue(first.contains("keeps running"), first)
        let a = try XCTUnwrap(pid(first))
        XCTAssertTrue(running(a))

        let second = await WorkspaceTools.runShell("sleep 60 & echo $!", in: folder, timeout: 10, owner: owner, studio: true)
        let b = try XCTUnwrap(pid(second))
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(running(a), "the first program should be stopped")
        XCTAssertTrue(running(b))

        BackgroundPrograms.stop(owner: owner)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(running(b), "the task ended: its program goes too")
    }

    func testAnotherConversationKeepsItsProgram() async throws {
        let mine = UUID(), theirs = UUID()
        let out = await WorkspaceTools.runShell("sleep 60 & echo $!", in: folder, timeout: 10, owner: theirs)
        let a = try XCTUnwrap(pid(out))
        _ = await WorkspaceTools.runShell("sleep 60 &", in: folder, timeout: 10, owner: mine)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(running(a))
        BackgroundPrograms.stop(owner: theirs)
        BackgroundPrograms.stop(owner: mine)
    }

    func testACommandThatEndsLeavesNothing() async {
        let out = await WorkspaceTools.runShell("echo hallo", in: folder, timeout: 10, owner: UUID(), studio: true)
        XCTAssertEqual(out, "hallo\n\n[exit code 0]")
    }
}
