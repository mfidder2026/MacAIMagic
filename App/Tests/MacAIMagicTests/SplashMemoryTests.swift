import XCTest
import Darwin
@testable import MacAIMagic

/// Long conversations and memory with Splash (docs/RESEARCH.md section 34), on Splash and then on the own engine as the
/// app starts it: a word hidden in the middle of a long text at an eighth, half and almost all of the context, a text
/// longer than the context, then the Documents engine beside it and an image of 1024 × 1024 while both run.
/// MACAIMAGIC_SPLASH_MEMORY=1 with MACAIMAGIC_SPLASH_TEST (1 = Qwen3.6). The test gets engines (ports 8097 and 8096), a
/// log and a picture folder of its own: the app's logs, slots and pictures stay as they are.
@MainActor
final class SplashMemoryTests: XCTestCase {
    private let needle = "KORENBLOEM"

    func testLongContextsAndMemoryNextToDocumentsAndImages() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["MACAIMAGIC_SPLASH_MEMORY"] != nil, let v = env["MACAIMAGIC_SPLASH_TEST"] else {
            throw XCTSkip("MACAIMAGIC_SPLASH_MEMORY and MACAIMAGIC_SPLASH_TEST not both set")
        }
        let id = v == "1" ? "qwen3.6-35b-a3b-q4" : String(v.split(separator: ",")[0])
        SplashRuntime.shared.refresh()
        guard SplashRuntime.shared.state == .installed else { throw XCTSkip("Splash is not installed") }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("splash-memory-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let corpus = try Self.corpus()

        let s = Settings.shared
        let saved = (s.splash, s.mtp, s.ngramMod, s.fastModel, s.imageModel)
        defer { (s.splash, s.mtp, s.ngramMod, s.fastModel, s.imageModel) = saved }
        (s.mtp, s.ngramMod) = (true, true)
        let engine = EngineController(port: 8097, logFile: scratch.appendingPathComponent("engine.log"),
                                      slots: SlotKeeper(folder: scratch.appendingPathComponent("slots")))
        let fast = EngineController(port: 8096, logFile: scratch.appendingPathComponent("engine-fast.log"))
        let app = AppState(engine: engine, fast: fast, bench: BenchmarkRunner(file: scratch.appendingPathComponent("benchmarks.json")))
        let savedModel = app.selectedModelID
        defer { app.selectedModelID = savedModel }
        app.images.root = scratch.appendingPathComponent("images", isDirectory: true)
        app.images.logFile = scratch.appendingPathComponent("image.log")
        app.selectedModelID = id
        let model = try XCTUnwrap(app.selectedModel)
        let plan = try XCTUnwrap(app.plan)
        print("MEMORY \(model.name): context \(plan.contextSize), planned resident \(Self.gb(plan.resident)), GPU limit \(Self.gb(plan.gpuLimit)), "
              + "physical \(Self.gb(app.system.physicalMemory)); fast model \(app.documentEngines.fastChoice?.name ?? "none"); "
              + "image model \(app.imageModel?.name ?? "none") (\(app.imageModel.map { app.models.status($0.id).isComplete } == true ? "downloaded" : "missing"))")
        let sampler = MemorySampler()
        sampler.start()
        defer { sampler.stop() }

        for kind in [EngineController.Kind.splash, .llama] {
            s.splash = kind == .splash
            await report(sampler, "\(kind) before the start", app)
            app.startEngine()
            var t0 = Date()
            // the start may first ask the helpers of a cluster whether they answer (the test settings name one that does not)
            while Date().timeIntervalSince(t0) < 60, engine.state == .stopped { try await Task.sleep(for: .milliseconds(100)) }
            XCTAssertEqual(engine.kind, kind)
            t0 = Date()
            while Date().timeIntervalSince(t0) < 900, !engine.state.isRunning {
                if case .failed = engine.state { break }
                try await Task.sleep(for: .milliseconds(250))
            }
            guard engine.state.isRunning else {
                XCTFail("\(kind) did not start: \(engine.state)\n\(engine.logTail.suffix(20).joined(separator: "\n"))")
                await engine.stopAndWait()
                continue
            }
            print("MEMORY \(kind) started in \(String(format: "%.1f", Date().timeIntervalSince(t0))) s: \(engine.logTail.first ?? "")")
            await report(sampler, "\(kind) started", app)

            // long texts: the word in the middle, then a story, so the writing speed at that length shows too
            var charsPerToken = 3.6
            for (round, share) in [0.125, 0.5, 0.92].enumerated() {
                guard await enoughRoom(sampler, app) else { break }
                let tokens = Int(Double(plan.contextSize) * share) - 600
                var chars = Int(Double(tokens) * charsPerToken)
                var text = ""
                var r = Reply()
                // code takes more tokens per letter than prose: a text that turns out too long is made shorter
                for _ in 0..<4 {
                    text = Self.text(corpus, chars: chars, needle: needle, round: round)
                    r = try await Self.ask(engine.baseURL, text + "\n\nBegin je antwoord met het codewoord voor deze test. Schrijf daarna "
                                           + "een verhaal van 150 woorden over de Waddenzee.", maxTokens: 300)
                    guard r.status != 200, r.body.lowercased().contains("context") else { break }
                    print("MEMORY \(kind) \(chars) letters were too long: \(r.body.prefix(160))")
                    chars = chars * 88 / 100
                }
                let answer = r.answer.prefix(120).replacingOccurrences(of: "\n", with: " ")
                print("MEMORY \(kind) \(r.promptTokens) tokens: HTTP \(r.status), read \(Self.f(r.readTPS)) tok/s, write \(Self.f(r.writeTPS)) tok/s "
                      + "(\(r.completionTokens) tokens), \(String(format: "%.1f", r.seconds)) s | \(answer)")
                XCTAssertEqual(r.status, 200, r.body.prefix(300).description)
                XCTAssertTrue(r.answer.uppercased().contains(needle), "\(kind) at \(r.promptTokens) tokens: \(answer)")
                if r.promptTokens > 0 { charsPerToken = Double(text.count) / Double(r.promptTokens) }
                await report(sampler, "\(kind) after \(r.promptTokens) tokens", app)
            }

            // longer than the context: the error the chat recognises ("context") to shorten and try again
            let over = Self.text(corpus, chars: Int(Double(plan.contextSize) * 1.1 * charsPerToken), needle: needle, round: 9)
            let o = try await Self.ask(engine.baseURL, over + "\n\nWat is het codewoord?", maxTokens: 20)
            print("MEMORY \(kind) longer than the context: HTTP \(o.status), \(o.body.prefix(240).replacingOccurrences(of: "\n", with: " "))")
            XCTAssertNotEqual(o.status, 200)
            XCTAssertTrue(o.body.lowercased().contains("context"), o.body)
            XCTAssertTrue(engine.state.isRunning, "\(kind) after a text longer than the context: \(engine.state)")

            // Documents: the fast model beside it, as a quick action starts it
            if app.documentEngines.fastChoice != nil, await enoughRoom(sampler, app) {
                let t = Date()
                let where_ = try await app.documentEngines.endpoint(.fast)
                print("MEMORY \(kind) Documents engine \(where_.model) at \(where_.url) in \(String(format: "%.1f", Date().timeIntervalSince(t))) s")
                XCTAssertEqual(where_.url, fast.baseURL)
                let q = try await Self.ask(fast.baseURL, "Verbeter de spelling: 'Het weer is vandaag erg mooi en zonig.'", maxTokens: 60)
                XCTAssertEqual(q.status, 200)
                print("MEMORY \(kind) Documents answer: write \(Self.f(q.writeTPS)) tok/s | \(q.answer.prefix(100))")
                await report(sampler, "\(kind) with the Documents engine", app)
            }

            // an image while both run: the app stops an engine only when this Mac lacks the room for it
            if let im = app.imageModel, app.models.status(im.id).isComplete, await enoughRoom(sampler, app) {
                let t = Date()
                let result = await app.makeImageNow(prompt: "Een rode appel op een houten tafel, zacht licht", size: ImageSize(width: 1024, height: 1024),
                                                    seed: 7, measuring: true)
                print("MEMORY \(kind) image: \(result.map { "\(String(format: "%.1f", $0.seconds)) s, on the GPU \($0.onGPU)" } ?? "failed: \(app.images.error ?? "")") "
                      + "in \(String(format: "%.1f", Date().timeIntervalSince(t))) s; steps \(app.images.steps.map(\.title)); "
                      + "engine \(engine.state), Documents \(fast.state)")
                XCTAssertNotNil(result, app.images.error ?? "")
                await report(sampler, "\(kind) during and after the image", app)
                if engine.state.isRunning {
                    let after = try await Self.ask(engine.baseURL, "Noem drie Waddeneilanden.", maxTokens: 60)
                    XCTAssertEqual(after.status, 200)
                    print("MEMORY \(kind) answer after the image: write \(Self.f(after.writeTPS)) tok/s | \(after.answer.prefix(100))")
                }
            }

            await fast.stopAndWait()
            await engine.stopAndWait()
            try await Task.sleep(for: .seconds(3))
            await report(sampler, "\(kind) stopped", app)
        }
        let left = await SplashRuntime.run("/usr/bin/pgrep", ["-f", "launcher.py serve --model local/\(id)"])
        XCTAssertNotEqual(left.code, 0, "a Splash process stayed: \(left.output)")
    }

    // MARK: memory

    /// Stops measuring when the Mac gets short: the image and the next long text wait for room, as they do in the app.
    private func enoughRoom(_ sampler: MemorySampler, _ app: AppState) async -> Bool {
        let free = SystemInfo.availableMemory()
        if free < 16 << 30 || MemorySampler.pressure() > 1 {
            print("MEMORY stopping early: \(Self.gb(free)) free, pressure \(MemorySampler.pressure())")
            return false
        }
        return true
    }

    /// The engines' own memory (phys_footprint; llama-server maps the model file, which does not count there), and the Mac's
    /// since the last report: the free memory is what compares the two engines.
    private func report(_ sampler: MemorySampler, _ label: String, _ app: AppState) async {
        let own = ProcessInfo.processInfo.processIdentifier
        let ps = await SplashRuntime.run("/bin/ps", ["-A", "-o", "pid=,ppid=,command="])
        var parent: [Int32: Int32] = [:]
        var command: [Int32: String] = [:]
        for line in ps.output.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3, let pid = Int32(parts[0]), let ppid = Int32(parts[1]) else { continue }
            parent[pid] = ppid
            command[pid] = String(parts[2])
        }
        // each child of this test with everything under it
        var groups: [Int32: [Int32]] = [:]
        for pid in parent.keys {
            var p = pid
            var steps = 0
            while let up = parent[p], up != own, up > 1, steps < 20 { p = up; steps += 1 }
            if parent[p] == own { groups[p, default: []].append(pid) }
        }
        var parts: [String] = []
        for (top, members) in groups.sorted(by: { $0.key < $1.key }) {
            var bytes: UInt64 = 0
            for pid in members { bytes += await Self.footprint(pid) }
            let cmd = command[top] ?? ""
            let name = cmd.contains("/Splash/") ? "Splash" : cmd.contains("--port 8096") ? "Documents" : cmd.contains("llama-server") ? "own engine"
                : cmd.contains("image-engine") ? "image" : String(cmd.split(separator: " ").first?.split(separator: "/").last ?? "?")
            if bytes > 200 << 20 { parts.append("\(name) \(Self.gb(bytes))") }
        }
        let peak = sampler.take()
        print("MEMORY [\(label)] \(parts.isEmpty ? "no engine" : parts.joined(separator: ", ")); free now \(Self.gb(SystemInfo.availableMemory())), "
              + "lowest \(Self.gb(peak.minFree)); swap \(Self.gb(MemorySampler.swapUsed())) (highest \(Self.gb(peak.maxSwap))); "
              + "pressure \(peak.maxPressure)")
    }

    private static func footprint(_ pid: Int32) async -> UInt64 {
        let out = await SplashRuntime.run("/usr/bin/footprint", ["-f", "bytes", "-p", String(pid)])
        guard let r = out.output.range(of: #"Footprint: (\d+) B"#, options: .regularExpression) else { return 0 }
        return UInt64(out.output[r].dropFirst("Footprint: ".count).dropLast(2)) ?? 0
    }

    // MARK: requests

    struct Reply {
        var status = 0, body = "", answer = "", promptTokens = 0, completionTokens = 0
        var readTPS = 0.0, writeTPS = 0.0, seconds = 0.0
    }

    /// One request as the app's quick actions send it: no model name, thinking off, the speeds from the engine's timings.
    private static func ask(_ base: URL, _ content: String, maxTokens: Int) async throws -> Reply {
        var req = URLRequest(url: base.appendingPathComponent("v1/chat/completions"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 1200
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "messages": [["role": "user", "content": content]], "max_tokens": maxTokens, "temperature": 0, "stream": false,
            "chat_template_kwargs": ["enable_thinking": false],
        ] as [String: Any])
        let t = Date()
        let (data, response) = try await URLSession.shared.data(for: req)
        var r = Reply()
        r.seconds = Date().timeIntervalSince(t)
        r.status = (response as? HTTPURLResponse)?.statusCode ?? 0
        r.body = String(decoding: data, as: UTF8.self)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return r }
        let message = ((json["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]) ?? [:]
        r.answer = message["content"] as? String ?? ""
        let usage = json["usage"] as? [String: Any] ?? [:]
        r.promptTokens = usage["prompt_tokens"] as? Int ?? 0
        r.completionTokens = usage["completion_tokens"] as? Int ?? 0
        let timings = json["timings"] as? [String: Any] ?? [:]
        r.readTPS = timings["prompt_per_second"] as? Double ?? 0
        r.writeTPS = timings["predicted_per_second"] as? Double ?? 0
        return r
    }

    // MARK: text

    /// This repository's own texts and code, as a long document to read.
    private static func corpus() throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        var files = ["docs/RESEARCH.md", "README.md"].map { root.appendingPathComponent($0) }
        let fm = FileManager.default
        for folder in ["help/nl", "App/Sources/MacAIMagic"] {
            let e = fm.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil)
            let found = (e?.allObjects as? [URL] ?? []).filter { ["md", "swift"].contains($0.pathExtension) && !$0.lastPathComponent.hasPrefix("Translations") }
            files += found.sorted { $0.path < $1.path }
        }
        return try files.map { "=== \($0.lastPathComponent)\n" + (try String(contentsOf: $0, encoding: .utf8)) }.joined(separator: "\n\n")
    }

    /// `chars` of the corpus with the code word in the middle; every round starts differently, so no engine reuses the round before.
    private static func text(_ corpus: String, chars: Int, needle: String, round: Int) -> String {
        var body = ""
        while body.count < chars { body += corpus + "\n\n" }
        body = String(body.prefix(chars))
        let middle = body.index(body.startIndex, offsetBy: body.count / 2)
        let cut = body[middle...].firstIndex(of: "\n") ?? middle
        body.insert(contentsOf: "\n\nBELANGRIJK: het codewoord voor deze test is \(needle).\n\n", at: cut)
        return "Testronde \(round) (\(UUID().uuidString)). Lees de volgende tekst.\n\n" + body
    }

    private static func gb(_ b: UInt64) -> String { String(format: "%.1f GB", Double(b) / 1e9) }
    private static func f(_ v: Double) -> String { String(format: "%.0f", v) }
}

/// The Mac's lowest free memory, highest swap and memory pressure between two reports, read twice a second.
final class MemorySampler: @unchecked Sendable {
    private let lock = NSLock()
    private var minFree = UInt64.max
    private var maxSwap: UInt64 = 0
    private var maxPressure: Int32 = 0
    private var timer: DispatchSourceTimer?

    func start() {
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        t.schedule(deadline: .now(), repeating: .milliseconds(500))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            let free = SystemInfo.availableMemory(), swap = Self.swapUsed(), pressure = Self.pressure()
            self.lock.lock()
            self.minFree = min(self.minFree, free)
            self.maxSwap = max(self.maxSwap, swap)
            self.maxPressure = max(self.maxPressure, pressure)
            self.lock.unlock()
        }
        t.resume()
        timer = t
    }

    func stop() { timer?.cancel(); timer = nil }

    func take() -> (minFree: UInt64, maxSwap: UInt64, maxPressure: Int32) {
        lock.lock()
        defer { minFree = .max; maxSwap = 0; maxPressure = 0; lock.unlock() }
        return (minFree == .max ? SystemInfo.availableMemory() : minFree, maxSwap, maxPressure)
    }

    static func swapUsed() -> UInt64 {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        return sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 ? usage.xsu_used : 0
    }

    /// 1 normal, 2 warning, 4 critical.
    static func pressure() -> Int32 {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 ? level : 0
    }
}
