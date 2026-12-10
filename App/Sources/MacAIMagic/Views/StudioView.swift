import SwiftUI
import AppKit

/// Studio: a project in a folder, made by a director and agents that work side by side (StudioController).
struct StudioView: View {
    var open: (Pane) -> Void
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: ConversationStore
    @EnvironmentObject var chat: ChatClient
    @ObservedObject var studio: StudioController
    @State private var folder: URL?
    @State private var brief = ""
    @State private var starting = false

    var body: some View {
        Form {
            Section {
                HStack(alignment: .top) {
                    Text(L("In de Studio maakt een team van agents samen een project: een spel, een app, een website. De regisseur verdeelt het werk: de ontwerper schrijft het ontwerp, de programmeur en de vormgever werken tegelijk, de tester draait het en de reviewer leest de code na. Pas als alle controles slagen is het af. Wat een soort project nodig heeft (de taal, het gereedschap), haalt het team uit de skill die erbij past."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section(L("Nieuw project")) {
                HStack {
                    Text(folder?.path ?? L("Nog geen map gekozen")).foregroundStyle(folder == nil ? .secondary : .primary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button(L("Kies map…")) { chooseFolder() }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("Wat maakt het team?")).font(.callout)
                    TextEditor(text: $brief).font(.body).frame(minHeight: 90)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                }
                LabeledContent(L("Teammodel")) {
                    Text(app.selectedModel?.name ?? L("Geen model")).foregroundStyle(.secondary)
                }
                Picker(L("Tweede model"), selection: Binding(get: { studio.reviewModelID }, set: { studio.reviewModelID = $0 })) {
                    Text(L("Geen")).tag("")
                    ForEach(studio.reviewChoices) { m in Text(m.name).tag(m.id) }
                }
                Stepper(L("Tegelijk aan het werk: \(studio.slots)"), value: Binding(get: { studio.slots }, set: { studio.slots = $0 }), in: 2...6)
                Toggle(L("Agents werken zonder te vragen in de projectmap"), isOn: Binding(get: { studio.autonomous }, set: { studio.autonomous = $0 }))
                Text(L("Aan: schrijven en opdrachten draaien in de projectmap gaan zonder kaart, zodat het team doorwerkt als je weg bent (wat je onder Instellingen → Rechten verbiedt, blijft verboden). Uit: elke agent vraagt het jou op een kaart.")).font(.caption).foregroundStyle(.secondary)
                if let problem = studio.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.callout)
                }
                HStack {
                    Spacer()
                    Button(starting ? L("Start…") : L("Start de studio")) { start() }
                        .buttonStyle(.borderedProminent)
                        .disabled(starting || folder == nil || brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !app.canStart)
                }
            }
            roleSection
            ForEach(studio.projects) { p in project(p) }
        }
        .formStyle(.grouped)
        .onAppear { studio.reloadRoles() }
    }

    /// Which model each role runs on: the team's model (the app's chat model, several agents at once) or the second
    /// model (on an engine of its own, so it makes other mistakes than the team).
    private var roleSection: some View {
        Section {
            LabeledContent(L("Regisseur")) { Text(L("Teammodel")).foregroundStyle(.secondary) }
            ForEach(studio.roles.filter { $0.id != StudioDefaults.lead }) { r in
                Picker(selection: Binding(get: { r.onReviewModel ? "review" : "team" }, set: { studio.setModel($0, for: r.id) })) {
                    Text(L("Teammodel")).tag("team")
                    Text(studio.reviewModel == nil ? L("Tweede model (niet gekozen)") : L("Tweede model")).tag("review")
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(r.title)
                        Text(r.summary).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Text(L("Het teammodel is het model dat je onder Modellen kiest; daarop werken meerdere agents tegelijk. Het tweede model draait ernaast en maakt andere fouten: goed voor het ontwerp en de review. Zonder tweede model werkt elke rol op het teammodel.")).font(.caption).foregroundStyle(.secondary)
        } header: {
            HStack {
                Text(L("Rollen en modellen"))
                Spacer()
                Button(L("Rollen…")) { NSWorkspace.shared.open(Paths.studioRoles) }
            }
        }
    }

    @ViewBuilder private func project(_ p: Conversation) -> some View {
        Section {
            row(p, name: L("Regisseur"), model: app.selectedModel?.name ?? "")
            ForEach(studio.agents(of: p.id)) { c in
                let role = studio.roles.first { $0.id == c.studioRole }
                let model = role?.onReviewModel == true ? (studio.reviewModel?.name ?? app.selectedModel?.name ?? "") : (app.selectedModel?.name ?? "")
                row(c, name: "\(c.studioAgent ?? "") · \(role?.title ?? "")", model: model)
            }
        } header: {
            HStack {
                Text(p.displayTitle)
                Spacer()
                if chat.isBusy(p.id) || studio.agents(of: p.id).contains(where: { chat.isBusy($0.id) }) {
                    Button(L("Stop alles")) { studio.stopAll(p.id) }
                } else {
                    Button(L("Ga door")) { Task { await studio.resume(p.id) } }
                }
                if let ws = p.workspace { Button(L("Map")) { NSWorkspace.shared.open(URL(fileURLWithPath: ws)) } }
            }
        }
    }

    private func row(_ c: Conversation, name: String, model: String) -> some View {
        Button { store.selection = c.id; open(.chat(c.id)) } label: {
            HStack {
                if chat.approvals[c.id] != nil {
                    Image(systemName: "hand.raised.fill").foregroundStyle(Theme.amber).help(L("Wacht op jouw goedkeuring"))
                } else if chat.isBusy(c.id) {
                    ProgressView().controlSize(.mini)
                } else if c.messages.last?.error != nil {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                } else {
                    Image(systemName: "checkmark.circle").foregroundStyle(Theme.mint)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).lineLimit(1)
                    if let step = c.messages.last(where: { $0.role == .assistant })?.activities.last?.label {
                        Text(step).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                Text(model).font(.caption).foregroundStyle(.secondary)
                Text(c.updated, style: .relative).font(.caption).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L("Kies")
        if panel.runModal() == .OK { folder = panel.url }
    }

    private func start() {
        guard let folder else { return }
        starting = true
        let text = brief
        Task {
            await studio.start(folder: folder, brief: text)
            starting = false
            if studio.problem == nil {
                brief = ""
                if let id = studio.projects.first?.id { open(.chat(id)) }
            }
        }
    }
}
