import Combine
import SwiftUI

/// The text of one open recording: read once, saved with every change.
@MainActor
final class MeetingDoc: ObservableObject {
    @Published private(set) var transcript: MeetingTranscript?
    @Published var problem: String?
    /// The text goes to this paragraph.
    let jump = PassthroughSubject<Int, Never>()
    let id: Meeting.ID
    private let store: MeetingStore

    init(_ id: Meeting.ID, _ store: MeetingStore) {
        self.id = id
        self.store = store
        load()
    }

    func load() { transcript = store.transcript(id) }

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

    init(meeting: Meeting, store: MeetingStore, back: @escaping () -> Void, delete: @escaping () -> Void) {
        self.meeting = meeting
        self.store = store
        self.back = back
        self.delete = delete
        _doc = StateObject(wrappedValue: MeetingDoc(meeting.id, store))
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                top
                GlassCard { PlayerBar(player: player, meeting: meeting) }
            }
            .padding(.horizontal, 28).padding(.top, 18).padding(.bottom, 12)
            HStack(alignment: .top, spacing: 18) {
                if let t = doc.transcript, !work.isBusy(meeting.id) {
                    TranscriptView(transcript: t, player: player, doc: doc)
                } else {
                    ScrollView { MeetingStart(meeting: meeting).padding(.bottom, 24) }
                }
                ScrollView { MeetingSide(meeting: meeting, player: player, doc: doc).padding(.bottom, 24) }.frame(width: 250)
            }
            .padding(.horizontal, 28)
        }
        .frame(maxWidth: 1240)
        .frame(maxWidth: .infinity)
        .onAppear { title = meeting.title; player.open(store.audio(meeting.id)) }
        .onDisappear { store.rename(meeting.id, to: title); player.close() }
        .onChange(of: work.finished) { doc.load(); player.open(store.audio(meeting.id)) }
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
                Menu {
                    if doc.transcript != nil {
                        Picker(L("Aantal sprekers"), selection: people) { MeetingStart.peopleChoices }
                        Button(L("Opnieuw een transcript maken…")) { again = true }.disabled(work.isBusy(meeting.id))
                        Divider()
                    }
                    Button(L("Verwijderen"), role: .destructive, action: delete)
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize().help(L("Meer"))
            }
            TextField(L("Titel"), text: $title).textFieldStyle(.plain).font(.system(size: 26, weight: .bold, design: .rounded))
                .onSubmit { store.rename(meeting.id, to: title) }
            Text(facts).font(.callout).foregroundStyle(.secondary)
            if let why = doc.problem { Text(why).font(.callout).foregroundStyle(Theme.pink) }
        }
    }

    private var people: Binding<Int> {
        Binding(get: { meeting.people ?? 0 }, set: { n in store.update(meeting.id) { $0.people = n == 0 ? nil : n } })
    }

    private var facts: String {
        var o = [meeting.date.formatted(date: .complete, time: .shortened), MeetingPlayer.clock(meeting.duration)]
        if let mic = meeting.microphone { o.append(mic) }
        if meeting.informed == true { o.append(L("deelnemers geïnformeerd")) }
        return o.joined(separator: " · ")
    }
}

/// A recording without a text yet: what is needed for it, and the button.
struct MeetingStart: View {
    let meeting: Meeting
    @EnvironmentObject var store: MeetingStore
    @EnvironmentObject var work: MeetingWork
    @ObservedObject private var speech = MeetingSpeech.shared

    @ViewBuilder static var peopleChoices: some View {
        Text(L("Automatisch")).tag(0)
        ForEach(1..<11, id: \.self) { Text("\($0)").tag($0) }
    }

    var body: some View {
        GlassCard(title: L("Transcript"), icon: "text.quote") {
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
                Text(L("De spraak wordt tekst met tijden en sprekers. Dat gebeurt op deze Mac; er gaat niets naar internet."))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if speech.state == .installed {
                    HStack(spacing: 18) {
                        Picker(L("Taal"), selection: Binding(get: { meeting.language ?? AppLanguage.current.rawValue },
                                                             set: { v in store.update(meeting.id) { $0.language = v } })) {
                            ForEach(FluidEars.languages, id: \.self) { Text(Self.name($0)).tag($0) }
                        }
                        .fixedSize()
                        Picker(L("Aantal sprekers"), selection: Binding(get: { meeting.people ?? 0 },
                                                                        set: { n in store.update(meeting.id) { $0.people = n == 0 ? nil : n } })) { Self.peopleChoices }
                            .fixedSize().help(L("Weet je hoeveel mensen er praten, kies het dan: dat houdt ze beter uit elkaar."))
                    }
                    Button { work.transcribe(meeting.id) } label: { Label(L("Maak transcript"), systemImage: "text.badge.plus") }
                        .buttonStyle(.borderedProminent)
                } else {
                    SpeechModelsRow()
                }
            }
        }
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
                default: Button(L("Download \((speech.size + 500_000) / 1_000_000) MB")) { speech.install() }.buttonStyle(.borderedProminent)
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
                    LazyVStack(alignment: .leading, spacing: 4) { ForEach(transcript.segments) { row($0).id($0.id) } }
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
                        Button(L("Bewaar")) { save(s.id) }.buttonStyle(.borderedProminent)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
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
                        Label(L("Op \(MeetingPlayer.clock(g.at)) ontbreekt \(MeetingPlayer.clock(g.seconds)): de Mac sliep of de microfoon was weg."), systemImage: "waveform.slash")
                            .font(.caption).foregroundStyle(Theme.amber)
                    }
                }
            }
        }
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

    private func save() { doc.change { $0.rename(speaker.id, to: name) } }
}
