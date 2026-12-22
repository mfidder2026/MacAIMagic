import XCTest
@testable import MacAIMagic

/// Muse Glimmer 1.5 30B (Meta): in the catalog as a choice, made to run on Splash with Meta's own draft.
final class GlimmerTests: XCTestCase {
    private func model() throws -> ModelInfo { try XCTUnwrap(ModelCatalog.shared.model("muse-glimmer-1.5-30b-q4")) }

    func testInTheCatalogButNotRecommended() throws {
        let c = ModelCatalog.shared, m = try model()
        XCTAssertEqual(c.vision(for: m)?.local, "muse-glimmer-1.5-vision.gguf")
        XCTAssertTrue(m.isPlain, "a dense model: all its weights work on every token")
        XCTAssertFalse(m.hasMTP)
        XCTAssertNotNil(m.splash)
        for gb: UInt64 in [8, 16, 24, 32, 48, 64, 96, 128] {
            XCTAssertNotEqual(SystemCheck.recommended(c.models, physical: gb << 30)?.id, m.id, "\(gb) GB")
        }
        for gb: UInt64 in [32, 48, 128] { XCTAssertEqual(MemoryPlanner.fit(m, physical: gb << 30), .fits, "\(gb) GB") }
    }

    /// The own engine does not know Glimmer 1.5's vision file and would not start with it: only Splash gets it.
    func testOnlySplashReadsItsImages() throws {
        let m = try model()
        XCTAssertTrue(AppState.readsImages(m, on: .splash))
        XCTAssertFalse(AppState.readsImages(m, on: .llama))
        for other in ModelCatalog.shared.models where other.family != "glimmer" { XCTAssertTrue(AppState.readsImages(other, on: .llama), other.id) }
    }

    /// Its template stops on any effort but low, medium, high and xhigh.
    @MainActor func testItGetsOnlyTheEffortsItsTemplateKnows() throws {
        let m = try model()
        let chat = ChatClient()
        chat.currentModel = { m }
        XCTAssertTrue(chat.isGlimmer)
        XCTAssertFalse(chat.isQwen)
        let s = Settings.shared
        let saved = (s.thinking, s.reasoningEffort)
        defer { (s.thinking, s.reasoningEffort) = saved }
        for thinking in [true, false] {
            for (chosen, sent) in ["low": "low", "medium": "medium", "high": "high", "max": "xhigh"] {
                (s.thinking, s.reasoningEffort) = (thinking, chosen)
                let kwargs = ChatClient.templateKwargs(qwen: chat.isQwen, qwen4: chat.isQwen4, glimmer: chat.isGlimmer)
                XCTAssertEqual(kwargs["reasoning_effort"] as? String, thinking ? sent : "low")
                XCTAssertEqual(kwargs["enable_thinking"] as? Bool, true, "it has no off")
            }
        }
    }

    /// Thinking off is a short thought: held to no thinking at all it repeated itself and skipped its tools.
    func testThinkingOffIsAShortThought() {
        var body: [String: Any] = ["max_tokens": 400, "chat_template_kwargs": ["enable_thinking": false]]
        ChatClient.noThinking(&body, family: "glimmer")
        let kwargs = body["chat_template_kwargs"] as? [String: Any]
        XCTAssertEqual(kwargs?["enable_thinking"] as? Bool, true)
        XCTAssertEqual(kwargs?["reasoning_effort"] as? String, "low")
        XCTAssertEqual(body["thinking_token_budget"] as? Int, ChatClient.glimmerLeastThinking)
        XCTAssertEqual(body["max_tokens"] as? Int, 400 + ChatClient.glimmerLeastThinking, "the answer keeps its room")
        // a request about a conversation that thinks keeps its effort, so the engine need not read it all again
        var later: [String: Any] = ["chat_template_kwargs": ["enable_thinking": true, "reasoning_effort": "xhigh"]]
        ChatClient.noThinking(&later, family: "glimmer")
        XCTAssertEqual((later["chat_template_kwargs"] as? [String: Any])?["reasoning_effort"] as? String, "xhigh")
        XCTAssertNil(later["max_tokens"])
    }

    /// Planned from the real file when it is on disk: whole on the GPU of a Mac with 128 GB, also with a long context.
    @MainActor func testThePlanFromTheRealFile() throws {
        let store = ModelStore()
        let present = ModelCatalog.shared.models.filter { $0.family == "glimmer" && store.status($0.id).isComplete }
        guard !present.isEmpty else { throw XCTSkip("Glimmer not downloaded") }
        for m in present {
            let index = try GGUFIndex.load(shards: store.shardURLs(m), sizes: m.files.map(\.size))
            XCTAssertEqual(index.architecture, "muse-glimmer")
            XCTAssertEqual(index.layerCount, 52)
            XCTAssertEqual(index.contextLength, 1_048_576)
            XCTAssertEqual(index.denseBytes, m.memory)
            let mac = SystemInfo(chip: "Apple M4 Max", physicalMemory: 128 << 30, performanceCores: 12, gpuWorkingSet: 115_000_000_000,
                                 wiredLimitMB: 0, freeDisk: 1 << 40)
            for context in [65_536, 1_048_576] {
                let plan = MemoryPlanner.plan(index: index, system: mac, contextSize: context, vision: true)
                XCTAssertTrue(plan.fitsInMemory)
                XCTAssertNil(plan.gpuLayers, "\(context)")
                print("GLIMMER \(m.id) context \(context): \(plan.resident.gb)")
            }
        }
    }

    /// The original 16-bit weights: whole in memory from 96 GB, the same draft, and nothing made smaller on Splash.
    @MainActor func testTheFullVersionKeepsItsPrecision() throws {
        let c = ModelCatalog.shared
        let q4 = try model(), full = try XCTUnwrap(c.model("muse-glimmer-1.5-30b-bf16"))
        XCTAssertEqual(full.splash?.draft, q4.splash?.draft)
        XCTAssertEqual(c.vision(for: full)?.local, "muse-glimmer-1.5-bf16-vision.gguf")
        XCTAssertFalse(AppState.readsImages(full, on: .llama))
        XCTAssertEqual(full.recommend, false)
        for gb: UInt64 in [96, 128] { XCTAssertEqual(MemoryPlanner.fit(full, physical: gb << 30), .fits, "\(gb) GB") }
        let plan = MemoryPlan(physical: 128 << 30, gpuLimit: 112 << 30, suggestedWiredLimitMB: 0, dense: 52 << 30, experts: 0,
                              engram: 0, overhead: 2 << 30, layers: 52, hostExpertLayers: [], gpuExperts: 0, cpuExperts: 0,
                              expertCache: 0, tensorSplit: [], threads: 12, contextSize: 65_536, warnings: [])
        func args(_ m: ModelInfo) -> [String] {
            EngineController(port: 1).splashArguments(model: m, shards: [URL(fileURLWithPath: "/x.gguf")], plan: plan, vision: nil,
                                                      splashDraft: URL(fileURLWithPath: "/d"), gpuWorkingSet: 112 << 30)
        }
        let a = args(full)
        XCTAssertEqual(a.firstIndex(of: "--kv-format").map { a[$0 + 1] }, "bf16")
        XCTAssertFalse(a.contains("--weights"), "Splash's default loads the weights as the file has them")
        XCTAssertFalse(args(q4).contains("--kv-format"))
    }
}
