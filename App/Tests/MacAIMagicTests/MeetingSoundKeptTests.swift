import XCTest
@testable import MacAIMagic

/// The sound of a recording goes after the time the user chose; never before there is a text, and never unasked.
@MainActor
final class MeetingSoundKeptTests: XCTestCase {
    private var base: URL!
    private var store: MeetingStore!
    private let day = 86_400.0
    private var kept = -1

    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("sound-kept-\(UUID().uuidString)")
        store = MeetingStore(root: base.appendingPathComponent("Meetings"))
        kept = Settings.shared.meetingsKeepSound
    }
    override func tearDown() async throws {
        Settings.shared.meetingsKeepSound = kept
        try? FileManager.default.removeItem(at: base)
    }

    private func meeting(age: Double = 0, stage: Meeting.Stage = .transcribed, text: Bool = true, imported: Bool? = nil,
                         files: [String] = ["audio.m4a"]) throws -> Meeting.ID {
        let m = Meeting(title: "Overleg", date: Date() - age * day, stage: stage, imported: imported)
        try store.save(m)
        if imported == nil { try FileManager.default.setAttributes([.creationDate: m.date], ofItemAtPath: store.folder(m.id).path) }
        for f in files { try Data("geluid".utf8).write(to: store.file(m.id, f)) }
        if text { try store.write(MeetingTranscriptTests.example, m.id, MeetingStore.transcriptName) }
        return m.id
    }
    private func names(_ id: Meeting.ID) -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: store.folder(id).path)) ?? []) }

    func testKeptAlwaysUnlessTheUserChooses() throws {
        UserDefaults.standard.removeObject(forKey: "meetingsKeepSound")
        XCTAssertEqual(Settings.shared.meetingsKeepSound, -1)
        let id = try meeting(age: 4_000)
        for days in [-1, -7, 1, 5, .min, .max] { XCTAssertEqual(store.dropOldSound(days: days), 0) }
        XCTAssertNotNil(store.audio(id))
    }

    func testOnlyTheSoundGoesAndBothTracks() throws {
        let old = try meeting(age: 31, stage: .reported, files: ["recording.caf", "others.m4a", "others.part.m4a", "report.json", "words.json"])
        let young = try meeting(age: 29)
        XCTAssertEqual(store.dropOldSound(days: 30), 1)
        XCTAssertEqual(names(old), ["meeting.json", "transcript.json", "report.json", "words.json"])
        XCTAssertNotNil(store.audio(young))
        XCTAssertNil(store[young]?.soundGone)
        // it is remembered, also after a restart
        XCTAssertNotNil(MeetingStore(root: store.root)[old]?.soundGone)
        XCTAssertEqual(store.dropOldSound(days: 30), 0)
    }

    func testWithoutATextTheSoundStays() throws {
        let ids = [try meeting(age: 400, stage: .recorded, text: false), try meeting(age: 400, stage: .recording, text: false),
                   try meeting(age: 400, text: false), try meeting(age: 400, stage: .recorded)]
        let broken = try meeting(age: 400, text: false)
        try Data("{".utf8).write(to: store.file(broken, MeetingStore.transcriptName))
        let live = try meeting(age: 400)
        store.live = live
        XCTAssertEqual(store.dropOldSound(days: 0), 0)
        for id in ids + [broken, live] { XCTAssertNotNil(store.audio(id)) }
    }

    /// An old file brought in today was not kept for a year yet; and what is being worked on stays.
    func testCountedFromWhenItCameIn() throws {
        let old = try meeting(age: 365, imported: true)
        XCTAssertEqual(store.soundToDrop(days: 7), [])
        XCTAssertEqual(store.soundToDrop(days: 7, now: Date() + 8 * day), [old])
        XCTAssertEqual(store.dropOldSound(days: 7, except: { $0 == old }, now: Date() + 8 * day), 0)
        XCTAssertNotNil(store.audio(old))
        // until the text is there
        XCTAssertEqual(store.dropOldSound(days: 0), 1)
        XCTAssertNil(store.audio(old))
    }

    func testARecordingOfBeforeThisCanStillBeRead() throws {
        let m = try MeetingStore.decoder.decode(Meeting.self, from: MeetingStore.encoder.encode(Meeting(title: "Oud")))
        XCTAssertNil(m.soundGone)
    }
}
