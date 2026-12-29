import XCTest
@testable import MacAIMagic

/// Mistral 5 Nano (Mistral's original weights) and Mistral 5 Flash (2-bit experts, for a Mac with 128 GB).
final class Mistral5Tests: XCTestCase {
    private func model(_ id: String) throws -> ModelInfo { try XCTUnwrap(ModelCatalog.shared.model(id)) }

    func testInTheCatalogButNotRecommended() throws {
        let c = ModelCatalog.shared
        for id in ["mistral-5-nano", "mistral-5-flash-compact"] {
            let m = try model(id)
            XCTAssertEqual(m.family, "mistral5")
            XCTAssertNotNil(c.vision(for: m))
            XCTAssertTrue(AppState.readsImages(m, on: .llama))
            for gb: UInt64 in [8, 16, 24, 32, 48, 64, 96, 128] {
                XCTAssertNotEqual(SystemCheck.recommended(c.models, physical: gb << 30)?.id, id, "\(gb) GB")
            }
        }
        for gb: UInt64 in [96, 128] { XCTAssertEqual(MemoryPlanner.fit(try model("mistral-5-nano"), physical: gb << 30), .fits, "\(gb) GB") }
    }

    /// Splash runs Nano since 1.9.3 (RESEARCH §68), with the conversation in 16 bits as on the own engine; Flash has no draft.
    @MainActor func testNanoRunsOnSplashInFullPrecision() throws {
        let nano = try model("mistral-5-nano")
        XCTAssertEqual(nano.splash?.kvFormat, "bf16")
        XCTAssertTrue(AppState.readsImages(nano, on: .splash))
        XCTAssertNil(try model("mistral-5-flash-compact").splash)
        let plan = MemoryPlan(physical: 128 << 30, gpuLimit: 116 << 30, suggestedWiredLimitMB: 0, dense: 10 << 30, experts: 45 << 30,
                              engram: 0, overhead: 2 << 30, layers: 72, hostExpertLayers: [], gpuExperts: 45 << 30, cpuExperts: 0,
                              expertCache: 0, tensorSplit: [], threads: 12, contextSize: 65_536, warnings: [])
        let args = EngineController(port: 1).splashArguments(model: nano, shards: [URL(fileURLWithPath: "/n.gguf")], plan: plan, vision: nil,
                                                             splashDraft: URL(fileURLWithPath: "/d"), gpuWorkingSet: 116 << 30)
        XCTAssertEqual(args.firstIndex(of: "--kv-format").map { args[$0 + 1] }, "bf16")
    }

    /// Its template stops on any effort but low, high and max, also on the app's Gemiddeld.
    @MainActor func testItGetsOnlyTheEffortsItsTemplateKnows() throws {
        let m = try model("mistral-5-nano")
        let chat = ChatClient()
        chat.currentModel = { m }
        XCTAssertTrue(chat.isMistral5)
        XCTAssertFalse(chat.isQwen || chat.isGlimmer)
        let s = Settings.shared
        let saved = (s.thinking, s.reasoningEffort)
        defer { (s.thinking, s.reasoningEffort) = saved }
        for thinking in [true, false] {
            for (chosen, sent) in ["low": "low", "medium": "high", "high": "high", "max": "max"] {
                (s.thinking, s.reasoningEffort) = (thinking, chosen)
                let kwargs = ChatClient.templateKwargs(mistral5: chat.isMistral5)
                XCTAssertEqual(kwargs["reasoning_effort"] as? String, thinking ? sent : "low")
                XCTAssertEqual(kwargs["enable_thinking"] as? Bool, true, "it has no off")
            }
        }
    }

    /// Thinking off is a short thought, as with Glimmer: its template knows no off.
    func testThinkingOffIsAShortThought() {
        var body: [String: Any] = ["max_tokens": 400, "chat_template_kwargs": ["enable_thinking": false]]
        ChatClient.noThinking(&body, family: "mistral5")
        XCTAssertEqual((body["chat_template_kwargs"] as? [String: Any])?["reasoning_effort"] as? String, "low")
        XCTAssertEqual(body["thinking_token_budget"] as? Int, ChatClient.glimmerLeastThinking)
        XCTAssertEqual(body["max_tokens"] as? Int, 400 + ChatClient.glimmerLeastThinking)
    }

    /// Flash's file has an MTP layer the app does not run: it must not count as memory.
    @MainActor func testALayerThatIsNotLoadedIsNotCounted() throws {
        for (id, layers) in [("mistral-5-nano", nil), ("mistral-5-flash-compact", 52)] as [(String, Int?)] {
            let store = ModelStore(), m = try model(id)
            guard store.status(id).isComplete else { continue }
            let index = try GGUFIndex.load(shards: store.shardURLs(m), sizes: m.files.map(\.size))
            XCTAssertEqual(index.architecture, "nemochonk")
            if let layers { XCTAssertFalse(index.tensors.contains { $0.name.hasPrefix("blk.\(layers).") }) }
            XCTAssertEqual(index.denseBytes, m.dense)
            XCTAssertEqual(index.denseBytes + index.expertBytesPerLayer.values.reduce(0, +), m.memory)
            let plan = MemoryPlanner.plan(index: index, system: .current(), contextSize: 65_536, vision: true)
            print("MISTRAL5 \(id): \(plan.resident.gb), \(plan.cpuMoELayers) expert layers on the processor")
        }
    }
}

/// Mistral 5 through the app's own chat: a file written, run and read back, thinking off and at Gemiddeld (the effort its
/// template does not know). The engine at MACAIMAGIC_TEST_URL runs the model MACAIMAGIC_TEST_MODEL.
@MainActor
final class Mistral5IntegrationTests: XCTestCase {
    func testItWorksInAFolder() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let base = env["MACAIMAGIC_TEST_URL"].flatMap(URL.init), let m = env["MACAIMAGIC_TEST_MODEL"].flatMap(ModelCatalog.shared.model),
              m.family == "mistral5" else { throw XCTSkip("no engine") }
        let s = Settings.shared
        let saved = (s.webSearch, s.workspaceTools, s.rightRead, s.rightWrite, s.rightRun), thought = (s.thinking, s.reasoningEffort)
        defer {
            (s.webSearch, s.workspaceTools, s.rightRead, s.rightWrite, s.rightRun) = saved
            (s.thinking, s.reasoningEffort) = thought
        }
        (s.webSearch, s.workspaceTools, s.rightRead, s.rightWrite, s.rightRun) = (false, true, "allow", "allow", "allow")
        for thinking in [false, true] {
            (s.thinking, s.reasoningEffort) = (thinking, "medium")
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("macaimagic-m5-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let store = ConversationStore(file: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json"))
            var c = Conversation(title: "Mistral 5")
            c.workspace = folder.path
            store.conversations = [c]   // in memory only
            let chat = ChatClient()
            chat.currentModel = { m }
            chat.send(text: "Maak som.py dat de som van de kwadraten van 1 tot en met 50 afdrukt, voer het uit en noem de uitkomst.",
                      attachments: [], in: c.id, store: store, baseURL: base)
            let start = Date()
            while chat.busy && Date().timeIntervalSince(start) < 300 { try await Task.sleep(for: .milliseconds(300)) }
            let messages = store.conversations[0].messages
            for x in messages { print("M5 [\(x.role)] \(x.toolCalls.map(\.name)) \(x.error ?? "") \(x.text.prefix(200).replacingOccurrences(of: "\n", with: " "))") }
            XCTAssertNil(messages.last?.error)
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("som.py").path))
            XCTAssertTrue((messages.last?.text ?? "").replacingOccurrences(of: ".", with: "").contains("42925"), "thinking \(thinking)")
        }
    }
}
