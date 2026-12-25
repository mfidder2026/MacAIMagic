import XCTest
import AVFoundation
@testable import MacAIMagic

/// From sound to a text with speakers, with made-up words: no model runs here.
@MainActor
final class MeetingTranscriptTests: XCTestCase {
    private var base: URL!
    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("transcripts-\(UUID().uuidString)")
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: base) }

    /// One word every 0.4 s from `at`.
    static func say(_ text: String, at: Double) -> [HeardWord] {
        text.split(separator: " ").enumerated().map { i, w in HeardWord(text: String(w), start: at + Double(i) * 0.4, end: at + Double(i) * 0.4 + 0.35) }
    }

    static var example: MeetingTranscript {
        let words = say("Goedemorgen, we bespreken vandaag het nieuwe magazijn in Zwolle. De aannemer wil in maart beginnen.", at: 1)
            + say("Dat klopt, de vergunning is binnen. Ik bel vrijdag met de gemeente over de inrit.", at: 9)
            + say("Prima. Dan vraag ik de offerte voor de stellingen op.", at: 16)
        return MeetingTranscript(words: words, turns: [.init(speaker: "b", start: 0, end: 8.5), .init(speaker: "a", start: 8.6, end: 15.5), .init(speaker: "b", start: 15.6, end: 21)])
    }

    // MARK: paragraphs

    func testWordsBecomeParagraphsPerSpeaker() {
        let t = Self.example
        XCTAssertEqual(t.speakers.map(\.id), ["S1", "S2"], "numbered in the order they speak, whatever the model calls them")
        XCTAssertEqual(t.segments.map(\.speaker), ["S1", "S2", "S1"])
        XCTAssertEqual(t.segments.map(\.id), [1, 2, 3])
        XCTAssertTrue(t.segments[1].text.hasPrefix("Dat klopt, de vergunning is binnen."))
        XCTAssertEqual(t.segments[1].start, 9, accuracy: 0.001)
        XCTAssertEqual(t.name("S2"), L("Spreker \("2")"))
        XCTAssertEqual(t.segment(at: 10)?.id, 2)
        XCTAssertNil(t.segment(at: 0))
        XCTAssertEqual(t.segment(at: 500)?.id, 3)
    }

    func testAPauseAndALongStretchBeginANewParagraph() {
        let turns = [SpeakerTurn(speaker: "x", start: 0, end: 500)]
        XCTAssertEqual(MeetingTranscript(words: Self.say("een twee", at: 0) + Self.say("drie", at: 2.2), turns: turns).segments.count, 1)
        XCTAssertEqual(MeetingTranscript(words: Self.say("een twee", at: 0) + Self.say("drie", at: 2.3), turns: turns).segments.count, 2)
        // 200 words of one speaker without a pause, a sentence every ten: cut at the first end after a minute
        let words = Self.say((1...200).map { $0 % 10 == 0 ? "woord\($0)." : "woord\($0)" }.joined(separator: " "), at: 0)
        let t = MeetingTranscript(words: words, turns: turns)
        XCTAssertEqual(t.segments.count, 2)
        XCTAssertTrue(t.segments[0].text.hasSuffix("woord160."), String(t.segments[0].text.suffix(20)))
        XCTAssertEqual(t.segments.flatMap { $0.text.split(separator: " ") }.count, 200, "no word is lost")
        // without an end of a sentence it is not cut in the middle of one
        XCTAssertEqual(MeetingTranscript(words: Self.say((1...200).map { "w\($0)" }.joined(separator: " "), at: 0), turns: turns).segments.count, 1)
    }

    func testAWordBetweenTurnsGoesToTheNearest() {
        let turns = [SpeakerTurn(speaker: "a", start: 0, end: 2), SpeakerTurn(speaker: "b", start: 5, end: 7)]
        XCTAssertEqual(MeetingTranscript.speaker(at: 3, in: turns), "a")
        XCTAssertEqual(MeetingTranscript.speaker(at: 4.5, in: turns), "b")
        XCTAssertNil(MeetingTranscript.speaker(at: 1, in: []))
        XCTAssertEqual(MeetingTranscript(words: Self.say("alleen ik", at: 0), turns: []).speakers.count, 1)
        XCTAssertTrue(MeetingTranscript(words: [], turns: turns).segments.isEmpty)
    }

    // MARK: nothing is lost

    /// Any mix of speakers, silences and words far from everybody's turns: every word once, in order.
    func testEveryWordEndsUpInTheTextOnce() {
        var random = SystemRandomNumberGenerator()
        for round in 0..<60 {
            var at = 0.0, words: [HeardWord] = [], turns: [SpeakerTurn] = []
            for part in 0..<Int.random(in: 1...25, using: &random) {
                let from = at
                for _ in 0..<Int.random(in: 1...40, using: &random) {
                    words.append(HeardWord(text: "w\(words.count)" + (Bool.random() ? "." : ""), start: at, end: at + 0.3))
                    at += [0.3, 0.4, 1.6, 9].randomElement()!
                }
                // now and then nobody was recognized
                if part % 4 != 3 { turns.append(SpeakerTurn(speaker: "\(Int.random(in: 1...4, using: &random))", start: from, end: at)) }
                at += [0, 2, 40].randomElement()!
            }
            for alone in [true, false] {
                let t = MeetingTranscript(words: words, turns: alone ? [] : turns, alone: alone)
                XCTAssertEqual(t.segments.flatMap { $0.text.components(separatedBy: " ") }, words.map(\.text), "round \(round)")
                XCTAssertEqual(t.segments.map(\.id), Array(1...t.segments.count))
                XCTAssertTrue(t.segments.allSatisfy { s in t.speakers.contains { $0.id == s.speaker } })
                // what is missing comes between the paragraphs and takes none away
                let said = t.items([.init(at: 0, seconds: 3), .init(at: at / 2, seconds: 9), .init(at: at + 5, seconds: 1)])
                XCTAssertEqual(said.compactMap { if case .said(let s) = $0 { return s }; return nil }, t.segments)
                XCTAssertEqual(said.count, t.segments.count + 3)
            }
        }
    }

    func testWordsWithoutAVoiceAreOfAnUnknownSpeaker() {
        let turns = [SpeakerTurn(speaker: "7", start: 0, end: 3)]
        var t = MeetingTranscript(words: Self.say("Goedemorgen allemaal.", at: 0) + Self.say("Wie zei dit?", at: 60), turns: turns, alone: false)
        XCTAssertEqual(t.segments.map(\.speaker), ["S1", "S0"])
        XCTAssertEqual(t.name("S0"), L("Onbekende spreker"))
        XCTAssertEqual(t.segments[1].text, "Wie zei dit?")
        XCTAssertEqual(t.newSpeaker(), "S2")
        t.rename("S0", to: "Karel")
        XCTAssertEqual(t.name("S0"), "Karel")
        XCTAssertEqual(MeetingTranscript(words: Self.say("Hallo", at: 0), turns: [], alone: false).segments.map(\.speaker), ["S0"], "no voice found at all")
        XCTAssertEqual(MeetingTranscript(words: Self.say("Hallo", at: 0), turns: [], alone: true).segments.map(\.speaker), ["S1"], "one person was chosen")
    }

    /// A word of the recognizer that got no time is put back between its neighbours.
    func testAWordWithoutATimeIsPutBack() {
        let timed = [HeardWord(text: "De", start: 1, end: 1.2), HeardWord(text: "is", start: 3, end: 3.2), HeardWord(text: "12.000", start: 3.3, end: 4)]
        let all = FluidEars.whole("Ja De offerte is 12000 euro nu", timed, length: 10)
        XCTAssertEqual(all.map(\.text), ["Ja", "De", "offerte", "is", "12.000"], "written differently: what has a time stays")
        XCTAssertEqual(all.map(\.start), all.map(\.start).sorted())
        XCTAssertEqual(FluidEars.whole("De is 12.000 euro.", timed, length: 10).map(\.text), ["De", "is", "12.000", "euro."])
        XCTAssertEqual(FluidEars.whole("De is 12.000", timed, length: 10), timed)
        XCTAssertEqual(FluidEars.whole("een twee", [], length: 4).map(\.end), [2, 4])
    }

    func testSoundWithoutWordsIsNamedAndSilenceIsNot() throws {
        // half a second each: 20 s of talking, 30 s that differ, 10 s of talking
        let talk = [Float](repeating: 0.6, count: 40), words = Self.say((1...49).map { "w\($0)" }.joined(separator: " "), at: 0) + Self.say((1...24).map { "x\($0)" }.joined(separator: " "), at: 50)
        func found(_ between: Float) -> [MeetingTranscript.Unheard] { MeetingAudio.unheard(talk + [Float](repeating: between, count: 60) + talk.prefix(20), words: words) }
        XCTAssertEqual(found(0.55).count, 1)
        XCTAssertEqual(try XCTUnwrap(found(0.55).first).start, 20, accuracy: 0.6)
        XCTAssertEqual(try XCTUnwrap(found(0.55).first).end, 50, accuracy: 0.6)
        XCTAssertEqual(found(0.02), [], "silence")
        XCTAssertEqual(found(0.3), [], "a hum, much softer than the talking")
        // a door that slams is no talking
        var bang = [Float](repeating: 0.02, count: 60); bang[30] = 0.9
        XCTAssertEqual(MeetingAudio.unheard(talk + bang + talk.prefix(20), words: words), [])
        XCTAssertEqual(MeetingAudio.unheard([], words: words), [])
        XCTAssertEqual(MeetingAudio.unheard(talk, words: []), [])
        // real sound in a file: a tone that goes on after the words
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let url = base.appendingPathComponent("a.caf"), w = try MeetingAudioWriter(url)
        w.append(MeetingTests.tone(20))
        w.finish(url)
        let levels = MeetingAudio.levels(url)
        XCTAssertEqual(levels.count, 40)
        let missed = MeetingAudio.unheard(levels, words: Self.say("een twee drie", at: 0))
        XCTAssertEqual(missed.count, 1)
        XCTAssertEqual(try XCTUnwrap(missed.first).end, 20, accuracy: 0.1)
        var t = MeetingTranscript(words: Self.say("een twee drie", at: 0))
        t.unheard = [.init(start: 724, end: 751)]
        XCTAssertEqual(t.items().last?.note, L("Niet verstaan, \("12:04") tot \("12:31")"))
    }

    // MARK: corrections

    func testCorrectingKeepsWhatWasHeard() {
        var t = Self.example
        let heard = t.segments[1].text, r = t.revision
        t.correct(2, "Dat klopt.")
        t.correct(2, "Dat klopt niet.")
        XCTAssertEqual(t[2]?.heard, heard)
        XCTAssertEqual(t.revision, r + 2)
        t.restore(2)
        XCTAssertEqual(t[2]?.text, heard)
        XCTAssertNil(t[2]?.heard)
        t.correct(2, "   ")
        XCTAssertEqual(t[2]?.text, heard, "an empty text is no correction")
    }

    func testSpeakersAreRenamedMergedAndCorrected() {
        var t = Self.example
        t.rename("S1", to: " Anna ")
        XCTAssertEqual(t.name("S1"), "Anna")
        t.assign(3, to: "S2")
        XCTAssertEqual(t.segments.map(\.speaker), ["S1", "S2", "S2"])
        let new = t.newSpeaker()
        XCTAssertEqual(new, "S3")
        t.assign(3, to: new)
        t.merge("S2", into: "S1")
        XCTAssertEqual(t.speakers.map(\.id), ["S1", "S3"])
        XCTAssertEqual(t.segments.map(\.speaker), ["S1", "S1", "S3"])
        let before = t
        t.merge("S1", into: "S1")
        t.merge("S1", into: "S9")
        t.assign(1, to: "S9")
        XCTAssertEqual(t, before, "what does not exist changes nothing")
    }

    func testReplaceTakesWholeWordsAndKeepsTheOriginal() {
        var t = MeetingTranscript(words: Self.say("Jansen belt Jansens over jansen. Kosten $1 per stuk", at: 0), turns: [])
        XCTAssertEqual(t.count("jansen"), 2)
        XCTAssertEqual(t.replace("jansen", with: "Janssen & $1"), 2)
        XCTAssertEqual(t.segments[0].text, "Janssen & $1 belt Jansens over Janssen & $1. Kosten $1 per stuk")
        XCTAssertEqual(t.segments[0].heard, "Jansen belt Jansens over jansen. Kosten $1 per stuk")
        XCTAssertEqual(t.replace("(", with: "x"), 0)
        XCTAssertEqual(t.replace("", with: "x"), 0)
    }

    // MARK: the queue

    actor FakeEars: MeetingEars {
        var log: [String] = []
        var failTurns = false
        var silent = false
        var slow = false
        func set(failTurns: Bool = false, silent: Bool = false, slow: Bool = false) { self.failTurns = failTurns; self.silent = silent; self.slow = slow }
        func words(_ sound: URL, language: String, progress: @escaping @Sendable (Double) -> Void) async throws -> [HeardWord] {
            log.append("words " + language)
            if slow { try await Task.sleep(for: .seconds(30)) }
            progress(0.5)
            return silent ? [] : await MeetingTranscriptTests.say("Hallo daar. Dag.", at: 0)
        }
        func turns(_ sound: URL, speakers: Int?, progress: @escaping @Sendable (Double) -> Void) async throws -> [SpeakerTurn] {
            log.append("turns \(speakers.map(String.init) ?? "?")")
            if failTurns { throw MeetingSpeech.Failure(errorDescription: "kapot") }
            return [SpeakerTurn(speaker: "1", start: 0, end: 0.7), SpeakerTurn(speaker: "2", start: 0.7, end: 2)]
        }
        func rest() async { log.append("rest") }
    }

    private func recording(_ store: MeetingStore, _ title: String, seconds: Double = 6) throws -> Meeting {
        let m = Meeting(title: title, duration: seconds, language: "nl")
        try store.save(m)
        let w = try MeetingAudioWriter(store.file(m.id, MeetingStore.recordingName))
        w.append(MeetingTests.tone(seconds))
        w.finish(store.file(m.id, MeetingStore.recordingName))
        return m
    }

    func testTheQueueMakesATextAndASmallFile() async throws {
        let store = MeetingStore(root: base.appendingPathComponent("Meetings")), ears = FakeEars(), work = MeetingWork(store: store, ears: ears)
        let a = try recording(store, "A"), b = try recording(store, "B")
        store.update(b.id) { $0.people = 2 }
        work.transcribe(a.id)
        work.transcribe(b.id)
        work.transcribe(a.id)
        XCTAssertTrue(work.isBusy(b.id))
        await work.settle()
        let log = await ears.log
        XCTAssertEqual(log, ["words nl", "turns ?", "words nl", "turns 2", "rest"], "one at a time, and the models leave the memory")
        XCTAssertFalse(work.busy)
        XCTAssertEqual(store[a.id]?.stage, .transcribed)
        XCTAssertEqual(store.transcript(a.id)?.segments.count, 2)
        // the small file took the place of the recording
        let sound = try XCTUnwrap(store.audio(a.id))
        XCTAssertEqual(sound.lastPathComponent, "audio.m4a")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.file(a.id, MeetingStore.recordingName).path))
        XCTAssertEqual(try XCTUnwrap(MeetingAudio.duration(sound)), 6, accuracy: 0.2)
        for name in ["audio.m4a", "transcript.json", "words.json"] {
            let rights = try FileManager.default.attributesOfItem(atPath: store.file(a.id, name).path)[.posixPermissions] as? Int
            XCTAssertEqual(rights, 0o600, name)
        }
    }

    func testAFailedStepIsDoneAgainAndNotTheOneBefore() async throws {
        let store = MeetingStore(root: base.appendingPathComponent("Meetings")), ears = FakeEars(), work = MeetingWork(store: store, ears: ears)
        let m = try recording(store, "A")
        await ears.set(failTurns: true)
        work.transcribe(m.id)
        await work.settle()
        XCTAssertEqual(store[m.id]?.problem, "kapot")
        XCTAssertEqual(store[m.id]?.stage, .recorded)
        XCTAssertEqual(store.audio(m.id)?.lastPathComponent, MeetingStore.recordingName, "the original stays until there is a text")
        await ears.set()
        work.transcribe(m.id)
        await work.settle()
        XCTAssertNil(store[m.id]?.problem)
        let log = await ears.log
        XCTAssertEqual(log, ["words nl", "turns ?", "rest", "turns ?", "rest"])
        // another language needs other words
        store.update(m.id) { $0.language = "en" }
        work.transcribe(m.id)
        await work.settle()
        let words = await ears.log.filter { $0.hasPrefix("words") }
        XCTAssertEqual(words, ["words nl", "words en"])
    }

    func testSilenceAndStoppingAndDeleting() async throws {
        let store = MeetingStore(root: base.appendingPathComponent("Meetings")), ears = FakeEars(), work = MeetingWork(store: store, ears: ears)
        let m = try recording(store, "A", seconds: 1)
        await ears.set(silent: true)
        work.transcribe(m.id)
        await work.settle()
        XCTAssertEqual(store[m.id]?.problem, L("Er is geen spraak gevonden in deze opname."))
        try FileManager.default.removeItem(at: store.file(m.id, MeetingStore.wordsName))
        await ears.set(slow: true)
        work.transcribe(m.id)
        try await Task.sleep(for: .milliseconds(100))
        work.cancel(m.id)
        await work.settle()
        XCTAssertNil(store[m.id]?.problem, "stopped by the user is no problem")
        XCTAssertNil(store.transcript(m.id))
        // deleted while it is worked on: nothing comes back
        work.transcribe(m.id)
        try await Task.sleep(for: .milliseconds(50))
        work.cancel(m.id)
        try store.delete(m.id)
        await work.settle()
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.folder(m.id).path))
    }

    // MARK: the models

    func testTheModelsAreCheckedAndADownloadGoesOn() async throws {
        let good = Data("goed".utf8) 
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let probe = base.appendingPathComponent("probe")
        try good.write(to: probe)
        let hash = try SplashRuntime.sha256(of: probe)
        let files = ["a", "b"].map { ModelFile(local: "m/\($0)", size: 4, sha256: hash, url: "https://example.invalid/\($0)", stamp: nil) }
        let d = SpeechDownload(id: "m", name: "M", maker: "x", licence: "CC BY 4.0", page: "https://example.invalid", revision: "abc", files: files)
        let speech = MeetingSpeech(downloads: [d], folder: base.appendingPathComponent("Speech"))
        guard speech.state != .unavailable else { throw XCTSkip("no Apple chip") }
        let dir = base!
        final class Log: @unchecked Sendable { var asked: [String] = [] }
        let log = Log()
        func give(_ bad: String?) {
            speech.fetch = { url, progress in
                log.asked.append(url.lastPathComponent)
                progress(1)
                let to = dir.appendingPathComponent(UUID().uuidString)
                try Data((url.lastPathComponent == bad ? "fout" : "goed").utf8).write(to: to)
                return to
            }
        }
        func wait() async throws { while case .installing = speech.state { try await Task.sleep(for: .milliseconds(10)) } }
        give("b")
        speech.install()
        try await wait()
        guard case .failed = speech.state else { return XCTFail("\(speech.state)") }
        give(nil)
        speech.install()
        try await wait()
        XCTAssertEqual(speech.state, .installed)
        XCTAssertEqual(log.asked, ["a", "b", "b"], "what was right is not fetched again")
        XCTAssertEqual(try String(contentsOf: base.appendingPathComponent("Speech/m/.fluidaudio-revision"), encoding: .utf8), "abc")
        XCTAssertEqual(MeetingSpeech(downloads: [d], folder: base.appendingPathComponent("Speech")).state, .installed)
    }

    func testTheCatalogHasBothModels() throws {
        let all = ModelCatalog.shared.speech
        XCTAssertEqual(all.map(\.id), ["parakeet-ultra", "speaker-diarization"])
        for d in all {
            XCTAssertTrue(d.files.allSatisfy { $0.local.hasPrefix(d.id + "/") && $0.sha256.count == 64 && $0.url.contains("/resolve/") }, d.id)
        }
        XCTAssertEqual(all[1].revision.map { r in all[1].files.allSatisfy { $0.url.contains(r) } }, true)
    }

    /// MACAIMAGIC_SPEECH=<folder with the models>, MACAIMAGIC_SPEECH_SAMPLE=<a made-up recording>: the real models.
    func testRealModels() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let models = env["MACAIMAGIC_SPEECH"], let sample = env["MACAIMAGIC_SPEECH_SAMPLE"] else { throw XCTSkip("no speech models") }
        let store = MeetingStore(root: base.appendingPathComponent("Meetings"))
        let m = try await store.bringIn(URL(fileURLWithPath: sample))
        let work = MeetingWork(store: store, ears: FluidEars(folder: URL(fileURLWithPath: models)))
        let start = Date()
        store.update(m.id) { $0.language = "nl" }
        work.transcribe(m.id)
        await work.settle()
        let t = try XCTUnwrap(store.transcript(m.id), store[m.id]?.problem ?? "")
        print("SPEECH \(m.duration) s of sound in \(Date().timeIntervalSince(start)) s, \(t.speakers.count) speakers, \(t.segments.count) paragraphs")
        for s in t.segments.prefix(4) { print("SPEECH", MeetingPlayer.clock(s.start), s.speaker, s.text.prefix(110)) }
        XCTAssertFalse(t.segments.isEmpty)
        XCTAssertFalse((try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)).contains { $0.hasPrefix("fluidaudio-streaming-") })
    }
}
