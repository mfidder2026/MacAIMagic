import SwiftUI
import AppKit

/// Studio: a project in a folder, made by a team of local models that learn from each other, check each other and keep
/// the best attempt (StudioController, StudioHarness).
struct StudioView: View {
    var open: (Pane) -> Void
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: ConversationStore
    @EnvironmentObject var chat: ChatClient
    @ObservedObject var studio: StudioController
    @State private var showNew = false
    @State private var showTeam = false
    @State private var selected: Conversation.ID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                StudioEnginesStrip(team: app.engine, second: studio.reviewEngine, secondModel: studio.reviewModel,
                                   teamModel: app.selectedModel, busy: studio.preparing)
                pillars
                if showNew || studio.projects.isEmpty {
                    NewStudioProject(studio: studio, open: open, done: { showNew = false })
                }
                if !studio.projects.isEmpty {
                    Text(L("Projecten")).font(.system(.title3, design: .rounded).weight(.semibold)).padding(.top, 4)
                    ForEach(studio.projects) { p in
                        StudioProjectCard(project: p, studio: studio, open: open,
                                          expanded: (selected ?? studio.projects.first?.id) == p.id,
                                          expand: { withAnimation(.easeOut(duration: 0.2)) { selected = p.id } })
                    }
                }
            }
            .padding(28)
        }
        .sheet(isPresented: $showTeam) { StudioTeamSheet(studio: studio) }
        .onAppear { studio.reloadRoles() }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "person.3.sequence.fill").font(.system(size: 26, weight: .bold)).foregroundStyle(Theme.brand)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Studio")).font(.system(size: 30, weight: .bold, design: .rounded))
                Text(L("Een team van lokale modellen dat samen een project maakt, van elkaar leert en elkaars werk controleert."))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button { showTeam = true } label: { Label(L("Team en modellen"), systemImage: "slider.horizontal.3") }
            if !studio.projects.isEmpty {
                Button { withAnimation { showNew.toggle() } } label: { Label(L("Nieuw project"), systemImage: "plus") }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    /// The four things the harness does, so the screen says what the Studio is for.
    private var pillars: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
            pillar("graduationcap.fill", Theme.violet, L("Leren"),
                   L("Elke fout wordt een les in LESSONS.md. Elke nieuwe agent krijgt de lessen bij zijn taak."))
            pillar("checkmark.seal.fill", Theme.mint, L("Controleren"),
                   L("Na elke agent draait de harness de vaste controle zelf. De reviewer leest na op een ander model."))
            pillar("bolt.fill", Theme.amber, L("Versnellen"),
                   L("\(studio.slots) agents schrijven tegelijk op één engine; het tweede model werkt ernaast."))
            pillar("trophy.fill", Theme.pink, L("Beste resultaat"),
                   L("Een lastige stap proberen twee agents tegelijk, elk in een eigen kopie. De beste blijft."))
        }
    }

    private func pillar(_ symbol: String, _ color: Color, _ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                PaneIcon(symbol: symbol, color: color, size: 24)
                Text(title).font(.system(.headline, design: .rounded))
            }
            Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.glass, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(color.opacity(0.25)))
    }
}

/// A role's icon and colour, the same everywhere in the Studio.
enum StudioLook {
    static func symbol(_ role: String?) -> String {
        switch role {
        case StudioDefaults.lead: return "megaphone.fill"
        case "ontwerper": return "pencil.and.ruler.fill"
        case "programmeur": return "chevron.left.forwardslash.chevron.right"
        case "vormgever": return "paintpalette.fill"
        case "tester": return "checklist"
        case "reviewer": return "eye.fill"
        default: return "person.fill"
        }
    }

    static func color(_ role: String?) -> Color {
        switch role {
        case StudioDefaults.lead: return Theme.violet
        case "ontwerper": return Theme.pink
        case "programmeur": return Theme.accent
        case "vormgever": return Theme.amber
        case "tester": return Theme.mint
        case "reviewer": return Theme.cyan
        default: return .gray
        }
    }
}

// MARK: - a new project

private struct NewStudioProject: View {
    @ObservedObject var studio: StudioController
    var open: (Pane) -> Void
    var done: () -> Void
    @EnvironmentObject var app: AppState
    @State private var folder: URL?
    @State private var brief = Unsent.studio
    @State private var starting = false

    private let examples = [
        L("Een klein platformspel voor de Commodore 64 met een eigen held, drie levels en muziek."),
        L("Een website voor een bakkerij met een menukaart en een contactformulier."),
        L("Een Python-programma dat mijn foto's op datum in mappen sorteert, met tests."),
    ]

    var body: some View {
        GlassCard(title: L("Nieuw project"), icon: "sparkles", glow: Theme.violet) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: folder == nil ? "folder.badge.plus" : "folder.fill").font(.title2).foregroundStyle(Theme.amber)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(folder?.lastPathComponent ?? L("Kies een map voor het project")).font(.headline)
                        Text(folder.map { ($0.path as NSString).abbreviatingWithTildeInPath }
                             ?? L("Een lege map voor iets nieuws, of een bestaand project om verder te bouwen."))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Button(folder == nil ? L("Kies map…") : L("Andere map…")) { chooseFolder() }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("Wat maakt het team?")).font(.callout.weight(.medium))
                    TextEditor(text: $brief)
                        .onChange(of: brief) { _, new in Unsent.studio = new }
                        .font(.body)
                        .frame(minHeight: 90)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.18)))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.08)))
                        .overlay(alignment: .topLeading) {
                            if brief.isEmpty {
                                Text(L("Beschrijf wat je wilt, zo precies als je kunt: wat het doet, voor wie, hoe het eruitziet."))
                                    .foregroundStyle(.tertiary).padding(.horizontal, 13).padding(.vertical, 8).allowsHitTesting(false)
                            }
                        }
                    HStack(spacing: 8) {
                        ForEach(examples, id: \.self) { e in
                            Button { brief = e } label: {
                                Text(e).font(.caption).lineLimit(1).truncationMode(.tail)
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(Theme.glass, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .help(e)
                        }
                    }
                }
                HStack(spacing: 8) {
                    Badge(text: L("Team: \(app.selectedModel?.name ?? L("geen model"))"), icon: "cpu", color: Theme.accent)
                    Badge(text: studio.reviewModel.map { L("Tweede: \($0.name)") } ?? L("Geen tweede model"), icon: "eye", color: Theme.cyan)
                    Badge(text: L("\(studio.slots) tegelijk"), icon: "bolt.fill", color: Theme.amber)
                    if studio.autonomous { Badge(text: L("Werkt door zonder te vragen"), icon: "hand.raised.slash", color: Theme.mint) }
                    Spacer()
                }
                if let problem = studio.problem {
                    FormWarning(text: problem)
                }
                HStack {
                    if !app.canStart {
                        Text(app.images.busy ? L("Er wordt een afbeelding gemaakt; daarna kan het model weer starten.") : L("Download eerst een model onder Modellen.")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { start() } label: {
                        Label(starting ? L("Start…") : L("Start de studio"), systemImage: "play.fill")
                            .padding(.horizontal, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(starting || folder == nil || brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !app.canStart)
                }
            }
        }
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
                done()
                if let id = studio.projects.first?.id { open(.chat(id)) }
            }
        }
    }
}

// MARK: - a project

private struct StudioProjectCard: View {
    let project: Conversation
    @ObservedObject var studio: StudioController
    var open: (Pane) -> Void
    var expanded: Bool
    var expand: () -> Void
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: ConversationStore
    @EnvironmentObject var chat: ChatClient
    @State private var board = StudioBoard()
    @State private var check = ""

    private var folder: URL? { project.workspace.map { URL(fileURLWithPath: $0, isDirectory: true) } }
    private var agents: [Conversation] { studio.agents(of: project.id) }
    private var working: Bool { chat.isBusy(project.id) || agents.contains { chat.isBusy($0.id) } }
    private var waiting: Bool { chat.approvals[project.id] != nil || agents.contains { chat.approvals[$0.id] != nil } }
    private var finished: Bool {
        project.messages.last(where: { $0.role == .assistant && !$0.text.isEmpty })?.text
            .trimmingCharacters(in: .whitespacesAndNewlines).uppercased().hasPrefix("KLAAR") == true
    }

    var body: some View {
        GlassCard(glow: working ? Theme.accent : finished ? Theme.mint : Theme.violet) {
            VStack(alignment: .leading, spacing: 16) {
                top
                if expanded {
                    progress
                    HStack(alignment: .top, spacing: 16) {
                        team.frame(maxWidth: .infinity, alignment: .topLeading)
                        checks.frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    HStack(alignment: .top, spacing: 16) {
                        lessons.frame(maxWidth: .infinity, alignment: .topLeading)
                        rounds.frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    harness
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if !expanded { expand() } }
        .task(id: expanded) {
            check = studio.checkCommand(project.id) ?? ""
            guard expanded, let folder else { return }
            // the team writes its files all the time: the board follows
            while !Task.isCancelled {
                let b = await StudioBoard.load(folder)
                if b != board { board = b }
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    private var top: some View {
        HStack(spacing: 12) {
            PaneIcon(symbol: "folder.fill", color: Theme.amber, size: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(project.displayTitle).font(.system(.title3, design: .rounded).weight(.semibold)).lineLimit(1)
                HStack(spacing: 6) {
                    status
                    if let path = project.workspace {
                        Text((path as NSString).abbreviatingWithTildeInPath).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
            }
            Spacer()
            Button { store.selection = project.id; open(.chat(project.id)) } label: {
                Label(L("Regisseur"), systemImage: "bubble.left.and.text.bubble.right")
            }
            if let folder {
                Button { NSWorkspace.shared.open(folder) } label: { Image(systemName: "folder") }.help(L("Toon in Finder"))
            }
            if working {
                Button(role: .destructive) { studio.stopAll(project.id) } label: { Label(L("Stop alles"), systemImage: "stop.fill") }
            } else {
                Button { Task { await studio.resume(project.id) } } label: { Label(L("Ga door"), systemImage: "play.fill") }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    @ViewBuilder private var status: some View {
        if waiting {
            Badge(text: L("Wacht op jou"), icon: "hand.raised.fill", color: Theme.amber)
        } else if working {
            Badge(text: L("\(agents.filter { chat.isBusy($0.id) }.count + (chat.isBusy(project.id) ? 1 : 0)) aan het werk"), icon: "bolt.fill", color: Theme.accent)
        } else if finished {
            Badge(text: L("Klaar"), icon: "checkmark.seal.fill", color: Theme.mint)
        } else {
            Badge(text: L("Gepauzeerd"), icon: "pause.fill")
        }
    }

    /// How far "Klaar als" is.
    private var progress: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(board.checks.isEmpty ? L("Nog geen controles: de ontwerper zet ze in DESIGN.md onder \"Klaar als\".")
                     : L("\(board.passed) van \(board.checks.count) controles geslaagd"))
                    .font(.callout.weight(.medium))
                Spacer()
                if board.failed > 0 { Badge(text: L("\(board.failed) mislukt"), icon: "xmark", color: .red) }
            }
            GeometryReader { geo in
                let total = max(1, board.checks.count)
                HStack(spacing: 0) {
                    Rectangle().fill(Theme.mint).frame(width: geo.size.width * CGFloat(board.passed) / CGFloat(total))
                    Rectangle().fill(Color.red.opacity(0.7)).frame(width: geo.size.width * CGFloat(board.failed) / CGFloat(total))
                    Spacer(minLength: 0)
                }
                .background(Color.white.opacity(0.08))
                .clipShape(Capsule())
            }
            .frame(height: 8)
        }
    }

    // MARK: team

    private var team: some View {
        section(L("Team"), symbol: "person.3.fill") {
            agentRow(project, name: L("Regisseur"), role: StudioDefaults.lead,
                     model: studio.modelName(of: project))
            ForEach(agents) { c in
                let role = studio.roles.first { $0.id == c.studioRole }
                agentRow(c, name: c.studioAgent ?? "", role: c.studioRole, model: model(for: c, role: role))
            }
            if agents.isEmpty {
                Text(L("De regisseur zet zo de eerste agents aan het werk.")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func model(for c: Conversation, role: StudioRole?) -> String { studio.modelName(of: c) }

    private func agentRow(_ c: Conversation, name: String, role: String?, model: String) -> some View {
        Button { store.selection = c.id; open(.chat(c.id)) } label: {
            HStack(spacing: 10) {
                PaneIcon(symbol: StudioLook.symbol(role), color: StudioLook.color(role), size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(name).font(.callout.weight(.medium)).lineLimit(1)
                        if c.studioAttempt != nil { Badge(text: L("poging"), color: Theme.pink) }
                        if c.studioOutcome == "chosen" { Badge(text: L("gekozen"), icon: "trophy.fill", color: Theme.mint) }
                        if c.studioOutcome == "dropped" { Badge(text: L("vervallen")) }
                    }
                    Text(stepText(c)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(model).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                stateIcon(c).frame(width: 16)
            }
            .padding(.vertical, 5).padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(chat.isBusy(c.id) ? Theme.accent.opacity(0.08) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(c.studioOutcome == "dropped" ? 0.55 : 1)
    }

    private func stepText(_ c: Conversation) -> String {
        if let step = c.messages.last(where: { $0.role == .assistant })?.activities.last?.label, chat.isBusy(c.id) { return step }
        if let error = c.messages.last?.error { return error }
        let said = c.messages.last(where: { $0.role == .assistant && !$0.text.isEmpty })?.text ?? ""
        let first = said.components(separatedBy: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        return first.isEmpty ? L("Nog niet begonnen") : first
    }

    @ViewBuilder private func stateIcon(_ c: Conversation) -> some View {
        if chat.approvals[c.id] != nil {
            Image(systemName: "hand.raised.fill").foregroundStyle(Theme.amber).help(L("Wacht op jouw goedkeuring"))
        } else if chat.isBusy(c.id) {
            ProgressView().controlSize(.mini)
        } else if c.messages.last?.error != nil {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        } else {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.mint.opacity(0.8))
        }
    }

    // MARK: checks, lessons, rounds

    private var checks: some View {
        section(L("Klaar als"), symbol: "checklist") {
            if board.checks.isEmpty {
                Text(L("Komt in DESIGN.md; de tester vult de uitslag in TESTREPORT.md in.")).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(board.checks) { c in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: c.passed == true ? "checkmark.circle.fill" : c.passed == false ? "xmark.circle.fill" : "circle.dashed")
                        .foregroundStyle(c.passed == true ? Theme.mint : c.passed == false ? .red : .secondary)
                    Text(verbatim: "\(c.id).").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Text(c.text).font(.caption).lineLimit(2)
                }
            }
        }
    }

    private var lessons: some View {
        section(L("Lessen"), symbol: "graduationcap.fill", trailing: {
            if let folder {
                Button(L("Open")) { openLessons(StudioLessons.file(in: folder)) }.controlSize(.small)
            }
        }) {
            if board.lessons.isEmpty {
                Text(L("Nog geen lessen. Een agent die een fout vindt, legt hem hier vast voor de rest van het team."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(Array(board.lessons.suffix(6).enumerated()), id: \.offset) { _, l in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "lightbulb.fill").font(.caption2).foregroundStyle(Theme.violet)
                    Text(l).font(.caption).lineLimit(3)
                }
            }
            if board.lessons.count > 6 {
                Text(L("en nog \(board.lessons.count - 6)")).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private var rounds: some View {
        section(L("Rondes"), symbol: "clock.arrow.circlepath") {
            if board.commits.isEmpty {
                Text(L("Elke ronde die bouwt en getest is, legt de regisseur vast in git.")).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(board.commits.prefix(6)) { c in
                HStack(spacing: 8) {
                    Text(c.id).font(.caption.monospaced()).foregroundStyle(Theme.cyan)
                    Text(c.subject).font(.caption).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(c.age).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }

    private var harness: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.seal").foregroundStyle(Theme.mint)
            Text(L("Vaste controle")).font(.callout.weight(.medium))
            TextField(L("bijvoorbeeld ./build.sh && ./test.sh (anders zet de regisseur hem zelf)"), text: $check)
                .textFieldStyle(.roundedBorder)
                .font(.callout.monospaced())
                .onSubmit { studio.setCheck(check, lead: project.id) }
            Button(L("Bewaar")) { studio.setCheck(check, lead: project.id) }
                .disabled(check == (studio.checkCommand(project.id) ?? ""))
        }
        .help(L("Een commando dat met 0 eindigt als het werk klopt. De harness draait het na elke agent die iets veranderde, en op elke poging."))
    }

    private func section<Content: View, Trailing: View>(_ title: String, symbol: String, @ViewBuilder trailing: () -> Trailing = { EmptyView() },
                                                         @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                Spacer()
                trailing()
            }
            content()
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.14)))
    }

    private func openLessons(_ url: URL) {
        if !FileManager.default.fileExists(atPath: url.path) {
            try? "# Lessen van het team\n\n".write(to: url, atomically: true, encoding: .utf8)
        }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - the team and its models

private struct StudioTeamSheet: View {
    @ObservedObject var studio: StudioController
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                PaneIcon(symbol: "person.3.fill", color: Theme.violet, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Team en modellen")).font(.title2.weight(.semibold))
                    Text(L("Wie wat doet, op welk model, en hoeveel tegelijk.")).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 4)
            Form {
                Section {
                    // the team model is the app's chat model: choosing it here is the same as under Modellen
                    Picker(L("Teammodel"), selection: Binding(get: { app.selectedModelID },
                                                             set: { id in if app.mayStopModel() { Task { await app.select(id) } } })) {
                        // the chat's model when it is not downloaded yet: say so instead of an empty choice
                        if !app.models.status(app.selectedModelID).isComplete {
                            Text(L("Kies een model")).tag(app.selectedModelID)
                        }
                        ForEach(app.models.catalog.models.filter { app.models.status($0.id).isComplete }) { m in
                            Text(m.name).tag(m.id)
                        }
                    }
                    .disabled(studio.projects.contains { app.chat.isBusy($0.id) })
                    Picker(L("Tweede model"), selection: Binding(get: { studio.reviewModelID }, set: { studio.reviewModelID = $0 })) {
                        Text(L("Geen")).tag("")
                        ForEach(studio.reviewChoices) { m in Text(m.name).tag(m.id) }
                    }
                    // the third model: the agents draw with it (draw_image), the same one as under Afbeeldingen
                    LabeledContent(L("Beeldmodel")) {
                        Text(studio.drawingModel?.name ?? L("Geen: download er een onder Modellen"))
                            .foregroundStyle(studio.drawingModel == nil ? .secondary : .primary)
                    }
                    Stepper(L("Tegelijk aan het werk: \(studio.slots)"), value: Binding(get: { studio.slots }, set: { studio.slots = $0 }), in: 2...6)
                    DetailToggle(L("Agents werken zonder te vragen in de projectmap"),
                                 detail: L("Aan: schrijven en opdrachten draaien in de projectmap gaan zonder kaart, zodat het team doorwerkt als je weg bent (wat je onder Instellingen → Rechten verbiedt, blijft verboden). Uit: elke agent vraagt het jou op een kaart."),
                                 isOn: Binding(get: { studio.autonomous }, set: { studio.autonomous = $0 }))
                } header: {
                    Text(L("Modellen"))
                } footer: {
                    Text(L("Het teammodel is ook het model van de chat; daarop werken meerdere agents tegelijk. Het tweede model draait ernaast en maakt andere fouten: goed voor het ontwerp, de review en de tweede poging van een lastige stap. Op deze Mac gemeten: een tweede MoE-model is snel genoeg, een dicht 27B-model houdt het team op.") + " " + L("Met het beeldmodel tekenen de agents figuren en sprites; de app maakt er zelf een sprite van."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    ForEach(studio.roles) { r in
                        roleRow(name: r.title, summary: r.summary, role: r.id) {
                            Picker("", selection: Binding(get: { r.onReviewModel ? "review" : "team" }, set: { studio.setModel($0, for: r.id) })) {
                                Text(L("Teammodel")).tag("team")
                                Text(studio.reviewModel == nil ? L("Tweede model (niet gekozen)") : L("Tweede model")).tag("review")
                            }
                            .labelsHidden().fixedSize()
                        }
                    }
                } header: {
                    HStack {
                        Text(L("Rollen"))
                        Spacer()
                        Button(L("Rollen bewerken…")) { NSWorkspace.shared.open(Paths.studioRoles) }.controlSize(.small)
                    }
                }
                Section {
                    HStack {
                        Text(L("Lessen die voor elk project gelden: een valkuil van een taal of gereedschap. De regisseur en de agents vullen ze aan."))
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button(L("Open")) {
                            let url = StudioLessons.global
                            if !FileManager.default.fileExists(atPath: url.path) {
                                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                                try? "# Lessen van de Studio (elk project)\n\n".write(to: url, atomically: true, encoding: .utf8)
                            }
                            NSWorkspace.shared.open(url)
                        }
                    }
                } header: {
                    Text(L("Lessen voor elk project (\(StudioLessons.read(StudioLessons.global).count))"))
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button(L("Klaar")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 620, height: 640)
    }

    private func roleRow<Trailing: View>(name: String, summary: String, role: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 10) {
            PaneIcon(symbol: StudioLook.symbol(role), color: StudioLook.color(role), size: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                Text(summary).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            trailing()
        }
    }
}
