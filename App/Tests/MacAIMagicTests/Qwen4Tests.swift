import XCTest
@testable import MacAIMagic

/// Qwen4-35B-A3B Q4 (taken over from WinAIMagic 6afe5fa): in the catalog with its own vision file, not recommended yet,
/// its own MTP layer, and a template that knows only the thinking efforts xhigh, high, low and off.
final class Qwen4Tests: XCTestCase {
    private func mac(_ gib: UInt64) -> UInt64 { gib << 30 }

    func testInTheCatalogButNotRecommended() throws {
        let c = ModelCatalog.shared
        let model = try XCTUnwrap(c.model("qwen4-35b-a3b-q4"))
        XCTAssertEqual(model.family, "qwen")
        XCTAssertTrue(model.name.hasPrefix("Qwen4"))
        XCTAssertEqual(c.vision(for: model)?.local, "qwen4-vision.gguf")
        XCTAssertEqual(model.recommend, false)
        XCTAssertEqual(model.files.count, 2)
        XCTAssertEqual(Double(model.totalSize) / 1e9, 36.2, accuracy: 0.1)
        // 11.5 GB of the files are per_layer_token_embd, which stays on the SSD: 24.7 GB stay in memory
        XCTAssertEqual(Double(model.memory ?? 0) / 1e9, 24.7, accuracy: 0.1)
        for gb: UInt64 in [8, 16, 24, 32, 48, 64, 96, 128] {
            XCTAssertNotEqual(SystemCheck.recommended(c.models, physical: mac(gb))?.id, model.id, "\(gb) GB")
        }
    }

    /// Fits whole from 48 GB and streams below, and is never called too big. On 32 GB it misses by 1.3 GB: 24.7 GB plus
    /// the planner's 2.9 GB of buffers and 8 GB for macOS (Qwen3.6-35B, 22.7 GB, still fits there).
    func testFitPerMac() throws {
        let model = try XCTUnwrap(ModelCatalog.shared.model("qwen4-35b-a3b-q4"))
        for gb: UInt64 in [48, 64, 96, 128] { XCTAssertEqual(MemoryPlanner.fit(model, physical: mac(gb)), .fits, "\(gb) GB") }
        for gb: UInt64 in [16, 24, 32] { XCTAssertEqual(MemoryPlanner.fit(model, physical: mac(gb)), .streams, "\(gb) GB") }
    }

    /// The smaller IQ4_XS is there because it fits whole on 32 GB, the Q4 does not. The sizes are those in its headers.
    func testTheSmallerOneFitsWholeOn32GB() throws {
        let c = ModelCatalog.shared
        let model = try XCTUnwrap(c.model("qwen4-35b-a3b-iq4xs"))
        XCTAssertEqual(c.vision(for: model)?.local, "qwen4-vision.gguf")
        XCTAssertTrue(model.hasMTP)
        XCTAssertNil(model.splash)
        for gb: UInt64 in [32, 48, 128] { XCTAssertEqual(MemoryPlanner.fit(model, physical: mac(gb)), .fits, "\(gb) GB") }
        XCTAssertEqual(MemoryPlanner.fit(model, physical: mac(24)), .streams)
        for gb: UInt64 in [8, 16, 24, 32, 48, 128] { XCTAssertNotEqual(SystemCheck.recommended(c.models, physical: mac(gb))?.id, model.id) }

        var index = GGUFIndex()
        index.metadata["general.architecture"] = "qwen4exp"
        index.tensors = [.init(name: "token_embd.weight", bytes: 2_503_323_136)] + (0..<41).map { .init(name: "blk.\($0).ffn_up_exps.weight", bytes: 18_001_952_768 / 41) }
        let system = SystemInfo(chip: "test", physicalMemory: mac(32), performanceCores: 8, gpuWorkingSet: 22_900_000_000, wiredLimitMB: 0, freeDisk: 1 << 40)
        let room = try XCTUnwrap(MemoryPlanner.contextRoom(index: index, system: system, vision: true))
        XCTAssertGreaterThanOrEqual(room, 32_768, "with images there is room for a useful context")
        let plan = MemoryPlanner.plan(index: index, system: system, contextSize: room, vision: true)
        XCTAssertEqual(plan.expertCache, 0)
        XCTAssertTrue(plan.fitsInMemory)
    }

    /// Its MTP layer is inside the model: it drafts without a second file.
    @MainActor func testItsOwnMTPLayerDraftsWithoutASecondFile() throws {
        let model = try XCTUnwrap(ModelCatalog.shared.model("qwen4-35b-a3b-q4"))
        XCTAssertTrue(model.hasMTP)
        XCTAssertNil(model.draft)
        let saved = Settings.shared.mtp
        defer { Settings.shared.mtp = saved }
        Settings.shared.mtp = true
        let plan = MemoryPlan(physical: 64 << 30, gpuLimit: 48 << 30, suggestedWiredLimitMB: 0, dense: 3 << 30, experts: 22 << 30,
                              engram: 11 << 30, overhead: 2 << 30, layers: 41, hostExpertLayers: [], gpuExperts: 22 << 30,
                              cpuExperts: 0, expertCache: 0, tensorSplit: [], threads: 8, contextSize: 32_768, warnings: [])
        let args = EngineController(port: 1).arguments(model: model, shards: [URL(fileURLWithPath: "/x.gguf")], plan: plan, vision: nil)
        XCTAssertTrue(args.contains("--spec-type"))
        XCTAssertFalse(args.contains("--model-draft"))
    }

    /// Qwen4's template stops on "medium" and on an effort beside enable_thinking=false ("Conflicting thinking settings").
    /// Qwen3.6 and Qwen3.8 keep what they got.
    @MainActor func testQwen4GetsOnlyTheEffortsItsTemplateKnows() throws {
        let c = ModelCatalog.shared
        let qwen4 = ChatClient()
        qwen4.currentModel = { c.model("qwen4-35b-a3b-q4") }
        XCTAssertTrue(qwen4.isQwen4)
        let qwen38 = ChatClient()
        qwen38.currentModel = { c.model("qwen3.8-flash-next-q4") }
        XCTAssertTrue(qwen38.isQwen)
        XCTAssertFalse(qwen38.isQwen4)
        XCTAssertFalse(ChatClient().isQwen4)

        let s = Settings.shared
        let saved = (s.thinking, s.reasoningEffort)
        defer { (s.thinking, s.reasoningEffort) = saved }
        func sent(_ thinking: Bool, _ effort: String) -> String? {
            (s.thinking, s.reasoningEffort) = (thinking, effort)
            let kwargs = ChatClient.templateKwargs(qwen: qwen4.isQwen, qwen4: qwen4.isQwen4)
            XCTAssertEqual(kwargs["enable_thinking"] as? Bool, thinking)
            XCTAssertEqual(kwargs["preserve_thinking"] as? Bool, false)
            return kwargs["reasoning_effort"] as? String
        }
        XCTAssertEqual(sent(true, "low"), "low")
        XCTAssertEqual(sent(true, "medium"), "high")
        XCTAssertEqual(sent(true, "high"), "high")
        XCTAssertEqual(sent(true, "max"), "xhigh")
        for e in ["low", "medium", "high", "max"] { XCTAssertEqual(sent(false, e), "off", e) }
        // Qwen3.6 and Qwen3.8 as before
        (s.thinking, s.reasoningEffort) = (true, "medium")
        XCTAssertEqual(ChatClient.templateKwargs(qwen: qwen38.isQwen, qwen4: qwen38.isQwen4)["reasoning_effort"] as? String, "medium")
    }

    /// The system check shows the engine's release and commit under the app's own name, without the upstream name.
    func testTheEngineVersionWithoutTheUpstreamName() {
        let text = SystemCheck.versionText("version: 1.1.0-dev (build 12828, commit 2881150)\nbuilt with AppleClang 21.0.0.21000401 for Darwin arm64\n")
        XCTAssertEqual(text, L("Eigen engine") + " 1.1.0-dev (build 12828, commit 2881150)")
        XCTAssertFalse(text.lowercased().contains("llama"))
    }
}
