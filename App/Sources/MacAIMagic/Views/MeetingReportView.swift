import SwiftUI

/// The report of a conversation. Everything can be changed in place; the times go to the sound.
struct ReportView: View {
    let report: MeetingReport
    let meeting: Meeting
    let player: MeetingPlayer
    @ObservedObject var doc: MeetingDoc

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // the picture first, before anything of the report
                    InfographicCard(report: report, meeting: meeting, transcript: doc.transcript).id("picture")
                    if let t = doc.transcript, t.revision != report.transcript {
                        Label(L("De tekst is na dit verslag veranderd. Klik op Verwerk om het verslag bij te werken; wat je zelf aanpaste, blijft staan."), systemImage: "arrow.triangle.2.circlepath")
                            .font(.callout).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
                    }
                    intro.id("intro")
                    ForEach(report.chapters) { c in chapter(c).id(c.id.uuidString) }
                    points(L("Besluiten"), "checkmark.seal", Theme.mint, report.decisions).id("decisions")
                    actions.id("actions")
                    points(L("Open vragen"), "questionmark.circle", Theme.amber, report.openQuestions).id("questions")
                    if let t = doc.transcript { FullTranscript(transcript: t, gaps: meeting.gaps, player: player) }
                }
                .padding(.bottom, 28)
            }
            .onReceive(doc.jumpInReport) { id in withAnimation { scroll.scrollTo(id, anchor: .top) } }
        }
    }

    private var intro: some View {
        GlassCard(title: report.kind.name, icon: "doc.text") {
            EditableText(text: report.outcome, empty: L("Uitkomst")) { v in doc.edit { $0.outcome = v; $0.editedTexts.insert("outcome") } }
                .font(.title3.weight(.semibold))
            EditableText(text: report.intro, empty: L("Inleiding")) { v in doc.edit { $0.intro = v; $0.editedTexts.insert("intro") } }
        }
    }

    private func chapter(_ c: MeetingReport.Chapter) -> some View {
        GlassCard {
            HStack(alignment: .firstTextBaseline) {
                EditableText(text: c.title, empty: L("Titel")) { v in
                    doc.edit { r in if let i = r.chapters.firstIndex(where: { $0.id == c.id }) { r.chapters[i].title = v; r.chapters[i].edited = true } }
                }
                .font(.system(.title3, design: .rounded).weight(.bold))
                Spacer()
                Button(MeetingPlayer.clock(c.start)) { player.play(from: c.start) }.buttonStyle(.link).font(.callout.monospacedDigit()).help(L("Luister vanaf hier"))
            }
            ForEach(c.points) { row($0) }
        }
    }

    @ViewBuilder private func points(_ title: String, _ icon: String, _ color: Color, _ all: [MeetingReport.Point]) -> some View {
        if !all.isEmpty { GlassCard(title: title, icon: icon, glow: color) { ForEach(all) { row($0) } } }
    }

    private func row(_ p: MeetingReport.Point) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle().fill(Theme.accent).frame(width: 5, height: 5).offset(y: -3)
            VStack(alignment: .leading, spacing: 2) {
                EditableText(text: p.text, lead: p.lead, empty: "") { v in doc.edit { $0.edit(point: p.id, v) } }
                SourceTimes(sources: p.sources, unfounded: p.isUnfounded, transcript: doc.transcript, player: player)
            }
        }
        .contextMenu { Button(L("Verwijderen"), role: .destructive) { doc.edit { $0.remove(p.id) } } }
    }

    private var actions: some View {
        GlassCard(title: L("Acties"), icon: "checklist", glow: Theme.pink) {
            if report.actions.isEmpty { Text(L("Geen acties afgesproken.")).foregroundStyle(.secondary) }
            ForEach(report.actionsPerPerson(doc.transcript), id: \.name) { group in
                Text(group.name ?? L("Nog niemand")).font(.callout.weight(.semibold)).foregroundStyle(group.name == nil ? Theme.amber : .primary)
                ForEach(group.actions) { ActionRow(action: $0, doc: doc, player: player) }
            }
            Button { doc.edit { $0.actions.append(.init(text: L("Nieuwe actie"), edited: true)) } } label: { Label(L("Actie toevoegen"), systemImage: "plus") }
                .buttonStyle(.borderless)
        }
    }
}

/// The whole conversation under the report, to read and to listen to; correcting it is on its own tab. The rows are made when
/// they come into view, so two hours scroll as smoothly as two minutes.
struct FullTranscript: View {
    let transcript: MeetingTranscript
    let gaps: [Meeting.Gap]
    let player: MeetingPlayer
    @State private var current: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(L("Volledig transcript"), systemImage: "text.quote").font(.system(.title3, design: .rounded).weight(.bold)).id("transcript")
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(transcript.items(gaps)) { i in
                    if case .said(let s) = i { row(s) } else { UnheardRow(item: i, player: player) }
                }
            }
        }
        .onReceive(player.$time) { t in
            let now = player.playing || t > 0 ? transcript.segment(at: t)?.id : nil
            if now != current { current = now }
        }
    }

    private func row(_ s: MeetingTranscript.Segment) -> some View {
        let color = SpeakerLook.color(s.speaker, transcript)
        return HStack(alignment: .top, spacing: 12) {
            Button(MeetingPlayer.clock(s.start)) { player.play(from: s.start) }
                .buttonStyle(.link).font(.callout.monospacedDigit()).frame(width: 58, alignment: .trailing).help(L("Luister vanaf hier"))
            VStack(alignment: .leading, spacing: 3) {
                Text(transcript.name(s.speaker)).font(.callout.weight(.semibold)).foregroundStyle(color)
                Text(s.text).textSelection(.enabled).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(current == s.id ? color.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 10))
    }
}

/// Where words are missing: sound that was not understood, or that is not in the recording.
struct UnheardRow: View {
    let item: MeetingTranscript.Item
    let player: MeetingPlayer

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button(MeetingPlayer.clock(item.start)) { player.play(from: item.start) }
                .buttonStyle(.link).font(.callout.monospacedDigit()).frame(width: 58, alignment: .trailing).help(L("Luister vanaf hier"))
            Label(item.note ?? "", systemImage: "waveform.slash").font(.callout).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
    }
}

private struct ActionRow: View {
    let action: MeetingReport.Action
    @ObservedObject var doc: MeetingDoc
    let player: MeetingPlayer

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Toggle("", isOn: Binding(get: { action.done }, set: { v in doc.edit { $0.edit(action: action.id) { $0.done = v } } }))
                .toggleStyle(.checkbox).labelsHidden().accessibilityLabel(action.text)
            VStack(alignment: .leading, spacing: 3) {
                EditableText(text: action.text, empty: L("Actie")) { v in change { $0.text = v } }
                    .strikethrough(action.done).foregroundStyle(action.done ? .secondary : .primary)
                HStack(spacing: 12) {
                    Menu {
                        ForEach(doc.transcript?.speakers ?? []) { s in Button(doc.transcript?.name(s.id) ?? s.id) { change { $0.owner = s.id } } }
                        Divider()
                        Button(L("Nog niemand")) { change { $0.owner = nil } }
                    } label: { Label(doc.report?.owner(action, in: doc.transcript) ?? L("Wie?"), systemImage: "person") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    HStack(spacing: 4) {
                        Image(systemName: "calendar")
                        EditableText(text: action.due ?? "", empty: L("Wanneer?")) { v in
                            change { $0.due = v.isEmpty ? nil : v; $0.day = MeetingDates.day(v, from: doc.date) }
                        }
                        if let day = action.day { Text("(" + day.formatted(date: .abbreviated, time: .omitted) + ")") }
                    }
                    SourceTimes(sources: action.sources, unfounded: action.isUnfounded, transcript: doc.transcript, player: player)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .contextMenu { Button(L("Verwijderen"), role: .destructive) { doc.edit { $0.remove(action.id) } } }
    }

    private func change(_ how: @escaping (inout MeetingReport.Action) -> Void) {
        doc.edit { $0.edit(action: action.id) { how(&$0); $0.edited = true } }
    }
}

/// Where in the conversation it was said; a warning when that is nowhere.
struct SourceTimes: View {
    let sources: [Int]
    let unfounded: Bool
    let transcript: MeetingTranscript?
    let player: MeetingPlayer

    var body: some View {
        if unfounded {
            Label(L("niet teruggevonden"), systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Theme.amber)
                .help(L("De app vond geen plek in het gesprek waar dit gezegd is. Controleer het."))
        } else {
            HStack(spacing: 8) {
                ForEach(sources.prefix(4), id: \.self) { id in
                    if let s = transcript?[id] {
                        Button(MeetingPlayer.clock(s.start)) { player.play(from: s.start) }.buttonStyle(.link).help(s.text)
                    }
                }
            }
            .font(.caption.monospacedDigit())
        }
    }
}

/// Text that turns into a field with a double click or the pencil.
struct EditableText: View {
    let text: String
    var lead = ""
    let empty: String
    let save: (String) -> Void
    @State private var editing = false
    @State private var draft = ""
    @State private var over = false
    @FocusState private var typing: Bool

    var body: some View {
        if editing {
            TextField(empty, text: $draft, axis: .vertical).textFieldStyle(.roundedBorder).focused($typing)
                .onSubmit(close).onExitCommand { editing = false }
                .onChange(of: typing) { _, now in if !now { close() } }
                .onAppear { typing = true }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                (Text(lead.isEmpty ? "" : lead + ": ").bold() + Text(text.isEmpty ? empty : text).foregroundColor(text.isEmpty ? .secondary : nil))
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                Button(action: open) { Image(systemName: "pencil") }.buttonStyle(.borderless).foregroundStyle(.secondary).opacity(over ? 1 : 0)
                    .help(L("Pas deze tekst aan")).accessibilityLabel(L("Pas deze tekst aan"))
            }
            .contentShape(Rectangle())
            .onHover { over = $0 }
            .onTapGesture(count: 2, perform: open)
        }
    }

    private func open() { draft = text; editing = true }
    private func close() {
        guard editing else { return }
        editing = false
        let new = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if new != text { save(new) }
    }
}
