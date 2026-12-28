import XCTest
import AppKit
import SwiftUI
@testable import MacAIMagic

/// Draws screens of the app to PNG files without a display (also with the screen locked), to look at them.
/// MACAIMAGIC_SNAPSHOT=<folder>. Only views that do not read the keychain: a test cannot, without asking the user.
@MainActor
final class ScreenSnapshotTests: XCTestCase {
    private var folder: URL? {
        ProcessInfo.processInfo.environment["MACAIMAGIC_SNAPSHOT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    private func host<V: View>(_ view: V, _ app: AppState, size: NSSize) -> NSWindow {
        let root = view
            .environmentObject(app).environmentObject(app.engine).environmentObject(app.models).environmentObject(app.store)
            .environmentObject(app.chat).environmentObject(Settings.shared).environmentObject(app.metrics).environmentObject(app.bench)
            .environmentObject(app.cluster).environmentObject(app.check).environmentObject(app.documents)
            .environmentObject(app.images).environmentObject(app.tasks)
        let w = NSWindow(contentViewController: NSHostingController(rootView: root))
        w.styleMask = [.titled, .closable, .resizable]
        w.setContentSize(size)
        return w
    }

    private func settle(_ w: NSWindow) async throws {
        for _ in 0..<12 {
            w.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    private func save(_ w: NSWindow, _ name: String) throws {
        let view = try XCTUnwrap(w.contentView)
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let folder = try XCTUnwrap(folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try png.write(to: folder.appendingPathComponent(name + ".png"))
        print("SNAPSHOT \(name) \(view.bounds.size)")
    }

    /// The sidebar, with the Studio not chosen and chosen, and the Studio's own button above a conversation.
    func testDrawTheSidebar() async throws {
        guard folder != nil else { throw XCTSkip("MACAIMAGIC_SNAPSHOT not set") }
        let app = AppState()
        for (name, pane) in [("sidebar", Pane.live), ("sidebar-studio", Pane.studio)] {
            let w = host(Sidebar(pane: .constant(pane)), app, size: NSSize(width: 250, height: 520))
            try await settle(w)
            try save(w, name)
        }
        // at its narrowest, in every language
        let language = Settings.shared.language
        defer { Settings.shared.language = language }
        for l in AppLanguage.allCases {
            Settings.shared.language = l.rawValue
            let w = host(Sidebar(pane: .constant(.live)), app, size: NSSize(width: 230, height: 640))
            try await settle(w)
            try save(w, "sidebar-\(l.rawValue)")
        }
        let bar = host(StudioChatBar(conversation: Conversation()), app, size: NSSize(width: 760, height: 90))
        try await settle(bar)
        try save(bar, "studio-bar")
    }

    /// More conversations than fit: the list ends above the card with the meters, whose glass is see-through.
    func testTheConversationsEndAboveTheMeters() async throws {
        let app = AppState(), kept = app.store.conversations
        defer { app.store.conversations = kept }
        app.store.conversations = (1...30).map { n in
            var c = Conversation()
            c.title = "Gesprek \(n)"
            return c
        }
        let w = host(Sidebar(pane: .constant(.live)), app, size: NSSize(width: 250, height: 700))
        try await settle(w)
        func all(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(all) }
        let content = try XCTUnwrap(w.contentView)
        let list = try XCTUnwrap(all(content).max { $0.frame.height < $1.frame.height })
        let frame = list.convert(list.bounds, to: nil)
        XCTAssertGreaterThan(list.documentView?.frame.height ?? 0, list.frame.height, "there is something to scroll")
        // the card: a gauge of 50, four rows and its padding
        XCTAssertGreaterThan(frame.minY, 120)
        if folder != nil { try save(w, "sidebar-full") }
    }

    func testDrawTheSplashScreens() async throws {
        guard folder != nil else { throw XCTSkip("MACAIMAGIC_SNAPSHOT not set") }
        let app = AppState()

        // Settings → Engine, the Splash block alone (the whole Settings reads the keychain: Telegram, connectors)
        let settings = host(Form { SplashSection() }.formStyle(.grouped), app, size: NSSize(width: 720, height: 330))
        try await settle(settings)
        try save(settings, "settings-splash")

        // Models: the cards of the models Splash runs, with the badge and the draft row (the whole page scrolls)
        let ids = ["qwen3.6-35b-a3b-q4", "qwen3.6-35b-a3b-heretic-q4", "qwen3.8-27b-q8", "inkling-2-mini-q4", "glm-5.3-flash-compact", "qwen3.8-flash-next-q4"]
        let cards = LazyVGrid(columns: [GridItem(.flexible(), spacing: 18), GridItem(.flexible(), spacing: 18)], spacing: 18) {
            ForEach(ids.compactMap { app.models.catalog.model($0) }) { ModelCard(model: $0) }
        }.padding(28).frame(width: 1000)
        let models = host(cards, app, size: NSSize(width: 1000, height: 900))
        try await settle(models)
        try save(models, "models")

        // the note above the chat after a failed Splash start
        app.splashNote = L("Splash kon Qwen3.6 niet draaien; de eigen engine neemt het over. Engine gestopt (code 1): cannot prepare draft")
        let chat = host(ChatView(conversationID: UUID()), app, size: NSSize(width: 1000, height: 600))
        try await settle(chat)
        try save(chat, "chat-note")

        // the row that offers a model's draft: every draft is downloaded here, so a model that is downloaded and has none
        // (Qwen3.8-Flash-Next) gets Qwen3.6's draft for this picture only
        if let plain = app.models.catalog.model("qwen3.8-flash-next-q4"), app.models.status(plain.id).isComplete,
           let draft = app.models.catalog.model("qwen3.6-35b-a3b-q4")?.splash {
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(plain)) as? [String: Any])
            json["splash"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(draft))
            let offered = try JSONDecoder().decode(ModelInfo.self, from: JSONSerialization.data(withJSONObject: json))
            XCTAssertNotNil(offered.splash)
            let row = host(ModelCard(model: offered).padding(28).frame(width: 520), app, size: NSSize(width: 520, height: 400))
            try await settle(row)
            try save(row, "models-draft-row")
        }
    }

    /// The screens while Splash runs a model for real (MACAIMAGIC_SPLASH_TEST as in SplashIntegrationTests, 1 = Qwen3.6):
    /// the start, the active model card, the plan, engine and API cards, and Compare with the model on Splash and on the
    /// own engine. The app gets an engine (port 8097) and a results file of its own: the app's log, the conversations it
    /// keeps in the engine and its measurements stay as they are.
    func testDrawTheScreensWhileSplashRuns() async throws {
        guard folder != nil, let v = ProcessInfo.processInfo.environment["MACAIMAGIC_SPLASH_TEST"] else {
            throw XCTSkip("MACAIMAGIC_SNAPSHOT and MACAIMAGIC_SPLASH_TEST not both set")
        }
        let id = v == "1" ? "qwen3.6-35b-a3b-q4" : String(v.split(separator: ",")[0])
        SplashRuntime.shared.refresh()
        guard SplashRuntime.shared.state == .installed else { throw XCTSkip("Splash is not installed") }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("splash-shots-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let engine = EngineController(port: 8097, logFile: scratch.appendingPathComponent("engine.log"),
                                      slots: SlotKeeper(folder: scratch.appendingPathComponent("slots")))
        let app = AppState(engine: engine, bench: BenchmarkRunner(file: scratch.appendingPathComponent("benchmarks.json")))
        let saved = (app.selectedModelID, Settings.shared.splash, Settings.shared.mtp, Settings.shared.ngramMod)
        defer { (app.selectedModelID, Settings.shared.splash, Settings.shared.mtp, Settings.shared.ngramMod) = saved }
        // the own engine as the app starts it by default, for a fair comparison
        (Settings.shared.splash, Settings.shared.mtp, Settings.shared.ngramMod) = (true, true, true)
        app.selectedModelID = id
        let model = try XCTUnwrap(app.selectedModel)
        XCTAssertEqual(model.id, id)
        XCTAssertNotNil(app.models.splashDraftURL(model), "\(id): draft not downloaded")
        let wide = NSSize(width: 1000, height: 900)

        // starting: the engine card with its progress and the pill
        app.startEngine()
        // the start may first ask the helpers of a cluster whether they answer (the test settings name one that does not)
        var t0 = Date()
        while Date().timeIntervalSince(t0) < 60, engine.state == .stopped { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(engine.kind, .splash)
        t0 = Date()
        while Date().timeIntervalSince(t0) < 3, case .starting = engine.state { try await Task.sleep(for: .milliseconds(250)) }
        let starting = host(VStack(spacing: 18) { EngineCard(); ModelCard(model: model) }.padding(28).frame(width: 1000), app, size: wide)
        try await settle(starting)
        try save(starting, "splash-starting")
        print("SNAPSHOT starting at \(String(format: "%.1f", Date().timeIntervalSince(t0))) s: \(engine.state), reported \(engine.loadProgress), "
              + "gauge \(String(format: "%.2f", engine.phaseFraction()))")

        while Date().timeIntervalSince(t0) < 900 && !engine.state.isRunning {
            if case .failed = engine.state { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(engine.state.isRunning, "\(engine.state)")
        guard engine.state.isRunning, let plan = app.plan else { await engine.stopAndWait(); return }
        XCTAssertEqual(engine.kind, .splash)

        // running: the card says ACTIEF · SPLASH, the engine and API cards name Splash
        let ids = [id, "qwen3.6-35b-a3b-heretic-q4", "qwen3.8-27b-q8", "inkling-2-mini-q4"]
        let cards = LazyVGrid(columns: [GridItem(.flexible(), spacing: 18), GridItem(.flexible(), spacing: 18)], spacing: 18) {
            ForEach(Array(NSOrderedSet(array: ids)).compactMap { app.models.catalog.model($0 as! String) }) { ModelCard(model: $0) }
        }.padding(28).frame(width: 1000)
        let running = host(cards, app, size: wide)
        try await settle(running)
        try save(running, "splash-running-models")
        let cardsRight = host(VStack(spacing: 18) { PlanDetails(plan: plan); EngineCard(); APICard() }.padding(28).frame(width: 1000),
                              app, size: wide)
        try await settle(cardsRight)
        try save(cardsRight, "splash-running-engine")

        // Compare: the model measured on Splash, then on the own engine; both stand in the table
        await engine.stopAndWait()
        await app.bench.run([id], app: app)
        XCTAssertEqual(app.bench.results.last?.engine, "splash")
        await engine.stopAndWait()
        Settings.shared.splash = false
        await app.bench.run([id], app: app)
        XCTAssertEqual(engine.kind, .llama)
        XCTAssertNil(app.bench.results.last?.engine)
        await engine.stopAndWait()
        for r in app.bench.results {
            print("SNAPSHOT bench \(r.label): write \(String(format: "%.1f", r.decodeTPS)) tok/s, read \(String(format: "%.0f", r.promptTPS)) tok/s "
                  + "(\(r.promptTokens) tokens), load \(String(format: "%.1f", r.loadSeconds)) s")
        }
        XCTAssertEqual(Set(app.bench.latest.map(\.label)), [model.name, model.name + " · Splash"])
        let text = app.bench.latest.filter { !$0.makesImage }
        let compare = host(VStack(spacing: 18) {
            BarCard(title: L("Schrijven"), unit: "tokens/s", icon: "bolt.fill", results: text, value: \.decodeTPS)
            BarCard(title: L("Laadtijd"), unit: "seconden", icon: "hourglass", results: text, value: \.loadSeconds)
            ResultsTable(results: app.bench.latest)
        }.padding(28).frame(width: 1000), app, size: wide)
        try await settle(compare)
        try save(compare, "splash-compare")
        let left = await SplashRuntime.run("/usr/bin/pgrep", ["-f", "launcher.py serve --model local/\(id)"])
        XCTAssertNotEqual(left.code, 0, "a Splash process stayed: \(left.output)")
    }
}
