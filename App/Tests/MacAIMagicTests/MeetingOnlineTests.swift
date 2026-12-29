import AVFoundation
import XCTest
@testable import MacAIMagic

/// Online conversations: two tracks, with made-up sound. No microphone and no sound of the Mac is used here.
@MainActor
final class MeetingOnlineTests: XCTestCase {
    /// The other apps, as a test plays them.
    final class FakeOthers: MeetingInput {
        var name = "Teams"
        var playing = true
        var broken = false
        var starts = 0
        var onSound: ((AVAudioPCMBuffer, Double?) -> Void)?
        struct No: Error {}
        func start(onSound: @escaping (AVAudioPCMBuffer, Double?) -> Void, onLost: @escaping () -> Void) throws {
            if broken { throw No() }
            starts += 1
            self.onSound = onSound
        }
        func stop() { onSound = nil; answer = nil }
        /// As macOS does the first time: nothing comes back until the user has answered.
        var asks = false
        var answer: (@MainActor (Error?) -> Void)?
        func startAside(onSound: @escaping (AVAudioPCMBuffer, Double?) -> Void, onLost: @escaping () -> Void, done: @escaping @MainActor (Error?) -> Void) -> Bool {
            guard asks else { return false }
            starts += 1
            answer = { [weak self] in if $0 == nil { self?.onSound = onSound }; done($0) }
            return true
        }
    }
    /// The Mac's clock, in the hands of the test.
    final class Hands: @unchecked Sendable { var now = 1_000.0 }

    private var base: URL!
    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("online-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: base) }

    private func sound(_ url: URL) throws -> [Float] {
        let f = try AVAudioFile(forReading: url), b = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)))
        try f.read(into: b)
        return Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
    }
    private func buffer(_ s: [Float], rate: Double = 48_000) -> AVAudioPCMBuffer {
        let b = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!, frameCapacity: AVAudioFrameCount(s.count))!
        b.frameLength = AVAudioFrameCount(s.count)
        s.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: s.count) }
        return b
    }
    private func firstLoud(_ s: ArraySlice<Float>) -> Int? { s.firstIndex { abs($0) > 0.3 } }

    // MARK: one clock

    /// A device that runs 100 parts in a million fast or slow is 0.7 s off after two hours; here it stays within a few ms.
    func testTwoHoursOfDriftStaySmall() {
        for ppm in [-300.0, -100, 100, 300] {
            var frames = 0.0, worst = 0.0
            let real = 4_096 / (48_000 * (1 + ppm / 1e6))
            for i in 0..<Int(7_200 / real) {
                let behind = Double(i) * real * 48_000 - frames
                worst = max(worst, abs(behind))
                XCTAssertLessThan(behind, MeetingClock.hole * 48_000)
                frames += 4_096 + Double(MeetingClock.correction(behind: behind, count: 4_096))
            }
            XCTAssertLessThan(worst / 48_000, 0.007, "\(ppm)")
        }
    }

    /// Clicks at known moments, recorded by a device that is off: they stay at their moments, and no sound falls away.
    func testClicksStayInPlaceOnBothTracks() throws {
        let hands = Hands(), clock = MeetingClock(now: { hands.now })
        clock.run(from: 0)
        var tracks: [[Float]] = []
        for (n, ppm) in [2_000.0, -2_000].enumerated() {
            let url = base.appendingPathComponent("\(n).caf"), w = try MeetingAudioWriter(url, clock: clock), rate = 48_000 * (1 + ppm / 1e6)
            var at = 0
            while Double(at) / rate < 60 {
                // a click of 5 ms every 10 s of real time
                let piece = (0..<4_800).map { i -> Float in let t = Double(at + i) / rate; return t >= 5 && t.truncatingRemainder(dividingBy: 10) - 5 >= 0 && t.truncatingRemainder(dividingBy: 10) < 5.005 ? 0.8 : 0 }
                hands.now = 1_000 + Double(at + 4_800) / rate
                w.append(buffer(piece), host: 1_000 + Double(at) / rate)
                at += 4_800
            }
            w.finish(url)
            tracks.append(try sound(url))
        }
        for t in tracks {
            for k in 0..<6 {
                let around = (k * 10 + 4) * 48_000..<(k * 10 + 6) * 48_000, at = try XCTUnwrap(firstLoud(t[around]), "click \(k)")
                XCTAssertEqual(Double(at) / 48_000, Double(k) * 10 + 5, accuracy: 0.012)
            }
        }
    }

    func testMissingSoundBecomesSilenceAndTakesNoWrite() throws {
        let hands = Hands(), clock = MeetingClock(now: { hands.now }), url = base.appendingPathComponent("a.caf")
        clock.run(from: 0)
        let w = try MeetingAudioWriter(url, clock: clock)
        hands.now = 1_003
        w.append(MeetingTests.tone(1), host: 1_002)         // the device came after two seconds
        hands.now = 1_014
        w.append(MeetingTests.tone(1), host: 1_013)         // and was gone for ten
        w.append(MeetingTests.tone(1), host: 77)            // a stamp that cannot be right: it just came
        w.fill(to: 20)
        XCTAssertEqual(w.finish(url), 20, accuracy: 0.001)
        let s = try sound(url)
        XCTAssertEqual(s.count, 20 * 48_000)
        XCTAssertEqual(Double(try XCTUnwrap(firstLoud(s[...]))) / 48_000, 2, accuracy: 0.01)
        XCTAssertEqual(Double(try XCTUnwrap(firstLoud(s[(4 * 48_000)...]))) / 48_000, 13, accuracy: 0.01)
        XCTAssertTrue(s[(5 * 48_000)..<(12 * 48_000)].allSatisfy { $0 == 0 })
        XCTAssertEqual(w.peaks.count, 81, accuracy: 2)
    }

    // MARK: recording

    private var hands = Hands()
    private func recorder(_ s: MeetingStore, _ mic: MeetingTests.FakeInput, _ others: FakeOthers?, listening: @escaping () -> [CallApp] = { [] }) -> MeetingRecorder {
        let hands = hands
        return MeetingRecorder(store: s, input: { mic }, others: { a in if let a { others?.name = a.name }; return others }, listening: listening,
                               clock: MeetingClock(now: { hands.now }), mayListen: { true }, freeDisk: { 100_000_000_000 })
    }
    private func store() -> MeetingStore { MeetingStore(root: base.appendingPathComponent("Meetings")) }
    /// A second of sound on each track (or on one).
    private func second(_ mic: MeetingTests.FakeInput?, _ others: FakeOthers?, volume: Float = 0.5) {
        let at = hands.now
        hands.now += 1
        mic?.onSound?(MeetingTests.tone(1), at)
        others?.onSound?(MeetingTests.tone(1, rate: 44_100, channels: 2, volume: volume), at)
    }

    func testTwoTracksWithAPauseEndTogether() async throws {
        let s = store(), mic = MeetingTests.FakeInput(), others = FakeOthers(), r = recorder(s, mic, others)
        await r.start(online: true, app: CallApp.all[0])
        XCTAssertEqual(r.state, .recording)
        XCTAssertEqual(r.othersFrom, "Teams")
        for _ in 0..<3 { second(mic, others) }
        second(mic, nil)
        r.pause()
        XCTAssertNil(others.onSound, "nothing is heard in a pause")
        r.mark()
        hands.now += 100
        r.resume()
        second(nil, others)
        let id = try XCTUnwrap(r.meeting?.id), m = try XCTUnwrap(r.stop())
        XCTAssertEqual(m.duration, 5, accuracy: 0.02)
        XCTAssertEqual(try XCTUnwrap(m.marks.first), 4, accuracy: 0.02)
        XCTAssertEqual(m.online, true)
        XCTAssertEqual(m.app, "Teams")
        let a = try sound(XCTUnwrap(s.audio(id))), b = try sound(XCTUnwrap(s.others(id)))
        XCTAssertEqual(a.count, b.count, "both tracks are as long")
        XCTAssertNil(firstLoud(a[(4 * 48_000 + 2_400)...]), "the microphone was silent after the pause")
        XCTAssertNil(firstLoud(b[(3 * 48_000 + 2_400)..<(4 * 48_000 - 2_400)]))
        XCTAssertEqual(Double(try XCTUnwrap(firstLoud(b[(3 * 48_000 + 2_400)...]))) / 48_000, 4, accuracy: 0.02)
        for f in try FileManager.default.contentsOfDirectory(at: s.folder(id), includingPropertiesForKeys: nil) {
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: f.path)[.posixPermissions] as? Int, 0o600, f.lastPathComponent)
        }
    }

    func testTheMicrophoneGoesOnWithoutTheOthers() async throws {
        let s = store(), mic = MeetingTests.FakeInput(), others = FakeOthers(), r = recorder(s, mic, others)
        others.broken = true
        await r.start(online: true)
        XCTAssertEqual(r.state, .recording)
        guard case .failed = r.trouble else { return XCTFail("it says so") }
        second(mic, nil); second(mic, nil)
        others.broken = false
        for _ in 0..<21 { r.tick(now: Date() + 30) }
        XCTAssertNil(r.trouble, "tried again by itself")
        XCTAssertEqual(others.starts, 1)
        second(mic, others)
        let m = try XCTUnwrap(r.stop())
        XCTAssertEqual(m.duration, 3, accuracy: 0.02)
        XCTAssertEqual(m.gaps.filter { $0.others == true }.count, 1)
        XCTAssertTrue(try XCTUnwrap(m.gaps.first).words.contains("0:3"), m.gaps.first?.words ?? "")
        XCTAssertEqual(Double(try XCTUnwrap(firstLoud(sound(XCTUnwrap(s.others(m.id)))[...]))) / 48_000, 2, accuracy: 0.02)
        // a Mac that cannot do it at all
        let old = recorder(s, mic, nil)
        await old.start(online: true)
        XCTAssertEqual(old.state, .recording)
        second(mic, nil)
        XCTAssertNil(s.others(try XCTUnwrap(old.stop()).id))
    }

    /// macOS asks the user the first time, and holds up whoever waits for it: the recording goes on, the page says why the others are
    /// not heard, and pause, another app and stop do not wait either.
    func testTheRecordingGoesOnWhileMacOSAsks() async throws {
        let s = store(), mic = MeetingTests.FakeInput(), others = FakeOthers(), r = recorder(s, mic, others)
        others.asks = true
        await r.start(online: true, app: CallApp.all[0])
        XCTAssertEqual(r.state, .recording)
        XCTAssertNil(r.trouble, "a start of a moment is no news")
        second(mic, nil); second(mic, nil)
        for _ in 0..<21 { r.tick(now: Date() + 6) }
        XCTAssertEqual(r.trouble, .asking)
        XCTAssertEqual(others.starts, 1, "asked once, not every five seconds")
        // another app chosen meanwhile: that one is taken after the answer
        let zoom = try XCTUnwrap(CallApp.all.first { $0.name == "Zoom" })
        r.take(zoom)
        XCTAssertEqual(others.starts, 1)
        others.asks = false
        others.answer?(nil)
        XCTAssertNil(r.trouble)
        XCTAssertEqual(r.othersFrom, "Zoom")
        XCTAssertEqual(others.starts, 2)
        second(mic, others)
        // an answer after a pause is for nobody
        others.asks = true
        r.pause(); r.resume()
        let late = others.answer
        r.pause()
        late?(nil)
        XCTAssertEqual(r.state, .paused)
        XCTAssertNil(r.trouble)
        r.resume()
        let m = try XCTUnwrap(r.stop())
        XCTAssertEqual(m.duration, 3, accuracy: 0.02)
        XCTAssertNotNil(s.others(m.id))
        XCTAssertEqual(r.state, .idle)
    }

    func testOnlyZerosAreSaidAndNotKept() async throws {
        let s = store(), mic = MeetingTests.FakeInput(), others = FakeOthers(), r = recorder(s, mic, others)
        await r.start(online: true)
        second(mic, others, volume: 0)
        let t = Date()
        others.playing = false
        for i in 0..<61 { r.tick(now: t + Double(i) / 2) }
        XCTAssertNil(r.trouble, "nothing plays, so nothing is wrong")
        others.playing = true
        for i in 0..<61 { r.tick(now: t + 40 + Double(i) / 2) }
        XCTAssertEqual(r.trouble, .silent("Teams"))
        second(mic, others)
        for _ in 0..<50 where r.meter.others == 0 { r.tick(now: t + 80); try await Task.sleep(for: .milliseconds(10)) }
        for _ in 0..<21 { r.tick(now: t + 81) }
        XCTAssertNil(r.trouble, "once heard, it is allowed")
        XCTAssertNotNil(s.others(try XCTUnwrap(r.stop()).id))
        await r.start(online: true)
        second(mic, others, volume: 0)
        let m = try XCTUnwrap(r.stop())
        XCTAssertNil(s.others(m.id))
        XCTAssertNotNil(s.audio(m.id))
    }

    func testTheCallIsFoundWhenItBeginsLater() async throws {
        var apps: [CallApp] = []
        let s = store(), mic = MeetingTests.FakeInput(), others = FakeOthers(), r = recorder(s, mic, others, listening: { apps })
        await r.start(online: true)
        XCTAssertNil(r.app)
        apps = CallApp.all.filter { $0.name == "Zoom" }
        for _ in 0..<21 { r.tick() }
        XCTAssertEqual(r.app?.name, "Zoom")
        XCTAssertEqual(r.meeting?.app, "Zoom")
        r.take(nil)
        for _ in 0..<21 { r.tick() }
        XCTAssertNil(r.app, "what the user chose stays")
        r.stop()
    }

    func testACrashKeepsBothTracks() async throws {
        let s = store(), mic = MeetingTests.FakeInput(), others = FakeOthers(), r = recorder(s, mic, others)
        await r.start(online: true)
        for _ in 0..<4 { second(mic, others) }
        second(nil, others)
        let id = try XCTUnwrap(r.meeting?.id)
        for _ in 0..<100 where r.meter.seconds < 4.9 { r.tick(); try await Task.sleep(for: .milliseconds(10)) }
        let again = store()
        XCTAssertEqual(again.interrupted.map(\.id), [id])
        await again.recover(id)
        XCTAssertEqual(try XCTUnwrap(again[id]).duration, 5, accuracy: 0.02)
        XCTAssertEqual(again[id]?.online, true)
        XCTAssertNotNil(again.others(id))
        r.stop()
    }

    func testOldRecordingsAndOldVersions() throws {
        // made by 1.14.60
        let old = #"{"date":"2026-12-20T10:00:00Z","duration":12,"gaps":[{"at":3,"seconds":4}],"id":"6F1B2B0E-7C36-4B0B-9F0A-3B1B4A2C5D6E","marks":[],"stage":"recorded","title":"Oud"}"#
        let m = try MeetingStore.decoder.decode(Meeting.self, from: Data(old.utf8))
        XCTAssertNil(m.online)
        XCTAssertNil(m.gaps[0].others)
        XCTAssertNil(try MeetingStore.decoder.decode(MeetingWork.Heard.self, from: Data(#"{"language":"nl","words":[]}"#.utf8)).others)
        // what an older version knows is still there under the same names
        var new = m
        new.online = true; new.app = "Teams"; new.crowd = true
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: MeetingStore.encoder.encode(new)) as? [String: Any])
        for k in ["title", "date", "duration", "stage", "marks", "gaps", "id"] { XCTAssertNotNil(keys[k], k) }
        XCTAssertEqual(MeetingStore.recordingName, "recording.caf", "the microphone, which an older version plays and writes out")
    }

    // MARK: small files, playing, passing on

    func testKeptSmallBothTracksStayAlignedAndPlayTogether() async throws {
        let s = store(), mic = MeetingTests.FakeInput(), others = FakeOthers(), r = recorder(s, mic, others)
        await r.start(online: true)
        second(mic, nil); second(nil, others); second(mic, nil); second(nil, others)
        let m = try XCTUnwrap(r.stop())
        let mix = base.appendingPathComponent("mix.m4a")
        try MeetingAudio.compress(XCTUnwrap(s.audio(m.id)), with: s.others(m.id), to: mix)
        let both = try sound(mix)
        for k in 0..<4 { XCTAssertNotNil(firstLoud(both[(k * 48_000 + 20_000)..<(k * 48_000 + 28_000)]), "second \(k) is in the one file") }
        await s.keepSmall(m.id)
        XCTAssertEqual(s.audio(m.id)?.lastPathComponent, "audio.m4a")
        XCTAssertEqual(s.others(m.id)?.lastPathComponent, "others.m4a")
        let a = try sound(XCTUnwrap(s.audio(m.id))), b = try sound(XCTUnwrap(s.others(m.id)))
        XCTAssertEqual(Double(a.count - b.count) / 48_000, 0, accuracy: 0.03)
        XCTAssertEqual(Double(try XCTUnwrap(firstLoud(b[...]))) / 48_000, 1, accuracy: 0.03)
        XCTAssertEqual(Double(try XCTUnwrap(firstLoud(a[(3 * 24_000)...]))) / 48_000, 2, accuracy: 0.03)
        let p = MeetingPlayer()
        p.open(s.audio(m.id), with: s.others(m.id))
        XCTAssertNil(p.problem)
        XCTAssertNotNil(p.second)
        p.seek(2)
        XCTAssertEqual(p.time, 2, accuracy: 0.05)
        p.close()
        XCTAssertNil(p.second)
    }

    // MARK: who says what

    typealias T = MeetingTranscriptTests

    func testMeAndTheOthersByTime() {
        let theirs = T.say("Goedemorgen, zullen we beginnen? Ik heb de offerte bekeken en die is te hoog.", at: 0) + T.say("Dat lijkt mij ook.", at: 12)
        let mine = T.say("Ja graag.", at: 1.3) + T.say("Dan vraag ik een nieuwe.", at: 8)
        let t = MeetingTranscript(mine: mine, theirs: theirs, turns: [.init(speaker: "x", start: 0, end: 7), .init(speaker: "y", start: 11, end: 15)], language: "nl", alone: false)
        XCTAssertEqual(t.segments.map { t.name($0.speaker) }, [L("Spreker \("1")"), L("Ik"), L("Spreker \("1")"), L("Ik"), L("Spreker \("2")")])
        XCTAssertEqual(t.segments[0].text, "Goedemorgen, zullen we beginnen?")
        XCTAssertEqual(t.segments.map(\.id), [1, 2, 3, 4, 5])
        var named = t
        named.rename(MeetingTranscript.me, to: "Fremen")
        XCTAssertEqual(named.name(MeetingTranscript.me), "Fremen")
        XCTAssertEqual(named.newSpeaker(), "S3")
        // more people at this side: told apart, and nobody is "Ik"
        let crowd = MeetingTranscript(mine: mine, near: [.init(speaker: "x", start: 2, end: 3), .init(speaker: "z", start: 8, end: 10)], theirs: theirs, turns: [], language: "nl", alone: true)
        XCTAssertEqual(Set(crowd.speakers.map(\.id)), ["S1", "S2", "S3"])
        XCTAssertEqual(MeetingTranscript(mine: mine, theirs: [], turns: [], language: "nl", alone: false).speakers.map(\.id), [MeetingTranscript.me])
    }

    func testEveryWordOfBothTracksOnce() {
        for _ in 0..<60 {
            func track(_ n: String) -> [HeardWord] {
                var at = Double.random(in: 0...20)
                return (0..<Int.random(in: 0...80)).map { i in defer { at += [0.3, 0.4, 0.5, 2, 9].randomElement()! }; return HeardWord(text: "\(n)\(i)" + (Int.random(in: 0..<6) == 0 ? "." : ""), start: at, end: at + 0.3) }
            }
            let mine = track("m"), theirs = track("t")
            let turns = stride(from: 0.0, to: 120, by: 17).map { SpeakerTurn(speaker: "\(Int.random(in: 1...3))", start: $0, end: $0 + 12) }
            let t = MeetingTranscript(mine: mine, near: Bool.random() ? turns : nil, theirs: theirs, turns: turns, language: "nl", alone: false)
            let all = t.segments.flatMap { $0.text.components(separatedBy: " ") }.filter { !$0.isEmpty }
            XCTAssertEqual(all.filter { $0.hasPrefix("m") }, mine.map(\.text))
            XCTAssertEqual(all.filter { $0.hasPrefix("t") }, theirs.map(\.text))
            XCTAssertEqual(t.segments.map(\.start), t.segments.map(\.start).sorted())
        }
    }

    func testEchoIsNotMine() {
        let theirs = T.say("De aannemer wil in maart beginnen met de fundering van het magazijn in Zwolle en vraagt een voorschot.", at: 0)
            + T.say("Ja.", at: 20) + T.say("Morgen bel ik hem terug.", at: 30)
        func late(_ w: [HeardWord], _ by: Double) -> [HeardWord] { w.map { HeardWord(text: $0.text, start: $0.start + by, end: $0.end + by) } }
        // loudspeakers: everything of the others a little later, one word misheard, and the user in between
        var heard = late(theirs, 0.18)
        heard[8].text = "funderink"
        let own = T.say("Nee, dat vind ik te veel.", at: 10)
        let mine = (heard + own).sorted { $0.start < $1.start }
        XCTAssertEqual(MeetingEcho.own(mine, theirs), own)
        // a headset: nothing is taken away
        XCTAssertEqual(MeetingEcho.own(own, theirs), own)
        // the user repeats it later, or says a word at the same time: kept
        XCTAssertEqual(MeetingEcho.own(late(theirs, 3), theirs).count, theirs.count)
        XCTAssertEqual(MeetingEcho.own(T.say("Ja.", at: 20.1), theirs).count, 1, "one word without loudspeakers is not certain")
        // words the others did not say are always kept, also in the middle of an echo
        var through = heard
        through.insert(HeardWord(text: "wacht", start: heard[4].start + 0.1, end: heard[4].end + 0.1), at: 5)
        XCTAssertEqual(MeetingEcho.own(through, theirs).map(\.text), ["wacht"])
        XCTAssertEqual(MeetingEcho.own([], theirs), [])
        XCTAssertEqual(MeetingEcho.own(mine, []), mine)
    }

    /// Whatever is taken away was said by the others at that moment.
    func testOnlyRepeatedWordsAreTakenAway() {
        let few = ["ja", "nee", "de", "offerte", "vloer", "morgen", "zwolle", "het"]
        for _ in 0..<100 {
            func track() -> [HeardWord] { var at = 0.0; return (0..<80).map { _ in at += [0.3, 0.4, 1.2].randomElement()!; return HeardWord(text: few.randomElement()!, start: at, end: at + 0.25) } }
            let mine = track(), theirs = track()
            for i in MeetingEcho.repeated(mine, theirs) {
                XCTAssertTrue(theirs.contains { $0.text == mine[i].text && mine[i].start - $0.start >= MeetingEcho.earliest && mine[i].start - $0.start <= MeetingEcho.latest })
            }
        }
    }

    func testTheWorkHearsBothTracks() async throws {
        actor Ears: MeetingEars {
            var asked: [String] = []
            func words(_ sound: URL, language: String, progress: @escaping @Sendable (Double) -> Void) async throws -> [HeardWord] {
                asked.append("words " + sound.deletingPathExtension().lastPathComponent)
                return await MainActor.run { sound.lastPathComponent == MeetingStore.othersName ? T.say("Hoe staat het met de vloer?", at: 0) : T.say("Die ligt er morgen in.", at: 3) }
            }
            func turns(_ sound: URL, speakers: Int?, progress: @escaping @Sendable (Double) -> Void) async throws -> [SpeakerTurn] {
                asked.append("turns " + sound.deletingPathExtension().lastPathComponent)
                return [.init(speaker: "a", start: 0, end: 6)]
            }
            func rest() async {}
        }
        let s = store(), mic = MeetingTests.FakeInput(), others = FakeOthers(), r = recorder(s, mic, others)
        await r.start(online: true)
        for _ in 0..<6 { second(mic, others) }
        let id = try XCTUnwrap(r.stop()).id, ears = Ears(), w = MeetingWork(store: s, ears: ears)
        w.transcribe(id)
        await w.settle()
        let t = try XCTUnwrap(s.transcript(id))
        XCTAssertEqual(t.segments.map { t.name($0.speaker) }, [L("Spreker \("1")"), L("Ik")])
        let asked = await ears.asked
        XCTAssertEqual(asked, ["words recording", "words others", "turns others"])
        XCTAssertEqual(s.others(id)?.pathExtension, "m4a")
        // "ik" in a sentence is no name
        var report = try MeetingReport(json: MeetingReport.object(in: MeetingReportTests.good)!, transcript: MeetingTranscriptTests.example, recorded: Date())
        report.outcome = "Ik bel en ik schrijf."
        report.rename(L("Ik"), to: "Fremen")
        XCTAssertEqual(report.outcome, "Ik bel en ik schrijf.")
    }

    // MARK: the offer

    private let teams = CallApp.all[0], chrome = CallApp.all.first { $0.name == "Chrome" }!

    func testAnOfferComesAfterAMomentAndOnce() {
        var w = CallWatch(), t = Date()
        func at(_ s: Double) -> Date { t + s }
        w.see([teams], at: at(0)); w.see([teams], at: at(3))
        XCTAssertNil(w.offer, "a test of the microphone is no call")
        w.see([teams], at: at(6))
        XCTAssertEqual(w.offer, .start(teams))
        w.answered()
        w.see([teams], at: at(60)); w.see([], at: at(63)); w.see([teams], at: at(66)); w.see([teams], at: at(90))
        XCTAssertNil(w.offer, "the same call, also after another headset")
        w.see([], at: at(100)); w.see([], at: at(110)); w.see([teams], at: at(200)); w.see([teams], at: at(206))
        XCTAssertEqual(w.offer, .start(teams), "the next call")
        w.see([], at: at(210)); w.see([], at: at(220))
        XCTAssertNil(w.offer, "over before an answer")
        t += 1_000
        w.see([chrome], at: at(0)); w.see([chrome], at: at(6))
        XCTAssertNil(w.offer)
        w.see([chrome], at: at(13), never: [chrome.id])
        XCTAssertNil(w.offer, "never for this app")
        w.see([chrome], at: at(14))
        XCTAssertEqual(w.offer, .start(chrome))
    }

    func testStoppingIsSuggestedWhenTheCallEnds() {
        var w = CallWatch(), t = Date()
        for s in stride(from: 0.0, to: 12, by: 3) { w.see([teams], at: t + s, recording: s > 5) }
        XCTAssertNil(w.offer, "it is being recorded")
        w.see([], at: t + 12, recording: true); w.see([], at: t + 24, recording: true)
        XCTAssertNil(w.offer)
        w.see([], at: t + 33, recording: true)
        XCTAssertEqual(w.offer, .stop(teams))
        w.see([teams], at: t + 36, recording: true)
        XCTAssertNil(w.offer, "it was not over")
        w.see([], at: t + 40, recording: true); w.see([], at: t + 61, recording: true)
        XCTAssertEqual(w.offer, .stop(teams))
        w.answered()
        w.see([], at: t + 90, recording: true)
        XCTAssertNil(w.offer, "said once")
        w.see([], at: t + 93)
        t += 200
        // a call that went on after the recording is not offered again; a recording in the room gets no question
        w.see([chrome], at: t, room: true); w.see([chrome], at: t + 30, room: true); w.see([chrome], at: t + 60)
        XCTAssertNil(w.offer)
    }

    func testAnswersDoWhatTheySay() async throws {
        let s = store(), mic = MeetingTests.FakeInput(), others = FakeOthers(), r = recorder(s, mic, others), o = CallOffers(recorder: r), before = Settings.shared.meetingsNever
        defer { Settings.shared.meetingsNever = before }
        o.listening = { [CallApp.all[0]] }
        let t = Date()
        o.look(now: t); o.look(now: t + 6)
        XCTAssertEqual(o.offer, .start(teams))
        XCTAssertFalse(r.isActive, "it never starts by itself")
        await o.answer(.yes)
        XCTAssertEqual(r.meeting?.online, true)
        XCTAssertEqual(r.app, teams)
        r.stop()
        let never = CallOffers(recorder: r)
        never.listening = o.listening
        never.look(now: t); never.look(now: t + 6)
        await never.answer(.never)
        XCTAssertTrue(Settings.shared.meetingsNever.contains(teams.id))
        XCTAssertFalse(r.isActive)
    }

    func testWhichProcessBelongsToWhichApp() {
        func p(_ bundle: String, _ app: String? = nil, listens: Bool = true) -> SoundProcess { SoundProcess(object: 1, pid: 2, bundle: bundle, app: app, listens: listens) }
        let of: (String) -> String? = { $0.contains("Teams") ? "com.microsoft.teams2" : nil }
        XCTAssertEqual(SoundProcess.outermostApp("/Applications/Microsoft Teams.app/Contents/Helpers/A.app/Contents/MacOS/A"), "/Applications/Microsoft Teams.app")
        XCTAssertNil(SoundProcess.outermostApp("/usr/libexec/avconferenced"))
        XCTAssertTrue(teams.owns(p("com.microsoft.teams2.helper", "/Applications/Microsoft Teams.app"), bundleOf: of))
        XCTAssertFalse(teams.owns(p("com.apple.Music", "/System/Applications/Music.app"), bundleOf: of))
        let all = [p("com.google.Chrome.helper"), p("us.zoom.xos"), p("com.apple.avconferenced"), p("com.microsoft.teams2", listens: false)]
        XCTAssertEqual(CallApp.listening(all, running: { _ in false }, bundleOf: of).map(\.name), ["Zoom"])
        XCTAssertEqual(CallApp.listening(all, running: { _ in true }, bundleOf: of).map(\.name), ["Zoom", "FaceTime"])
        // the real list can be read without a question of macOS
        XCTAssertFalse(SoundProcess.all().contains { $0.pid == ProcessInfo.processInfo.processIdentifier })
    }

    // MARK: the whole way, with the speech models

    /// MACAIMAGIC_SPEECH=<folder with the models>: an invented conversation of three computer voices, through the recorder,
    /// the speech models and the transcript; without and with loudspeakers that the microphone hears.
    func testAnOnlineConversationWithTheRealModels() async throws {
        guard let models = ProcessInfo.processInfo.environment["MACAIMAGIC_SPEECH"] else { throw XCTSkip("no speech models") }
        let lines: [(who: Int, text: String)] = [
            (1, "Goedemorgen allemaal, fijn dat jullie er zijn. We bespreken vandaag de verbouwing van de bibliotheek."),
            (0, "Goedemorgen. Ik heb de tekeningen gisteren naar de architect gestuurd."),
            (2, "Dank je wel. De aannemer vraagt of de nieuwe vloer in april gelegd kan worden."),
            (0, "Dat lukt alleen als de kasten voor die tijd weg zijn."),
            (1, "De kasten gaan in maart naar de opslag. Dat heeft de verhuizer vorige week bevestigd."),
            (0, "Mooi, dan bel ik vrijdag de leverancier van de vloer."),
            (2, "Kun je dan ook vragen wat de extra isolatie kost? Wij hebben nog twaalfduizend euro over."),
            (0, "Ja, dat vraag ik meteen mee."),
            (1, "Prima. Dan spreken we elkaar volgende week dinsdag weer."),
            (0, "Akkoord, tot dinsdag."),
        ]
        func say(_ voice: String, _ text: String, slower: Double) throws -> [Float] {
            let url = base.appendingPathComponent("\(UUID().uuidString).wav"), p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            p.arguments = ["-v", voice, "-o", url.path, "--data-format=LEF32@\(Int(48_000 / slower))", text]
            try p.run(); p.waitUntilExit()
            return try sound(url)       // read as if it were 48 kHz: a deeper voice when `slower`
        }
        // the third voice is Ellen's, deeper and slower: there are two Dutch voices
        let voices = try lines.map { try say($0.who == 1 ? "Xander" : "Ellen", $0.text, slower: $0.who == 0 ? 0.84 : 1) }
        let total = voices.reduce(0) { $0 + $1.count + 24_000 } + 96_000
        /// `over`: so many samples an answer comes before two of the others are done.
        func tracks(over: Int) -> (mine: [Float], theirs: [Float]) {
            var mine = [Float](repeating: 0, count: total), theirs = mine, at = 48_000
            for (l, v) in zip(lines, voices) {
                for i in v.indices { if l.who == 0 { mine[at + i] += v[i] } else { theirs[at + i] += v[i] } }
                at += v.count + (l.text.hasPrefix("Kun je") || l.text.hasPrefix("De kasten") ? -over : 24_000)
            }
            return (mine, theirs)
        }
        let ears = FluidEars(folder: URL(fileURLWithPath: models)), store = store()
        func plain(_ s: String) -> [String] { s.components(separatedBy: .whitespaces).map { String(MeetingEcho.plain($0)) }.filter { !$0.isEmpty } }
        let myWords = lines.filter { $0.who == 0 }.flatMap { plain($0.text) }, theirWords = lines.filter { $0.who != 0 }.flatMap { plain($0.text) }
        for (name, gain, over) in [("koptelefoon", Float(0), 14_000), ("luidsprekers", 0.25, 14_000), ("luidsprekers hard", 0.7, 14_000), ("luidsprekers, door elkaar", 0.4, 80_000)] {
            let (mine, theirs) = tracks(over: over)
            // the room: 90 ms late, and once more off a wall
            var mic = mine
            for i in 6_000..<total { mic[i] += gain * (theirs[i - 4_320] + 0.4 * theirs[i - 5_900]) + Float.random(in: -0.0008...0.0008) }
            let input = MeetingTests.FakeInput(), others = FakeOthers(), r = recorder(store, input, others)
            await r.start(online: true, app: teams)
            let from = hands.now
            for i in stride(from: 0, to: total - 4_800, by: 4_800) {
                hands.now = from + Double(i + 4_800) / 48_000
                input.onSound?(buffer(Array(mic[i..<(i + 4_800)])), from + Double(i) / 48_000)
                others.onSound?(buffer(Array(theirs[i..<(i + 4_800)])), from + Double(i) / 48_000)
            }
            let id = try XCTUnwrap(r.stop()).id, work = MeetingWork(store: store, ears: ears), start = Date()
            store.update(id) { $0.language = "nl" }
            work.transcribe(id)
            await work.settle()
            let t = try XCTUnwrap(store.transcript(id), store[id]?.problem ?? "")
            let said = t.segments.filter { $0.speaker == MeetingTranscript.me }.flatMap { plain($0.text) }, rest = t.segments.filter { $0.speaker != MeetingTranscript.me }.flatMap { plain($0.text) }
            func missing(_ a: [String], _ b: [String]) -> [String] { var b = b; return a.filter { w in if let i = b.firstIndex(of: w) { b.remove(at: i); return false }; return true } }
            print("ONLINE \(name): \(Int(store[id]!.duration)) s in \(String(format: "%.1f", Date().timeIntervalSince(start))) s; speakers \(t.speakers.map(\.id)); mine \(myWords.count), missing \(missing(myWords, said)), extra \(missing(said, myWords)); theirs \(theirWords.count), missing \(missing(theirWords, rest)), extra \(missing(rest, theirWords)); heard by the microphone \(store.read(MeetingWork.Heard.self, id, MeetingStore.wordsName)!.words.count) words")
            for s in t.segments { print("ONLINE   ", MeetingPlayer.clock(s.start), t.name(s.speaker), "|", s.text) }
            if over > 20_000 { continue }        // two at once is hard for any microphone: only shown
            XCTAssertLessThanOrEqual(missing(said, myWords).count, 3, "\(name): hardly a word of the others is mine")
            XCTAssertLessThanOrEqual(missing(myWords, said).count, 6, name)
        }
    }
}
