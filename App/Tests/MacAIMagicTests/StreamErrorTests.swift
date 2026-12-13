import XCTest
@testable import MacAIMagic

/// An error the engine sends inside the stream is an error, not an empty answer (2026-12-12: the Studio's second engine
/// ran out of GPU memory and every answer read as "the model stopped without working").
final class StreamErrorTests: XCTestCase {
    func testLlamaServerErrorInTheStream() {
        let json: [String: Any] = ["error": ["code": 500, "message": "Compute error.", "type": "server_error"]]
        XCTAssertEqual(ChatClient.streamError(json), "Compute error.")
    }

    func testAnOrdinaryChunkIsNoError() {
        let json: [String: Any] = ["choices": [["delta": ["content": "hoi"]]]]
        XCTAssertNil(ChatClient.streamError(json))
        XCTAssertNil(ChatClient.streamError(["timings": ["predicted_per_second": 40.0]]))
    }

    func testAPlainErrorText() {
        XCTAssertEqual(ChatClient.streamError(["error": "engine is recovering"]), "engine is recovering")
    }

    /// A Qwen4-like model: 20 GB of weights, 36 KB of KV per token, made for 262,144 tokens.
    private func model(_ gb: Double = 20, context: UInt64 = 262_144) -> GGUFIndex {
        var idx = GGUFIndex()
        idx.metadata["general.architecture"] = "qwen4exp"
        idx.metadata["qwen4exp.context_length"] = context
        idx.tensors.append(.init(name: "token_embd.weight", bytes: UInt64(gb * 1e9)))
        return idx
    }

    func testEveryStudioAgentGetsTheModelsWholeContextWhenItFits() {
        // 128 GiB: two models of 12 GB, four agents and three, the image model and two prompt caches beside them
        let c = StudioController.contexts(team: model(12), teamSlots: 4, review: model(12), reviewSlots: 3,
                                          physical: 137_438_953_472, reserve: 9_000_000_000)
        XCTAssertEqual(c.team, 262_144)
        XCTAssertEqual(c.review, 262_144)
    }

    func testStudioContextsShrinkTogetherWhenMemoryIsShort() {
        let c = StudioController.contexts(team: model(), teamSlots: 4, review: model(), reviewSlots: 3,
                                          physical: 96_000_000_000, reserve: 9_000_000_000)
        XCTAssertLessThan(c.team, 262_144)
        XCTAssertEqual(c.team, c.review, "every agent the same")
        XCTAssertEqual(c.team % 4096, 0)
        // what they take fits in what is left
        let fixed = 2 * (20_000_000_000 + MemoryPlanner.minimumOverhead + 400_000_000) + MemoryPlanner.osHeadroom + 9_000_000_000
            + 2 * StudioController.promptCache
        XCTAssertLessThanOrEqual(UInt64(36_000 * c.team * 7), 96_000_000_000 - fixed)
        // without a second model the team gets more
        let alone = StudioController.contexts(team: model(), teamSlots: 4, review: nil, reviewSlots: 3,
                                              physical: 96_000_000_000, reserve: 9_000_000_000)
        XCTAssertEqual(alone.team, 262_144)
    }

    func testAMillionTokenModelDoesNotTakeTheTeamsRoom() {
        // Qwen4 is made for 1,048,576 tokens: the team keeps its whole 262,144 when the rest fits
        let c = StudioController.contexts(team: model(12), teamSlots: 4, review: model(12, context: 1_048_576), reviewSlots: 3,
                                          physical: 137_438_953_472, reserve: 9_000_000_000)
        XCTAssertEqual(c.team, 262_144)
        XCTAssertGreaterThanOrEqual(c.review, 262_144)
        XCTAssertLessThan(c.review, 1_048_576)
    }

    /// The GPU may keep less than the whole memory (Metal's working set): the contexts fit in that, not in the 128 GB.
    /// The Studio's second engine ran out of GPU memory with 147,456 tokens per agent and answered only "Compute
    /// error." (2026-12-13).
    func testTheContextsFitWhatTheGPUMayKeep() {
        let physical: UInt64 = 137_438_953_472, gpu: UInt64 = 100_000_000_000
        let c = StudioController.contexts(team: model(30), teamSlots: 5, review: model(30), reviewSlots: 3,
                                          physical: physical, gpuLimit: gpu, reserve: 9_000_000_000)
        let onGPU = 2 * (30_000_000_000 + MemoryPlanner.minimumOverhead + 400_000_000) + 9_000_000_000
        XCTAssertLessThanOrEqual(UInt64(36_000 * c.team * 8) + onGPU, gpu)
        let whole = StudioController.contexts(team: model(30), teamSlots: 5, review: model(30), reviewSlots: 3,
                                              physical: physical, reserve: 9_000_000_000)
        XCTAssertLessThan(c.team, whole.team)
    }

    func testABrokenGPUBackendIsSeen() {
        XCTAssertTrue(EngineController.backendBroken("E ggml_metal_graph_compute: backend is in error state from a previous command buffer failure - recreate the backend to recover"))
        XCTAssertTrue(EngineController.backendBroken("E error: Insufficient Memory (00000008:kIOGPUCommandBufferCallbackErrorOutOfMemory)"))
        XCTAssertFalse(EngineController.backendBroken("I srv  update_slots: all slots are idle"))
    }

    func testAModelThatDoesNotFitKeeps64K() {
        let c = StudioController.contexts(team: model(120), teamSlots: 4, review: nil, reviewSlots: 2,
                                          physical: 128_000_000_000, reserve: 0)
        XCTAssertEqual(c.team, AppState.studioAgentContext)
    }
}
