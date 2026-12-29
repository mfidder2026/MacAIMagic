import Foundation
import Combine
import AppKit
import SwiftUI

/// Ties the parts together: models, memory plan, engine, live metrics, conversations, chat, benchmarks.
@MainActor
final class AppState: ObservableObject {
    let engine: EngineController
    let models = ModelStore()
    let store = ConversationStore()
    let chat = ChatClient()
    let metrics = LiveMetrics()
    let bench: BenchmarkRunner
    let cluster = ClusterController()
    let check = SystemCheck()
    let documents = DocumentStudio()
    let images = ImageMaker()
    /// The page Opnames: recordings, apart from the conversations with the model.
    let meetings: MeetingStore
    let recorder: MeetingRecorder
    let callOffers: CallOffers
    let meetingWork: MeetingWork
    private(set) lazy var documentEngines = DocumentEngines(app: self, fast: givenFast)
    private let givenFast: EngineController?
    /// The app as the model sees it (app_status, app_action).
    private(set) lazy var appControl = AppControl(app: self)
    /// The Studio: a director and agents that work side by side (StudioController.swift).
    private(set) lazy var studio = StudioController(app: self)
    private(set) lazy var share = ShareServer(app: self)
    // Taken: the scheduled tasks and their runs (TaskRunner.swift)
    let tasks = TaskStore()
    /// The conversations of task runs that are going on, with their task.
    @Published var taskRuns: [Conversation.ID: UUID] = [:]
    var modelStartedByTasks = false
    /// Tasks waiting for the model to load before their run starts.
    @Published var tasksStarting: Set<UUID> = []
    var taskTimer: Timer?
    private var soundTimer: Timer?

    /// The sound of recordings that is older than the user wants to keep it.
    private func dropOldSound() { meetings.dropOldSound(days: Settings.shared.meetingsKeepSound, except: meetingWork.isBusy) }
    var taskActivity: NSObjectProtocol?
    /// What the last heartbeat found, for Instellingen → Taken.
    @Published var heartbeatStatus: String?
    private var tasksChanged: AnyCancellable?
    private var recorderChanged: AnyCancellable?
    /// Telegram as a way into the chat (TelegramBridge.swift).
    private(set) lazy var telegram = TelegramBridge(
        service: .shared, chat: chat, store: store,
        baseURL: { [unowned self] in self.engine.baseURL },
        modelRunning: { [unowned self] in self.engine.state.isRunning },
        ensureModel: { [unowned self] in await self.ensureModel() },
        statusText: { [unowned self] in self.shortStatus() })

    /// For /status in Telegram: the model, what runs, the next task.
    func shortStatus() -> String {
        var o: [String] = []
        if let m = engine.model, engine.state.isRunning { o.append(L("Model: \(m.name), geladen.")) } else { o.append(L("Model: niet geladen (laadt bij je volgende vraag).")) }
        if chat.busy { o.append(L("Bezig in \(chat.running.count) gesprek(ken).")) }
        if let next = tasks.tasks.filter(\.enabled).compactMap({ t in t.nextRun.map { (t, $0) } }).min(by: { $0.1 < $1.1 }) {
            o.append(L("Volgende taak: \(next.0.title), \(next.1.formatted(date: .abbreviated, time: .shortened))."))
        }
        o.append(L("Vrij op schijf: \(system.freeDisk / 1_000_000_000) GB."))
        return o.joined(separator: "\n")
    }


    /// What would be cut off by quitting or by another model, in a sentence; nil when nothing works.
    var workInProgress: String? {
        if recorder.isActive { return L("Er wordt een gesprek opgenomen; wat er al is, blijft bewaard.") }
        if meetingWork.busy { return L("Er wordt nog aan een opname gewerkt; daarna kun je verder waar het gebleven was.") }
        return modelWork
    }

    /// The same for the model only.
    private var modelWork: String? {
        if chat.busy { return L("Het model werkt nog aan een antwoord.") }
        if documents.busy { return L("Er wordt nog aan een document geschreven.") }
        if images.busy { return L("Er wordt nog een afbeelding gemaakt.") }
        return nil
    }

    /// For a button that stops the model or starts another: asks when that cuts off work.
    func mayStopModel() -> Bool {
        guard chat.busy || documents.busy, let work = modelWork else { return true }
        return Confirm.ask(L("Het model stoppen?"), L("\(work) Dat stopt dan ook."), yes: L("Stoppen"))
    }

    /// There is something that may run with the window closed.
    var hasBackgroundWork: Bool {
        recorder.isActive || meetingWork.busy || Settings.shared.meetingsOffer || tasks.tasks.contains(where: \.enabled) || Settings.shared.heartbeat || !taskRuns.isEmpty
            || (Settings.shared.featureTelegram && TelegramService.shared.token != nil)
    }

    /// The window closed and the app stays in the menu bar: no Dock icon, and the model stops unless something runs.
    func windowClosed() {
        NSApp.setActivationPolicy(.accessory)
        if Settings.shared.stopModelOnClose && !chat.busy && taskRuns.isEmpty {
            engine.stop()
            documentEngines.fast.stop()
            studio.reviewEngine.stop()
        }
    }

    @AppStorage("selectedModel") var selectedModelID = "deepseek-v4.1-flash-compact" {
        didSet {
            // the heavy model is never the fast one too, however it was chosen (a card, the system check, Compare)
            if Settings.shared.fastModel == selectedModelID { Settings.shared.fastModel = "" }
            loadIndex()
            objectWillChange.send()
        }
    }
    @Published private(set) var system = SystemInfo.current()
    /// For the tests: the app as another Mac sees it.
    var simulatedSystem: SystemInfo? { didSet { refreshSystem() } }
    @Published private(set) var index: GGUFIndex?
    @Published private(set) var indexError: String?

    /// The app's own engines and results; a test gives its own, so it leaves the app's logs, slots and results alone.
    init(engine given: EngineController? = nil, fast: EngineController? = nil, bench givenBench: BenchmarkRunner? = nil) {
        let library = MeetingStore()
        meetings = library
        recorder = MeetingRecorder(store: library)
        callOffers = CallOffers(recorder: recorder)
        meetingWork = MeetingWork(store: library)
        engine = given ?? EngineController()
        givenFast = fast
        bench = givenBench ?? BenchmarkRunner()
        chat.metrics = metrics
        chat.slots = engine.slots
        chat.taskStore = tasks
        chat.appControl = appControl
        chat.studio = studio
        chat.currentModel = { [weak self] in self?.engine.model ?? self?.selectedModel }
        // the menu bar item depends on the tasks
        tasksChanged = tasks.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        recorderChanged = recorder.$state.removeDuplicates().sink { [weak self] _ in self?.objectWillChange.send() }
        dropOldSound()
        // an app that stays open for weeks looks too
        soundTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in Task { @MainActor in self?.dropOldSound() } }
        recorder.finished = { [weak self] m in
            guard let self, Settings.shared.meetingsAuto, MeetingSpeech.shared.state == .installed, self.canStart || self.engine.state.isRunning else { return }
            self.meetingWork.process(m.id)
        }
        Notifier.shared.answered = { [weak self] a in Task { await self?.callOffers.answer(a) } }
        if !AppLog.underTests { callOffers.apply() }
        meetingWork.writer = { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.meetingWriter()
        }
        LocalModel.metrics = metrics
        engine.onStateChange = { [weak self, weak metrics] state in
            // not during a measurement: it wants the engine for itself
            if state == .running, let self, self.bench.running == nil { self.chat.prepareStart() }
            switch state {
            case .running, .starting: metrics?.fast = true
            default: metrics?.fast = false
            }
            metrics?.modelRunning = state.isRunning
        }
        // the second engine writes too (documents, a description for an image): the gauge counts it
        let fastPort = documentEngines.fast.baseURL.port
        documentEngines.fast.onStateChange = { [weak metrics] state in
            switch state {
            case .running, .starting: metrics?.fastPort = fastPort
            default: metrics?.fastPort = nil
            }
        }
        // and the Studio's second engine (the director, the design, the review)
        let studioPort = studio.reviewEngine.baseURL.port
        studio.reviewEngine.onStateChange = { [weak metrics] state in
            switch state {
            case .running, .starting: metrics?.studioPort = studioPort
            default: metrics?.studioPort = nil
            }
        }
        images.onRate = { [weak metrics] rate in metrics?.imageRate = rate }
        if Settings.shared.fastModel == selectedModelID { Settings.shared.fastModel = "" }   // a choice from before that rule
        loadIndex()
        documents.endpoint = { [weak self] role in
            guard let self else { throw CancellationError() }
            return try await self.documentEngines.endpoint(role)
        }
        documents.contextLimit = { [weak self] in self?.chat.contextLimit ?? 32_768 }
        engine.onSplashFailure = { [weak self] why in self?.splashFailed(why) }
        // a newer Splash in this version's catalog: bring an installed one up to it (not under tests: no downloads there)
        if !AppLog.underTests { Task { await SplashRuntime.shared.upgradeIfNeeded() } }
        // snapshots of the work folders older than 30 days
        if !AppLog.underTests { Task.detached(priority: .background) { await FileSnapshots.shared.tidy() } }
    }

    /// Why Splash did not run the model this time, shown above the chat until it is closed.
    @Published var splashNote: String?
    /// Models whose Splash start failed since the app started: they run on the app's own engine until the next start.
    private(set) var splashRefused: Set<String> = []

    /// Splash runs the model when this Mac can (M3 or newer, macOS 26.4), it is installed and switched on, the model has
    /// a Splash draft that is downloaded, the model fits in memory whole (Splash does not stream from the SSD as the own
    /// engine does), no helpers take part (Splash does not join a cluster), and it did not fail on this model before.
    nonisolated static func engineKind(splashUsable: Bool, hasSplash: Bool, draftReady: Bool, fitsInMemory: Bool,
                                       cluster: Bool, refused: Bool) -> EngineController.Kind {
        splashUsable && hasSplash && draftReady && fitsInMemory && !cluster && !refused ? .splash : .llama
    }

    func engineKind(for m: ModelInfo, plan: MemoryPlan?) -> EngineController.Kind {
        Self.engineKind(splashUsable: SplashRuntime.shared.usable, hasSplash: m.splash != nil,
                        draftReady: models.splashDraftURL(m) != nil, fitsInMemory: plan?.fitsInMemory ?? false,
                        cluster: cluster.rpcArgument != nil, refused: splashRefused.contains(m.id))
    }

    /// Whether the engine can read images with this model's vision file (see `visionOnSplashOnly`).
    nonisolated static func readsImages(_ m: ModelInfo, on kind: EngineController.Kind) -> Bool {
        kind == .splash || m.visionOnSplashOnly != true
    }

    /// Splash did not start (or stopped by itself): the own engine takes the model over, and the chat says why.
    private func splashFailed(_ why: String) {
        guard let m = engine.model else { return }
        splashRefused.insert(m.id)
        splashNote = L("Splash kon \(m.shortName) niet draaien; de eigen engine neemt het over. \(why)")
        guard m.id == selectedModel?.id else { return }
        startEngine(forImage: true, helpersChecked: true)
    }

    var selectedModel: ModelInfo? { models.catalog.model(selectedModelID) ?? models.catalog.models.first }

    var plan: MemoryPlan? {
        guard let index else { return nil }
        return MemoryPlanner.plan(index: index, system: system, contextSize: contextSize(index),
                                  vision: useVision(index), helpers: cluster.helperBudgets)
    }

    /// The chosen context, at most what the model was made for, and on a Mac with little memory at most what leaves
    /// the model its room in memory (a cluster gives this Mac room, so there the setting decides).
    func contextSize(_ index: GGUFIndex) -> Int {
        var one = index.contextLength > 0 ? min(Settings.shared.contextSize, index.contextLength) : Settings.shared.contextSize
        // the Studio's agents share one context in the engine: each gets what the model was made for, as far as memory
        // goes beside the second model and the image model (StudioController.contexts)
        if studioSlots > 1 {
            guard cluster.helperBudgets.isEmpty else { return min(one, Self.studioAgentContext) * studioSlots }
            return studio.agentContexts(team: index, vision: useVision(index)).team * studioSlots
        }
        let chosen = one
        guard cluster.helperBudgets.isEmpty,
              let room = MemoryPlanner.contextRoom(index: index, system: system, vision: useVision(index)) else { return chosen }
        return min(chosen, room)
    }

    /// Vision when it is on and downloaded, unless it would leave the model too little room: then the model goes first.
    func useVision(_ index: GGUFIndex) -> Bool {
        guard Settings.shared.vision, selectedModel.flatMap(models.visionURL) != nil else { return false }
        guard cluster.helperBudgets.isEmpty else { return true }
        guard MemoryPlanner.fitsWhole(index: index, system: system) else { return system.physicalMemory >= MemoryPlanner.roomyMemory }
        return (MemoryPlanner.contextRoom(index: index, system: system, vision: true) ?? 0) >= 16_384
    }

    /// The context of one Studio agent when it cannot be worked out (a cluster, a model of unknown length).
    static let studioAgentContext = 65_536

    var canStart: Bool { !images.busy && chatModelReady }

    /// Answers the chat engine writes at once: 1, or one per agent while the Studio works (`StudioController`).
    /// A change takes effect at the engine's next start.
    @Published var studioSlots = 1

    /// The chosen chat model can start: downloaded, planned, and the engine is there.
    private var chatModelReady: Bool {
        guard let m = selectedModel else { return false }
        return models.status(m.id).isComplete && plan != nil && Paths.engineBinary("llama-server") != nil
    }

    func loadIndex() {
        models.refresh()
        guard let m = selectedModel, models.status(m.id).headersAvailable else { index = nil; return }
        do {
            index = try GGUFIndex.load(shards: models.shardURLs(m), sizes: m.files.map(\.size))
            indexError = nil
        } catch {
            index = nil
            indexError = error.localizedDescription
        }
    }

    func refreshSystem() { system = simulatedSystem ?? SystemInfo.current() }

    /// The chat's model, when it runs only as the fast model on the second engine: the chat does not talk to that one.
    var chatModelOnFast: ModelInfo? {
        let fast = documentEngines.fast
        guard engine.state == .stopped || { if case .failed = engine.state { return true }; return false }() else { return nil }
        guard fast.state.isRunning || { if case .starting = fast.state { return true }; return false }() else { return nil }
        return fast.model?.id == selectedModel?.id ? fast.model : nil
    }

    /// A start that was asked for but waits for something first (the cluster check, the second engine making room): the
    /// engine still says "stopped" then. Whoever waits for the model must wait for this too (`startBegun()`), or it took
    /// that "stopped" for a failed start: Documents gave up at once while the model then loaded anyway.
    @Published private(set) var startPending = false

    /// Returns once a start that was asked for has really begun (or was not possible after all).
    func startBegun() async {
        while startPending { try? await Task.sleep(for: .milliseconds(200)) }
    }

    /// `forImage`: the image being made needs the chat model first, to improve its description.
    func startEngine(forImage: Bool = false, helpersChecked: Bool = false) {
        // the same model twice in memory helps nothing: the copy on the second engine makes room for the real one
        if chatModelOnFast != nil {
            startPending = true
            Task {
                await documentEngines.fast.stopAndWait()
                startPending = false
                startEngine(forImage: forImage)
            }
            return
        }
        // a helper that does not answer would make the start wait for minutes: it stays out, and Cluster says why
        if !helpersChecked && cluster.role == .main && !cluster.selected.isEmpty {
            startPending = true
            Task {
                await cluster.checkBeforeStart()
                startPending = false
                startEngine(forImage: forImage, helpersChecked: true)
            }
            return
        }
        if index == nil { loadIndex() }
        guard forImage || !images.busy, let m = selectedModel, let index, var plan else { return }
        if !plan.fitsInMemory {
            // the expert cache leaves room for what other apps hold right now
            plan = MemoryPlanner.plan(index: index, system: system, contextSize: contextSize(index),
                                      vision: useVision(index),
                                      helpers: cluster.helperBudgets,
                                      inUse: system.physicalMemory - min(system.physicalMemory, SystemInfo.availableMemory()))
        }
        let slots = max(1, studioSlots)
        chat.contextLimit = plan.contextSize / slots
        let rpc = cluster.rpcArgument
        // Splash writes one answer at a time: the Studio's agents run on the own engine
        let kind = slots > 1 ? .llama : engineKind(for: m, plan: plan)
        engine.parallel = kind == .llama ? slots : 1
        chat.gate.capacity = engine.parallel
        let vision = useVision(index) && Self.readsImages(m, on: kind) ? models.visionURL(m) : nil
        chat.seesImages = vision != nil
        engine.start(model: m, shards: models.shardURLs(m), plan: plan,
                     vision: vision, draft: models.draftURL(m),
                     rpc: rpc, kind: kind, splashDraft: kind == .splash ? models.splashDraftURL(m) : nil)
        if rpc != nil {
            // the model parts go to the helpers while it loads: Cluster shows how far
            let expected = ClusterController.expectedTransfer(modelBytes: m.memory ?? m.totalSize, helperBudgets: cluster.helperBudgets,
                                                              localBudget: system.gpuWorkingSet)
            Task { [engine, cluster] in
                await cluster.watchTransfer(loading: { if case .starting = engine.state { return true }; return false }, expected: expected)
            }
        }
    }

    /// The app's own model for the page Opnames, started when it does not run. Every question first checks that
    /// the engine is this Mac's alone, and waits until the chat has its answer.
    func meetingWriter() async throws -> MeetingWriter {
        if let helpers = cluster.rpcArgument, !helpers.isEmpty { throw MeetingPrivacy.Refusal.cluster }
        engine.leaveNothing = true
        defer { engine.leaveNothing = false }
        let (url, model) = try await documentEngines.endpoint(.heavy)
        try mayRead(url)
        return meetingWriter(url, model, window: chat.contextLimit, kind: engine.kind)
    }

    func meetingWriter(_ url: URL, _ model: String, window: Int, kind: EngineController.Kind) -> MeetingWriter {
        let owner = UUID()
        return MeetingWriter(window: window) { [weak self] system, user, most, schema in
            guard let self else { throw CancellationError() }
            guard await self.chat.gate.acquire(owner) else { throw CancellationError() }
            defer { Task { @MainActor in self.chat.gate.release(owner) } }
            try await self.mayRead(url)
            // Splash is not known to take a schema: there the text alone asks for the shape
            let shape = kind == .llama ? schema : nil
            let format: [String: Any]? = shape.flatMap { s in
                (try? JSONSerialization.jsonObject(with: Data(s.json.utf8))).map { ["type": "json_schema", "json_schema": ["name": s.name, "schema": $0]] }
            }
            let got = try await LocalModel.complete(url: url, model: model, system: system, user: user, maxTokens: most, temperature: 0.2,
                                                    json: format, plain: schema == nil)
            return .init(text: got.text, cutOff: got.cutOff, tokensPerSecond: got.tokensPerSecond)
        }
    }

    private func mayRead(_ url: URL) throws {
        try MeetingPrivacy.check(url: url, arguments: engine.launched, cluster: cluster.rpcArgument)
    }

    /// One image. Next to a chat model there is rarely room, so what runs stops first: not an answer being written or a
    /// measurement, those go first, and the chat engine is not started again by itself.
    func makeImage(prompt: String, size: ImageSize) {
        Task { await makeImageNow(prompt: prompt, size: size, improve: Settings.shared.imageImprove) }
    }

    /// The model that writes the better description, and on which engine.
    struct Describer: Equatable {
        let model: ModelInfo
        /// On the second engine, the fast model's (Snel); else the app's own, the heavy model's (Zwaar).
        let onFast: Bool
        var role: String { onFast ? L("Snel") : L("Zwaar") }
    }

    /// The fast model (Snel) writes it: it is small, starts in seconds and can stay beside the image. The heavy model only
    /// when there is no other, or when it runs already and the fast one would not fit beside it.
    nonisolated static func describer(heavy: ModelInfo?, downloaded: [ModelInfo], chosenFast: String, heavyRunning: Bool,
                                      fastRunning: ModelInfo?, available: UInt64) -> Describer? {
        if let running = fastRunning { return Describer(model: running, onFast: true) }
        func size(_ m: ModelInfo) -> UInt64 { m.memory ?? m.totalSize }
        let others = downloaded.filter { $0.id != heavy?.id }
        let chosen = others.first { $0.id == chosenFast }
        let smallest = others.min { size($0) < size($1) }.flatMap { m in heavy.map { size(m) < size($0) } ?? true ? m : nil }
        if let fast = chosen ?? smallest {
            let fits = size(fast) + MemoryPlanner.minimumOverhead + MemoryPlanner.osHeadroom <= available
            if !(heavyRunning && !fits) || heavy == nil { return Describer(model: fast, onFast: true) }
        }
        return heavy.map { Describer(model: $0, onFast: false) }
    }

    var describer: Describer? {
        let downloaded = models.catalog.models.filter { models.status($0.id).isComplete }
        let fast = documentEngines.fast
        return Self.describer(heavy: selectedModel.flatMap { downloaded.contains($0) ? $0 : nil }, downloaded: downloaded,
                              chosenFast: Settings.shared.fastModel, heavyRunning: engine.state.isRunning,
                              fastRunning: fast.state.isRunning ? fast.model : nil, available: SystemInfo.availableMemory())
    }

    /// The chat model writes a better description: started first when it does not run, and afterwards the engines make room
    /// as for any image. Fails without a downloaded chat model.
    private func improveDescription(_ text: String, onStep: @escaping (String) -> Void) async throws -> (prompt: String, sources: [Source]) {
        guard let writer = describer else { throw ImproveError(L("Er is geen chatmodel gedownload.")) }
        let model = writer.model
        let target = writer.onFast ? documentEngines.fast : engine
        if !(target.state.isRunning && target.model?.id == model.id) {
            onStep(L("\(model.shortName) (\(writer.role)) laden…"))
            if writer.onFast {
                try await documentEngines.startForImage(model)
            } else {
                guard chatModelReady else { throw ImproveError(L("\(model.name) kan nu niet starten.")) }
                startEngine(forImage: true)
                let started = Date()
                while !engine.state.isRunning {
                    if case .failed(let why) = engine.state { throw ImproveError(why) }
                    if Date().timeIntervalSince(started) > 1800 { throw ImproveError(L("\(model.name) startte niet.")) }
                    try await Task.sleep(for: .milliseconds(500))
                }
            }
        }
        onStep(L("\(model.shortName) (\(writer.role)) schrijft de beschrijving…"))
        let base = target.baseURL
        // the chat's conversation in this engine is saved first, or the next answer there read it all again
        await SlotKeeper.yield(to: base)
        let result = try await ImagePrompt.improve(text, model: model.name, family: model.family, send: { body in
            var req = URLRequest(url: base.appendingPathComponent("v1/chat/completions"))
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if !Settings.shared.apiKey.isEmpty { req.setValue("Bearer \(Settings.shared.apiKey)", forHTTPHeaderField: "Authorization") }
            req.httpBody = try JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
            req.timeoutInterval = 600
            let (data, response) = try await URLSession.shared.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { throw ImproveError(L("Engine gaf \(status): \(String(decoding: data.prefix(300), as: UTF8.self))")) }
            return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        }, onStep: { onStep(model.shortName + " " + $0) })
        return (result.prompt, result.sources)
    }

    struct ImproveError: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// The model that makes images: chosen under Modellen, else the first.
    var imageModel: ModelInfo? {
        models.catalog.images.first { $0.id == Settings.shared.imageModel } ?? models.catalog.images.first
    }

    @discardableResult
    func makeImageNow(prompt: String, size: ImageSize, seed: Int? = nil, measuring: Bool = false, improve: Bool = false) async -> ImageResult? {
        guard let m = imageModel else { return nil }
        let files = models.shardURLs(m).map(\.path)
        let rewrite: ((@escaping (String) -> Void) async throws -> (prompt: String, sources: [Source]))? =
            improve ? { [weak self] step in
                guard let self else { throw CancellationError() }
                return try await self.improveDescription(prompt, onStep: step)
            } : nil
        return await images.make(prompt: prompt, size: size, system: system, files: files, seed: seed, drawer: m.shortName,
                                 improve: rewrite) { [weak self] in
                guard let self else { return nil }
                if !self.models.status(m.id).isComplete { return L("De bestanden voor afbeeldingen zijn er nog niet helemaal.") }
                if !measuring && self.bench.running != nil { return L("Er loopt een meting. Wacht tot die klaar is.") }
                if self.documents.busy { return L("De documentmodule is bezig. Wacht tot die klaar is of stop hem.") }
                // the engine says it is done a moment after the description came in
                for _ in 0..<8 where self.metrics.engineBusy && !self.chat.busy { try? await Task.sleep(for: .milliseconds(500)) }
                if self.chat.busy || self.metrics.engineBusy { return L("De engine werkt aan een antwoord. Wacht tot dat klaar is of stop het.") }
                // a model stays beside the image when this Mac has the room for a whole one; else it makes room, the largest first
                let need = ImagePlanner.wholeBytes(size) + ImagePlanner.wholeMargin + MemoryPlanner.osHeadroom
                for engine in [self.engine, self.documentEngines.fast] where SystemInfo.availableMemory() < need {
                    guard engine.state != .stopped, let name = engine.model?.shortName else { continue }
                    self.images.step(L("\(name) stopt om ruimte te maken voor de afbeelding"))
                    await engine.stopAndWait()
                }
                self.refreshSystem()
                return nil
            }
    }

    /// Switch to another model: stops the engine first when it runs a different one.
    /// "Start dit model": choose it and start it, in one go. Another model that runs stops first; this one running
    /// or loading already is left as it is.
    func startModel(_ id: String) async {
        let active: Bool
        switch engine.state {
        case .running, .starting: active = true
        default: active = false
        }
        if active && engine.model?.id == id { return }
        // also one that is still unloading: a start before it is gone did nothing
        if active || engine.state == .stopping {
            await engine.stopAndWait()
            await documentEngines.fast.stopAndWait()
        }
        selectedModelID = id
        if canStart { startEngine() }
    }

    func select(_ id: String) async {
        let wasActive: Bool
        switch engine.state {
        case .running, .starting: wasActive = true
        default: wasActive = false
        }
        if (wasActive && engine.model?.id != id) || engine.state == .stopping {
            await engine.stopAndWait()
            await documentEngines.fast.stopAndWait()     // what fits next to the new model is worked out again
        }
        selectedModelID = id
        if wasActive && engine.model?.id != id && canStart { startEngine() }
    }

    /// Raise iogpu.wired_limit_mb so the GPU may keep more experts resident (asks for an admin password; resets on reboot).
    /// Outside the app's main thread: the window stood still until the password was given. True when it is raised.
    @discardableResult
    func raiseWiredLimit(mb: Int) async -> Bool {
        let (_, error) = await AgentTools.appleScript("do shell script \"/usr/sbin/sysctl iogpu.wired_limit_mb=\(mb)\" with administrator privileges", timeout: 600)
        refreshSystem()
        // -128: the user chose Cancel
        if let error, !error.contains("-128") { Confirm.tell(L("De GPU-limiet is niet verhoogd"), error) }
        return error == nil
    }
}
