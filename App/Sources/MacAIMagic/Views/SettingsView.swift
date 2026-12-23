import SwiftUI

/// The settings as System Settings shows them: a sidebar of panes with a coloured icon, and the pane beside it with its
/// title on top. Every switch says right below it what it does.
enum SettingsPane: String, CaseIterable, Identifiable {
    case chat, workspace, engine, system, connectors, tasks, agent, telegram, share
    var id: String { rawValue }

    var title: String {
        switch self {
        case .chat: return L("Chat")
        case .workspace: return L("Werkmap")
        case .engine: return L("Engine")
        case .system: return L("Systeembeheer")
        case .connectors: return L("Connectors")
        case .tasks: return L("Taken")
        case .agent: return L("Agent")
        case .telegram: return L("Telegram")
        case .share: return L("Delen")
        }
    }

    var subtitle: String {
        switch self {
        case .chat: return L("Taal, nadenken en hoe het model antwoordt")
        case .workspace: return L("Bestanden en commando's in een map op deze Mac")
        case .engine: return L("Context, snelheid, geheugen en de server")
        case .system: return L("Skills, de app zelf en deze Mac")
        case .connectors: return L("Andere programma's als gereedschap (MCP)")
        case .tasks: return L("Heartbeat, taken en de menubalk")
        case .agent: return L("Mail, de browser, apps en spraak")
        case .telegram: return L("Met het model praten via Telegram")
        case .share: return L("Collega's en VS Code op het netwerk")
        }
    }

    var symbol: String {
        switch self {
        case .chat: return "bubble.left.and.bubble.right.fill"
        case .workspace: return "folder.fill"
        case .engine: return "cpu.fill"
        case .system: return "gearshape.2.fill"
        case .connectors: return "puzzlepiece.extension.fill"
        case .tasks: return "clock.badge.checkmark.fill"
        case .agent: return "wand.and.stars"
        case .telegram: return "paperplane.fill"
        case .share: return "network"
        }
    }

    var color: Color {
        switch self {
        case .chat: return Theme.accent
        case .workspace: return Theme.amber
        case .engine: return Theme.violet
        case .system: return .gray
        case .connectors: return Theme.mint
        case .tasks: return .orange
        case .agent: return Theme.pink
        case .telegram: return Theme.cyan
        case .share: return .indigo
        }
    }
}

/// A rounded square with a white symbol, as in System Settings.
struct PaneIcon: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 22

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(LinearGradient(colors: [color.opacity(0.95), color.opacity(0.7)], startPoint: .top, endPoint: .bottom))
            .frame(width: size, height: size)
            .overlay(Image(systemName: symbol).font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(.white))
            .shadow(color: color.opacity(0.35), radius: 2, y: 1)
    }
}

/// A switch with what it does right below its name.
struct DetailToggle: View {
    let title: String
    var detail: String? = nil
    @Binding var isOn: Bool

    init(_ title: String, detail: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        self._isOn = isOn
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// A warning in a form: orange, with a sign, so it is not read as one more explanation.
struct FormWarning: View {
    let text: String
    var body: some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .font(.caption)
        .foregroundStyle(.primary.opacity(0.85))
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.orange.opacity(0.12)))
    }
}

struct SettingsView: View {
    @EnvironmentObject var settings: Settings
    @AppStorage("settingsPane") private var paneName = SettingsPane.chat.rawValue

    private var pane: SettingsPane { SettingsPane(rawValue: paneName) ?? .chat }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(spacing: 0) {
                header
                content
                    .formStyle(.grouped)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 820, idealWidth: 900, minHeight: 600, idealHeight: 720)
    }

    private var sidebar: some View {
        List(selection: Binding(get: { pane }, set: { if let p = $0 { paneName = p.rawValue } })) {
            ForEach(SettingsPane.allCases) { p in
                HStack(spacing: 9) {
                    PaneIcon(symbol: p.symbol, color: p.color)
                    Text(p.title)
                }
                .padding(.vertical, 2)
                .tag(p)
            }
        }
        .listStyle(.sidebar)
        .frame(width: 210)
    }

    private var header: some View {
        HStack(spacing: 12) {
            PaneIcon(symbol: pane.symbol, color: pane.color, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(pane.title).font(.title2.weight(.semibold))
                Text(pane.subtitle).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 4)
    }

    @ViewBuilder private var content: some View {
        switch pane {
        case .chat: chatPane
        case .workspace: workspacePane
        case .engine: enginePane
        case .system: systemPane
        case .connectors: ConnectorsView()
        case .tasks: TasksSettingsView()
        case .agent: AgentSettingsView()
        case .telegram: TelegramSettingsView()
        case .share: ShareSettingsView()
        }
    }

    // MARK: - Chat

    private var chatPane: some View {
        Form {
            Section(L("Taal")) {
                Picker(L("Taal van de app"), selection: $settings.language) {
                    ForEach(AppLanguage.allCases) { Text($0.name).tag($0.rawValue) }
                }
                Text(L("Ook het model krijgt zijn instructies in deze taal."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L("Antwoorden")) {
                Picker(L("Denkniveau"), selection: $settings.reasoningEffort) {
                    Text(L("Laag")).tag("low"); Text(L("Gemiddeld")).tag("medium")
                    Text(L("Hoog")).tag("high"); Text(L("Maximaal")).tag("max")
                }
                .pickerStyle(.segmented)
                VStack(alignment: .leading, spacing: 4) {
                    Picker(L("Maximaal nadenken"), selection: $settings.thinkingBudget) {
                        ForEach([4_000, 8_000, 16_000, 32_000], id: \.self) { Text(L("\($0.formatted()) tokens")).tag($0) }
                        Text(L("Onbeperkt")).tag(0)
                    }
                    Text(L("Geldt voor Denken: hoog. Daarna schrijft het model zijn antwoord. Zonder grens kan een model bij een lastige vraag blijven twijfelen en nooit antwoorden. Laag is 2.000 tokens, normaal 8.000."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                LabeledContent(L("Temperatuur")) {
                    HStack(spacing: 10) {
                        Text(L("Precies")).font(.caption).foregroundStyle(.secondary)
                        Slider(value: $settings.temperature, in: 0...1.5, step: 0.1).frame(maxWidth: 220)
                        Text(L("Creatief")).font(.caption).foregroundStyle(.secondary)
                        Text(settings.temperature, format: .number.precision(.fractionLength(1)))
                            .monospacedDigit().frame(width: 28, alignment: .trailing)
                    }
                }
            }
            Section {
                TextEditor(text: $settings.systemPrompt)
                    .font(.body)
                    .frame(minHeight: 70, maxHeight: 160)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
                    .overlay(alignment: .topLeading) {
                        if settings.systemPrompt.isEmpty {
                            Text(L("Bijvoorbeeld: antwoord kort en zakelijk, en gebruik geen Engelse woorden.")).foregroundStyle(.tertiary)
                                .padding(.horizontal, 11).padding(.vertical, 6).allowsHitTesting(false)
                        }
                    }
                HStack(alignment: .firstTextBaseline) {
                    Text(L("Algemene notities voor het model (MACAIMAGIC.md), in elk gesprek. Een werkmap kan er een eigen MACAIMAGIC.md bij hebben."))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("Open bestand")) {
                        let url = Paths.generalNotes
                        if !FileManager.default.fileExists(atPath: url.path) {
                            try? L("# Notities voor het model\n\nSchrijf hier wat het model in elk gesprek moet weten.\n").write(to: url, atomically: true, encoding: .utf8)
                        }
                        NSWorkspace.shared.open(url)
                    }
                }
            } header: {
                Text(L("Systeemprompt"))
            }
            MemorySection()
            Section(L("Web zoeken")) {
                SecureField(L("Brave Search API-sleutel (optioneel)"), text: $settings.braveKey)
                Label(settings.braveKey.isEmpty ? L("Zonder sleutel zoekt MacAIMagic via DuckDuckGo.") : L("Zoekt via Brave Search."),
                      systemImage: settings.braveKey.isEmpty ? "magnifyingglass" : "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Werkmap

    private var workspacePane: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: settings.workspace.isEmpty ? "folder.badge.questionmark" : "folder.fill")
                        .font(.title2).foregroundStyle(Theme.amber)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(settings.workspace.isEmpty ? L("Nog geen werkmap") : URL(fileURLWithPath: settings.workspace).lastPathComponent)
                            .font(.headline)
                        Text(settings.workspace.isEmpty ? L("Nog geen werkmap gekozen (knop in de chat).")
                             : settings.workspace.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    if !settings.workspace.isEmpty {
                        Button(L("Toon in Finder")) {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: settings.workspace)])
                        }
                    }
                    Button(L("Kies map…")) { chooseWorkspace() }
                }
                .padding(.vertical, 4)
            } header: {
                Text(L("Map voor een nieuw gesprek"))
            } footer: {
                Text(L("Elk gesprek kan een eigen map hebben: kies hem met de mapknop in de chat.")).font(.caption).foregroundStyle(.secondary)
            }
            Section(L("Wat het model mag")) {
                DetailToggle(L("Bestanden en commando's in de werkmap"), isOn: $settings.workspaceTools)
                Picker(L("Lezen (mappen en bestanden)"), selection: $settings.rightRead) { rightOptions }
                Picker(L("Schrijven (bestanden maken en aanpassen)"), selection: $settings.rightWrite) { rightOptions }
                Picker(L("Uitvoeren (commando's, scripts, apps)"), selection: $settings.rightRun) { rightOptions }
                if settings.rightWrite == "allow" || settings.rightRun == "allow" {
                    FormWarning(text: L("Let op: het model kan dan zonder te vragen bestanden in de werkmap wijzigen of commando's uitvoeren."))
                }
            }
            .disabled(false)
            Section(L("Afscherming van commando's")) {
                DetailToggle(L("Voer commando's afgeschermd uit"),
                             detail: L("Een commando van het model schrijft alleen in de werkmap, tijdelijke mappen en buildcaches, en kan je sleutels, wachtwoorden, browserprofielen en mail niet lezen. macOS bewaakt dit, ook in de Studio."),
                             isOn: $settings.sandboxCommands)
                DetailToggle(L("Commando's mogen het internet op"),
                             detail: L("Uit: een commando bereikt alleen deze Mac, zoals een testserver of VICE."),
                             isOn: $settings.sandboxNetwork)
                    .disabled(!settings.sandboxCommands)
                if !settings.sandboxCommands {
                    FormWarning(text: L("Let op: een commando kan nu alles lezen en wijzigen wat jij ook kunt."))
                }
            }
            Section(L("Bestanden terugzetten")) {
                DetailToggle(L("Bewaar een momentopname voor elke stap die bestanden wijzigt"),
                             detail: L("Onder een antwoord zie je dan wat er veranderde, en je zet het met een knop terug. De momentopnamen staan los van je eigen git, 30 dagen lang."),
                             isOn: $settings.fileSnapshots)
                SnapshotSize()
            }
            Section(L("Lange taken")) {
                DetailToggle(L("Bewaar wat het model leert in MACAIMAGIC.md, zodat het fouten niet twee keer maakt"), isOn: $settings.learnFromChats)
                DetailToggle(L("Ga door zonder te pauzeren (niet na 200 stappen stoppen)"),
                             detail: L("Het model werkt door tot het klaar is. Met de stopknop houd je het altijd tegen."),
                             isOn: $settings.noStepLimit)
            }
        }
    }

    private func chooseWorkspace() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L("Kies")
        if !settings.workspace.isEmpty { panel.directoryURL = URL(fileURLWithPath: settings.workspace) }
        if panel.runModal() == .OK, let url = panel.url { settings.workspace = url.path }
    }

    // MARK: - Engine

    private var enginePane: some View {
        Form {
            Section(L("Model")) {
                VStack(alignment: .leading, spacing: 4) {
                    Picker(L("Context"), selection: $settings.contextSize) {
                        Text("32K").tag(32_768); Text("64K").tag(65_536)
                        Text("128K").tag(131_072); Text("256K").tag(262_144)
                        Text("512K").tag(524_288); Text("1M").tag(1_048_576)
                    }
                    .pickerStyle(.segmented)
                    Text(L("Meer context kost geheugen (KV-cache en rekenbuffers): bij 1M ~23 GB voor DeepSeek, ~20 GB voor GLM. Qwen gaat tot 256K. Een vol gesprek wordt automatisch samengevat."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                DetailToggle(L("Afbeeldingen (vision, 1 GB extra)"), isOn: $settings.vision)
            }
            Section(L("Snelheid")) {
                DetailToggle(L("Sneller schrijven met MTP (GLM en Qwen)"), isOn: $settings.mtp)
                DetailToggle(L("Herhaalde tekst sneller schrijven"),
                             detail: L("Neemt het model tekst over die al in het gesprek staat, zoals code die het aanpast of een bestand dat het herschrijft, dan schrijft het die in grote stukken tegelijk: tot vier keer zo snel. Het antwoord blijft hetzelfde. Werkt bij elk model dat helemaal in het geheugen past, met of zonder MTP, en geldt na het herstarten van de engine."),
                             isOn: $settings.ngramMod)
                DetailToggle(L("Experts rechtstreeks van de SSD lezen (proef)"),
                             detail: L("Voor een model dat groter is dan het geheugen: wat het van de SSD leest, komt dan niet ook nog in het bestandsgeheugen van macOS. Gemeten met 32 GB: een lange vraag leest het ongeveer 14% sneller, maar het schrijft ongeveer 13% langzamer. Het antwoord blijft hetzelfde. Geldt na het herstarten van de engine."),
                             isOn: $settings.directExperts)
                DetailToggle(L("Gesprekken in de engine bewaren"),
                             detail: L("Wat de engine van een gesprek gelezen heeft, gaat naar de SSD als een ander gesprek of een taak het model krijgt, of als de engine stopt. Verder gaan leest het dan niet opnieuw: bij DeepSeek scheelt dat minuten. Hooguit 40 GB, de oudste gaan eerst."),
                             isOn: $settings.keepEngineMemory)
                HStack {
                    Spacer()
                    Button(L("Wis (\(SlotKeeper.usedText))")) {
                        if Confirm.ask(L("Bewaarde gesprekken in de engine wissen?"), L("Je gesprekken zelf blijven; het model leest ze bij de volgende vraag opnieuw."), yes: L("Wissen")) { SlotKeeper.clearAll() }
                    }.controlSize(.small)
                }
            }
            SplashSection()
            Section(L("Opstarten")) {
                DetailToggle(L("Engine starten bij openen app"), isOn: $settings.autoStart)
                DetailToggle(L("Bewegende achtergrond"), isOn: $settings.animatedBackground)
            }
            Section(L("Server")) {
                TextField(L("Adres"), text: $settings.host)
                TextField(L("Poort"), value: $settings.port, format: .number.grouping(.never))
                SecureField(L("API-sleutel (leeg = alleen deze Mac)"), text: $settings.apiKey)
                LabeledContent(L("Adres van de engine")) {
                    Text(verbatim: "http://\(settings.host.isEmpty ? "127.0.0.1" : settings.host):\(settings.port)/v1")
                        .font(.callout.monospaced()).textSelection(.enabled).foregroundStyle(.secondary)
                }
                if ["0.0.0.0", "::", "*"].contains(settings.host.trimmingCharacters(in: .whitespaces)) && settings.apiKey.isEmpty {
                    FormWarning(text: L("Gebruik 0.0.0.0 alleen met een API-sleutel: anders kan iedereen in het netwerk het model gebruiken. Voor collega's is Delen veiliger."))
                }
                Text(L("Wijzigingen gelden na het herstarten van de engine. Gebruik 0.0.0.0 alleen met een API-sleutel."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Systeembeheer

    private var systemPane: some View {
        Form {
            Section {
                HStack {
                    Text(L("Het model kan deze Mac voor je bekijken en instellen. Een wijziging keur je eerst goed, en het model kan hem weer ongedaan maken."))
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    HelpButton(topic: "sysadmin")
                }
            }
            Section(L("Skills")) {
                DetailToggle(L("Skills: instructies per onderwerp, met geteste commando's"),
                             detail: L("Eigen skills: een map met een SKILL.md erin. Een eigen skill met dezelfde naam vervangt de ingebouwde."),
                             isOn: $settings.skills)
                HStack {
                    Spacer()
                    Button(L("Open map")) {
                        try? FileManager.default.createDirectory(at: Paths.userSkills, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(Paths.userSkills)
                    }
                }
            }
            Section(L("De app")) {
                DetailToggle(L("Het model kent de app en mag er dingen in doen"),
                             detail: L("Het model leest de hulp en de stand van de app, en doet wat je vraagt: een model downloaden of kiezen, de engine starten, een instelling wijzigen, een scherm openen, een skill maken. Een wijziging komt eerst op een kaart; een model verwijderen vraagt altijd. Zijn eigen rechten en sleutels kan het niet wijzigen."),
                             isOn: $settings.appTools)
            }
            Section(L("Deze Mac")) {
                DetailToggle(L("Het model mag deze Mac bekijken en instellen"),
                             detail: L("Wijzigingen met beheerdersrechten vragen altijd eerst, en daarna vraagt macOS om je wachtwoord. Gevoelige instellingen krijgen een waarschuwing. Vraag het model om een wijziging ongedaan te maken."),
                             isOn: $settings.systemManagement)
                Picker(L("Systeem lezen (diagnose)"), selection: $settings.rightSystemRead) { rightOptions }
                    .disabled(!settings.systemManagement)
                Picker(L("Systeem wijzigen (een plan dat je goedkeurt)"), selection: $settings.rightSystemChange) { rightOptions }
                    .disabled(!settings.systemManagement)
                if settings.rightSystemChange == "allow" {
                    FormWarning(text: L("Let op: het model kan dan zonder te vragen instellingen van je gebruiker wijzigen."))
                }
            }
        }
    }

    @ViewBuilder private var rightOptions: some View {
        Text(L("Toestaan")).tag("allow")
        Text(L("Eerst vragen")).tag("ask")
        Text(L("Weigeren")).tag("deny")
    }
}

/// Splash, a second engine for some models on an M3 or newer (SplashRuntime): the switch, install and remove.
/// How much the snapshots of the work folders take, and a button to remove them.
private struct SnapshotSize: View {
    @State private var size: UInt64 = 0
    @State private var asking = false

    var body: some View {
        HStack {
            Text(L("Momentopnamen op deze Mac: \(size.gb)"))
            Spacer()
            Button(L("Verwijder"), role: .destructive) { asking = true }.disabled(size == 0)
        }
        .task { await measure() }
        .confirmationDialog(L("Alle momentopnamen verwijderen?"), isPresented: $asking) {
            Button(L("Verwijder"), role: .destructive) { FileSnapshots.shared.removeAll(); Task { await measure() } }
        } message: { Text(L("Je bestanden zelf blijven zoals ze zijn; eerdere wijzigingen kun je daarna niet meer terugzetten.")) }
    }

    private func measure() async { size = await Task.detached { FileSnapshots.shared.sizeOnDisk() }.value }
}

struct SplashSection: View {
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var app: AppState
    @ObservedObject private var runtime = SplashRuntime.shared
    @State private var size: UInt64 = 0
    @State private var askRemove = false

    var body: some View {
        Section(L("Splash")) {
            if case .unavailable(let why) = runtime.state {
                Text(why).font(.caption).foregroundStyle(.secondary)
            } else {
                Toggle(L("Splash gebruiken waar het kan"), isOn: $settings.splash)
                Text(L("Een tweede engine, van incoAI, voor Qwen3.6 (ook de Heretic), Qwen3.8-27B, Qwen3.8-Flash-Next, Qwen4, Inkling-2-Mini en Muse-Glimmer. Gemeten op een M3 Max met Qwen3.6: even snel op gewone tekst, 40 tot 100% sneller op code en met nadenken. Op een M4 Max met Qwen4: 36 tot 40% sneller op een verhaal, 64 tot 96% op code en meer dan twee keer zo snel met nadenken. Een model draait erop als zijn gokmodel gedownload is (bij Modellen) en het helemaal in het geheugen past. Andere modellen, een cluster en een model dat van de SSD leest blijven op de eigen engine. Geldt na het herstarten van de engine."))
                    .font(.caption).foregroundStyle(.secondary)
                status
            }
            Link(L("Splash op GitHub (open source, Apache-2.0)"), destination: URL(string: "https://github.com/incoai/splash")!)
                .font(.caption)
        }
        .onAppear { runtime.refresh(); measure() }
        .alert(L("Splash verwijderen?"), isPresented: $askRemove) {
            Button(L("Verwijder"), role: .destructive) { runtime.remove(); measure() }
            Button(L("Annuleer"), role: .cancel) {}
        } message: {
            Text(L("De engine en wat hij voor je modellen voorbereidde (\(size.gbShort)) gaan van de schijf. De gokmodellen blijven bij hun modellen; de modellen draaien dan weer op de eigen engine."))
        }
    }

    @ViewBuilder private var status: some View {
        switch runtime.state {
        case .notInstalled:
            HStack {
                Text(L("Niet geïnstalleerd")).foregroundStyle(.secondary)
                Spacer()
                Button(L("Installeer Splash (\(runtime.download?.size.gbShort ?? ""))")) {
                    Task { await runtime.install(); measure() }
                }
            }
        case .installing(let step):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(step).foregroundStyle(.secondary)
            }
        case .installed:
            HStack {
                Label(L("Splash \(runtime.version ?? "") geïnstalleerd · \(size.gbShort)"), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Theme.mint)
                Spacer()
                Button(L("Verwijder")) { askRemove = true }
                    .disabled(splashRuns)
                    .help(splashRuns ? L("Stop het model eerst.") : L("Verwijder Splash"))
            }
        case .failed(let why):
            Text(why).font(.caption).foregroundStyle(Theme.pink).textSelection(.enabled)
            Button(L("Opnieuw installeren")) { Task { await runtime.install(); measure() } }
        case .unavailable:
            EmptyView()
        }
    }

    /// A model runs on Splash now: its files cannot go.
    private var splashRuns: Bool { app.engine.kind == .splash && app.engine.state != .stopped }

    private func measure() {
        size = runtime.isInstalled ? runtime.sizeOnDisk() : 0
    }
}
