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
    }
}
