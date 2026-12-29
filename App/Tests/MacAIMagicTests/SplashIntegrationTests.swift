import XCTest
import AppKit
@testable import MacAIMagic

/// Splash for real (docs/RESEARCH.md section 34): installs it as Settings → Engine does, runs each model on it through the
/// app's own EngineController and ChatClient (an answer, thinking, a web search, an image), stops it, and checks that a
/// broken draft hands the model back. MACAIMAGIC_SPLASH_TEST="id1,id2" (or 1 for Qwen3.6), with nothing on port 8097.
/// MACAIMAGIC_SPLASH_BENCH=<script> also runs that speed script against each engine (Splash, then the own engine with
/// MTP and ngram-mod on, as the app starts it), with the URL, the model, a label and "splash" or "llama" as arguments;
/// MACAIMAGIC_SPLASH_LLAMA="id1,id2" limits the own engine to those models.
@MainActor
final class SplashIntegrationTests: XCTestCase {
    private let port = 8097
    private lazy var scratch: URL = {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("splash-it-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    private var ids: [String]? {
        guard let v = ProcessInfo.processInfo.environment["MACAIMAGIC_SPLASH_TEST"] else { return nil }
        return v == "1" ? ["qwen3.6-35b-a3b-q4"] : v.split(separator: ",").map(String.init)
    }

    func testSplashRunsTheModels() async throws {
        guard let ids else { throw XCTSkip("MACAIMAGIC_SPLASH_TEST not set") }
        let runtime = SplashRuntime.shared
        if !runtime.isInstalled {
            let t = Date()
            await runtime.install()
            print("SPLASH install \(String(format: "%.0f", Date().timeIntervalSince(t))) s, \(runtime.sizeOnDisk().gb)")
        }
        runtime.refresh()
        XCTAssertEqual(runtime.state, .installed)
        let realHome = FileManager.default.homeDirectoryForCurrentUser
        let saved = (Settings.shared.mtp, Settings.shared.ngramMod, Settings.shared.thinking, Settings.shared.webSearch, Settings.shared.vision)
        defer {
            (Settings.shared.mtp, Settings.shared.ngramMod, Settings.shared.thinking, Settings.shared.webSearch, Settings.shared.vision) = saved
        }
        Settings.shared.mtp = true
        Settings.shared.ngramMod = true
        Settings.shared.vision = true
        let store = ModelStore()
        for id in ids {
            let model = try XCTUnwrap(ModelCatalog.shared.model(id))
            let draft = try XCTUnwrap(store.splashDraftURL(model), "\(id): draft not downloaded")
            let shards = store.shardURLs(model)
            let index = try GGUFIndex.load(shards: shards, sizes: model.files.map(\.size))
            let vision = store.visionURL(model)
            let plan = MemoryPlanner.plan(index: index, system: SystemInfo.current(), contextSize: 65_536, vision: vision != nil)
            XCTAssertEqual(AppState.engineKind(splashUsable: true, hasSplash: true, draftReady: true, fitsInMemory: plan.fitsInMemory,
                                               cluster: false, refused: false), .splash, "\(id) should run on Splash here")

            for kind in [EngineController.Kind.splash, .llama] {
                // the own engine only for a speed comparison, and only for the models MACAIMAGIC_SPLASH_LLAMA names (all when unset)
                if kind == .llama {
                    let env = ProcessInfo.processInfo.environment
                    if env["MACAIMAGIC_SPLASH_BENCH"] == nil { continue }
                    if let only = env["MACAIMAGIC_SPLASH_LLAMA"], !only.split(separator: ",").contains(Substring(id)) { continue }
                }
                let engine = EngineController(port: port, logFile: scratch.appendingPathComponent("\(id)-\(kind).log"),
                                              slots: SlotKeeper(folder: scratch.appendingPathComponent("slots")))
                var fellBack: String?
                engine.onSplashFailure = { fellBack = $0 }
                let t0 = Date()
                engine.start(model: model, shards: shards, plan: plan, vision: vision, draft: store.draftURL(model),
                             kind: kind, splashDraft: kind == .splash ? draft : nil)
                while Date().timeIntervalSince(t0) < 1200 {
                    if engine.state.isRunning { break }
                    if case .failed = engine.state { break }
                    try await Task.sleep(for: .milliseconds(250))
                }
                let load = Date().timeIntervalSince(t0)
                print("SPLASH \(id) \(kind) load \(String(format: "%.1f", load)) s, state \(engine.state), fell back: \(fellBack ?? "no")")
                guard engine.state.isRunning else {
                    print(engine.logTail.suffix(30).joined(separator: "\n"))
                    XCTFail("\(id) \(kind) did not start")
                    await engine.stopAndWait()
                    continue
                }
                if kind == .splash {
                    XCTAssertEqual(engine.kind, .splash)
                    XCTAssertTrue(engine.logTail.first?.hasPrefix("$ splash serve") == true, engine.logTail.first ?? "")
                    try await chatChecks(model: model, base: engine.baseURL, vision: vision != nil)
                }
                if let script = ProcessInfo.processInfo.environment["MACAIMAGIC_SPLASH_BENCH"] {
                    let out = await SplashRuntime.run("/usr/bin/python3", [script, engine.baseURL.absoluteString, model.name,
                                                                           "\(kind)-\(id)", kind.rawValue])
                    print(out.output)
                }
                let s0 = Date()
                await engine.stopAndWait()
                print("SPLASH \(id) \(kind) stop \(String(format: "%.1f", Date().timeIntervalSince(s0))) s, state \(engine.state)")
                XCTAssertEqual(engine.state, .stopped)
                let left = await SplashRuntime.run("/usr/bin/pgrep", ["-f", "launcher.py serve --model local/\(id)"])
                XCTAssertNotEqual(left.code, 0, "a Splash process stayed: \(left.output)")
            }
        }
        // Splash ran with its own HOME: nothing of it in the user's Library
        XCTAssertFalse(FileManager.default.fileExists(atPath: realHome.appendingPathComponent("Library/Application Support/Splash").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: SplashRuntime.home.path))
    }

    /// The app's own chat loop on Splash: an answer without thinking (its speed from Splash's timings), one with thinking,
    /// a web search (tool calls), and an image when the model reads them.
    private func chatChecks(model: ModelInfo, base: URL, vision: Bool) async throws {
        func ask(_ text: String, thinking: Bool, web: Bool = false, image: Attachment? = nil) async throws -> [ChatMessage] {
            Settings.shared.thinking = thinking
            Settings.shared.webSearch = web
            let store = ConversationStore(file: scratch.appendingPathComponent(UUID().uuidString + ".json"))
            store.conversations = [Conversation()]
            let id = store.conversations[0].id
            let chat = ChatClient()
            chat.currentModel = { model }
            chat.modelName = model.name
            chat.contextLimit = 65_536
            chat.seesImages = vision        // as the app sets it when the model reads images
            chat.send(text: text, attachments: image.map { [$0] } ?? [], in: id, store: store, baseURL: base)
            let start = Date()
            while chat.busy && Date().timeIntervalSince(start) < 900 { try await Task.sleep(for: .milliseconds(250)) }
            return store.conversations[0].messages
        }
        func show(_ label: String, _ msgs: [ChatMessage]) {
            let last = msgs.last
            print("SPLASH \(model.id) \(label): \(String(format: "%.1f", last?.tokensPerSecond ?? 0)) tok/s, thinking \(last?.reasoning.count ?? 0) chars, "
                  + "tools \(msgs.flatMap(\.toolCalls).map(\.name)), error \(last?.error ?? "none") | \(last?.text.prefix(160).replacingOccurrences(of: "\n", with: " ") ?? "")")
        }
        let plain = try await ask("Schrijf drie zinnen over de Waddenzee.", thinking: false)
        show("no thinking", plain)
        XCTAssertNil(plain.last?.error)
        XCTAssertFalse(plain.last?.text.isEmpty ?? true)
        XCTAssertGreaterThan(plain.last?.tokensPerSecond ?? 0, 5, "the speed comes from Splash's timings")
        if !["inkling", "glimmer", "mistral5"].contains(model.family) { XCTAssertTrue(plain.last?.reasoning.isEmpty ?? false, "thinking off means off") }

        let thought = try await ask("Hoeveel positieve gehele getallen kleiner dan 100 zijn deelbaar door 3 of door 5? Eindig met: ANTWOORD: <getal>", thinking: true)
        show("thinking", thought)
        XCTAssertNil(thought.last?.error)
        XCTAssertFalse(thought.last?.reasoning.isEmpty ?? true, "thinking on: a reasoning comes back")
        XCTAssertTrue(thought.last?.text.contains("46") ?? false)

        let web = try await ask("Zoek op het web wat de hoofdstad van Australië is en noem de bron.", thinking: false, web: true)
        show("web search", web)
        XCTAssertNil(web.last?.error)
        XCTAssertTrue(web.contains { !$0.toolCalls.isEmpty }, "the model should have called a tool")

        if vision {
            let seen = try await ask("Welke kleur heeft dit vlak? Antwoord met één woord.", thinking: false, image: Self.redSquare())
            show("image", seen)
            XCTAssertNil(seen.last?.error)
            let answer = seen.last?.text.lowercased() ?? ""
            XCTAssertTrue(answer.contains("rood") || answer.contains("red"), answer)
        }
    }

    private static func redSquare() -> Attachment {
        let image = NSImage(size: NSSize(width: 256, height: 256))
        image.lockFocus()
        NSColor.red.setFill()
        NSRect(x: 0, y: 0, width: 256, height: 256).fill()
        image.unlockFocus()
        let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
        return Attachment(filename: "vlak.jpg", jpeg: rep.representation(using: .jpeg, properties: [:])!)
    }

    /// A draft Splash cannot read: the start fails and the app is told, so it can run the model on its own engine.
    func testABrokenDraftIsHandedBack() async throws {
        guard ids != nil else { throw XCTSkip("MACAIMAGIC_SPLASH_TEST not set") }
        let model = try XCTUnwrap(ModelCatalog.shared.model("qwen3.6-35b-a3b-q4"))
        let store = ModelStore()
        let broken = scratch.appendingPathComponent("dflash2", isDirectory: true)
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try "{\"architectures\": [\"nothing\"]}".write(to: broken.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        try Data(count: 1024).write(to: broken.appendingPathComponent("model.safetensors"))
        let shards = store.shardURLs(model)
        let index = try GGUFIndex.load(shards: shards, sizes: model.files.map(\.size))
        let plan = MemoryPlanner.plan(index: index, system: SystemInfo.current(), contextSize: 32_768, vision: false)
        let engine = EngineController(port: port, logFile: scratch.appendingPathComponent("broken.log"),
                                      slots: SlotKeeper(folder: scratch.appendingPathComponent("slots")))
        var told: String?
        var stateWhenTold: EngineController.State?
        engine.onSplashFailure = { why in told = why; stateWhenTold = engine.state }
        engine.start(model: model, shards: shards, plan: plan, vision: nil, kind: .splash, splashDraft: broken)
        let t0 = Date()
        while told == nil && Date().timeIntervalSince(t0) < 600 { try await Task.sleep(for: .milliseconds(250)) }
        print("SPLASH broken draft after \(String(format: "%.1f", Date().timeIntervalSince(t0))) s: \(told ?? "not told")")
        XCTAssertNotNil(told)
        if case .starting = stateWhenTold {} else { XCTFail("\(String(describing: stateWhenTold))") }
        if case .failed = engine.state {} else { XCTFail("\(engine.state)") }
        await engine.stopAndWait()
    }
}
