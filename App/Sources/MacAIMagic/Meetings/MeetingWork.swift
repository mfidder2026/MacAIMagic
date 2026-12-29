import Foundation

/// The work after a recording, one meeting at a time. Each step leaves a file, so work that was broken off goes on where
/// it was: the words (words.json), the speakers and the paragraphs (transcript.json), then the report (report.json).
@MainActor
final class MeetingWork: ObservableObject {
    enum Step: Equatable { case words, speakers, saving, model, notes, report }
    struct Now: Equatable {
        let id: Meeting.ID
        var step: Step
        /// 0…1 within the step; nil while a model loads.
        var part: Double?
    }
    struct Heard: Codable {
        var language: String
        var words: [HeardWord]
        /// Of the others, in an online conversation.
        var others: [HeardWord]? = nil
    }

    @Published private(set) var now: Now?
    @Published private(set) var queue: [Meeting.ID] = []
    /// Goes up when a meeting's files changed here: an open page reads them again.
    @Published private(set) var finished = 0

    /// Starts the language model, or says why a conversation may not go there. Asked for only when the user wants a report.
    var writer: (@MainActor () async throws -> MeetingWriter)?
    /// Who gets a report too, and not only a text.
    private var wantsReport: Set<Meeting.ID> = []

    private let store: MeetingStore
    private let ears: MeetingEars
    private var job: Task<Void, Never>?
    private var cancelled: Set<Meeting.ID> = []

    init(store: MeetingStore, ears: MeetingEars? = nil) {
        self.store = store
        self.ears = ears ?? FluidEars(folder: MeetingSpeech.shared.folder)
    }

    var busy: Bool { now != nil || !queue.isEmpty }
    func isBusy(_ id: Meeting.ID) -> Bool { now?.id == id || queue.contains(id) }

    /// What is being done to this meeting, for the page and the list.
    func words(_ id: Meeting.ID) -> String {
        guard let now, now.id == id else { return L("Wacht op een ander gesprek") }
        switch now.step {
        case .words: return L("Spraak wordt tekst…")
        case .speakers: return L("Sprekers uit elkaar houden…")
        case .saving: return L("Geluid verkleinen…")
        case .model: return L("Taalmodel starten…")
        case .notes: return L("Het gesprek lezen…")
        case .report: return L("Verslag schrijven…")
        }
    }

    /// A text only. `again`: also the words are made anew.
    func transcribe(_ id: Meeting.ID, again: Bool = false) {
        guard !isBusy(id) else { return }
        if again { for n in [MeetingStore.wordsName, MeetingStore.transcriptName] { try? FileManager.default.removeItem(at: store.file(id, n)) } }
        wantsReport.remove(id)
        add(id)
    }

    /// What is still missing: the text, and then the report. This starts the language model.
    func process(_ id: Meeting.ID) {
        guard !isBusy(id) else { return }
        wantsReport.insert(id)
        add(id)
    }

    private func add(_ id: Meeting.ID) {
        guard let m = store[id], m.stage != .recording, store.audio(id) != nil || store.transcript(id) != nil else { return }
        store.update(id) { $0.problem = nil }
        cancelled.remove(id)
        queue.append(id)
        if job == nil { job = Task { await run() } }
    }

    func cancel(_ id: Meeting.ID) {
        queue.removeAll { $0 == id }
        guard now?.id == id else { return }
        cancelled.insert(id)
        step?.cancel()
    }

    /// The tests wait for the queue.
    func settle() async { await job?.value }

    private var step: Task<Void, Error>?

    private func run() async {
        while let id = queue.first {
            queue.removeFirst()
            now = Now(id: id, step: .words, part: nil)
            let started = Date()
            let task = Task { try await self.make(id) }
            step = task
            do {
                try await task.value
                AppLog.info("gesprekken", "\(id) processed in \(Int(Date().timeIntervalSince(started))) s")
            } catch {
                if !(error is CancellationError), !cancelled.contains(id) {
                    store.update(id) { $0.problem = error.localizedDescription }
                    AppLog.error("gesprekken", "\(id): failed at \(now.map { "\($0.step)" } ?? "?")")
                }
            }
            step = nil
            cancelled.remove(id)
            now = nil
            store.dropOldSound(days: Settings.shared.meetingsKeepSound, except: isBusy)
            finished += 1
        }
        // the memory is for the language model, not for a model that is done
        await ears.rest()
        job = nil
        if !queue.isEmpty { job = Task { await run() } }
    }

    private func tell(_ id: Meeting.ID, _ step: Step) -> @Sendable (Double) -> Void {
        { part in Task { @MainActor [weak self] in if self?.now?.id == id, self?.now?.step == step { self?.now?.part = part } } }
    }

    private func make(_ id: Meeting.ID) async throws {
        let wanted = wantsReport.contains(id)
        if !wanted || store.transcript(id) == nil { try await listen(id) }
        guard wanted, let m = store[id], let t = store.transcript(id) else { return }
        // the speech models make room for the language model
        await ears.rest()
        now = Now(id: id, step: .model)
        guard let writer else { throw MeetingSpeech.Failure(errorDescription: L("Download eerst een model onder Modellen.")) }
        let model = try await writer()
        try Task.checkCancellation()
        now = Now(id: id, step: .report)
        let store = store
        let reporter = MeetingReporter(writer: model) { part, of in
            Task { @MainActor [weak self] in
                if self?.now?.id == id { self?.now = Now(id: id, step: part < of ? .notes : .report, part: Double(part) / Double(max(of, 1))) }
            }
        }
        var report = try await reporter.write(m, t, saved: store.read(MeetingReporter.Notes.self, id, MeetingStore.notesName)) { notes in
            try await MainActor.run { try store.write(notes, id, MeetingStore.notesName) }
        }
        try Task.checkCancellation()
        if let old = store.report(id) { report = report.keeping(old) }
        // a name given to a speaker meanwhile
        if let now = store.transcript(id) {
            for s in t.speakers where now.speakers.contains(where: { $0.id == s.id }) { report.rename(t.name(s.id), to: now.name(s.id)) }
        }
        try store.write(report, id, MeetingStore.reportName)
        try? FileManager.default.removeItem(at: store.file(id, MeetingStore.notesName))
        store.update(id) {
            $0.stage = .reported
            $0.problem = nil
            // a title the app made up from the date gives way to what it was about
            if $0.title == MeetingStore.title($0.date), !report.title.isEmpty { $0.title = report.title }
        }
    }

    private func listen(_ id: Meeting.ID) async throws {
        guard let m = store[id], let sound = store.audio(id) else { return }
        let language = m.language ?? AppLanguage.current.rawValue, second = store.others(id), show = tell(id, .words)
        var heard = store.read(Heard.self, id, MeetingStore.wordsName)
        if heard?.language != language {
            heard = Heard(language: language, words: try await ears.words(sound, language: language) { show(second == nil ? $0 : $0 / 2) })
            try Task.checkCancellation()
            try store.write(heard, id, MeetingStore.wordsName)
        }
        if let second, heard?.others == nil {
            heard?.others = try await ears.words(second, language: language) { show(0.5 + $0 / 2) }
            try Task.checkCancellation()
            try store.write(heard, id, MeetingStore.wordsName)
        }
        let words = heard?.words ?? [], theirs = second == nil ? [] : heard?.others ?? []
        guard !words.isEmpty || !theirs.isEmpty else { throw MeetingSpeech.Failure(errorDescription: L("Er is geen spraak gevonden in deze opname.")) }
        now = Now(id: id, step: .speakers)
        var text: MeetingTranscript
        if let second {
            let turns = m.people == 1 || theirs.isEmpty ? [] : try await ears.turns(second, speakers: m.people, progress: tell(id, .speakers))
            try Task.checkCancellation()
            let mine = MeetingEcho.own(words, theirs)
            let near = m.crowd == true && !mine.isEmpty ? try await ears.turns(sound, speakers: nil, progress: tell(id, .speakers)) : nil
            text = MeetingTranscript(mine: mine, near: near, theirs: theirs, turns: turns, language: language, alone: m.people == 1)
        } else {
            let turns = m.people == 1 ? [] : try await ears.turns(sound, speakers: m.people, progress: tell(id, .speakers))
            text = MeetingTranscript(words: words, turns: turns, language: language, alone: m.people == 1)
        }
        try Task.checkCancellation()
        let missed = await Task.detached {
            // on one track only when the other says nothing there either: what the others play is no speech missed, and
            // loudspeakers make the microphone hear it
            let all = (words + theirs).sorted { $0.start < $1.start }
            return MeetingAudio.unheard(MeetingAudio.both(MeetingAudio.levels(sound), second.map { MeetingAudio.levels($0) } ?? []), words: all)
        }.value
        text.unheard = missed.isEmpty ? nil : missed
        try store.write(text, id, MeetingStore.transcriptName)
        store.update(id) { $0.stage = store.report(id) == nil ? .transcribed : .reported; $0.problem = nil }
        now = Now(id: id, step: .saving)
        await store.keepSmall(id)
    }
}
