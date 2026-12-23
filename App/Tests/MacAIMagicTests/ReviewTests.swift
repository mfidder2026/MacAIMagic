import AppKit
import XCTest
@testable import MacAIMagic

/// The screens' own rules: following the end, drafts, deleting, small pictures, the files panel.
@MainActor
final class ReviewTests: XCTestCase {
    func testTheChatLetsGoWhenTheUserScrollsUp() {
        typealias P = ChatView.ScrollPlace
        let end = P(top: 1000, bottom: 1500, height: 1500)
        XCTAssertTrue(ChatView.follows(true, from: end, to: P(top: 1000, bottom: 1500, height: 2400)), "the text grew")
        XCTAssertFalse(ChatView.follows(true, from: end, to: P(top: 900, bottom: 1400, height: 1500)), "the user went up")
        XCTAssertFalse(ChatView.follows(false, from: P(top: 900, bottom: 1400, height: 1500), to: P(top: 900, bottom: 1400, height: 2400)), "and it stays let go")
        XCTAssertTrue(ChatView.follows(false, from: P(top: 900, bottom: 1400, height: 1500), to: P(top: 990, bottom: 1490, height: 1500)), "back at the end")
        XCTAssertTrue(ChatView.follows(true, from: end, to: P(top: 900, bottom: 1300, height: 1500)), "the window became smaller")
    }

    func testADraftStaysWithItsConversation() {
        let a = UUID(), b = UUID()
        ChatDraft.of(a).text = "half een vraag"
        XCTAssertTrue(ChatDraft.of(b).isEmpty)
        XCTAssertEqual(ChatDraft.of(a).text, "half een vraag")
        ChatDraft.forget(a)
        XCTAssertTrue(ChatDraft.of(a).isEmpty)
    }

    func testTheTeamGoesWithItsDirector() {
        let store = ConversationStore(file: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json"))
        let other = Conversation()
        var lead = Conversation(), agent = Conversation()
        lead.studioRole = "director"
        agent.studioLead = lead.id
        store.conversations = [lead, agent, other]
        store.selection = agent.id
        XCTAssertEqual(store.team(of: lead.id), [agent.id])
        store.delete(lead.id)
        XCTAssertEqual(store.conversations.map(\.id), [other.id])
        XCTAssertEqual(store.selection, other.id)
    }

    func testBulletsBecomeBullets() {
        XCTAssertEqual(MarkdownText.blocks("- een\n  * twee\n-drie\n**vet** vier\n-"), [.text("• een\n  • twee\n-drie\n**vet** vier\n-")])
    }

    func testTheLiveGistOfALongThought() {
        let long = String(repeating: "een regel denkwerk\n", count: 20_000) + "nu dit"
        XCTAssertEqual(LiveThought.lines(long, columns: 100), ["een regel denkwerk", "een regel denkwerk", "een regel denkwerk", "nu dit"])
        let start = Date()
        for _ in 0..<100 { _ = LiveThought.lines(long, columns: 100) }
        print("MEASURE gist of \(long.count) characters: \(Date().timeIntervalSince(start) / 100 * 1000) ms")
    }

    func testAThumbnailIsSmallAndKept() throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2400, pixelsHigh: 1200, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let a = Attachment(filename: "a.jpg", jpeg: try XCTUnwrap(rep.representation(using: .jpeg, properties: [:])))
        let small = try XCTUnwrap(Thumbnail.of(a, side: 300))
        XCTAssertEqual(small.size, NSSize(width: 300, height: 150))
        XCTAssertTrue(Thumbnail.of(a, side: 300) === small)
    }

    func testTheFilesPanelSeesAChange() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("a.txt")
        try "een".write(to: f, atomically: true, encoding: .utf8)
        let first = WorkspaceFiles.snapshot(folders: [dir], file: f)
        XCTAssertEqual(first, WorkspaceFiles.snapshot(folders: [dir], file: f))
        XCTAssertEqual(first.folders[dir]?.entries.map(\.name), ["a.txt"])
        try "een en twee".write(to: f, atomically: true, encoding: .utf8)
        XCTAssertNotEqual(first, WorkspaceFiles.snapshot(folders: [dir], file: f))
    }
}
