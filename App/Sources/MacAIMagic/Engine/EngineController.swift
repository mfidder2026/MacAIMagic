import Foundation
import IOKit.pwr_mgt

/// Runs llama-server (the patched llama.cpp engine) with the memory plan, and follows its log and health.
@MainActor
final class EngineController: ObservableObject {
    enum State: Equatable {
        /// `stopping`: unloading, from the stop until the process has ended; nothing is sent to it then.
        case stopped, starting(String), running, stopping, failed(String)
        var isRunning: Bool { self == .running }
    }

    /// Which engine runs the model: MacAIMagic's own llama-server, or Splash (a second engine for some models on an M3 or
    /// newer, see SplashRuntime). Both answer the same OpenAI API on the same port, so the chat, tasks and Telegram do not
    /// need to know.
    enum Kind: String { case llama, splash }
    @Published private(set) var kind: Kind = .llama

    @Published private(set) var state: State = .stopped {
        didSet {
            if case .failed(let why) = state, state != oldValue { AppLog.error(logFile.deletingPathExtension().lastPathComponent, why) }
            onStateChange?(state)
        }
    }
    var onStateChange: ((State) -> Void)?
    /// Splash did not start, or stopped on its own: the app runs the model on its own engine instead (AppState), told why.
    /// Until it does, the state stays "starting", so a chat or task that waits for the model goes on waiting.
    var onSplashFailure: ((String) -> Void)?
    @Published private(set) var logTail: [String] = []
    @Published private(set) var loadProgress: Double = 0
    /// When the current load or unload began and how long it should take (LoadClock): the gauge runs on this.
    @Published private(set) var phaseStart: Date?
    private(set) var phaseExpected: TimeInterval = 0
    /// The gauge's value now, 0..0.99 (while loading or unloading).
    func phaseFraction(at now: Date = Date()) -> Double {
        guard let phaseStart else { return 0 }
        let reported = state == .stopping ? 0 : loadProgress
        return LoadClock.fraction(reported: reported, elapsed: now.timeIntervalSince(phaseStart), expected: phaseExpected)
    }
    /// Seconds still to go, nil when it is past the expected time.
    func phaseRemaining(at now: Date = Date()) -> Int? {
        guard let phaseStart else { return nil }
        return LoadClock.remaining(elapsed: now.timeIntervalSince(phaseStart), expected: phaseExpected)
    }

    private var process: Process?
    /// Keeps the Mac awake while the engine runs: during idle sleep a running answer or benchmark freezes for minutes.
    private var sleepAssertion: IOPMAssertionID = 0
    private var logHandle: FileHandle?
    private var logPending = ""
    private var healthTask: Task<Void, Never>?

    /// A second engine next to the app's own: its own port, only reachable from this Mac, and its own log.
    private let fixedPort: Int?
    private let logFile: URL

    /// Keeps a conversation's place in the engine across a switch and a restart (see SlotKeeper).
    let slots: SlotKeeper

    init(port: Int? = nil, logFile: URL = Paths.engineLog, slots: SlotKeeper? = nil) {
        fixedPort = port
        self.logFile = logFile
        self.slots = slots ?? SlotKeeper()
        self.slots.note = { [weak self] line in self?.writeLog(line) }
    }

    /// The log of the run before, as <name>-previous.log, so a failure is still there after a new start.
    nonisolated static func keepPrevious(_ log: URL) {
        let fm = FileManager.default
        guard (try? log.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 > 0 else { return }
        let previous = log.deletingPathExtension().appendingPathExtension("previous").appendingPathExtension("log")
        try? fm.removeItem(at: previous)
        try? fm.moveItem(at: log, to: previous)
    }

    /// A line of the app's own in the engine's log (and the log view).
    func writeLog(_ line: String) {
        logHandle?.write(Data((line + "\n").utf8))
        logTail.append(line)
    }

    /// The context checkpoints the engine keeps per conversation while conversations are kept (its default is 32).
    nonisolated static let keptCheckpoints = "4"

    /// What a saved conversation state belongs to: the same model, context, vision and draft head.
    nonisolated static func slotKey(model: ModelInfo, plan: MemoryPlan, vision: URL?, speculative: Bool) -> String {
        "\(model.id)-c\(plan.contextSize)-v\(vision == nil ? 0 : 1)-s\(speculative ? 1 : 0)"
    }

    private var host: String { fixedPort == nil ? Settings.shared.host : "127.0.0.1" }
    private var port: Int { fixedPort ?? Settings.shared.port }
    var baseURL: URL { Self.url(host: host, port: port) }

    /// The engine's address. A typed address that makes no URL ("::1", "my mac", "localhost:") stopped the whole app on
    /// a force unwrap; it falls back to this Mac. An IPv6 address gets its brackets.
    /// "0.0.0.0" (or "::") lets the engine listen on every network, but it is no address to connect to: URLSession calls
    /// http://0.0.0.0 a bad URL, so the health check never got an answer and a model stood at 98% for good. The app itself
    /// reaches such an engine on this Mac.
    nonisolated static func url(host: String, port: Int) -> URL {
        var h = host.trimmingCharacters(in: .whitespaces)
        if ["", "0.0.0.0", "*"].contains(h) { h = "127.0.0.1" }
        if ["::", "[::]"].contains(h) { h = "::1" }
        let shown = h.contains(":") && !h.hasPrefix("[") ? "[\(h)]" : h
        return URL(string: "http://\(shown):\(port)").flatMap { $0.host == nil ? nil : $0 }
            ?? URL(string: "http://127.0.0.1:\(port)")!
    }

    /// What the running engine was started with; empty when it was not started here.
    private(set) var launched: [String] = []
    /// The next start of Splash keeps nothing of what it reads on the disk (a conversation from the page Opnames).
    var leaveNothing = false

    /// The model the engine runs (or last ran).
    @Published private(set) var model: ModelInfo?

    /// Answers the engine writes at once: 1, or one per Studio agent. Measured on the M4 Max with Qwen4-35B-A3B Q4
    /// (code, 500 tokens): one at a time 112 tok/s with MTP; four at once 146 tok/s together with MTP, 162 without, about
    /// 40 each (RESEARCH section 39). With more than one the context is shared by all (--kv-unified), and conversations
    /// are not kept in the engine: a saved place is per slot, and an agent gets whichever slot is free.
    var parallel = 1

    func arguments(model: ModelInfo, shards: [URL], plan: MemoryPlan, vision: URL?, draft: URL? = nil, rpc: String? = nil) -> [String] {
        let s = Settings.shared
        var args = [
            "--model", shards[0].path,
            "--host", host, "--port", String(port),
            "--ctx-size", String(plan.contextSize),
            "--n-gpu-layers", plan.gpuLayers.map(String.init) ?? "999",
            "--flash-attn", "on",
            // measured on an M3 Max: ubatch 1024 reads prompts ~20% faster than 512; for a model that fits, 2048 grows the
            // compute buffers past the wired limit and writing drops from 20 to 3 tok/s. A model larger than memory reads
            // its uncached experts from the SSD once per ubatch, so there 4096 reads a 2,500-token prompt in one pass:
            // 81 instead of 60 tok/s (DeepSeek Q4), 92 instead of 56 (GLM Q4); the plan makes room for the buffers
            "--ubatch-size", plan.expertCache > 0 ? "4096" : "1024", "--batch-size", plan.expertCache > 0 ? "4096" : "2048",
            "--fit", "off",               // the plan above already decided where every tensor goes
            "--threads", String(plan.threads),
            // the CPU threads wait without spinning (llama.cpp issue #29858): Qwen3.6-35B wrote at the same 75 tok/s
            // with 12% CPU instead of 220-320%; GLM-5.3-Flash Q4 from the SSD at the same 5 tok/s (M3 Max)
            "--poll", "0",
            // one conversation at a time keeps the whole KV and compute budget for it; the Studio's agents share them
            "--parallel", String(max(1, parallel)),
            "--jinja",
            "--reasoning-format", "deepseek",   // thinking goes to reasoning_content, for both DeepSeek and GLM
            "--metrics",
            "--alias", model.id,
        ]
        if plan.tensorSplit.isEmpty {
            // the first N layers: --n-cpu-moe; any other choice (a looped model keeps its loop on the GPU): the layers by name
            let firstLayers = plan.hostExpertLayers.enumerated().allSatisfy { $0.offset == $0.element }
            if firstLayers {
                args += ["--n-cpu-moe", String(plan.cpuMoELayers)]
            } else {
                let layers = plan.hostExpertLayers.map(String.init).joined(separator: "|")
                args += ["--override-tensor", "blk\\.(\(layers))\\.ffn_(up|down|gate|gate_up)_(ch|)exps=CPU"]
            }
        } else {
            // cluster: llama.cpp puts the helpers first, so the layers kept in this Mac's memory are the last ones
            args += ["--tensor-split", plan.tensorSplit.map(String.init).joined(separator: ",")]
            if !plan.hostExpertLayers.isEmpty {
                let layers = plan.hostExpertLayers.map(String.init).joined(separator: "|")
                args += ["--override-tensor", "blk\\.(\(layers))\\.ffn_(up|down|gate|gate_up)_(ch|)exps=CPU"]
            }
        }
        // larger than memory: the experts stay mapped from the file, never repacked into RAM, and the GPU caches the
        // ones the conversation uses most
        // a model without experts neither: the same speed with less private memory (measured on the Windows version)
        if !plan.fitsInMemory || plan.experts == 0 { args += ["--no-repack"] }
        if plan.expertCache > 0 { args += ["--moe-cache-mib", String(plan.expertCache >> 20)] }
        if let vision { args += ["--mmproj", vision.path] }
        // a conversation's place in the engine can be saved and read back (not tried on a cluster), with only the last
        // context checkpoints: a hybrid model adds a few every turn and a saved state carries them all. With the engine's
        // default of 32, Qwen3.8-Flash-Next (3 per turn, ~112 MB each) saved 1.9 GB after six turns on the M3 Max
        // (WinAIMagic saw the same with Qwen3.6). The last ones are what the next turn needs.
        if parallel > 1 { args.append("--kv-unified") }
        if s.keepEngineMemory && rpc == nil && parallel <= 1 { args += ["--slot-save-path", slots.folder.path, "--ctx-checkpoints", Self.keptCheckpoints] }
        // cluster: the helpers' GPUs join as RPC devices
        if let rpc { args += ["--rpc", rpc] }
        // multi-token prediction: a small head guesses the next tokens, the model checks them in one pass
        // (measured on GLM-5.3 Compact: 2 tokens ahead gives +44% on code, +20% on explanations and the same
        // speed on creative text; 3+ ahead loses on creative text because too many guesses are rejected).
        // Not for a model larger than memory: checking 3 tokens needs more experts from the SSD, and the head runs without
        // the expert cache (GLM-5.3-Flash Q4: 5.2-5.5 tok/s with MTP, 5.2-5.9 without)
        // ngram-mod beside it: when the model writes again what is already in the conversation (code it changes, a
        // file it rewrites, a quote) it proposes the rest of that stretch at once. Measured on the M3 Max with
        // Qwen3.8-Flash-Next Q4 (tools/spec_bench.py): changing code 52-53 -> 115-122 tok/s; a story, code, an
        // explanation and thinking at the same speed as MTP alone (it proposed nothing there).
        // ("Herhaalde tekst sneller schrijven" in the settings)
        // Without MTP (DeepSeek, Ministral, Ling, or MTP switched off) ngram-mod runs alone, only for a model
        // that fits whole in memory: checking a long proposal needs many experts at once, which from the SSD costs more
        // than it saves. Measured on the M3 Max (docs/RESEARCH.md section 20): changing code with Qwen3.6-35B 52-62 ->
        // 218-245 tok/s, with DeepSeek Compact about 20 -> 45 tok/s; the other tasks at the same speed, the texts the same.
        let mtpArgs: [String]? = {
            guard s.mtp && model.hasMTP && plan.expertCache == 0 else { return nil }
            let types = s.ngramMod ? "draft-mtp,ngram-mod" : "draft-mtp"
            if model.mtp == "file", let draft { return ["--spec-type", types, "--model-draft", draft.path, "--spec-draft-n-max", "2"] }
            if model.mtp == "builtin" { return ["--spec-type", types, "--spec-draft-n-max", "2"] }
            return nil
        }()
        if let mtpArgs { args += mtpArgs }
        else if s.ngramMod && plan.fitsInMemory { args += ["--spec-type", "ngram-mod"] }
        return args
    }

    /// Splash's command line after `launcher.py`: the model and its draft from the files on this Mac, never the Hub.
    /// `--max-memory`: Splash plans as if it were alone on the Mac; this leaves room for macOS and the second engine.
    func splashArguments(model: ModelInfo, shards: [URL], plan: MemoryPlan, vision: URL?, splashDraft: URL, gpuWorkingSet: UInt64,
                         keepConversations: Bool = Settings.shared.keepEngineMemory) -> [String] {
        let budget = min(plan.gpuLimit, gpuWorkingSet > 0 ? gpuWorkingSet : plan.gpuLimit)
        let gib = max(8, Int(Double(budget > 4 << 30 ? budget - (4 << 30) : budget) / Double(1 << 30)))
        var args = [
            "serve", "--model", "local/" + model.id, "--model-dir", shards[0].path, "--draft-model", splashDraft.path,
            // Splash answers only to the names it serves (llama-server to any): the model's id too, for other apps
            "--served-model-name", model.id,
            "--host", host, "--port", String(port),
            "--max-context", String(plan.contextSize),
            "--max-memory", "\(gib)G",
            "--offline",                     // the files on this Mac, never a question to the Hub
            "--idle-release", "off",         // the app stops the engine itself
        ]
        if let kv = model.splash?.kvFormat { args += ["--kv-format", kv] }
        // conversations kept: Splash keeps their shared start on the SSD across restarts (it has no slots to save)
        if keepConversations { args.append("--persistent-cache") }
        if let vision { args += ["--mmproj", vision.path] } else { args.append("--language-only") }
        return args
    }

    func start(model: ModelInfo, shards: [URL], plan: MemoryPlan, vision: URL?, draft: URL? = nil, rpc: String? = nil,
               kind: Kind = .llama, splashDraft: URL? = nil) {
        guard process == nil else {
            writeLog("MacAIMagic: \(model.name) niet gestart: de vorige engine draait nog")
            return
        }
        if kind == .splash {
            startSplash(model: model, shards: shards, plan: plan, vision: vision, splashDraft: splashDraft)
            return
        }
        self.kind = .llama
        lastLaunch = Launch(model: model, shards: shards, plan: plan, vision: vision, draft: draft, rpc: rpc)
        guard let bin = Paths.engineBinary("llama-server") else {
            state = .failed(L("Engine niet gevonden. Bouw hem met scripts/build_engine.sh."))
            return
        }
        let p = Process()
        p.executableURL = bin
        p.arguments = arguments(model: model, shards: shards, plan: plan, vision: vision, draft: draft, rpc: rpc)
        self.model = model
        var env = ProcessInfo.processInfo.environment
        // not on the command line: the process list and the log would show it
        if !Settings.shared.apiKey.isEmpty { env["LLAMA_API_KEY"] = Settings.shared.apiKey }
        env["LLAMA_ARG_LAZY_MODE"] = "auto"   // tables over 4 GB (DeepSeek's Engram) are read row by row from the SSD
        // larger than memory: reading the whole file ahead at load would take minutes and evict itself
        if !plan.fitsInMemory { env["LLAMA_MMAP_PREFETCH"] = "0" }
        if plan.expertCache > 0 {
            // the experts in the GPU cache are saved when the engine stops and read back at the next start, so the first
            // answer is as fast as the later ones
            env["LLAMA_MOE_CACHE_FILE"] = Paths.modelDir(model.id).appendingPathComponent("expert-cache.bin").path
            // writing (up to 8 tokens at once) reads its experts from the cache; prompts copy the experts they use to the
            // GPU without pushing the conversation's experts out of the cache
            env["LLAMA_MOE_CACHE_MAX_BATCH"] = "8"
            env["GGML_OP_OFFLOAD_MIN_BATCH"] = "9"
            if Settings.shared.directExperts { env["LLAMA_MOE_CACHE_DIRECT"] = "1" }
        }
        p.environment = env

        Self.keepPrevious(logFile)
        FileManager.default.createFile(atPath: logFile.path, contents: nil)
        logHandle = try? FileHandle(forWritingTo: logFile)
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            // the end: without this the handler goes on being called, and keeps a core busy
            guard !data.isEmpty else { h.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor in self?.consume(text, raw: data) }
        }
        p.terminationHandler = { [weak self] proc in
            Task { @MainActor in self?.terminated(code: proc.terminationStatus) }
        }
        do {
            try p.run()
        } catch {
            state = .failed(L("Kon de engine niet starten: \(error.localizedDescription)"))
            return
        }
        process = p
        launched = p.arguments ?? []
        preventSleep(true)
        if Settings.shared.keepEngineMemory && rpc == nil && parallel <= 1 {
            let speculative = p.arguments!.contains("--spec-type")
            slots.started(baseURL: baseURL, key: Self.slotKey(model: model, plan: plan, vision: vision, speculative: speculative))
        } else {
            slots.stopped()
        }
        loadProgress = 0
        logTail = ["$ \(bin.lastPathComponent) " + p.arguments!.joined(separator: " ")]
        state = .starting(L("Model laden…"))
        phaseStart = Date()
        phaseExpected = LoadClock.expected(clockKey("load"), guess: LoadClock.firstLoad(model.memory ?? model.totalSize))
        pollHealth()
    }

    /// The load and unload clock per engine: Splash prepares and warms up in its own time.
    private func clockKey(_ phase: String) -> String {
        guard let id = model?.id else { return phase + ":" }
        return kind == .splash ? "\(phase):splash:\(id)" : "\(phase):\(id)"
    }

    private func startSplash(model: ModelInfo, shards: [URL], plan: MemoryPlan, vision: URL?, splashDraft: URL?) {
        let runtime = SplashRuntime.shared
        guard let python = runtime.python, let launcher = runtime.launcher, runtime.isInstalled, let splashDraft else {
            kind = .splash
            self.model = model
            splashFailed(L("Splash is niet geïnstalleerd of het gokmodel ontbreekt."))
            return
        }
        kind = .splash
        self.model = model
        let p = Process()
        p.executableURL = python
        // -B: no bytecode written into the release folder
        p.arguments = ["-B", "-u", launcher.path] + splashArguments(model: model, shards: shards, plan: plan, vision: vision,
                                                                   splashDraft: splashDraft, gpuWorkingSet: SystemInfo.current().gpuWorkingSet,
                                                                   keepConversations: Settings.shared.keepEngineMemory && !leaveNothing)
        try? FileManager.default.createDirectory(at: SplashRuntime.home, withIntermediateDirectories: true)
        p.environment = Self.splashEnvironment(ProcessInfo.processInfo.environment, home: SplashRuntime.home,
                                               appPID: ProcessInfo.processInfo.processIdentifier, apiKey: Settings.shared.apiKey)
        Self.keepPrevious(logFile)
        FileManager.default.createFile(atPath: logFile.path, contents: nil)
        logHandle = try? FileHandle(forWritingTo: logFile)
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            // the end: without this the handler goes on being called, and keeps a core busy
            guard !data.isEmpty else { h.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor in self?.consume(text, raw: data) }
        }
        p.terminationHandler = { [weak self] proc in
            Task { @MainActor in self?.terminated(code: proc.terminationStatus) }
        }
        do {
            try p.run()
        } catch {
            splashFailed(L("Kon Splash niet starten: \(error.localizedDescription)"))
            return
        }
        process = p
        launched = p.arguments ?? []
        preventSleep(true)
        // Splash has no slots: it keeps shared starts itself (memory, SSD, --persistent-cache)
        if Settings.shared.keepEngineMemory && !leaveNothing { slots.reads(baseURL: baseURL) } else { slots.stopped() }
        loadProgress = 0
        logTail = ["$ splash " + p.arguments!.dropFirst(3).joined(separator: " ")]
        state = .starting(L("Splash bereidt het model voor…"))
        phaseStart = Date()
        phaseExpected = LoadClock.expected(clockKey("load"), guess: LoadClock.firstLoad(model.memory ?? model.totalSize))
        pollHealth()
    }

    /// Shows a state without a process behind it (README screenshots).
    func previewState(_ s: State, model: ModelInfo? = nil) { state = s; self.model = model }

    /// Stop and wait until the process is gone (switching models needs the memory back first).
    func stopAndWait() async {
        guard process != nil else { state = .stopped; return }
        stop()
        // a save first, then the interrupt, and a terminate after 10 s: wait for all of it, or a model started next
        // found the old process still there and did not start (start() returns when one runs)
        for _ in 0..<120 where process != nil { try? await Task.sleep(for: .milliseconds(500)) }
    }

    /// Set while a stop that was asked for is under way: how the process then ends is no failure.
    private var stopping = false

    /// Unloading begins: a state of its own until the process is gone, with its own clock.
    private func beginUnloading() {
        guard process != nil, state != .stopping else { return }
        if model != nil {
            phaseExpected = LoadClock.expected(clockKey("unload"), guess: LoadClock.firstUnload(model?.memory ?? model?.totalSize ?? 0))
        }
        phaseStart = Date()
        state = .stopping
    }

    func stop() {
        restartAfterStop = false
        // one stop is enough: a second interrupt makes llama-server quit at once, without writing what it keeps
        guard !stopping || process == nil else { return }
        // the conversation in the engine is saved first, so it continues after a restart without reading it all again
        if process != nil, state == .running, !stopping, slots.hasUnsaved {
            stopping = true
            healthTask?.cancel()
            beginUnloading()
            Task {
                await slots.saveCurrent(onlyWhenIdle: true)
                stopNow()
            }
            return
        }
        stopNow()
    }

    /// For quitting the app: the save blocks (nothing async runs any more), then the engine stops.
    func stopForQuit() {
        restartAfterStop = false
        if process != nil {
            if state == .running { slots.saveBlocking() }
            else { writeLog("MacAIMagic: afsluiten, engine niet klaar (\(state)): niets bewaard") }
        }
        stopNow()
    }

    /// The process that was asked to stop.
    private weak var interrupted: Process?

    private func stopNow() {
        stopping = process != nil
        slots.willStop()
        beginUnloading()
        healthTask?.cancel()
        let p = process
        if let p, interrupted !== p { interrupted = p; p.interrupt() }
        // Splash drains its requests and flushes its persistent cache first: up to 45 s at worst
        let grace: Double = kind == .splash ? 45 : 10
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) { if p?.isRunning == true { p?.terminate() } }
    }

    /// The GGUF metadata dump is noise (hundreds of lines), and carries the file's original names: not in the log either.
    nonisolated static func keepsInLog(_ line: some StringProtocol) -> Bool {
        !(line.contains("llama_model_loader:") || line.contains("print_info: general.") || line.contains("quantize.")
            || line.range(of: "maya", options: .caseInsensitive) != nil)
    }

    /// How the running llama-server was started, to start it again the same way after its GPU backend broke.
    private struct Launch { var model: ModelInfo; var shards: [URL]; var plan: MemoryPlan; var vision: URL?; var draft: URL?; var rpc: String? }
    private var lastLaunch: Launch?
    /// The GPU ran out of memory once: llama-server's Metal backend stays broken ("Compute error." to every request
    /// after), while the process lives on. The engine is stopped and started again (2026-12-13: the Studio's second
    /// engine answered nothing but errors for an hour).
    private var restartAfterStop = false
    /// Restarts in a row without a good answer in between, so a model that never fits does not loop.
    private var gpuRestarts: [Date] = []

    nonisolated static func backendBroken(_ line: Substring) -> Bool {
        line.contains("backend is in error state") || line.contains("kIOGPUCommandBufferCallbackErrorOutOfMemory")
    }

    private func gpuFailed() {
        guard kind == .llama, process != nil, !stopping, !restartAfterStop, lastLaunch != nil else { return }
        gpuRestarts = gpuRestarts.filter { Date().timeIntervalSince($0) < 3600 } + [Date()]
        guard gpuRestarts.count <= 3 else {
            writeLog("MacAIMagic: het GPU-geheugen raakte opnieuw op; de engine wordt niet nog eens gestart")
            return
        }
        writeLog("MacAIMagic: het GPU-geheugen raakte op en de engine rekent niet meer; hij start opnieuw")
        restartAfterStop = true
        stopNow()
    }

    private func consume(_ text: String, raw: Data) {
        // whole lines only: a chunk can end halfway a line
        logPending += text
        if let end = logPending.lastIndex(of: "\n") {
            let lines = logPending[...end].split(separator: "\n", omittingEmptySubsequences: false).dropLast()
            let kept = lines.filter { Self.keepsInLog($0) }.joined(separator: "\n")
            if !kept.isEmpty { logHandle?.write(Data((kept + "\n").utf8)) }
            logPending = String(logPending[logPending.index(after: end)...])
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard Self.keepsInLog(line) else { continue }
            logTail.append(String(line))
            // llama.cpp prints a dot per loaded chunk; the tensor loader also reports "loading tensors"
            if line.contains("load_tensors") { state = .starting(L("Gewichten laden…")) }
            if line.contains("warming up") { state = .starting(L("Opwarmen…")); loadProgress = 0.95 }
            if line.contains("lazy read enabled") { state = .starting(L("Engram-tabellen koppelen…")) }
            if kind == .splash { splashProgress(line) }
            if Self.backendBroken(line) { gpuFailed() }
        }
        if text.allSatisfy({ $0 == "." || $0 == "\n" }) { loadProgress = min(0.9, loadProgress + 0.002 * Double(text.count)) }
        if logTail.count > 400 { logTail.removeFirst(logTail.count - 400) }
    }

    private func terminated(code: Int32) {
        healthTask?.cancel()
        process = nil
        slots.stopped()
        preventSleep(false)
        try? logHandle?.close()
        logHandle = nil
        // 0: clean exit, 2 / 15: our interrupt or terminate. A stop that was asked for is a stop whatever the exit
        // code: llama.cpp's Metal backend can assert while it shuts down after a cancelled request (code 6,
        // "rsets->data count == 0"), and that is no failure of the model.
        let asked = stopping
        stopping = false
        if state == .stopping, let start = phaseStart, model != nil {
            LoadClock.record(clockKey("unload"), took: Date().timeIntervalSince(start))
        }
        phaseStart = nil
        // Splash: 0 a stop, 130/143 a stop before it served; 1 a failed start, 2 refused arguments, 69 gave up
        if restartAfterStop, let l = lastLaunch {
            restartAfterStop = false
            state = .stopped
            start(model: l.model, shards: l.shards, plan: l.plan, vision: l.vision, draft: l.draft, rpc: l.rpc)
        } else if Self.cleanExit(code, kind: kind) || asked {
            state = .stopped
        } else {
            let last = logTail.last(where: { $0.localizedCaseInsensitiveContains("error") || $0.contains("failed") }) ?? logTail.last ?? ""
            let why = L("Engine gestopt (code \(code)): \(last)")
            if kind == .splash { splashFailed(why) } else { state = .failed(why) }
        }
    }

    /// The display may still sleep; the system does not, until the engine stops.
    private func preventSleep(_ on: Bool) {
        if on, sleepAssertion == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                        IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                        "MacAIMagic: het model draait" as CFString, &sleepAssertion)
        } else if !on, sleepAssertion != 0 {
            IOPMAssertionRelease(sleepAssertion)
            sleepAssertion = 0
        }
    }

    nonisolated static func splashEnvironment(_ base: [String: String], home: URL, appPID: Int32, apiKey: String) -> [String: String] {
        var env = base
        env["HOME"] = home.path                         // its data, locks and caches in MacAIMagic's own folder
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        env["SPLASH_APP_PID"] = String(appPID)          // it stops itself when the app is gone, also after a crash
        env["SPLASH_API_KEY"] = apiKey.isEmpty ? nil : apiKey
        return env
    }

    private func splashFailed(_ why: String) {
        writeLog("MacAIMagic: Splash: \(why)")
        state = .starting(L("Splash startte niet; de eigen engine neemt het over…"))
        onSplashFailure?(why)
        // nobody took over (another model chosen meanwhile, or it cannot start): then it failed after all
        if process == nil, case .starting = state { state = .failed(why) }
    }

    nonisolated static func cleanExit(_ code: Int32, kind: Kind) -> Bool {
        kind == .splash ? [0, 130, 143].contains(code) : [0, 2, 15].contains(code)
    }

    /// Splash's console while it starts: "Loading · …", "Weights loaded in N s.", "Warming up · k of N steps", "Ready · …".
    /// The first start of a model reads the whole GGUF once (its sha256), which takes a while.
    private func splashProgress(_ line: Substring) {
        if line.contains("Loading ·") { state = .starting(L("Splash bereidt het model voor (de eerste keer duurt dit langer)…")) }
        if line.contains("Weights loaded") { state = .starting(L("Gewichten geladen")); loadProgress = max(loadProgress, 0.5) }
        if let r = line.range(of: #"Warming up · (\d+) of (\d+)"#, options: .regularExpression) {
            let nums = line[r].split(whereSeparator: { !$0.isNumber }).compactMap { Double($0) }
            if nums.count == 2, nums[1] > 0 {
                state = .starting(L("Opwarmen…"))
                loadProgress = 0.5 + 0.45 * nums[0] / nums[1]
            }
        }
    }

    private func pollHealth() {
        healthTask?.cancel()
        let url = baseURL.appendingPathComponent("health")
        healthTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                var req = URLRequest(url: url)
                req.timeoutInterval = 2
                if let (_, resp) = try? await URLSession.shared.data(for: req),
                   (resp as? HTTPURLResponse)?.statusCode == 200 {
                    if let start = self.phaseStart, self.model != nil {
                        LoadClock.record(self.clockKey("load"), took: Date().timeIntervalSince(start))
                    }
                    self.phaseStart = nil
                    self.state = .running
                    self.loadProgress = 1
                    return
                }
            }
        }
    }
}

/// Engines left behind by an app that was forced to quit: they hold their port and over 100 GB of memory, and a new
/// engine would fail on that. Engines of an app that still runs have that app as parent, and are left alone.
enum EngineOrphans {
    /// `app`: only the engines of the app at this path (the test version leaves the installed app's alone).
    static func pids(inProcessList list: String, app: String? = TestBuild.isActive ? Bundle.main.bundlePath : nil) -> [Int32] {
        list.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3, parts[1] == "1",
                  parts[2].contains("/Contents/Resources/engine/llama-server") || parts[2].contains("/Contents/Resources/engine/ggml-rpc-server"), app.map({ parts[2].hasPrefix($0 + "/") }) ?? true
            else { return nil }
            return Int32(parts[0])
        }
    }

    static func stop() {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-axo", "pid=,ppid=,command="]
        let pipe = Pipe()
        ps.standardOutput = pipe
        guard (try? ps.run()) != nil else { return }
        let list = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ps.waitUntilExit()
        let orphans = pids(inProcessList: list)
        for pid in orphans { kill(pid, SIGINT) }    // as the app stops them: the expert cache gets saved
        for _ in 0..<40 where orphans.contains(where: { kill($0, 0) == 0 }) { usleep(250_000) }
        for pid in orphans where kill(pid, 0) == 0 { kill(pid, SIGTERM) }
    }
}

