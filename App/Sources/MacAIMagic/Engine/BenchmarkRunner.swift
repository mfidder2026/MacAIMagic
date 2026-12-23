import Foundation

struct BenchResult: Codable, Identifiable, Hashable {
    var id = UUID()
    var modelID: String
    var modelName: String
    var date = Date()
    var loadSeconds: Double
    var promptTPS: Double
    var promptTokens: Int
    var decodeTPS: Double
    var decodeTokens: Int
    var ssdMBs: Double          // average SSD reads while writing
    var wiredGB: Double
    var cpuMoELayers: Int
    /// Larger than memory: the GPU expert cache (nil in results from before 1.4)
    var expertCacheGB: Double?
    /// A model that makes images: the seconds for one image of `imageSize`, with loading; the image tokens per second go in
    /// decodeTPS. Nil for a model that chats.
    var imageSeconds: Double?
    var imageSize: String?
    /// How busy the GPU was just before this model started, with no engine running: another program (or a window it
    /// draws without end) shares the GPU then, and the speeds come out too low. Nil: not measured (older results,
    /// or the model was already running).
    var otherGPU: Double?
    /// "splash" when Splash ran the model; nil the own engine (and every result from before 1.14.18).
    var engine: String? = nil
    var makesImage: Bool { imageSeconds != nil }
    /// The model's name, and the engine when it was not the own one: both can stand in Compare side by side.
    var label: String { engine == "splash" ? modelName + " · Splash" : modelName }
    /// Another program kept the GPU busy before the measurement (`otherGPUBusy` percent or more).
    var sharedGPU: Bool { (otherGPU ?? 0) >= BenchmarkRunner.otherGPUBusy }
    var imageSecondsOrZero: Double { imageSeconds ?? 0 }
}

/// Runs the same measurement on each model in turn: start it, read a ~2.5K-token prompt, write 300 tokens.
@MainActor
final class BenchmarkRunner: ObservableObject {
    @Published private(set) var results: [BenchResult] = []
    @Published private(set) var running: String?
    @Published private(set) var step = ""

    /// Where the results are kept: the app's own file; a test gives one of its own.
    private let file: URL

    init(file: URL = Paths.benchmarksFile) {
        self.file = file
        if let data = try? Data(contentsOf: file),
           let list = try? JSONDecoder().decode([BenchResult].self, from: data) {
            results = list
        }
    }

    /// The latest result per model and engine, in catalog order: a model measured on Splash and on the own engine shows twice.
    var latest: [BenchResult] {
        ModelCatalog.shared.all.flatMap { m in
            [nil, "splash"].compactMap { engine in results.last { $0.modelID == m.id && $0.engine == engine } }
        }
    }

    func run(_ ids: [String], app: AppState) async {
        // the comparison starts each model by choosing it; afterwards the user's own choice comes back (it stayed on the
        // last model measured: after a full run Ling-3.0-tiny was the chosen model and ran instead of Qwen3.8-Flash-Next)
        let chosen = app.selectedModelID
        let wasRunning = app.engine.state.isRunning ? app.engine.model?.id : nil
        for id in ids {
            guard let model = ModelCatalog.shared.model(id), app.models.status(id).isComplete else { continue }
            running = model.name
            if ModelCatalog.shared.images.contains(model) {
                await measureImage(model, app: app)
                continue
            }
            step = "Engine starten…"
            var otherGPU: Double?
            if app.engine.model?.id != id || !app.engine.state.isRunning {
                await app.engine.stopAndWait()
                // no engine runs now: what keeps the GPU busy is another program, and it makes this measurement too slow.
                // Wait until it is quiet (the previous model's unloading, a window settling), at most 20 s
                step = "Wachten tot de GPU vrij is…"
                otherGPU = await Self.gpuLoadNow()
                for _ in 0..<9 where (otherGPU ?? 0) >= Self.otherGPUBusy {
                    otherGPU = await Self.gpuLoadNow()
                }
                step = "Engine starten…"
                app.selectedModelID = id
                app.startEngine()
            }
            let started = Date()
            await app.startBegun()
            while !app.engine.state.isRunning {
                if case .failed = app.engine.state { break }
                if app.engine.state == .stopped || app.engine.state == .stopping { break }     // stopped by the user: the next one
                if Date().timeIntervalSince(started) > 1800 { break }
                try? await Task.sleep(for: .seconds(1))
            }
            guard app.engine.state.isRunning, let plan = app.plan else { continue }
            let load = Date().timeIntervalSince(started)
            do {
                step = "Prompt lezen…"
                let p = try await complete(app.engine.baseURL, prompt: Self.longPrompt(), maxTokens: 16)
                step = "Schrijven…"
                let t0 = Date()
                let d = try await complete(app.engine.baseURL, prompt: "Schrijf een verhaal van 300 woorden over een vuurtorenwachter op Terschelling.", maxTokens: 300)
                let during = app.metrics.samples.filter { $0.t >= t0 }
                let ssd = during.isEmpty ? 0 : during.map(\.ssdMBs).reduce(0, +) / Double(during.count)
                let r = BenchResult(modelID: id, modelName: model.name, loadSeconds: load,
                                    promptTPS: p.promptTPS, promptTokens: p.promptTokens,
                                    decodeTPS: d.decodeTPS, decodeTokens: d.decodeTokens,
                                    ssdMBs: ssd, wiredGB: during.map(\.wiredGB).max() ?? 0, cpuMoELayers: plan.cpuMoELayers,
                                    expertCacheGB: Double(plan.expertCache) / 1e9, otherGPU: otherGPU,
                                    engine: app.engine.kind == .splash ? "splash" : nil)
                results.append(r)
                save()
            } catch {
                step = "Fout: \(error.localizedDescription)"
            }
        }
        let back = Self.afterRun(chosen: chosen, wasRunning: wasRunning,
                                 nowRunning: app.engine.state.isRunning ? app.engine.model?.id : nil)
        if back.stop {
            step = "Engine stoppen…"
            await app.engine.stopAndWait()
        }
        if app.selectedModelID != chosen { app.selectedModelID = chosen }
        if back.start { app.startEngine() }
        running = nil
        step = ""
    }

    /// From this GPU load (percent) with no engine running, the comparison waits, and then says the GPU was shared.
    /// Measured on the M3 Max (2026-11-15): idle 0-13%; the Claude app drawing a conversation 21-25%, and GLM-5.3-Flash
    /// Compact still wrote 23.9 tokens/s; Claude's screen control holding the app window 65-97%, and it wrote 2.5.
    nonisolated static let otherGPUBusy = 50.0

    /// The GPU's load over two seconds (six samples).
    static func gpuLoadNow() async -> Double {
        var sum = 0.0
        for _ in 0..<6 {
            sum += LiveMetrics.gpuUtilization()
            try? await Task.sleep(for: .milliseconds(333))
        }
        return sum / 6
    }

    /// What follows a comparison: a model the comparison left running stops, unless it is the user's own; the user's own
    /// model starts again when it ran before the comparison.
    nonisolated static func afterRun(chosen: String, wasRunning: String?, nowRunning: String?) -> (stop: Bool, start: Bool) {
        let stop = nowRunning != nil && nowRunning != chosen
        let start = wasRunning == chosen && (nowRunning != chosen)
        return (stop, start)
    }

    /// The same image every time: a fixed description and seed, at the size measured on every Mac. The chat engine stops first.
    static let imagePrompt = "a lighthouse on a rocky coast at dusk, waves, photo"
    static let imageSize = ImageSize(width: 1024, height: 1024)

    private func measureImage(_ model: ModelInfo, app: AppState) async {
        step = "Afbeelding maken…"
        let saved = Settings.shared.imageModel
        Settings.shared.imageModel = model.id
        defer { Settings.shared.imageModel = saved }
        let root = app.images.root
        app.images.root = FileManager.default.temporaryDirectory.appendingPathComponent("macaimagic-measure")
        defer { app.images.root = root }
        let t0 = Date()
        guard let r = await app.makeImageNow(prompt: Self.imagePrompt, size: Self.imageSize, seed: 7, measuring: true) else {
            step = "Fout: \(app.images.error ?? "")"
            return
        }
        try? FileManager.default.removeItem(atPath: r.path)
        let during = app.metrics.samples.filter { $0.t >= t0 }
        results.append(BenchResult(modelID: model.id, modelName: model.name, loadSeconds: 0, promptTPS: 0, promptTokens: 0,
                                   decodeTPS: r.tokensPerSecond ?? 0, decodeTokens: ImagePlanner.tokensPerStep(Self.imageSize) * 4,
                                   ssdMBs: during.isEmpty ? 0 : during.map(\.ssdMBs).reduce(0, +) / Double(during.count),
                                   wiredGB: during.map(\.wiredGB).max() ?? 0, cpuMoELayers: 0, expertCacheGB: nil,
                                   imageSeconds: r.seconds, imageSize: Self.imageSize.key))
        save()
    }

    private struct Timings { var promptTPS = 0.0, promptTokens = 0, decodeTPS = 0.0, decodeTokens = 0 }

    private func complete(_ base: URL, prompt: String, maxTokens: Int) async throws -> Timings {
        var req = URLRequest(url: base.appendingPathComponent("v1/chat/completions"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !Settings.shared.apiKey.isEmpty { req.setValue("Bearer \(Settings.shared.apiKey)", forHTTPHeaderField: "Authorization") }
        req.timeoutInterval = 1800
        let body: [String: Any] = [
            "messages": [["role": "user", "content": prompt]],
            "max_tokens": maxTokens, "temperature": 0.7,
            "chat_template_kwargs": ["enable_thinking": false],
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw AppState.ImproveError(L("Engine gaf \(status): \(String(decoding: data.prefix(300), as: UTF8.self))")) }
        let t = ((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["timings"] as? [String: Any]) ?? [:]
        // (an answer without its times was kept as 0 tokens/s)
        guard !t.isEmpty else { throw AppState.ImproveError(L("De engine gaf geen meetwaarden.")) }
        return Timings(promptTPS: t["prompt_per_second"] as? Double ?? 0, promptTokens: t["prompt_n"] as? Int ?? 0,
                       decodeTPS: t["predicted_per_second"] as? Double ?? 0, decodeTokens: t["predicted_n"] as? Int ?? 0)
    }

    /// ~2.5K tokens of varied text; a fresh first line each run so the prompt cache never hides the reading cost.
    static func longPrompt() -> String {
        let topics = ["de geschiedenis van de Nederlandse waterbouw", "hoe een mixture-of-experts taalmodel werkt",
                      "de werking van unified memory in Apple Silicon", "het klimaat in de Waddenzee",
                      "de ontwikkeling van open-source software", "de natuurkunde van zonnepanelen"]
        var text = "[\(Date().timeIntervalSince1970)] Lees de volgende notities en vat ze samen in drie zinnen.\n\n"
        for i in 0..<36 {
            let t = topics[i % topics.count]
            text += "Notitie \(i + 1): over \(t). Dit onderwerp raakt aan techniek, economie en maatschappij. "
            text += "Onderzoekers noemen in rapport \(1000 + i * 7) vooral de kosten, de betrouwbaarheid en de gevolgen op lange termijn. "
            text += "In \(1950 + i) werd een belangrijke stap gezet, en sindsdien zijn er \(i * 3 + 2) grote verbeteringen geweest. "
            text += "Critici wijzen op risico's; voorstanders op kansen voor \(["regio's", "bedrijven", "studenten", "gemeenten"][i % 4]).\n"
        }
        return text
    }

    func clear() { results = []; save() }

    /// Exporteer meting: one file with this Mac's hardware and the results, without paths or names. Nothing leaves by itself:
    /// the user drops it in the form on GitHub (Deel op GitHub) and sees it all before sending.
    func exportData(system: SystemInfo) throws -> Data {
        struct Hardware: Encodable {
            let chip: String, model: String, memoryGB: Double, performanceCores: Int, gpuLimitGB: Double, wiredLimitMB: Int, macOS: String
        }
        struct Export: Encodable { let app: String, hardware: Hardware, results: [BenchResult] }
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let hardware = Hardware(chip: system.chip, model: Self.macModel(), memoryGB: (Double(system.physicalMemory) / 1e8).rounded() / 10,
                                performanceCores: system.performanceCores, gpuLimitGB: (Double(system.effectiveGPULimit) / 1e8).rounded() / 10,
                                wiredLimitMB: system.wiredLimitMB, macOS: "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(Export(app: Paths.appVersion ?? "source", hardware: hardware, results: results))
    }

    /// "Mac15,8": which Mac it is, without its name.
    static func macModel() -> String {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return "?" }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return "?" }
        return String(cString: bytes)
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(results) else { return }
        try? data.write(to: file, options: .atomic)
    }
}
