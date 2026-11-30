import XCTest
@testable import MacAIMagic

/// Inkling-2-Mini (taken over from WinAIMagic ac60420): its looped layers stay on the GPU first, and it never gets a
/// thinking budget of 0.
final class InklingTests: XCTestCase {
    func testTheLoopIsReadFromTheHeader() {
        var idx = GGUFIndex()
        idx.metadata["general.architecture"] = "inkling2_loop"
        XCTAssertNil(idx.loop)
        idx.metadata["inkling2_loop.loop.start"] = UInt32(6)
        idx.metadata["inkling2_loop.loop.end"] = UInt32(18)
        idx.metadata["inkling2_loop.loop.count"] = UInt32(3)
        XCTAssertEqual(idx.loop?.start, 6)
        XCTAssertEqual(idx.loop?.end, 18)
        XCTAssertEqual(idx.loop?.count, 3)
        XCTAssertEqual(idx.kvBytesPerToken, 32_768)
    }

    func testLayersOutsideTheLoopGoToTheProcessorFirst() {
        let layers = Array(0..<24)
        XCTAssertEqual(MemoryPlanner.ramOrder(layers, loop: nil), layers)
        let order = MemoryPlanner.ramOrder(layers, loop: (6, 18, 3))
        XCTAssertEqual(Array(order.prefix(12)), [0, 1, 2, 3, 4, 5, 18, 19, 20, 21, 22, 23])
        XCTAssertEqual(Set(order), Set(layers))
    }

    @MainActor func testLayersThatAreNotTheFirstOnesAreNamed() throws {
        let model = try XCTUnwrap(ModelCatalog.shared.model("inkling-2-mini-q4"))
        func plan(_ host: [Int]) -> MemoryPlan {
            MemoryPlan(physical: 16 << 30, gpuLimit: 10 << 30, suggestedWiredLimitMB: 0, dense: 2 << 30, experts: 16 << 30,
                       engram: 0, overhead: 2 << 30, layers: 24, hostExpertLayers: host, gpuExperts: 8 << 30, cpuExperts: 8 << 30,
                       expertCache: 0, tensorSplit: [], threads: 8, contextSize: 16_384, warnings: [])
        }
        let engine = EngineController(port: 1)
        let named = engine.arguments(model: model, shards: [URL(fileURLWithPath: "/x.gguf")], plan: plan([0, 1, 2, 3, 4, 5, 18, 19]), vision: nil)
        XCTAssertFalse(named.contains("--n-cpu-moe"))
        XCTAssertTrue(named.contains("blk\\.(0|1|2|3|4|5|18|19)\\.ffn_(up|down|gate|gate_up)_(ch|)exps=CPU"))
        let first = engine.arguments(model: model, shards: [URL(fileURLWithPath: "/x.gguf")], plan: plan([0, 1, 2]), vision: nil)
        XCTAssertEqual(first.firstIndex(of: "--n-cpu-moe").map { first[$0 + 1] }, "3")
        XCTAssertFalse(first.contains("--override-tensor"))
    }

    func testInklingNeverGetsABudgetOfZero() {
        var body: [String: Any] = [:]
        ChatClient.noThinking(&body, family: "inkling")
        XCTAssertEqual(body["thinking_budget_tokens"] as? Int, 64)
        XCTAssertNotNil(body["reasoning_budget_message"])
        var other: [String: Any] = [:]
        ChatClient.noThinking(&other, family: "glm")
        XCTAssertEqual(other["thinking_budget_tokens"] as? Int, 0)
        XCTAssertNil(other["reasoning_budget_message"])
    }
}
