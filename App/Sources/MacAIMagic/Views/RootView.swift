import SwiftUI

enum Pane: Hashable { case live, models, documents, images, compare, cluster, system, logs, tasks, studio, meetings, help, chat(Conversation.ID) }

struct RootView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: ConversationStore
    @EnvironmentObject var models: ModelStore
    // no LiveMetrics here: its samples (twice a second while a model runs) would rebuild the whole window each time
    @State private var pane: Pane?

    var body: some View {
        NavigationSplitView {
            Sidebar(pane: $pane)
                .navigationSplitViewColumnWidth(min: 230, ideal: 260)
        } detail: {
            ZStack {
                AuroraBackground()
                Group {
                    switch pane {
                    case .live?: LiveView()
                    case .models?, nil: ModelsView()
                    case .documents?: DocumentsView()
                    case .images?: ImagesView()
                    case .compare?: CompareView()
                    case .cluster?: ClusterView()
                    case .system?: SystemView { pane = $0 }
                    case .tasks?: TasksView { pane = $0 }
                    case .studio?: StudioView(open: { pane = $0 }, studio: app.studio)
                    case .meetings?: MeetingsView()
                    case .logs?: LogsView()
                    case .help?: HelpView()
                    case .chat(let id)?: ChatView(conversationID: id).id(id)
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.985)))
            }
            .animation(.easeInOut(duration: 0.25), value: pane)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                ModelMenu(pane: $pane)
            }
            ToolbarItem(placement: .primaryAction) {
                // the help for the page on screen
                Button { HelpCenter.shared.open(HelpCenter.topic(for: pane)) } label: { Label(L("Hulp"), systemImage: "questionmark.circle") }
                    .help(L("Hulp bij dit onderdeel"))
            }
            ToolbarItem(placement: .primaryAction) {
                SettingsLink { Label(L("Instellingen"), systemImage: "gearshape") }
                    .help(L("Instellingen (⌘,)"))
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    store.newConversation()
                    if let id = store.selection { pane = .chat(id) }
                } label: { Label(L("Nieuw gesprek"), systemImage: "square.and.pencil") }
            }
        }
        .onAppear {
            // first run: show the models until one is there
            let ready = models.status(app.selectedModelID).isComplete
            pane = ready ? store.selection.map { .chat($0) } : .models
        }
        .task {
            // what this Mac needs is checked at every start; the very first start, or something in the way, shows it
            await app.check.run(app: app)
            if app.check.needsAttention || !Settings.shared.systemCheckSeen { pane = .system }
            Settings.shared.systemCheckSeen = true
        }
        .onReceive(HelpCenter.shared.$openRequest.dropFirst()) { _ in pane = .help }
        .onReceive(AppNavigator.shared.$pane.compactMap { $0 }) { p in pane = p; AppNavigator.shared.pane = nil }
        // a click on a notification: its conversation
        .onReceive(Notifier.shared.$openRequest.compactMap { $0 }) { id in
            guard store.conversations.contains(where: { $0.id == id }) else { return }
            store.selection = id
            pane = .chat(id)
        }
        .onChange(of: pane) { _, new in
            if case .chat(let id) = new { store.selection = id }
        }
    }
}

/// The mark at the top of the sidebar: it moves while a model writes.
private struct SidebarMark: View {
    @EnvironmentObject var metrics: LiveMetrics
    var body: some View { BrandMark(size: 30, active: (metrics.current?.tokensPerSec ?? 0) > 0) }
}

struct Sidebar: View {
    @EnvironmentObject var chat: ChatClient
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: ConversationStore
    // no LiveMetrics: twice a second the whole list was worked out again, for the mark alone (SidebarMark)
    @Binding var pane: Pane?
    /// The conversation the pointer is over: it shows its trash button.
    @State private var hovered: Conversation.ID?
    /// The conversation the user asked to delete, waiting for the yes.
    @State private var deleting: Conversation?
    /// What the user searches for in all conversations; the hits stand in place of the list.
    @State private var searching = ""

    /// Room for the window's close, minimize and zoom buttons. The sidebar reaches the top of the window, and macOS does
    /// not always keep a list clear of them, so the name stands outside the list at a fixed place.
    static let windowButtonsHeight: CGFloat = 46

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                SidebarMark()
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(L("MacAIMagic")).font(.system(.headline, design: .rounded).weight(.bold)).lineLimit(1).fixedSize()
                        if let version = Paths.appVersion { Text("v" + version).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                        if TestBuild.isActive {
                            Text(verbatim: "TEST").font(.caption2.weight(.bold)).foregroundStyle(Theme.amber).lineLimit(1)
                                .help(L("Dit is de testversie: taken, heartbeat, delen, Telegram en starten bij inloggen staan hier uit."))
                        }
                        // the portable build says where its data is: everything stays on that drive
                        if Portable.isActive {
                            Text(verbatim: "USB" + (Portable.volumeName.map { " · " + $0 } ?? ""))
                                .font(.caption2.weight(.semibold)).foregroundStyle(Portable.dataRoot == nil ? Theme.amber : Theme.mint).lineLimit(1)
                                .help(Portable.dataRoot?.path ?? (Portable.problem ?? ""))
                        }
                    }
                    Text(app.selectedModel?.name ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                ShareIndicator(activity: app.share.activity)
            }
            .padding(.top, Self.windowButtonsHeight)
            .padding(.horizontal, 18)
            .padding(.bottom, 6)
            SearchField(text: $searching).padding(.horizontal, 14).padding(.bottom, 6)
            if searching.trimmingCharacters(in: .whitespaces).isEmpty {
                list
                // under the list, not over it: the card is see-through, and the conversations showed behind its figures
                MiniDashboard { pane = .live }.padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 10)
            } else { SearchResults(typed: searching, pane: $pane) }
        }
        .ignoresSafeArea(.container, edges: .top)
    }

    private var list: some View {
        List(selection: $pane) {
            Section {
                Label(L("Live"), systemImage: "waveform.path.ecg").tag(Pane.live)
                Label(L("Modellen"), systemImage: "square.stack.3d.up").tag(Pane.models)
                Label(L("Documenten"), systemImage: "doc.richtext").tag(Pane.documents)
                Label(L("Beeld"), systemImage: "photo").tag(Pane.images)
                HStack(spacing: 6) {
                    Label(L("Opnames"), systemImage: "waveform.badge.mic").lineLimit(1)
                    Spacer(minLength: 0)
                    if app.recorder.isActive { RecordingMark(paused: app.recorder.state == .paused) }
                }
                .tag(Pane.meetings)
                Label(L("Taken"), systemImage: "clock.badge.checkmark").tag(Pane.tasks)
                // three figures side by side are wider than the column of icons: at the normal size they touched the name
                Label { Text(L("Studio")) } icon: { Image(systemName: "person.3.sequence").font(.system(size: 8.5, weight: .medium)) }.tag(Pane.studio)
                Label(L("Cluster"), systemImage: "point.3.connected.trianglepath.dotted").tag(Pane.cluster)
                Label(L("Vergelijken"), systemImage: "chart.bar.xaxis").tag(Pane.compare)
                Label(L("Systeem"), systemImage: "checkmark.shield").tag(Pane.system)
                Label(L("Logging"), systemImage: "doc.text.magnifyingglass").tag(Pane.logs)
                Label(L("Hulp"), systemImage: "questionmark.circle").tag(Pane.help)
            }
            Section {
                // macOS puts its own Hide button in a sidebar heading on hover: a button there cannot be clicked
                Button {
                    store.newConversation()
                    if let id = store.selection { pane = .chat(id) }
                } label: {
                    Label(L("Nieuw gesprek"), systemImage: "plus.bubble").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(L("Nieuw gesprek (⌘N)"))
                // a Studio's agents are listed indented under their director, not as conversations of their own:
                // eleven programmers in an hour made the list unreadable (RIVER, 13 Dec 2026)
                let teams = Dictionary(grouping: store.conversations.filter { $0.studioLead != nil }, by: \.studioLead)
                ForEach(store.conversations.filter { $0.hidden != true && $0.studioLead == nil }) { c in
                    let team = c.studioRole != nil ? teams[c.id] ?? [] : []
                    let working = team.filter { chat.isBusy($0.id) }.count
                    HStack(spacing: 6) {
                        if c.web != nil {
                            Image(systemName: "globe").font(.caption).foregroundStyle(.secondary).help(L("Van de gedeelde chatpagina"))
                        } else if c.studioRole != nil {
                            Image(systemName: StudioLook.symbol(c.studioRole)).font(.caption)
                                .foregroundStyle(StudioLook.color(c.studioRole)).frame(width: 14)
                                .help(c.studioLead == nil ? L("Studio: de regisseur") : L("Studio: een agent van de regisseur"))
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.displayTitle).lineLimit(1)
                            if team.isEmpty {
                                Text(c.updated, style: .relative).font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text(working > 0 ? L("\(team.count) agents, \(working) bezig") : L("\(team.count) agents"))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        // at work, or waiting for the user's approval
                        if chat.approvals[c.id] != nil {
                            Circle().fill(Theme.amber).frame(width: 7, height: 7).help(L("Wacht op jouw goedkeuring"))
                        } else if chat.isBusy(c.id) || working > 0 {
                            ProgressView().controlSize(.mini).help(L("Bezig"))
                        } else if hovered == c.id {
                            Button { deleting = c } label: { Image(systemName: "trash").foregroundStyle(.secondary) }
                                .buttonStyle(.plain).help(L("Verwijder dit gesprek"))
                        }
                    }
                    .contentShape(Rectangle())
                    .onHover { inside in hovered = inside ? c.id : (hovered == c.id ? nil : hovered) }
                    .tag(Pane.chat(c.id))
                    .contextMenu {
                        if chat.isBusy(c.id) { Button(L("Stoppen")) { chat.stop(c.id) } }
                        Button(L("Verwijderen"), role: .destructive) { deleting = c }.disabled(chat.isBusy(c.id) || working > 0)
                    }
                    // the director's team, under it: who it is, what it does now, busy or not
                    ForEach(team.sorted { (chat.isBusy($0.id) ? 1 : 0, $0.updated) > (chat.isBusy($1.id) ? 1 : 0, $1.updated) }) { a in
                        agentRow(a)
                    }
                }
            } header: {
                Text(L("Gesprekken"))
            }
        }
        // the Delete key on the conversation that is selected
        .onDeleteCommand {
            if case .chat(let id)? = pane, let c = store.conversations.first(where: { $0.id == id }), !chat.isBusy(id),
               !store.team(of: id).contains(where: { chat.isBusy($0) }) { deleting = c }
        }
        .confirmationDialog(L("Dit gesprek verwijderen?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { c in
            Button(L("Verwijderen"), role: .destructive) {
                let wasOpen = pane == .chat(c.id)
                store.delete(c.id)
                if wasOpen, let next = store.selection { pane = .chat(next) }
                deleting = nil
            }
            Button(L("Annuleer"), role: .cancel) { deleting = nil }
        } message: { c in
            let team = store.team(of: c.id).count
            Text(L("'\(c.displayTitle)' verdwijnt met alle berichten. Dit kun je niet ongedaan maken.")
                 + (team > 0 ? " " + L("Ook de gesprekken van de \(team) agents van dit project gaan weg; de bestanden in de projectmap blijven.") : ""))
        }
        .listStyle(.sidebar)
    }

    /// One agent of a director, indented under it: its name, its task now, and whether it works.
    private func agentRow(_ a: Conversation) -> some View {
        let busy = chat.isBusy(a.id)
        return HStack(spacing: 6) {
            Image(systemName: StudioLook.symbol(a.studioRole)).font(.caption2)
                .foregroundStyle(StudioLook.color(a.studioRole)).frame(width: 12)
            VStack(alignment: .leading, spacing: 1) {
                Text(a.studioAgent ?? a.displayTitle).font(.callout).lineLimit(1)
                Text(Self.agentTask(a)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if chat.approvals[a.id] != nil {
                Circle().fill(Theme.amber).frame(width: 6, height: 6).help(L("Wacht op jouw goedkeuring"))
            } else if busy {
                ProgressView().controlSize(.mini).help(L("Bezig"))
            } else if a.messages.last?.error != nil {
                Circle().fill(.red).frame(width: 6, height: 6)
            }
        }
        .padding(.leading, 18)
        .opacity(busy || a.studioOutcome == "chosen" ? 1 : 0.7)
        .tag(Pane.chat(a.id))
        .contextMenu {
            if busy { Button(L("Stoppen")) { chat.stop(a.id) } }
        }
    }

    /// The first line of an agent's latest task, without the line that says the previous one is over.
    static func agentTask(_ a: Conversation) -> String {
        // the task is the first message or a later "Nieuwe taak;": the app's own notes in between ("Je antwoord werd te
        // lang…") are not one
        guard let text = (a.messages.last { $0.role == .user && $0.text.hasPrefix("Nieuwe taak;") } ?? a.messages.first { $0.role == .user })?.text else { return "" }
        let line = text.prefix(2000).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("Nieuwe taak;") && !$0.allSatisfy { "#-*=".contains($0) } }
        return String((line ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "#* ")).prefix(80))
    }
}

/// The live dashboard in miniature, at the bottom of the sidebar: speed gauge and sparklines of every metric.
struct MiniDashboard: View {
    var open: () -> Void
    @EnvironmentObject var metrics: LiveMetrics
    @State private var shown = Shown()
    @State private var hover = false

    /// What the card shows, renewed at most every 2 seconds. While a model runs the samples come twice a second, and every
    /// change made macOS redraw the glass sidebar on the GPU the model uses: GLM-5.3-Flash Compact wrote 16 tokens/s in
    /// Vergelijken this way, 20.5 with the sidebar hidden (M3 Max). The Live page keeps every sample.
    struct Shown {
        var now: LiveMetrics.Sample?
        var recent: [LiveMetrics.Sample] = []
        var scale = 60.0
        var totalGB = 0.0
        var at = Date.distantPast
    }

    var body: some View {
        card(shown)
            .onReceive(metrics.$samples) { samples in
                guard Date().timeIntervalSince(shown.at) >= 1.9 else { return }
                shown = Shown(now: samples.last, recent: Array(samples.suffix(80)), scale: metrics.scale(base: 60),
                              totalGB: metrics.totalMemoryGB, at: Date())
            }
    }

    private func card(_ s: Shown) -> some View {
        let now = s.now
        let recent = s.recent
        return Button(action: open) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    GaugeRing(value: now?.tokensPerSec ?? 0, maximum: s.scale, label: "", unit: "tok/s", size: 50, lively: false)
                    MiniSpark(values: recent.map(\.tokensPerSec), color: Theme.violet, maxY: nil, glow: false)
                        .frame(height: 34)
                }
                VStack(spacing: 5) {
                    MiniRow(label: "GPU", value: String(format: "%.0f%%", now?.gpu ?? 0), color: Theme.accent,
                            values: recent.map(\.gpu), maxY: 100)
                    MiniRow(label: "CPU", value: String(format: "%.0f%%", now?.cpu ?? 0), color: Theme.cyan,
                            values: recent.map(\.cpu), maxY: 100)
                    MiniRow(label: "RAM", value: String(format: "%.0f GB", now?.usedGB ?? 0), color: Theme.pink,
                            values: recent.map(\.usedGB), maxY: s.totalGB)
                    MiniRow(label: "SSD", value: ssd(now?.ssdMBs ?? 0), color: Theme.amber,
                            values: recent.map(\.ssdMBs), maxY: nil)
                }
            }
            .padding(10)
            .background(Theme.glass, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(
                LinearGradient(colors: [Theme.violet.opacity(hover ? 0.8 : 0.45), .white.opacity(0.05)],
                               startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(L("Klik voor het volledige live dashboard"))
    }

    private func ssd(_ mbs: Double) -> String {
        mbs >= 1000 ? String(format: "%.1f GB/s", mbs / 1000) : String(format: "%.0f MB/s", mbs)
    }
}

/// One metric as a row: label, sparkline, current value.
private struct MiniRow: View {
    let label: String
    let value: String
    let color: Color
    let values: [Double]
    let maxY: Double?

    var body: some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 9, weight: .bold, design: .rounded)).foregroundStyle(color.opacity(0.9))
                .frame(width: 24, alignment: .leading)
            MiniSpark(values: values, color: color, maxY: maxY, glow: false).frame(height: 16)
            Text(value).font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.primary.opacity(0.85)).lineLimit(1).fixedSize()
        }
    }
}

/// A tiny area chart: gradient fill under a glowing line, scaled to maxY (or to the largest value).
struct MiniSpark: View {
    let values: [Double]
    let color: Color
    let maxY: Double?
    /// The glow under the line; off in the sidebar (see GaugeRing.lively)
    var glow = true

    var body: some View {
        GeometryReader { geo in
            let top = max(maxY ?? (values.max() ?? 1) * 1.15, 0.001)
            let step = geo.size.width / CGFloat(max(values.count - 1, 1))
            let pts = values.enumerated().map { i, v in
                CGPoint(x: CGFloat(i) * step, y: geo.size.height * (1 - CGFloat(min(v / top, 1))))
            }
            ZStack {
                Path { p in
                    guard let first = pts.first, let last = pts.last else { return }
                    p.move(to: CGPoint(x: first.x, y: geo.size.height))
                    pts.forEach { p.addLine(to: $0) }
                    p.addLine(to: CGPoint(x: last.x, y: geo.size.height))
                }
                .fill(LinearGradient(colors: [color.opacity(0.45), color.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                Path { p in
                    guard let first = pts.first else { return }
                    p.move(to: first)
                    pts.dropFirst().forEach { p.addLine(to: $0) }
                }
                .stroke(color, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                .shadow(color: color.opacity(glow ? 0.8 : 0), radius: glow ? 2 : 0)
            }
        }
    }
}

/// The pill at the top as a menu: start any downloaded model with one click, stop the one that runs, or go to Live or
/// Modellen. The one place to start a model, on every page.
struct ModelMenu: View {
    @Binding var pane: Pane?
    @EnvironmentObject var app: AppState
    @EnvironmentObject var engine: EngineController
    @EnvironmentObject var models: ModelStore

    var body: some View {
        Menu {
            let ready = models.catalog.models.filter { models.status($0.id).isComplete }
            if ready.isEmpty {
                Text(L("Nog geen model gedownload"))
            } else {
                Section(L("Start een model")) {
                    ForEach(ready, id: \.id) { m in
                        let active = engine.model?.id == m.id && engine.state != .stopped
                        Button { if app.mayStopModel() { Task { await app.startModel(m.id) } } } label: {
                            Label(m.name + "  " + m.totalSize.gbShort, systemImage: active ? "checkmark.circle.fill" : "play.circle")
                        }
                        .disabled(active)
                    }
                }
            }
            if engine.state != .stopped {
                Button(role: .destructive) { if app.mayStopModel() { engine.stop() } } label: { Label(L("Stop model"), systemImage: "stop.fill") }
            }
            Divider()
            if case .failed = engine.state { Button(L("Waarom? Bekijk de logging")) { pane = .logs } }
            Button(L("Modellen…")) { pane = .models }
            Button(L("Live-dashboard")) { pane = .live }
        } label: {
            EngineStatusPill()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

struct EngineStatusPill: View {
    @EnvironmentObject var app: AppState
    /// False: only the app's own engine, beside its Start and Stop.
    var all = true

    var body: some View {
        PillBody(engine: app.engine, fast: app.documentEngines.fast, images: app.images, all: all)
    }

    /// The first sentence, as far as the pill has room; its tip holds the rest.
    static func gist(_ why: String) -> String {
        let line = why.split(separator: "\n").first.map(String.init) ?? why
        let first = line.range(of: ". ").map { String(line[..<$0.lowerBound]) } ?? line
        return first.count > 60 ? first.prefix(58).trimmingCharacters(in: .whitespaces) + "…" : first
    }
}

/// Every model that is in memory, with what it does: the chat engine (Zwaar), the second engine (Snel) and the image model
/// while it draws. Green: runs; amber: loading; red: failed; grey: nothing in memory.
private struct PillBody: View {
    @ObservedObject var engine: EngineController
    @ObservedObject var fast: EngineController
    @ObservedObject var images: ImageMaker
    let all: Bool
    @EnvironmentObject var app: AppState

    private struct Part { let text: String; let color: Color; let rank: Int; var why: String? = nil }

    private func part(_ e: EngineController, role: String?) -> Part? {
        let name = e.model?.shortName ?? L("Model")
        switch e.state {
        case .running: return Part(text: role.map { L("\(name) actief (\($0))") } ?? L("\(name) actief"), color: Theme.mint, rank: 1)
        case .starting: return Part(text: role.map { L("\(name) laden… (\($0))") } ?? L("\(name) laden…"), color: Theme.amber, rank: 2)
        case .failed(let why): return Part(text: L("\(name): fout") + " · " + EngineStatusPill.gist(why), color: .red, rank: 3, why: why)
        case .stopping: return Part(text: role.map { L("\(name) ontladen… (\($0))") } ?? L("\(name) ontladen…"), color: Theme.status(.stopping), rank: 2)
        case .stopped: return nil
        }
    }

    private var parts: [Part] {
        // the role only matters when a second (fast) model runs beside the chat model
        let both = all && fast.state != .stopped
        var list = [part(engine, role: both ? L("Zwaar") : nil)].compactMap { $0 }
        guard all else { return list }
        if let p = part(fast, role: L("Snel")) { list.append(p) }
        if images.busy { list.append(Part(text: L("\(app.imageModel?.shortName ?? L("Beeld")) tekent"), color: Theme.mint, rank: 1)) }
        return list
    }

    var body: some View {
        let list = parts
        let color = list.max { $0.rank < $1.rank }?.color ?? .gray
        // loading or unloading: a gauge with the percentage in place of the dot
        let moving = [engine, fast].first { if case .starting = $0.state { return true }; return $0.state == .stopping }
        HStack(spacing: 7) {
            if let moving {
                LoadGauge(engine: moving, size: 13)
            } else {
                Circle().fill(color).frame(width: 8, height: 8).shadow(color: color, radius: 4)
            }
            Text(list.isEmpty ? L("Geen model · klik om te starten") : list.map(\.text).joined(separator: " · "))
                .font(.callout.weight(.medium)).lineLimit(1)
            if let moving { LoadGauge(engine: moving, size: 0, showsText: true).font(.callout.weight(.medium)).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 11).padding(.vertical, 5)
        .background(Theme.glass, in: Capsule())
        .overlay(Capsule().stroke(color.opacity(0.4), lineWidth: 1))
        .help(list.compactMap(\.why).first ?? L("Welk model er draait. Klik om een model te starten of te stoppen."))
    }
}

/// A phone or a colleague connected right now (Instellingen → Delen), beside the app's name. A click opens those settings.
struct ShareIndicator: View {
    @ObservedObject var activity: ShareActivity
    @Environment(\.openSettings) private var openSettings
    @AppStorage("settingsPane") private var settingsPane = SettingsPane.chat.rawValue

    var body: some View {
        let peers = activity.connected
        if !peers.isEmpty {
            Button {
                settingsPane = SettingsPane.share.rawValue
                openSettings()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: peers.contains { $0.kind == .phone } ? "iphone" : "person.2.fill")
                    if peers.count > 1 { Text(verbatim: "\(peers.count)") }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.mint)
                .padding(.horizontal, 7).padding(.vertical, 4)
                .background(Capsule().fill(Theme.mint.opacity(0.16)))
            }
            .buttonStyle(.plain)
            .help(L("Nu verbonden: \(peers.map(Self.name).joined(separator: ", "))"))
            .accessibilityLabel(L("Nu verbonden: \(peers.map(Self.name).joined(separator: ", "))"))
        }
    }

    static func name(_ p: Connections.Peer) -> String {
        switch p.kind {
        case .phone: return p.name
        case .colleague: return L("Chatpagina op \(p.name)")
        case .program: return L("Programma op \(p.name)")
        }
    }
}
