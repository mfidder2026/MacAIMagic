import XCTest
import AVFoundation
@testable import MacAIMagic

/// The page Opnames, with made-up sound: the microphone is never used here.
@MainActor
final class MeetingTests: XCTestCase {
    /// A microphone that gives what the test gives it.
    final class FakeInput: MeetingInput {
        var name = "Testmicrofoon"
        var onSound: ((AVAudioPCMBuffer, Double?) -> Void)?
        var onLost: (() -> Void)?
        var starts = 0
        var broken = false
        func start(onSound: @escaping (AVAudioPCMBuffer, Double?) -> Void, onLost: @escaping () -> Void) throws {
            if broken { throw MicrophoneInput.NoMicrophone() }
            starts += 1
            self.onSound = onSound
            self.onLost = onLost
        }
        func stop() { onSound = nil }
    }

    private var base: URL!
    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("meetings-\(UUID().uuidString)")
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: base) }

    private func store() -> MeetingStore { MeetingStore(root: base.appendingPathComponent("Meetings")) }

    static func tone(_ seconds: Double, rate: Double = 48_000, channels: AVAudioChannelCount = 1, volume: Float = 0.5) -> AVAudioPCMBuffer {
        let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels)!
        let f = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, interleaved: false, channelLayout: layout)
        let n = AVAudioFrameCount(seconds * rate), b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: n)!
        b.frameLength = n
        for c in 0..<Int(channels) { for i in 0..<Int(n) { b.floatChannelData![c][i] = volume * Float(sin(Double(i) * 440 * 2 * .pi / rate)) } }
        return b
    }

    private func rights(_ url: URL) throws -> Int { try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) }

    // MARK: the file

    func testARecordingCutOffAtAnyMomentCanBeRead() throws {
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let url = base.appendingPathComponent("recording.caf")
        let w = try MeetingAudioWriter(url)
        for _ in 0..<20 { w.append(Self.tone(0.5)) }
        w.pause()   // (waits until it is written)
        // never closed, as after a crash: the whole of it, and cut in the middle of a sample
        XCTAssertEqual(try XCTUnwrap(MeetingAudio.duration(url)), 10, accuracy: 0.01)
        let cut = base.appendingPathComponent("cut.caf")
        try Data(contentsOf: url).prefix(MeetingAudio.headerBytes + 96_000 * 3 + 1).write(to: cut)
        XCTAssertEqual(try XCTUnwrap(MeetingAudio.duration(cut)), 3, accuracy: 0.01)
        XCTAssertTrue(MeetingAudio.close(cut))
        XCTAssertEqual(try XCTUnwrap(MeetingAudio.duration(cut)), 3, accuracy: 0.01)
        XCTAssertEqual(try Data(contentsOf: cut).count, MeetingAudio.headerBytes + 96_000 * 3)
        // closed as it should be, it is the same sound
        XCTAssertEqual(w.finish(url), 10, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(MeetingAudio.duration(url)), 10, accuracy: 0.01)
        let peaks = MeetingAudio.peaks(url)
        XCTAssertEqual(peaks.count, 240)
        XCTAssertGreaterThan(peaks.min() ?? 0, 0.7)
        XCTAssertFalse(MeetingAudio.close(base.appendingPathComponent("no.caf")))
    }

    func testAnyMicrophoneBecomesOneChannelAt48kHz() throws {
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let url = base.appendingPathComponent("recording.caf")
        let w = try MeetingAudioWriter(url)
        w.append(Self.tone(1, rate: 44_100, channels: 2))
        w.append(Self.tone(1, rate: 16_000))      // a headset takes over
        w.append(Self.tone(1, rate: 48_000, channels: 4))
        XCTAssertEqual(w.finish(url), 3, accuracy: 0.05)
        let f = try AVAudioFile(forReading: url)
        XCTAssertEqual(f.fileFormat.channelCount, 1)
        XCTAssertEqual(f.fileFormat.sampleRate, 48_000)
        XCTAssertEqual(try rights(url), 0o600)
    }

    func testTimeWithoutSoundIsNoted() throws {
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let w = try MeetingAudioWriter(base.appendingPathComponent("recording.caf"))
        let t = Date()
        w.append(Self.tone(1), now: t)
        w.append(Self.tone(1), now: t + 1)
        w.append(Self.tone(1), now: t + 62)      // the lid was closed for a minute
        w.pause()                                // wanted: no gap
        w.append(Self.tone(1), now: t + 200)
        w.pause()
        XCTAssertEqual(w.gaps.count, 1)
        XCTAssertEqual(w.gaps[0].at, 2, accuracy: 0.01)
        XCTAssertEqual(w.gaps[0].seconds, 60, accuracy: 0.01)
        XCTAssertEqual(w.seconds, 4, accuracy: 0.01)
    }

    // MARK: recording

    private func recorder(_ s: MeetingStore, _ input: FakeInput, may: Bool = true, free: @escaping () -> Int64 = { 100_000_000_000 }) -> MeetingRecorder {
        MeetingRecorder(store: s, input: { input }, mayListen: { may }, freeDisk: free)
    }

    func testRecordingPauseMarkAndStop() async throws {
        let s = store(), input = FakeInput(), r = recorder(s, input)
        await r.start()
        XCTAssertEqual(r.state, .recording)
        XCTAssertNotNil(MeetingRecorder.active)
        XCTAssertTrue(s.interrupted.isEmpty, "the one being made is no leftover")
        input.onSound?(Self.tone(2), nil)
        r.pause()
        XCTAssertNil(input.onSound, "the microphone is off in a pause")
        r.mark()
        r.resume()
        input.onSound?(Self.tone(1), nil)
        r.rename("Overleg nieuwbouw")
        r.setInformed(true)
        let m = try XCTUnwrap(r.stop())
        XCTAssertEqual(m.duration, 3, accuracy: 0.01)
        XCTAssertEqual(m.marks.count, 1)
        XCTAssertEqual(m.marks[0], 2, accuracy: 0.01)
        XCTAssertTrue(m.gaps.isEmpty)
        XCTAssertNil(MeetingRecorder.active)
        // and it is there after a restart, for this user only
        let again = store()
        let back = try XCTUnwrap(again.meetings.first)
        XCTAssertEqual(back.title, "Overleg nieuwbouw")
        XCTAssertEqual(back.stage, .recorded)
        XCTAssertEqual(back.informed, true)
        XCTAssertEqual(back.microphone, "Testmicrofoon")
        XCTAssertEqual(try rights(again.folder(m.id)), 0o700)
        XCTAssertEqual(try rights(again.root), 0o700)
        for f in try FileManager.default.contentsOfDirectory(at: again.folder(m.id), includingPropertiesForKeys: nil) { XCTAssertEqual(try rights(f), 0o600, f.lastPathComponent) }
    }

    func testARecordingAfterACrashComesBack() async throws {
        let s = store(), input = FakeInput(), r = recorder(s, input)
        await r.start()
        let id = try XCTUnwrap(r.meeting?.id)
        input.onSound?(Self.tone(4), nil)
        r.mark()
        for _ in 0..<50 where r.meter.seconds < 4 { r.tick(); try await Task.sleep(for: .milliseconds(20)) }
        // the app is gone; a new start finds it
        let again = store()
        XCTAssertEqual(again.interrupted.map(\.id), [id])
        await again.recover(id)
        XCTAssertTrue(again.interrupted.isEmpty)
        let m = try XCTUnwrap(again[id])
        XCTAssertEqual(m.duration, 4, accuracy: 0.01)
        XCTAssertEqual(m.marks.count, 1)
        XCTAssertEqual(m.stage, .recorded)
        r.stop()
    }

    func testAMicrophoneThatGoesAway() async throws {
        let s = store(), input = FakeInput(), r = recorder(s, input)
        await r.start()
        input.onSound?(Self.tone(1), nil)
        input.broken = true
        r.restart()
        XCTAssertNotNil(r.warning)
        XCTAssertEqual(r.state, .recording, "it waits for a microphone")
        input.broken = false
        r.tick(now: Date() + 10)
        XCTAssertEqual(input.starts, 2)
        input.onSound?(Self.tone(1), nil)
        XCTAssertEqual(try XCTUnwrap(r.stop()).duration, 2, accuracy: 0.01)
    }

    func testAFullDiskStopsAndKeeps() async throws {
        let s = store(), input = FakeInput()
        var free: Int64 = 100_000_000_000
        let r = recorder(s, input, free: { free })
        await r.start()
        input.onSound?(Self.tone(1), nil)
        free = 4_000_000_000
        for _ in 0..<101 { r.tick() }
        XCTAssertNotNil(r.warning, "said before it stops")
        free = 1_000_000_000
        for _ in 0..<101 { r.tick() }
        XCTAssertEqual(r.state, .idle)
        XCTAssertNotNil(r.problem)
        XCTAssertEqual(try XCTUnwrap(s.meetings.first).duration, 1, accuracy: 0.01)
        await r.start()
        XCTAssertEqual(r.state, .idle, "no room, no start")
        XCTAssertEqual(s.meetings.count, 1)
    }

    func testNoMicrophoneNoRecording() async throws {
        let s = store(), input = FakeInput()
        let r = recorder(s, input, may: false)
        await r.start()
        XCTAssertEqual(r.state, .idle)
        XCTAssertNotNil(r.problem)
        input.broken = true
        let r2 = recorder(s, input)
        await r2.start()
        XCTAssertEqual(r2.state, .idle)
        XCTAssertNotNil(r2.problem)
        XCTAssertTrue(s.meetings.isEmpty)
        XCTAssertNil(MeetingRecorder.active)
    }

    func testSpeakingAQuestionWaitsForTheRecording() async throws {
        let r = recorder(store(), FakeInput())
        await r.start()
        await Voice.shared.startListening { _ in }
        XCTAssertFalse(Voice.shared.listening)
        XCTAssertNotNil(Voice.shared.problem)
        Voice.shared.problem = nil
        r.stop()
    }

    func testTheAppKnowsThatItRecords() async throws {
        let app = AppState()
        XCTAssertNil(app.workInProgress)
        XCTAssertFalse(app.recorder.isActive)
        XCTAssertFalse(app.meetings.root.path.hasPrefix(Paths.appSupport.path), "a test never sees the user's recordings")
    }

    // MARK: the library

    func testBringingAFileIn() async throws {
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let wav = base.appendingPathComponent("Interview bakker.wav")
        do {
            let f = try AVAudioFile(forWriting: wav, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1])
            try f.write(from: Self.tone(3))
        }
        let s = store()
        let m = try await s.bringIn(wav)
        XCTAssertEqual(m.title, "Interview bakker")
        XCTAssertEqual(m.duration, 3, accuracy: 0.01)
        XCTAssertEqual(s.audio(m.id)?.lastPathComponent, "audio.wav")
        XCTAssertTrue(FileManager.default.fileExists(atPath: wav.path), "the user's file stays")
        // not sound: nothing stays behind
        let fake = base.appendingPathComponent("tekst.mp3")
        try Data("geen geluid".utf8).write(to: fake)
        for bad in [fake, base.appendingPathComponent("film.mov")] {
            do { _ = try await s.bringIn(bad); XCTFail(bad.lastPathComponent) } catch {}
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: s.root.path).count, 1)
    }

    func testRenameSearchAndDelete() async throws {
        let s = store()
        let a = Meeting(title: "Overleg met Ève over de vloer"), b = Meeting(title: "Interview")
        try s.save(a); try s.save(b)
        s.rename(b.id, to: "  Interview bakker ")
        s.rename(a.id, to: "   ")
        XCTAssertEqual(s[b.id]?.title, "Interview bakker")
        XCTAssertEqual(MeetingStore.matching("eve VLOER", in: s.meetings).map(\.id), [a.id])
        XCTAssertEqual(MeetingStore.matching(" ", in: s.meetings).count, 2)
        try s.delete(a.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: s.folder(a.id).path))
        XCTAssertEqual(store().meetings.map(\.id), [b.id])
    }

    func testAPageThatCannotBeReadDoesNotLoseTheSound() async throws {
        let s = store(), input = FakeInput(), r = recorder(s, input)
        await r.start()
        input.onSound?(Self.tone(2), nil)
        let id = try XCTUnwrap(r.stop()).id
        try Data("{kapot".utf8).write(to: s.file(id, "meeting.json"))
        let again = store()
        XCTAssertEqual(again.interrupted.map(\.id), [id])
        await again.recover(id)
        XCTAssertEqual(try XCTUnwrap(again[id]).duration, 2, accuracy: 0.01)
    }

    func testTimeMachineLeavesThemOut() throws {
        let s = store()
        try s.save(Meeting(title: "Test"))
        XCTAssertEqual(try URL(fileURLWithPath: s.root.path).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }

    /// The model's tools do not reach the recordings, also not with a work folder above them.
    func testToolsAreRefused() async throws {
        let data = Paths.appSupport
        XCTAssertTrue(Paths.isMeeting(Paths.meetings.appendingPathComponent("x/transcript.json")))
        XCTAssertTrue(Paths.isMeeting(Paths.meetingsIndex))
        XCTAssertFalse(Paths.isMeeting(data.appendingPathComponent("Meetings2/a")))
        try WorkspaceTools.$current.withValue(data.path) {
            for p in ["Meetings", "Meetings/a/transcript.json", "meetings.search.sqlite", "x/../Meetings/a"] {
                XCTAssertThrowsError(try WorkspaceTools.resolve(p), p) { e in
                    guard case WorkspaceTools.ToolError.meeting = e else { return XCTFail("\(p): \(e)") }
                }
            }
        }
        // a command in the sandbox, even when the recordings are its own work folder
        let fake = base.appendingPathComponent("data")
        let one = fake.appendingPathComponent("Meetings/1")
        try FileManager.default.createDirectory(at: one, withIntermediateDirectories: true)
        try Data("geheim".utf8).write(to: one.appendingPathComponent("transcript.json"))
        let profile = try CommandSandbox.profile(.init(root: one, network: false), appData: fake)
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        p.arguments = ["-p", profile, "/bin/cat", one.appendingPathComponent("transcript.json").path]
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        let said = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        XCTAssertTrue(said.isEmpty)
        XCTAssertNotEqual(p.terminationStatus, 0)
    }
}
