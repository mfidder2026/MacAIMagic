import XCTest
@testable import MacAIMagic

/// Splash as a second engine (docs/RESEARCH.md section 32): which Macs, which models, and how it is downloaded.
final class SplashTests: XCTestCase {
    func testTheChipGenerationIsReadFromItsName() {
        XCTAssertEqual(SystemInfo.generation(of: "Apple M3 Max"), 3)
        XCTAssertEqual(SystemInfo.generation(of: "Apple M1"), 1)
        XCTAssertEqual(SystemInfo.generation(of: "Apple M5 Pro"), 5)
        XCTAssertEqual(SystemInfo.generation(of: "Apple M10 Ultra"), 10)
        XCTAssertNil(SystemInfo.generation(of: "Apple Silicon"))
    }

    func testOnlyAnM3OrNewerWithMacOS26Point4() {
        let new = OperatingSystemVersion(majorVersion: 26, minorVersion: 4, patchVersion: 0)
        XCTAssertNil(SplashRuntime.unavailableReason(chip: "Apple M3 Max", os: new))
        XCTAssertNil(SplashRuntime.unavailableReason(chip: "Apple M5", os: OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)))
        XCTAssertNotNil(SplashRuntime.unavailableReason(chip: "Apple M1", os: new))
        XCTAssertNotNil(SplashRuntime.unavailableReason(chip: "Apple M2 Ultra", os: new))
        XCTAssertNotNil(SplashRuntime.unavailableReason(chip: "Apple M4", os: OperatingSystemVersion(majorVersion: 26, minorVersion: 3, patchVersion: 0)))
        XCTAssertNotNil(SplashRuntime.unavailableReason(chip: "Apple Silicon", os: new))
    }

    func testTheCatalogNamesSplashAndItsDrafts() throws {
        let c = ModelCatalog.shared
        let engine = try XCTUnwrap(c.engine("splash"))
        XCTAssertEqual(engine.version, "1.9.3")
        XCTAssertEqual(engine.size, 130_530_151)
        XCTAssertEqual(engine.sha256.count, 64)
        XCTAssertTrue(engine.url.contains("/releases/download/1.9.3/"))
        let withSplash = c.models.filter { $0.splash != nil }.map(\.id).sorted()
        XCTAssertEqual(withSplash, ["inkling-2-mini-q4", "mistral-5-nano", "muse-glimmer-1.5-30b-bf16", "muse-glimmer-1.5-30b-q4", "qwen3.6-35b-a3b-heretic-q4", "qwen3.6-35b-a3b-q4", "qwen3.8-27b-q8", "qwen3.8-flash-next-q4",
                                     "qwen4-35b-a3b-q4"])
        for m in c.models.compactMap({ $0.splash.map { ($0, $0) } }).map(\.0) {
            XCTAssertEqual(Set(m.draft.map(\.local)), ["dflash2/config.json", "dflash2/model.safetensors"])
            for f in m.draft {
                XCTAssertEqual(f.sha256.count, 64, f.local)
                XCTAssertTrue(f.url.contains("/resolve/") && !f.url.contains("/resolve/main/"), "pinned to a commit: \(f.url)")
            }
        }
        // the Heretic is Qwen3.6 with other weights: the same draft
        XCTAssertEqual(c.model("qwen3.6-35b-a3b-heretic-q4")?.splash, c.model("qwen3.6-35b-a3b-q4")?.splash)
        XCTAssertNil(c.model("glm-5.3-flash-compact")?.splash)
    }

    func testTheDraftDownloadsUnderAKeyOfItsOwn() {
        XCTAssertEqual(ModelStore.splashKey("qwen3.6-35b-a3b-q4"), "splash:qwen3.6-35b-a3b-q4")
    }

    private func plan(gpuLimit: UInt64 = 100 << 30, context: Int = 65_536) -> MemoryPlan {
        MemoryPlan(physical: 128 << 30, gpuLimit: gpuLimit, suggestedWiredLimitMB: 0, dense: 2 << 30, experts: 18 << 30,
                   engram: 0, overhead: 2 << 30, layers: 40, hostExpertLayers: [], gpuExperts: 18 << 30, cpuExperts: 0,
                   expertCache: 0, tensorSplit: [], threads: 12, contextSize: context, warnings: [])
    }

    @MainActor func testSplashStartsFromTheFilesOnThisMac() throws {
        let model = try XCTUnwrap(ModelCatalog.shared.model("qwen3.6-35b-a3b-q4"))
        let engine = EngineController(port: 8095)
        let draft = URL(fileURLWithPath: "/m/qwen/dflash2")
        let args = engine.splashArguments(model: model, shards: [URL(fileURLWithPath: "/m/qwen/q.gguf")], plan: plan(), vision: nil,
                                          splashDraft: draft, gpuWorkingSet: 96 << 30, keepConversations: false)
        func value(_ flag: String) -> String? { args.firstIndex(of: flag).map { args[$0 + 1] } }
        XCTAssertEqual(args.first, "serve")
        XCTAssertEqual(value("--model"), "local/qwen3.6-35b-a3b-q4")
        XCTAssertEqual(value("--model-dir"), "/m/qwen/q.gguf")
        XCTAssertEqual(value("--draft-model"), "/m/qwen/dflash2")
        // other apps may name the model by its id; the app's own requests send no name
        XCTAssertEqual(value("--served-model-name"), "qwen3.6-35b-a3b-q4")
        XCTAssertEqual(value("--port"), "8095")
        XCTAssertEqual(value("--max-context"), "65536")
        // the smaller of the plan's limit and the GPU's working set, less 4 GB for macOS and the second engine
        XCTAssertEqual(value("--max-memory"), "92G")
        XCTAssertTrue(args.contains("--offline"))
        XCTAssertEqual(value("--idle-release"), "off")
        XCTAssertTrue(args.contains("--language-only"))
        XCTAssertFalse(args.contains("--persistent-cache"))
        XCTAssertFalse(args.contains("--mmproj"))

        let seeing = engine.splashArguments(model: model, shards: [URL(fileURLWithPath: "/m/qwen/q.gguf")], plan: plan(gpuLimit: 10 << 30),
                                            vision: URL(fileURLWithPath: "/m/qwen/mmproj.gguf"), splashDraft: draft,
                                            gpuWorkingSet: 0, keepConversations: true)
        XCTAssertEqual(seeing.firstIndex(of: "--mmproj").map { seeing[$0 + 1] }, "/m/qwen/mmproj.gguf")
        XCTAssertFalse(seeing.contains("--language-only"))
        XCTAssertTrue(seeing.contains("--persistent-cache"))
        // never below 8 GB, whatever the Mac reports
        XCTAssertEqual(seeing.firstIndex(of: "--max-memory").map { seeing[$0 + 1] }, "8G")
    }

    func testSplashRunsWithItsOwnHomeAndStopsWithTheApp() {
        let home = URL(fileURLWithPath: "/data/Splash/home")
        let env = EngineController.splashEnvironment(["HOME": "/Users/x", "PATH": "/usr/bin", "SPLASH_API_KEY": "old"],
                                                     home: home, appPID: 4242, apiKey: "")
        XCTAssertEqual(env["HOME"], "/data/Splash/home")
        XCTAssertEqual(env["SPLASH_APP_PID"], "4242")
        XCTAssertEqual(env["PYTHONDONTWRITEBYTECODE"], "1")
        XCTAssertEqual(env["PATH"], "/usr/bin")
        XCTAssertNil(env["SPLASH_API_KEY"], "no key set in the app: none from the environment either")
        XCTAssertEqual(EngineController.splashEnvironment([:], home: home, appPID: 1, apiKey: "k")["SPLASH_API_KEY"], "k")
    }

    func testSplashStopCodesAreNotFailures() {
        for code: Int32 in [0, 130, 143] { XCTAssertTrue(EngineController.cleanExit(code, kind: .splash), "\(code)") }
        for code: Int32 in [1, 2, 69, 6] { XCTAssertFalse(EngineController.cleanExit(code, kind: .splash), "\(code)") }
        for code: Int32 in [0, 2, 15] { XCTAssertTrue(EngineController.cleanExit(code, kind: .llama), "\(code)") }
        XCTAssertFalse(EngineController.cleanExit(1, kind: .llama))
    }

    func testWhichEngineRunsTheModel() {
        func kind(usable: Bool = true, splash: Bool = true, draft: Bool = true, fits: Bool = true, cluster: Bool = false,
                  refused: Bool = false) -> EngineController.Kind {
            AppState.engineKind(splashUsable: usable, hasSplash: splash, draftReady: draft, fitsInMemory: fits, cluster: cluster, refused: refused)
        }
        XCTAssertEqual(kind(), .splash)
        XCTAssertEqual(kind(usable: false), .llama, "an M1/M2, not installed, or switched off")
        XCTAssertEqual(kind(splash: false), .llama, "a model Splash cannot run (GLM, DeepSeek, ...)")
        XCTAssertEqual(kind(draft: false), .llama, "its draft not downloaded")
        XCTAssertEqual(kind(fits: false), .llama, "streamed from the SSD: the own engine")
        XCTAssertEqual(kind(cluster: true), .llama, "Splash does not join a cluster")
        XCTAssertEqual(kind(refused: true), .llama, "it failed on this model before")
    }

    @MainActor func testAFailedSplashStartIsHandedToTheApp() throws {
        let model = try XCTUnwrap(ModelCatalog.shared.model("qwen3.6-35b-a3b-q4"))
        let engine = EngineController(port: 1)
        var told: String?
        var stateWhenTold: EngineController.State?
        engine.onSplashFailure = { why in told = why; stateWhenTold = engine.state }
        // no draft: Splash cannot start
        engine.start(model: model, shards: [URL(fileURLWithPath: "/x.gguf")], plan: plan(), vision: nil, kind: .splash, splashDraft: nil)
        XCTAssertNotNil(told)
        // while the app takes over, a chat that waits sees a start, not a failure
        if case .starting = stateWhenTold {} else { XCTFail("\(String(describing: stateWhenTold))") }
        // nobody took over here: then it failed
        if case .failed = engine.state {} else { XCTFail("\(engine.state)") }
        XCTAssertEqual(engine.kind, .splash)
    }

    /// A pipe holds 64 KB: a command that writes more must be read while it runs, or both wait for each other for good.
    func testACommandThatWritesMuchEnds() async {
        let done = expectation(description: "the command ended")
        Task {
            let r = await SplashRuntime.run("/usr/bin/seq", ["1", "60000"])
            XCTAssertEqual(r.code, 0)
            XCTAssertGreaterThan(r.output.utf8.count, 300_000)
            XCTAssertTrue(r.output.hasSuffix("60000\n"))
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 20)
        let missing = await SplashRuntime.run("/nonexistent/tool", [])
        XCTAssertEqual(missing.code, -1)
    }

    func testBothEnginesGetTheThinkingBudget() {
        var body: [String: Any] = [:]
        ChatClient.thinkingBudget(&body, 2048)
        XCTAssertEqual(body["thinking_budget_tokens"] as? Int, 2048)
        XCTAssertEqual(body["thinking_token_budget"] as? Int, 2048)
        var off: [String: Any] = [:]
        ChatClient.noThinking(&off, family: "qwen")
        XCTAssertEqual(off["thinking_budget_tokens"] as? Int, 0)
        XCTAssertEqual(off["thinking_token_budget"] as? Int, 0)
        var inkling: [String: Any] = [:]
        ChatClient.noThinking(&inkling, family: "inkling")
        XCTAssertEqual(inkling["thinking_token_budget"] as? Int, ChatClient.inklingLeastThinking)
    }

    /// After an update of the app the release of the earlier Splash goes, its prepared models and caches in home stay.
    func testOnlyEarlierReleasesAreCleanedUp() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("splash-versions-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: folder) }
        for name in ["1.9.0", "1.9.1", "home", ".unpack", "notes"] {
            try fm.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        for name in ["1.9.0", "1.9.1", "home", ".unpack"] {
            try Data("{}".utf8).write(to: folder.appendingPathComponent(name).appendingPathComponent("release.json"))
        }
        XCTAssertEqual(SplashRuntime.otherVersions(in: folder, keep: "1.9.1").map(\.lastPathComponent), ["1.9.0"])
        XCTAssertEqual(SplashRuntime.otherVersions(in: folder, keep: "1.9.0").map(\.lastPathComponent), ["1.9.1"])
        XCTAssertEqual(SplashRuntime.otherVersions(in: folder.appendingPathComponent("missing"), keep: "1.9.1"), [])
    }
}
