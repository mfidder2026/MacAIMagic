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
        for other in ModelCatalog.shared.models where other.id != m.id { XCTAssertTrue(AppState.readsImages(other, on: .llama), other.id) }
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
                XCTAssertEqual(kwargs["reasoning_effort"] as? String, sent)
                XCTAssertEqual(kwargs["enable_thinking"] as? Bool, thinking)
            }
        }
    }

    /// Planned from the real file when it is on disk: whole on the GPU of a Mac with 128 GB, also with a long context.
    @MainActor func testThePlanFromTheRealFile() throws {
        let m = try model(), store = ModelStore()
        guard store.status(m.id).isComplete else { throw XCTSkip("Glimmer not downloaded") }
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
            print("GLIMMER context \(context): \(plan.resident.gb)")
        }
    }
}
