import SwiftUI

/// Questions about this recording only.
struct MeetingAskView: View {
    let meeting: Meeting
    let transcript: MeetingTranscript
    let player: MeetingPlayer
    @ObservedObject var doc: MeetingDoc
    @EnvironmentObject var app: AppState
    @EnvironmentObject var work: MeetingWork
    @State private var typed = ""

    private var ready: Bool { app.canStart || app.engine.state.isRunning }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GlassCard(title: L("Vraag over dit gesprek"), icon: "questionmark.bubble") {
                    HStack(spacing: 10) {
                        TextField(L("Bijvoorbeeld: wat spraken we af over de planning?"), text: $typed, axis: .vertical).textFieldStyle(.roundedBorder).onSubmit(ask)
                        if doc.asking {
                            ProgressView().controlSize(.small)
                            Button(L("Stop")) { doc.stopAsking() }
                        } else {
                            Button(L("Vraag"), action: ask).buttonStyle(.borderedProminent)
                                .disabled(!ready || work.busy || typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if let why = doc.askProblem { Label(why, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.amber) }
                }
                ForEach(doc.answers.reversed()) { a in
                    GlassCard {
                        Text(a.question).font(.headline)
                        Text(a.answer).textSelection(.enabled).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                        SourceTimes(sources: a.sources, unfounded: a.sources.isEmpty, transcript: transcript, player: player)
                    }
                }
            }
            .padding(.bottom, 24)
        }
    }

    private var note: String {
        guard ready, let m = app.selectedModel else { return L("Hiervoor is een taalmodel nodig: download er een onder Modellen.") }
        if work.busy { return L("Er wordt nog een gesprek verwerkt. Daarna kun je een vraag stellen.") }
        return (app.engine.state.isRunning ? L("\(m.name) antwoordt alleen uit dit gesprek.") : L("\(m.name) wordt gestart en antwoordt alleen uit dit gesprek."))
            + " " + L("Vragen en antwoorden worden niet bewaard.")
    }

    private func ask() {
        let q = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, ready, !work.busy, !doc.asking else { return }
        doc.ask(q, meeting, writer: work.writer)
        typed = ""
    }
}
