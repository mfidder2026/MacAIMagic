import XCTest
import SwiftUI
@testable import MacAIMagic

/// Draws the page Opnames to PNG with invented recordings: MACAIMAGIC_SNAPSHOTS=<dir>.
@MainActor
final class MeetingSnapshotTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        guard let d = ProcessInfo.processInfo.environment["MACAIMAGIC_SNAPSHOTS"] else { throw XCTSkip("no snapshot dir") }
        dir = URL(fileURLWithPath: d)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func shot(_ view: some View, _ app: AppState, _ name: String, size: NSSize = NSSize(width: 1180, height: 800)) throws {
        let root = ZStack { AuroraBackground(); view }
            .environmentObject(app).environmentObject(app.meetings).environmentObject(app.recorder).environmentObject(app.meetingWork).environmentObject(Settings.shared)
            .environmentObject(app.engine).environmentObject(app.models).environmentObject(app.metrics)
            .environmentObject(app.store).environmentObject(app.chat).environmentObject(app.tasks)
            .tint(Theme.accent).frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: root)
        host.appearance = NSAppearance(named: .darkAqua)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent("\(name).png"))
    }

    /// Loudness that looks like people talking.
    static let peaks: [Float] = (0..<240).map { i in 0.35 + 0.3 * abs(sin(Float(i) * 0.37)) * abs(cos(Float(i) * 0.05)) + (i % 17 < 2 ? -0.25 : 0.1) }

    func testDrawTheLibrary() async throws {
        let app = AppState()
        defer { try? FileManager.default.removeItem(at: app.meetings.root.deletingLastPathComponent()) }
        try app.meetings.save(Meeting(title: "Overleg nieuw magazijn", date: Date() - 86_400, duration: 3_725, stage: .reported, peaks: Self.peaks))
        try app.meetings.save(Meeting(title: "Interview met de arbeidsongeschiktheidsverzekeringsadviseur", date: Date() - 200_000, duration: 1_514, imported: true, peaks: Self.peaks))
        try app.meetings.save(Meeting(title: "Kennismaking leverancier", date: Date() - 3_000, duration: 0, stage: .recording))
        try shot(MeetingsView(), app, "meetings-list")

        let input = MeetingTests.FakeInput()
        let r = MeetingRecorder(store: app.meetings, input: { input }, mayListen: { true }, freeDisk: { .max })
        await r.start()
        input.onSound?(MeetingTests.tone(8, volume: 0.1), nil)
        r.mark()
        r.tick()
        try shot(RecordingCard(recorder: r, meter: r.meter) { _ in }.padding(28), app, "meetings-recording", size: NSSize(width: 1000, height: 380))
        r.stop()

        var m = Meeting(title: "Overleg nieuw magazijn", date: Date() - 86_400, duration: 3_725, marks: [640, 2_050], gaps: [.init(at: 1_800, seconds: 95)],
                        microphone: "MacBook Pro-microfoon", informed: true, peaks: Self.peaks)
        m.stage = .recorded
        try app.meetings.save(m)
        try shot(MeetingPage(meeting: m, store: app.meetings, back: {}, delete: {}), app, "meetings-start")
        var t = MeetingTranscriptTests.example
        t.rename("S1", to: "Anna")
        t.correct(2, "Dat klopt, de vergunning is er al.")
        try app.meetings.write(t, m.id, MeetingStore.transcriptName)
        try shot(MeetingPage(meeting: m, store: app.meetings, back: {}, delete: {}), app, "meetings-noreport")
        var made = try MeetingReport(json: MeetingReport.object(in: MeetingReportTests.good)!, transcript: t, recorded: m.date)
        made.actions[0].done = true
        try app.meetings.write(made, m.id, MeetingStore.reportName)
        try shot(MeetingPage(meeting: m, store: app.meetings, back: {}, delete: {}), app, "meetings-page")
        try shot(MeetingPage(meeting: m, store: app.meetings, tab: .ask, back: {}, delete: {}), app, "meetings-ask")
        try shot(MeetingPage(meeting: m, store: app.meetings, goTo: 3, back: {}, delete: {}), app, "meetings-found")
    }

    /// The page as it opens, and the whole of it: the picture, the report, the conversation.
    func testDrawTheWholePage() async throws {
        let app = AppState()
        defer { try? FileManager.default.removeItem(at: app.meetings.root.deletingLastPathComponent()) }
        var (r, m, t) = try MeetingFindTests.trial()
        m.peaks = Self.peaks
        r.transcript = t.revision
        try app.meetings.save(m)
        try app.meetings.write(t, m.id, MeetingStore.transcriptName)
        try app.meetings.write(r, m.id, MeetingStore.reportName)
        try shot(MeetingPage(meeting: m, store: app.meetings, back: {}, delete: {}), app, "page-opens")
        try shot(MeetingPage(meeting: m, store: app.meetings, back: {}, delete: {}), app, "page-whole", size: NSSize(width: 1180, height: 9_200))
        // two hours of conversation: only what is in view is made
        t = MeetingReportTests.long(1_500)
        let start = Date(), host = NSHostingView(rootView: ScrollView { FullTranscript(transcript: t, gaps: [], player: MeetingPlayer()) }.frame(width: 800, height: 700))
        host.layoutSubtreeIfNeeded()
        print("two hours, \(t.segments.count) paragraphs, laid out in \(Date().timeIntervalSince(start)) s")
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
    }

    /// An online conversation: the card while it records, with what can be wrong, the questions, the settings, the page.
    func testDrawAnOnlineConversation() async throws {
        let app = AppState(), before = Settings.shared.meetingsNever
        defer { try? FileManager.default.removeItem(at: app.meetings.root.deletingLastPathComponent()); Settings.shared.meetingsNever = before }
        let mic = MeetingTests.FakeInput(), others = MeetingOnlineTests.FakeOthers()
        let r = MeetingRecorder(store: app.meetings, input: { mic }, others: { _ in others }, listening: { [] }, mayListen: { true }, freeDisk: { .max })
        await r.start(online: true, app: CallApp.all[0])
        mic.onSound?(MeetingTests.tone(8, volume: 0.1), nil)
        others.onSound?(MeetingTests.tone(8, volume: 0.3), nil)
        for _ in 0..<20 { r.tick(); try await Task.sleep(for: .milliseconds(10)) }
        try shot(RecordingCard(recorder: r, meter: r.meter) { _ in }.padding(28), app, "online-recording", size: NSSize(width: 1000, height: 420))
        r.stop()
        await r.start(online: true, app: CallApp.all[0])
        mic.onSound?(MeetingTests.tone(8, volume: 0.1), nil)
        others.onSound?(MeetingTests.tone(8, volume: 0), nil)
        for i in 0..<61 { r.tick(now: Date() + Double(i) / 2) }
        try shot(RecordingCard(recorder: r, meter: r.meter) { _ in }.padding(28), app, "online-silent", size: NSSize(width: 1000, height: 460))
        r.stop()
        Settings.shared.meetingsNever = CallApp.all[1].id
        try shot(VStack(spacing: 20) {
            CallOfferCard(offer: .start(CallApp.all[0])) { _ in }
            CallOfferCard(offer: .stop(CallApp.all[0])) { _ in }
            MeetingSettings().background(Color(nsColor: .controlBackgroundColor))
        }.padding(28), app, "online-questions", size: NSSize(width: 900, height: 760))
        var m = Meeting(title: "Weekstart met de leverancier", date: Date() - 86_400, duration: 3_725, gaps: [.init(at: 1_800, seconds: 95, others: true)],
                        microphone: "MacBook Pro-microfoon", informed: true, peaks: Self.peaks)
        m.stage = .recorded
        m.online = true
        m.app = "Teams"
        try app.meetings.save(m)
        for name in [MeetingStore.recordingName, MeetingStore.othersName] {
            let w = try MeetingAudioWriter(app.meetings.file(m.id, name))
            w.append(MeetingTests.tone(5))
            w.finish(app.meetings.file(m.id, name))
        }
        try shot(MeetingPage(meeting: m, store: app.meetings, back: {}, delete: {}), app, "online-start", size: NSSize(width: 1180, height: 420))
        let t = MeetingTranscript(mine: MeetingTranscriptTests.say("Goedemorgen, ik heb de planning erbij.", at: 5), theirs: MeetingTranscriptTests.say("Goedemorgen allemaal. De levering komt een week later.", at: 0),
                                  turns: [.init(speaker: "a", start: 0, end: 9)], language: "nl", alone: false)
        try app.meetings.write(t, m.id, MeetingStore.transcriptName)
        try shot(MeetingPage(meeting: m, store: app.meetings, tab: .text, back: {}, delete: {}), app, "online-transcript")
    }

    /// MEETING_LONG=1: two hours of sound through the recorder's writer, nothing lost.
    func testTwoHours() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MEETING_LONG"] == "1", "two hours of sound: 690 MB")
        let url = dir.appendingPathComponent("two-hours.caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let w = try MeetingAudioWriter(url), piece = MeetingTests.tone(10), start = Date()
        for i in 0..<720 { w.append(piece, now: start + Double(i) * 10); if i % 20 == 0 { w.pause() } }
        XCTAssertEqual(w.finish(url), 7_200, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(MeetingAudio.duration(url)), 7_200, accuracy: 0.001)
    }
}
