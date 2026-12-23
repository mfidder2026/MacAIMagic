import SwiftUI

/// The models: one card each (download, select, start), then the selected model's plan, engine and API.
struct ModelsView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var engine: EngineController
    @EnvironmentObject var models: ModelStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 14) {
                    Image(systemName: "square.stack.3d.up.fill").font(.system(size: 26, weight: .bold)).foregroundStyle(Theme.brand)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Modellen")).font(.system(size: 30, weight: .bold, design: .rounded))
                        Text(L("\(app.system.chip) · \(app.system.physicalMemory >> 30) GB unified · \(app.system.freeDisk.gbShort) vrij op schijf"))
                            .foregroundStyle(.secondary)
                    }
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 18), GridItem(.flexible(), spacing: 18)], spacing: 18) {
                    ForEach(models.catalog.all) { m in ModelCard(model: m) }
                }
                if let plan = app.plan {
                    PlanStrip(plan: plan)
                    PlanDetails(plan: plan)
                }
                EngineCard()
                APICard()
                FolderCard()
            }
            .padding(28)
        }
        .onChange(of: models.status(app.selectedModelID).headersAvailable) { _, ok in if ok { app.loadIndex() } }
        .onAppear { app.refreshSystem(); app.loadIndex() }
    }
}

struct ModelCard: View {
    let model: ModelInfo
    @EnvironmentObject var app: AppState
    @EnvironmentObject var engine: EngineController
    @EnvironmentObject var models: ModelStore
    @State private var hover = false
    @State private var askDelete = false
    @State private var deleteProblem: String?
    @ObservedObject private var splash = SplashRuntime.shared
    @ObservedObject private var settings = Settings.shared

    /// This Mac can run the model on Splash (M3 or newer, macOS 26.4, a model Splash knows, whole in memory: what streams
    /// from the SSD runs on the own engine), the switch is on: then its draft is offered.
    private var splashOffered: Bool {
        guard model.splash != nil, !makesImages, settings.splash, fitsWhole else { return false }
        if case .unavailable = splash.state { return false }
        return true
    }
    /// Splash runs this model when it starts now: the rule of the engine start, so the badge never promises what the start
    /// does not do (helpers taking part, a model streamed from the SSD, a Splash start that failed on it before).
    private var runsOnSplash: Bool {
        !makesImages && AppState.engineKind(splashUsable: splash.usable, hasSplash: model.splash != nil, draftReady: status.splashReady,
                                            fitsInMemory: fitsWhole, cluster: app.cluster.rpcArgument != nil,
                                            refused: app.splashRefused.contains(model.id)) == .splash
    }
    /// The plan of the chosen model; for the others the card's own estimate (a plan is made only for the chosen model).
    private var fitsWhole: Bool {
        if app.selectedModelID == model.id, let plan = app.plan { return plan.fitsInMemory }
        if case .fits = fit { return true }
        return false
    }
    private var splashKey: String { ModelStore.splashKey(model.id) }

    private var status: ModelStore.ModelStatus { models.status(model.id) }
    /// Makes images instead of chatting: chosen apart, for the page Beeld.
    private var makesImages: Bool { models.catalog.images.contains(model) }
    private var selected: Bool { makesImages ? app.imageModel?.id == model.id : app.selectedModelID == model.id }
    /// Running now: then it cannot be deleted.
    private var inUse: Bool {
        if makesImages { return app.images.busy }
        let active = engine.state.isRunning || { if case .starting = engine.state { return true }; return false }()
        let fast = app.documentEngines.fast
        return (active && engine.model?.id == model.id) || (fast.state != .stopped && fast.model?.id == model.id)
    }

    /// The documents module's fast model: chosen here, or the one it picks itself.
    private var isFast: Bool { !makesImages && app.documentEngines.fastChoice?.id == model.id }
    private var running: Bool { engine.model?.id == model.id && engine.state.isRunning }
    /// Does the model fit in this Mac's memory, stream from the SSD, or not run here at all?
    private var fit: MemoryPlanner.Fit { MemoryPlanner.fit(model, physical: app.system.physicalMemory) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                ZStack {
                    Circle().stroke(.white.opacity(0.08), lineWidth: 5)
                    Circle().trim(from: 0, to: status.fraction)
                        .stroke(Theme.familyGradient(model.family), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .shadow(color: Theme.family(model.family).opacity(0.7), radius: 5)
                    Image(systemName: status.isComplete ? "checkmark" : (models.downloading.contains(model.id) ? "arrow.down" : "icloud.and.arrow.down"))
                        .font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.family(model.family))
                }
                .frame(width: 46, height: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.name).font(.system(.title3, design: .rounded).weight(.bold))
                    Text(L(key: model.summary)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if running {
                    Text(engine.kind == .splash ? L("ACTIEF · SPLASH") : L("ACTIEF")).font(.caption2.weight(.heavy)).padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Theme.mint.opacity(0.2), in: Capsule()).foregroundStyle(Theme.mint)
                }
            }
            HStack(spacing: 8) {
                Badge(text: model.totalSize.gbShort, icon: "externaldrive")
                switch fit {
                case .fits: Badge(text: L("Past in geheugen"), icon: "memorychip", color: Theme.mint)
                case .streams:
                    Badge(text: L("Streamt van SSD"), icon: "bolt.horizontal", color: Theme.amber)
                    if MemoryPlanner.isSmallMac(app.system.physicalMemory) {
                        Badge(text: L("Op \(app.system.physicalMemory >> 30) GB niet gemeten, kan traag zijn"), icon: "speedometer", color: Theme.amber)
                    } else if let speed = model.speedOn32GB, app.system.physicalMemory < MemoryPlanner.roomyMemory {
                        Badge(text: L("\(speed) tok/s op 32 GB"), icon: "speedometer", color: Theme.amber)
                    }
                case .tooBig: Badge(text: L("Waarschijnlijk te krap voor deze Mac, niet gemeten"), icon: "exclamationmark.triangle", color: Theme.amber)
                }
                if makesImages { Badge(text: L("Afbeeldingen"), icon: "photo", color: Theme.violet) }
                if status.vision?.complete == true { Badge(text: L("Vision"), icon: "eye") }
                if model.hasMTP { Badge(text: "MTP", icon: "forward.fill", color: Theme.violet) }
                if runsOnSplash {
                    Badge(text: "Splash", icon: "bolt.circle", color: Theme.mint)
                        .help(L("Dit model draait op deze Mac op Splash: sneller, vooral in code en nadenken."))
                }
            }
            if !status.isComplete {
                ProgressView(value: status.fraction).tint(Theme.family(model.family))
                HStack {
                    Text(L("\(status.have.gbShort) van \(status.expected.gbShort)")).font(.caption).foregroundStyle(.secondary)
                    if let eta = models.etaSeconds(model.id) {
                        Text(L("· \(String(format: "%.0f MB/s", models.speed / 1e6)) · nog \(duration(eta))")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
            if models.checking.contains(model.id) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(L("Op update controleren…")).font(.caption).foregroundStyle(.secondary)
                }
            } else if let result = models.checkResult[model.id], !models.downloading.contains(model.id) || result.good {
                Text(result.text).font(.caption).foregroundStyle(result.good ? Theme.mint : Theme.amber).fixedSize(horizontal: false, vertical: true)
            } else if status.updateAvailable && !models.downloading.contains(model.id) {
                Text(L("Er is een nieuwere versie van dit model. Update downloadt alleen de bestanden die anders zijn (\(status.updateBytes.gbShort)); tot dan werkt de versie die er staat."))
                    .font(.caption).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
            }
            if splashOffered && status.isComplete && !status.splashReady { splashDraftRow }
            if let problem = models.lastError[model.id] ?? deleteProblem {
                Text(problem).font(.caption).foregroundStyle(Theme.pink).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                // not here: Download; here: Controleer op update, which updates at once when there is one
                if models.downloading.contains(model.id) {
                    Button(L("Pauzeer")) { models.stopDownload(model.id) }
                } else if !status.isComplete {
                    Button { models.startDownload(model.id) } label: { Label(L("Download"), systemImage: "arrow.down.circle.fill") }
                        .buttonStyle(.borderedProminent).tint(Theme.family(model.family))
                } else if status.updateAvailable {
                    Button { models.startDownload(model.id) } label: { Label(L("Update"), systemImage: "arrow.triangle.2.circlepath") }
                        .buttonStyle(.borderedProminent).tint(Theme.amber)
                } else {
                    Button { models.checkForUpdate(model.id) } label: { Label(L("Controleer op update"), systemImage: "arrow.triangle.2.circlepath") }
                        .disabled(models.checking.contains(model.id))
                        .help(L("Vergelijkt de bestanden op deze Mac met deze versie van MacAIMagic en vraagt de server of er iets nieuws is. Duurt enkele seconden; een update begint meteen."))
                }
                if status.have > 0 && !models.downloading.contains(model.id) {
                    Button { askDelete = true } label: { Image(systemName: "trash") }
                        .help(inUse ? L("Stop het model eerst.") : L("Verwijder model"))
                        .disabled(inUse)
                }
                Spacer()
                // the same three roles on every card: heavy and fast for a model that chats, images for one that draws
                if makesImages {
                    RoleButton(title: L("Afbeeldingen"), icon: "photo", on: selected, color: Theme.family(model.family)) {
                        Settings.shared.imageModel = model.id
                        app.objectWillChange.send()
                    }
                } else {
                    RoleButton(title: L("Snel"), icon: "bolt.fill", on: isFast, color: Theme.family(model.family)) {
                        // the chosen one again: back to the automatic choice
                        Settings.shared.fastModel = isFast && !Settings.shared.fastModel.isEmpty ? "" : model.id
                        app.objectWillChange.send()
                    }
                    .disabled(selected || !status.isComplete)
                    .help(selected ? L("Dit is het zware model.") : L("Het snelle model doet in Documenten het kleine werk: notities, spelling, korter maken."))
                    // the one thing to do with a downloaded model: start it (another one stops)
                    if running {
                        Button(role: .destructive) { if app.mayStopModel() { engine.stop() } } label: { Label(L("Stop"), systemImage: "stop.fill") }
                            .buttonStyle(.bordered)
                    } else if engine.model?.id == model.id, case .starting = engine.state {
                        ProgressView().controlSize(.small)
                        Text(L("Laden…")).font(.callout).foregroundStyle(.secondary)
                    } else if status.isComplete {
                        Button {
                            if Settings.shared.fastModel == model.id { Settings.shared.fastModel = "" }
                            if app.mayStopModel() { Task { await app.startModel(model.id) } }
                        } label: { Label(L("Start dit model"), systemImage: "play.fill") }
                            .buttonStyle(.borderedProminent).tint(Theme.family(model.family))
                            .help(L("Laadt dit model; een ander model dat draait, stopt eerst."))
                    }
                }
            }
        }
        .padding(18)
        .background(Theme.glass, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(selected ? AnyShapeStyle(Theme.familyGradient(model.family)) : AnyShapeStyle(.white.opacity(0.08)),
                                                           lineWidth: selected ? 2 : 1))
        .shadow(color: Theme.family(model.family).opacity(selected ? 0.35 : (hover ? 0.2 : 0.05)), radius: selected ? 22 : 12)
        .scaleEffect(hover ? 1.01 : 1)
        .animation(.spring(response: 0.35), value: hover)
        .onHover { hover = $0 }
        .alert(L("\(model.name) verwijderen?"), isPresented: $askDelete) {
            Button(L("Verwijder model"), role: .destructive) {
                deleteProblem = models.deleteModel(model.id)
                app.loadIndex()
            }
            Button(L("Annuleer"), role: .cancel) {}
        } message: {
            Text(L("De map van dit model met alle bestanden (\(status.have.gbShort)) wordt van de schijf verwijderd: \(Paths.modelDir(model.id).path). Je kunt het model later opnieuw downloaden."))
        }
    }

    /// Splash needs the model's draft beside it (about 1 GB, 3.85 GB for Qwen3.8-27B; its size is in the catalog): downloaded here on request.
    @ViewBuilder private var splashDraftRow: some View {
        let size = model.splash?.draftSize ?? 0
        if models.downloading.contains(splashKey) {
            let have = status.splashDraft.reduce(UInt64(0)) { $0 + $1.have }
            ProgressView(value: size == 0 ? 0 : min(1, Double(have) / Double(size))).tint(Theme.mint)
            HStack {
                Text(L("Gokmodel voor Splash: \(have.gbShort) van \(size.gbShort)")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L("Pauzeer")) { models.stopDownload(splashKey) }.controlSize(.small)
            }
        } else if splash.state == .installed {
            Button { models.startDownload(model.id, splash: true) } label: {
                Label(L("Sneller met Splash: gokmodel downloaden (\(size.gbShort))"), systemImage: "bolt.circle")
            }
            .controlSize(.small)
            .help(L("Een klein model dat de volgende woorden raadt; Splash controleert ze in één keer. Daarmee schrijft dit model sneller, vooral code en nadenken."))
        } else {
            Text(L("Sneller met Splash: installeer het in Instellingen → Engine."))
                .font(.caption).foregroundStyle(.secondary)
        }
        if let problem = models.lastError[splashKey] {
            Text(problem).font(.caption).foregroundStyle(Theme.pink).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func duration(_ s: Double) -> String {
        s > 3600 ? String(format: "%.0f u %.0f min", (s / 3600).rounded(.down), s.truncatingRemainder(dividingBy: 3600) / 60)
                 : String(format: "%.0f min", s / 60)
    }
}

struct Badge: View {
    let text: String
    var icon: String? = nil
    var color: Color = .secondary

    var body: some View {
        HStack(spacing: 4) {
            if let icon { Image(systemName: icon) }
            Text(text)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(color.opacity(0.14), in: Capsule())
        .foregroundStyle(color == .secondary ? Color.secondary : color)
    }
}

struct PlanDetails: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var engine: EngineController
    let plan: MemoryPlan

    var body: some View {
        GlassCard(title: L("Geheugenplan"), icon: "memorychip", glow: Theme.violet) {
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                GridRow { Text(L("Vaste gewichten (GPU)")).foregroundStyle(.secondary); Text(plan.dense.gb) }
                if plan.expertCache > 0 {
                    GridRow { Text(L("Expert-cache (GPU)")).foregroundStyle(.secondary); Text(plan.expertCache.gb + L(" · de experts die het gesprek het meest gebruikt")) }
                    GridRow { Text(L("Experts van de SSD")).foregroundStyle(.secondary); Text(plan.streamedExperts.gb + L(" · alleen als een woord ze nodig heeft")) }
                } else {
                    GridRow { Text(L("Experts op de GPU")).foregroundStyle(.secondary); Text(plan.gpuExperts.gb) }
                    GridRow {
                        Text(L("Experts via CPU")).foregroundStyle(.secondary)
                        Text(plan.cpuMoELayers == 0 ? L("geen") : L("\(plan.cpuExperts.gb) · \(plan.cpuMoELayers) lagen"))
                    }
                }
                if !plan.tensorSplit.isEmpty {
                    GridRow { Text(L("Lagen per Mac")).foregroundStyle(.secondary); Text(plan.tensorSplit.dropLast().map { "helper \($0)" }.joined(separator: " · ") + L(" · deze Mac \(max(plan.tensorSplit.last ?? 1, 1) - 1)")) }
                }
                if plan.engram > 0 {
                    GridRow { Text(L("Engram-tabellen (SSD)")).foregroundStyle(.secondary); Text(plan.engram.gb + L(" · per token een paar rijen")) }
                }
                GridRow { Text(L("KV-cache + buffers")).foregroundStyle(.secondary); Text(plan.overhead.gb + L(" · \(plan.contextSize / 1024)K context")) }
                GridRow { Text(L("GPU-limiet")).foregroundStyle(.secondary); Text(plan.gpuLimit.gb + (app.system.wiredLimitMB > 0 ? L(" (verhoogd)") : L(" (macOS-standaard)"))) }
            }
            .font(.callout)
            if engine.kind == .splash && engine.state != .stopped {
                Label(L("Splash plant het geheugen zelf, binnen de GPU-limiet min 4 GB. Dit plan geldt voor de eigen engine."),
                      systemImage: "bolt.circle").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(plan.warnings, id: \.self) { w in
                Label(w, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Theme.amber)
            }
            if app.system.wiredLimitMB < plan.suggestedWiredLimitMB - 1024 {
                Button(L("Verhoog GPU-limiet naar \((UInt64(plan.suggestedWiredLimitMB) << 20).gb)")) { Task { await app.raiseWiredLimit(mb: plan.suggestedWiredLimitMB) } }
                    .help(L("Voert 'sysctl iogpu.wired_limit_mb' uit (vraagt je wachtwoord). Geldt tot de volgende herstart."))
            }
        }
    }
}

struct EngineCard: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var engine: EngineController
    @State private var showLog = false

    var body: some View {
        GlassCard(title: L("Gekozen model"), icon: "bolt.horizontal.fill", glow: Theme.mint) {
            HStack {
                EngineStatusPill(all: false)
                Text(app.selectedModel?.name ?? "").foregroundStyle(.secondary)
                Spacer()
                EngineButton()
            }
            if engine.kind == .splash && engine.state != .stopped {
                Label(L("Draait op Splash \(SplashRuntime.shared.version ?? "")"), systemImage: "bolt.circle")
                    .font(.callout).foregroundStyle(Theme.mint)
            }
            if case .starting = engine.state {
                // the same clock as the gauge in the pill beside it: Splash reports nothing until its weights are loaded
                TimelineView(.periodic(from: .now, by: 0.5)) { context in
                    ProgressView(value: engine.phaseFraction(at: context.date)).tint(Theme.mint)
                }
            }
            if case .failed(let e) = engine.state { Text(e).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
            if Paths.engineBinary("llama-server") == nil {
                Label(L("Engine nog niet gebouwd: voer scripts/build_engine.sh uit."), systemImage: "hammer").font(.callout).foregroundStyle(Theme.amber)
            }
            DisclosureGroup(L("Log"), isExpanded: $showLog) {
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(engine.logTail.suffix(200).joined(separator: "\n"))
                            .font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        Color.clear.frame(height: 1).id("end")
                    }
                    .frame(height: 220)
                    .onChange(of: engine.logTail.count) { _, _ in proxy.scrollTo("end") }
                }
            }
        }
    }
}

struct APICard: View {
    @EnvironmentObject var engine: EngineController

    var body: some View {
        GlassCard(title: L("API voor andere apps"), icon: "network", glow: Theme.cyan) {
            Text(L("Zolang de engine draait, kunnen andere programma's het model gebruiken via dezelfde poort."))
                .font(.callout).foregroundStyle(.secondary)
            snippet(L("OpenAI-compatibel"), "\(engine.baseURL.absoluteString)/v1")
            if engine.kind == .splash, let id = engine.model?.id {
                // Splash answers only to its own model names, where the own engine takes any
                snippet(L("Modelnaam (Splash neemt alleen deze aan, of geen)"), id)
                snippet(L("Anthropic-compatibel (Claude Code)"),
                        "ANTHROPIC_BASE_URL=\(engine.baseURL.absoluteString) ANTHROPIC_MODEL=\(id) ANTHROPIC_SMALL_FAST_MODEL=\(id) claude")
            } else {
                snippet(L("Anthropic-compatibel (Claude Code)"), "ANTHROPIC_BASE_URL=\(engine.baseURL.absoluteString) claude")
            }
            snippet("Responses API (Codex)", "\(engine.baseURL.absoluteString)/v1/responses")
        }
    }

    private func snippet(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack {
                Text(value).font(.callout.monospaced()).textSelection(.enabled)
                Spacer()
                Button { copy(value) } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.plain).help(L("Kopieer"))
            }
            .padding(8).background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

private struct FolderCard: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var settings: Settings

    var body: some View {
        GlassCard(title: L("Modelmap"), icon: "folder.fill", glow: Theme.amber) {
            Text(L("Elk model staat in een eigen submap; afbeeldingsmodellen in vision/.")).font(.callout).foregroundStyle(.secondary)
            HStack {
                Text(Paths.modelsRoot.path).font(.caption.monospaced()).textSelection(.enabled)
                Spacer()
                Button(L("Kies map…")) { chooseFolder() }
                if !settings.modelFolder.isEmpty { Button(L("Standaard")) { settings.modelFolder = ""; app.loadIndex() } }
            }
        }
    }

    /// Use model files the user downloaded elsewhere (another disk, a shared folder).
    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = L("Kies de map met de modelmappen (bijv. deepseek-v4.1-flash-compact/)")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.modelFolder = url.path
        app.loadIndex()
    }
}

/// One role of a model: heavy, fast or images. The same look on every card: filled with a check when it has the role.
struct RoleButton: View {
    let title: String
    let icon: String
    let on: Bool
    let color: Color
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: on ? "checkmark.circle.fill" : icon)
                .font(.callout.weight(on ? .semibold : .regular))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .foregroundStyle(on ? AnyShapeStyle(color) : AnyShapeStyle(.primary))
                .background(Capsule().fill(on ? color.opacity(0.16) : .white.opacity(0.05)))
                .overlay(Capsule().stroke(on ? color.opacity(0.6) : .white.opacity(0.1), lineWidth: 1))
                .opacity(enabled || on ? 1 : 0.4)
        }
        .buttonStyle(.plain)
    }
}
