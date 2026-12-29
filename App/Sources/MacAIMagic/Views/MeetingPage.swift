import Combine
import SwiftUI

/// The text of one open recording: read once, saved with every change.
@MainActor
final class MeetingDoc: ObservableObject {
    @Published private(set) var transcript: MeetingTranscript?
    @Published private(set) var report: MeetingReport?
    @Published var problem: String?
    /// The text goes to this paragraph.
    let jump = PassthroughSubject<Int, Never>()
    let jumpInReport = PassthroughSubject<String, Never>()
    /// The day of the recording: "vrijdag" is counted from it.
    let date: Date
    let id: Meeting.ID
    /// Questions about it and the answers, as long as the page is open.
    @Published private(set) var answers: [MeetingQuestion] = []
    @Published private(set) var asking = false
    @Published var askProblem: String?
    private var question: Task<Void, Never>?

    func ask(_ q: String, _ m: Meeting, writer: (@MainActor () async throws -> MeetingWriter)?) {
        guard !asking, let t = transcript, let writer else { return }
        asking = true
        askProblem = nil
        question = Task {
            do { answers.append(try await MeetingQuestion.ask(q, m, t, report, writer: try await writer())) }
            catch { if !Task.isCancelled { askProblem = error.localizedDescription } }
            asking = false
        }
    }
    func stopAsking() { question?.cancel() }
    func settle() async { await question?.value }
    private let store: MeetingStore

    init(_ id: Meeting.ID, _ store: MeetingStore) {
        self.id = id
        self.store = store
        date = store[id]?.date ?? Date()
        load()
    }

    func load() {
        transcript = store.transcript(id)
        report = store.report(id)
    }

    /// A change in the report by the user.
    func edit(_ how: (inout MeetingReport) -> Void) {
        guard var r = report else { return }
        how(&r)
        guard r != report else { return }
        r.revision += 1
        do {
            try store.write(r, id, MeetingStore.reportName)
            report = r
        } catch { problem = L("De wijziging is niet bewaard: \(error.localizedDescription)") }
    }

    /// A speaker's name goes into the report too, which is no reason to make it again.
    func rename(_ speaker: String, to name: String) {
        guard let before = transcript else { return }
        change { $0.rename(speaker, to: name) }
        guard let after = transcript, after.revision != before.revision else { return }
        edit { r in
            r.rename(before.name(speaker), to: after.name(speaker))
            if r.transcript == before.revision { r.transcript = after.revision }
        }
    }

    func change(_ how: (inout MeetingTranscript) -> Void) {
        guard var t = transcript else { return }
        how(&t)
        guard t != transcript else { return }
        do {
            try store.write(t, id, MeetingStore.transcriptName)
            transcript = t
        } catch { problem = L("De wijziging is niet bewaard: \(error.localizedDescription)") }
    }
}

/// One recording: the sound at the top, the text below it, and who and where at the right.
struct MeetingPage: View {
    enum Tab { case report, text, ask }
    let meeting: Meeting
    let store: MeetingStore
    var back: () -> Void
    var delete: () -> Void
    @EnvironmentObject var work: MeetingWork
    @StateObject private var doc: MeetingDoc
    // not observed here: the time changes five times a second, and only the parts that show it draw themselves again
    @State private var player = MeetingPlayer()
    @State private var title = ""
    @State private var again = false
    @State private var tab: Tab
    @State private var exporting = false
    /// The paragraph a search led to.
    private let goTo: Int?
    @EnvironmentObject var app: AppState

    init(meeting: Meeting, store: MeetingStore, tab: Tab = .report, goTo: Int? = nil, back: @escaping () -> Void, delete: @escaping () -> Void) {
        self.meeting = meeting
        self.store = store
        self.back = back
        self.delete = delete
        self.goTo = goTo
        _tab = State(initialValue: goTo == nil ? tab : .text)
        _doc = StateObject(wrappedValue: MeetingDoc(meeting.id, store))
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                top
                if store.audio(meeting.id) != nil { GlassCard { PlayerBar(player: player, meeting: meeting) } }
                else if let gone = meeting.soundGone {
                    Label(L("Het geluid is op \(gone.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: Voice.locale))) gewist, na de bewaartijd die je koos."), systemImage: "speaker.slash")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 28).padding(.top, 18).padding(.bottom, 12)
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    if doc.transcript != nil {
                        Picker("", selection: $tab) {
                            Text(L("Verslag")).tag(Tab.report)
                            Text(L("Transcript")).tag(Tab.text)
                            Text(L("Vraag")).tag(Tab.ask)
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                    if let t = doc.transcript, tab == .text {
                        TranscriptView(transcript: t, gaps: meeting.gaps, player: player, doc: doc)
                    } else if let t = doc.transcript, tab == .ask {
                        MeetingAskView(meeting: meeting, transcript: t, player: player, doc: doc)
                    } else if let r = doc.report, !work.isBusy(meeting.id) {
                        ReportView(report: r, meeting: meeting, player: player, doc: doc)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 18) {
                                MeetingStart(meeting: meeting, hasText: doc.transcript != nil)
                                if let t = doc.transcript, !work.isBusy(meeting.id) { FullTranscript(transcript: t, gaps: meeting.gaps, player: player) }
                            }
                            .padding(.bottom, 24)
                        }
                    }
                }
                ScrollView { MeetingSide(meeting: meeting, player: player, doc: doc, showText: tab == .text).padding(.bottom, 24) }.frame(width: 250)
            }
            .padding(.horizontal, 28)
        }
        .frame(maxWidth: 1240)
        .frame(maxWidth: .infinity)
        .onAppear { title = meeting.title; player.open(store.audio(meeting.id), with: store.others(meeting.id)) }
        .task {
            guard let goTo else { return }
            // the list has to be there first
            try? await Task.sleep(for: .milliseconds(300))
            if let s = doc.transcript?[goTo] { player.seek(s.start) }
            doc.jump.send(goTo)
        }
        .onDisappear { doc.stopAsking(); store.rename(meeting.id, to: title); player.close() }
        .onChange(of: meeting.soundGone) { player.open(store.audio(meeting.id), with: store.others(meeting.id)) }
        .onChange(of: work.finished) { doc.load(); player.open(store.audio(meeting.id), with: store.others(meeting.id)) }
        .confirmationDialog(L("Opnieuw een transcript maken?"), isPresented: $again) {
            Button(L("Opnieuw maken"), role: .destructive) { work.transcribe(meeting.id, again: true) }
            Button(L("Annuleer"), role: .cancel) {}
        } message: { Text(L("De tekst wordt opnieuw gemaakt. Je verbeteringen en de namen van de sprekers gaan verloren.")) }
    }

    private var top: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button(action: back) { Label(L("Alle opnames"), systemImage: "chevron.left") }.buttonStyle(.borderless)
                Spacer()
                if let r = doc.report, !work.isBusy(meeting.id) {
                    Button { work.process(meeting.id) } label: { Label(L("Verwerk"), systemImage: "sparkles") }
                        .help(L("Maakt het verslag opnieuw met \(app.selectedModel?.name ?? L("het taalmodel")); wat je zelf aanpaste, blijft staan"))
                        .tint(r.transcript == doc.transcript?.revision ? nil : Theme.amber)
                }
                if exporting { ProgressView().controlSize(.small) }
                Menu {
                    ForEach(MeetingExport.Format.allCases.filter { $0.fits(report: doc.report != nil, transcript: doc.transcript != nil, sound: store.audio(meeting.id) != nil) }) { f in
                        Button(f.name) { export(f) }
                    }
                } label: { Image(systemName: "square.and.arrow.up") }
                    .menuStyle(.borderlessButton).fixedSize().disabled(exporting).help(L("Exporteer"))
                Menu {
                    if doc.transcript != nil {
                        Picker(L("Soort gesprek"), selection: MeetingStart.kind(meeting, store)) { MeetingStart.kindChoices }
                        Picker(hasOthers ? L("Aantal anderen") : L("Aantal sprekers"), selection: people) { MeetingStart.peopleChoices }
                        if hasOthers { Toggle(L("Meer mensen aan deze kant"), isOn: MeetingStart.crowd(meeting, store)) }
                        Button(L("Opnieuw een transcript maken…")) { again = true }.disabled(work.isBusy(meeting.id) || store.audio(meeting.id) == nil)
                        Divider()
                    }
                    Button(L("Verwijderen"), role: .destructive, action: delete)
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize().help(L("Meer"))
            }
            TextField(L("Titel"), text: $title).textFieldStyle(.plain).font(.system(size: 26, weight: .bold, design: .rounded))
                .onSubmit { store.rename(meeting.id, to: title) }
            Text(facts).font(.callout).foregroundStyle(.secondary)
            if doc.report != nil, let why = meeting.problem { Label(why, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Theme.amber) }
            if let why = doc.problem { Text(why).font(.callout).foregroundStyle(Theme.pink) }
        }
    }

    private func export(_ f: MeetingExport.Format) {
        let sound = store.audio(meeting.id), others = store.others(meeting.id), kept = sound?.pathExtension ?? "m4a"
        guard let url = MeetingExport.place(title.isEmpty ? meeting.title : title, f == .sound && kept != "caf" ? kept : f.ending) else { return }
        exporting = true
        var m = meeting
        if !title.isEmpty { m.title = title }
        Task {
            do { try await MeetingExport.write(f, m, report: doc.report, transcript: doc.transcript, sound: sound, others: others, to: url); doc.problem = nil }
            catch { doc.problem = error.localizedDescription }
            exporting = false
        }
    }

    private var hasOthers: Bool { store.others(meeting.id) != nil }

    private var people: Binding<Int> {
        Binding(get: { meeting.people ?? 0 }, set: { n in store.update(meeting.id) { $0.people = n == 0 ? nil : n } })
    }

    private var facts: String {
        var o = [meeting.date.formatted(date: .complete, time: .shortened), MeetingPlayer.clock(meeting.duration)]
        if let mic = meeting.microphone { o.append(mic) }
        if meeting.online == true {
            o.append(hasOthers ? L("geluid van \(meeting.app ?? L("alle apps"))") : L("alleen je microfoon: van de anderen kwam geen geluid binnen"))
        }
        if meeting.informed == true { o.append(L("deelnemers geïnformeerd")) }
        return o.joined(separator: " · ")
    }
}

/// A recording without a text yet: what is needed for it, and the button.
struct MeetingStart: View {
    let meeting: Meeting
    /// There is a text already: only the report is missing.
    var hasText = false
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: MeetingStore
    @EnvironmentObject var work: MeetingWork
    @ObservedObject private var speech = MeetingSpeech.shared

    @ViewBuilder static var peopleChoices: some View {
        Text(L("Automatisch")).tag(0)
        ForEach(1..<11, id: \.self) { Text("\($0)").tag($0) }
    }

    @ViewBuilder static var kindChoices: some View {
        Text(L("Automatisch")).tag(MeetingReport.Kind?.none)
        ForEach(MeetingReport.Kind.allCases, id: \.self) { Text($0.name).tag(MeetingReport.Kind?.some($0)) }
    }

    static func crowd(_ m: Meeting, _ store: MeetingStore) -> Binding<Bool> {
        Binding(get: { m.crowd == true }, set: { on in store.update(m.id) { $0.crowd = on ? true : nil } })
    }

    static func kind(_ m: Meeting, _ store: MeetingStore) -> Binding<MeetingReport.Kind?> {
        Binding(get: { m.kind }, set: { v in store.update(m.id) { $0.kind = v } })
    }

    @State private var terms = ""

    /// Which model writes, and that it is started: nothing starts before the click.
    private var modelLine: String {
        guard app.canStart || app.engine.state.isRunning, let m = app.selectedModel else { return L("Voor het verslag is een taalmodel nodig: download er een onder Modellen.") }
        return app.engine.state.isRunning ? L("Het verslag schrijft \(m.name), dat al draait.") : L("Het verslag schrijft \(m.name). Dat model wordt daarvoor gestart.")
    }

    var body: some View {
        GlassCard(title: hasText ? L("Verslag") : L("Transcript en verslag"), icon: "text.quote") {
            if work.isBusy(meeting.id) {
                HStack(spacing: 12) {
                    if let part = work.now?.id == meeting.id ? work.now?.part : nil { ProgressView(value: part).frame(maxWidth: 260) }
                    else { ProgressView().controlSize(.small) }
                    Text(work.words(meeting.id)).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("Stop")) { work.cancel(meeting.id) }
                }
            } else {
                if let why = meeting.problem { Label(why, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.amber) }
                if hasText {
                    Text(L("Van de tekst komt een verslag met hoofdstukken, besluiten, acties en open vragen. Dat gebeurt op deze Mac."))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    choices
                } else {
                    Text(L("De spraak wordt tekst met tijden en sprekers. Dat gebeurt op deze Mac; er gaat niets naar internet."))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if speech.state == .installed { choices } else { SpeechModelsRow() }
                }
            }
        }
        .onAppear { terms = meeting.terms ?? "" }
        .onDisappear(perform: keepTerms)
    }

    private func keepTerms() { if terms != meeting.terms ?? "" { store.update(meeting.id) { $0.terms = terms.isEmpty ? nil : terms } } }

    @ViewBuilder private var choices: some View {
        HStack(spacing: 18) {
            if !hasText {
                Picker(L("Taal"), selection: Binding(get: { meeting.language ?? AppLanguage.current.rawValue },
                                                     set: { v in store.update(meeting.id) { $0.language = v } })) {
                    ForEach(FluidEars.languages, id: \.self) { Text(Self.name($0)).tag($0) }
                }
                .fixedSize()
                Picker(store.others(meeting.id) != nil ? L("Aantal anderen") : L("Aantal sprekers"), selection: Binding(get: { meeting.people ?? 0 },
                                                                set: { n in store.update(meeting.id) { $0.people = n == 0 ? nil : n } })) { Self.peopleChoices }
                    .fixedSize().help(L("Weet je hoeveel mensen er praten, kies het dan: dat houdt ze beter uit elkaar."))
            }
            Picker(L("Soort gesprek"), selection: Self.kind(meeting, store)) { Self.kindChoices }.fixedSize()
        }
        if !hasText, store.others(meeting.id) != nil {
            Toggle(L("Meer mensen aan deze kant"), isOn: Self.crowd(meeting, store)).toggleStyle(.checkbox)
                .help(L("Uit: wat de microfoon hoorde, ben jij (\"Ik\"). Aan: ook aan jouw kant worden de stemmen uit elkaar gehouden."))
        }
        TextField(L("Namen en vaktermen, bijvoorbeeld: Jansen, Zwolle, stellingen"), text: $terms).textFieldStyle(.roundedBorder).onSubmit(keepTerms)
            .help(L("Zo schrijft het verslag namen goed die de app verkeerd verstond."))
        HStack(spacing: 12) {
            Button { keepTerms(); work.process(meeting.id) } label: { Label(L("Verwerk"), systemImage: "sparkles") }
                .buttonStyle(MainButton()).disabled(!(app.canStart || app.engine.state.isRunning))
            if !hasText { Button { keepTerms(); work.transcribe(meeting.id) } label: { Label(L("Alleen transcript"), systemImage: "text.badge.plus") } }
        }
        Text(modelLine).font(.caption).foregroundStyle(.secondary)
    }

    static func name(_ code: String) -> String { Voice.locale.localizedString(forLanguageCode: code)?.localizedCapitalized ?? code }
}

/// The download of the speech models, with what they are and under which licence.
struct SpeechModelsRow: View {
    @ObservedObject var speech = MeetingSpeech.shared
    @State private var removing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("Spraakmodellen")).fontWeight(.medium)
                Spacer()
                switch speech.state {
                case .installed: Button(L("Verwijder"), role: .destructive) { removing = true }
                case .installing(let part):
                    ProgressView(value: part).frame(width: 110)
                    Text("\(Int(part * 100))%").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    Button(L("Stop")) { speech.cancel() }
                case .unavailable: EmptyView()
                default: Button(L("Download \((speech.size + 500_000) / 1_000_000) MB")) { speech.install() }.buttonStyle(MainButton())
                }
            }
            if speech.state == .unavailable {
                Text(L("Deze Mac kan de spraakmodellen niet draaien.")).foregroundStyle(Theme.amber)
            }
            Text(L("Eén keer nodig. Ze draaien op de Neural Engine van deze Mac; je opnames gaan nergens heen.")).font(.caption).foregroundStyle(.secondary)
            ForEach(speech.downloads, id: \.id) { d in
                if let page = URL(string: d.page) {
                    HStack(spacing: 4) {
                        Text("\(d.name) · \(d.maker) · \(d.licence)")
                        Link(L("bron"), destination: page)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            if case .failed(let why) = speech.state { Text(why).font(.caption).foregroundStyle(Theme.amber) }
        }
        .confirmationDialog(L("De spraakmodellen verwijderen?"), isPresented: $removing) {
            Button(L("Verwijder"), role: .destructive) { speech.remove() }
        } message: { Text(L("Je opnames en teksten blijven. Voor een nieuw transcript download je ze opnieuw.")) }
    }
}

/// Everybody's own colour, in the text and at the right.
enum SpeakerLook {
    static let colors = [Theme.cyan, Theme.amber, Theme.mint, Theme.pink, Theme.violet, Color(red: 0.55, green: 0.75, blue: 1), .orange, .teal]
    static func color(_ id: String, _ t: MeetingTranscript) -> Color {
        colors[(t.speakers.firstIndex { $0.id == id } ?? 0) % colors.count]
    }
}

struct TranscriptView: View {
    let transcript: MeetingTranscript
    var gaps: [Meeting.Gap] = []
    let player: MeetingPlayer
    let doc: MeetingDoc
    @State private var current: Int?
    @State private var follow = true
    @State private var editing: Int?
    @State private var draft = ""
    @State private var searching = false
    @State private var find = ""
    @State private var replacement = ""
    @State private var replaced: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            tools
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(transcript.items(gaps)) { i in
                            if case .said(let s) = i { row(s).id(s.id) } else { UnheardRow(item: i, player: player) }
                        }
                    }
                        .padding(.bottom, 24)
                }
                .onReceive(player.$time) { t in
                    let now = player.playing || t > 0 ? transcript.segment(at: t)?.id : nil
                    if now != current { current = now }
                }
                .onChange(of: current) { _, id in
                    if follow, editing == nil, player.playing, let id { withAnimation { scroll.scrollTo(id, anchor: .center) } }
                }
                .onReceive(doc.jump) { id in withAnimation { scroll.scrollTo(id, anchor: .top) } }
            }
        }
    }

    private var tools: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Text(L("Transcript")).font(.headline)
                Spacer()
                Toggle(L("Volg het geluid"), isOn: $follow).toggleStyle(.checkbox).font(.callout)
                Button { searching.toggle(); if !searching { find = "" } } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(.borderless).help(L("Zoek en vervang in deze tekst"))
            }
            if searching {
                HStack(spacing: 8) {
                    TextField(L("Zoek een woord"), text: $find).textFieldStyle(.roundedBorder).onChange(of: find) { replaced = nil }
                    TextField(L("Vervang door"), text: $replacement).textFieldStyle(.roundedBorder)
                    let n = transcript.count(find)
                    Button(L("Vervang alles")) {
                        doc.change { replaced = $0.replace(find, with: replacement) }
                    }
                    .disabled(n == 0 || replacement.trimmingCharacters(in: .whitespaces).isEmpty)
                    Text(replaced.map { L("\($0) vervangen") } ?? (find.isEmpty ? "" : L("\(n) gevonden"))).font(.caption).foregroundStyle(.secondary)
                        .frame(minWidth: 80, alignment: .leading)
                }
            }
        }
    }

    private func row(_ s: MeetingTranscript.Segment) -> some View {
        let color = SpeakerLook.color(s.speaker, transcript)
        return HStack(alignment: .top, spacing: 12) {
            Button(MeetingPlayer.clock(s.start)) { player.play(from: s.start) }
                .buttonStyle(.link).font(.callout.monospacedDigit()).frame(width: 58, alignment: .trailing).help(L("Luister vanaf hier"))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Menu {
                        ForEach(transcript.speakers) { p in Button(transcript.name(p.id)) { doc.change { $0.assign(s.id, to: p.id) } } }
                        Divider()
                        Button(L("Nieuwe spreker")) { doc.change { let new = $0.newSpeaker(); $0.assign(s.id, to: new) } }
                    } label: { Text(transcript.name(s.speaker)).font(.callout.weight(.semibold)) }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(color).foregroundStyle(color)
                        .help(L("Iemand anders zei dit"))
                    if s.heard != nil {
                        Button { doc.change { $0.restore(s.id) } } label: { Label(L("aangepast"), systemImage: "arrow.uturn.backward") }
                            .buttonStyle(.borderless).font(.caption).foregroundStyle(.secondary).help(L("Zet terug wat er gehoord was: \(s.heard ?? "")"))
                    }
                    Spacer()
                    if editing != s.id {
                        Button { draft = s.text; editing = s.id } label: { Image(systemName: "pencil") }
                            .buttonStyle(.borderless).foregroundStyle(.secondary).help(L("Verbeter deze tekst"))
                    }
                }
                if editing == s.id {
                    TextField("", text: $draft, axis: .vertical).textFieldStyle(.roundedBorder).labelsHidden()
                        .onSubmit { save(s.id) }.onExitCommand { editing = nil }
                    HStack {
                        Button(L("Bewaar")) { save(s.id) }.buttonStyle(MainButton())
                        Button(L("Annuleer")) { editing = nil }
                    }
                    .controlSize(.small)
                } else {
                    Text(shown(s.text)).textSelection(.enabled).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(10)
        .background(current == s.id ? color.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 10))
    }

    private func save(_ id: Int) {
        doc.change { $0.correct(id, draft) }
        editing = nil
    }

    /// The text with what is searched for marked.
    private func shown(_ text: String) -> AttributedString {
        var out = AttributedString(text)
        guard searching, let p = MeetingTranscript.pattern(find) else { return out }
        for m in p.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            if let r = Range(m.range, in: text), let a = Range(r, in: out) { out[a].backgroundColor = Theme.amber.opacity(0.45) }
        }
        return out
    }
}

/// At the right: who took part, and the places to go to.
struct MeetingSide: View {
    let meeting: Meeting
    let player: MeetingPlayer
    @ObservedObject var doc: MeetingDoc
    var showText = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let r = doc.report {
                GlassCard(title: L("Inhoud"), icon: "list.bullet.indent") {
                    if !showText {
                        place(L("Afbeelding"), "picture")
                        place(L("Inleiding"), "intro")
                    }
                    ForEach(r.chapters) { c in
                        Button { if showText { go(c.start) } else { doc.jumpInReport.send(c.id.uuidString) } } label: {
                            HStack(alignment: .firstTextBaseline) {
                                Text(c.title).multilineTextAlignment(.leading)
                                Spacer(minLength: 4)
                                Text(MeetingPlayer.clock(c.start)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if !showText {
                        if !r.decisions.isEmpty { place(L("Besluiten"), "decisions") }
                        place(L("Acties"), "actions")
                        if !r.openQuestions.isEmpty { place(L("Open vragen"), "questions") }
                        if doc.transcript != nil { place(L("Volledig transcript"), "transcript") }
                    }
                }
            }
            if let t = doc.transcript {
                GlassCard(title: L("Sprekers"), icon: "person.2") {
                    ForEach(t.talking, id: \.speaker.id) { SpeakerRow(speaker: $0.speaker, seconds: $0.seconds, transcript: t, doc: doc) }
                }
            }
            if !meeting.marks.isEmpty || !meeting.gaps.isEmpty {
                GlassCard(title: L("Gemarkeerd"), icon: "bookmark") {
                    ForEach(meeting.marks, id: \.self) { m in
                        Button { go(m) } label: { Label(MeetingPlayer.clock(m), systemImage: "bookmark.fill") }.buttonStyle(.link)
                    }
                    ForEach(meeting.gaps, id: \.self) { g in
                        Label(g.words, systemImage: "waveform.slash")
                            .font(.caption).foregroundStyle(Theme.amber)
                    }
                }
            }
        }
    }

    private func place(_ title: String, _ id: String) -> some View {
        Button { doc.jumpInReport.send(id) } label: { Text(title).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }.buttonStyle(.plain)
    }

    private func go(_ time: Double) {
        player.play(from: time)
        if let s = doc.transcript?.segment(at: time) { doc.jump.send(s.id) }
    }
}

private struct SpeakerRow: View {
    let speaker: MeetingTranscript.Speaker
    let seconds: Double
    let transcript: MeetingTranscript
    let doc: MeetingDoc
    @State private var name = ""
    @FocusState private var typing: Bool

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(SpeakerLook.color(speaker.id, transcript)).frame(width: 9, height: 9)
            TextField(transcript.name(speaker.id), text: $name).textFieldStyle(.plain).focused($typing)
                .onSubmit(save).help(L("Typ de naam van deze spreker"))
            Text(MeetingPlayer.clock(seconds)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            if transcript.speakers.count > 1 {
                Menu {
                    ForEach(transcript.speakers.filter { $0.id != speaker.id }) { other in
                        Button(L("Is dezelfde als \(transcript.name(other.id))")) { doc.change { $0.merge(speaker.id, into: other.id) } }
                    }
                } label: { Image(systemName: "arrow.triangle.merge") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(L("Samenvoegen met een andere spreker"))
            }
        }
        .onAppear { name = speaker.name ?? "" }
        .onChange(of: speaker.name) { _, new in name = new ?? "" }
        .onChange(of: typing) { _, now in if !now { save() } }
    }

    private func save() { doc.rename(speaker.id, to: name) }
}
