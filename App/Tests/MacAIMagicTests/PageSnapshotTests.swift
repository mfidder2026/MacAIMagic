import XCTest
import SwiftUI
@testable import MacAIMagic

/// Draws every page of the app with the same size and invented content, to put side by side: they should look like one app.
/// MACAIMAGIC_SNAPSHOTS=<dir for the pictures> MACAIMAGIC_DATA=<an empty folder>: without a data folder of its own the
/// tasks and logs of the installed app would be on the pictures.
@MainActor
final class PageSnapshotTests: XCTestCase {
    private var dir: URL!
    nonisolated private static let wide = NSSize(width: 1180, height: 800)
    /// The page at the window's smallest size, beside the sidebar.
    nonisolated private static let narrow = NSSize(width: 740, height: 640)

    override func setUp() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let d = env["MACAIMAGIC_SNAPSHOTS"], env["MACAIMAGIC_DATA"]?.isEmpty == false else { throw XCTSkip("no snapshot dir and data folder") }
        dir = URL(fileURLWithPath: d)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func shot(_ view: some View, _ app: AppState, _ name: String, size: NSSize = PageSnapshotTests.wide) async throws {
        let root = ZStack { AuroraBackground(); view }
            .environmentObject(app).environmentObject(app.engine).environmentObject(app.models).environmentObject(app.store)
            .environmentObject(app.chat).environmentObject(app.metrics).environmentObject(app.bench).environmentObject(app.cluster)
            .environmentObject(app.check).environmentObject(app.documents).environmentObject(app.images).environmentObject(app.tasks)
            .environmentObject(app.meetings).environmentObject(app.recorder).environmentObject(app.meetingWork)
            .environmentObject(Settings.shared)
            .tint(Theme.accent).frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .dark).environment(\.controlActiveState, .key)
        let host = NSHostingView(rootView: root)
        host.appearance = NSAppearance(named: .darkAqua)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // (a RunLoop here would keep the views' own tasks from running)
        try await Task.sleep(for: .milliseconds(900))
        host.layoutSubtreeIfNeeded()
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent("\(name).png"))
    }

    private func both(_ view: some View, _ app: AppState, _ name: String) async throws {
        try await shot(view, app, name)
        try await shot(view, app, name + "-smal", size: Self.narrow)
    }

    func testDrawTheModelPages() async throws {
        let app = AppState()
        try await both(LiveView(), app, "live")
        try await both(ModelsView(), app, "modellen")
        try await both(ImagesView(), app, "beeld")
        try await both(CompareView(), app, "vergelijken")
    }

    func testDrawTheMacPages() async throws {
        let app = AppState()
        defer { try? FileManager.default.removeItem(at: app.meetings.root.deletingLastPathComponent()) }
        try await both(ClusterView(), app, "cluster")
        await app.check.run(app: app)
        try await both(SystemView { _ in }, app, "systeem")
        try await both(StudioView(open: { _ in }, studio: app.studio), app, "studio")
        try await both(HelpView(), app, "hulp")

        try app.meetings.save(Meeting(title: "Overleg nieuw magazijn", date: Date() - 86_400, duration: 3_725, stage: .reported, peaks: MeetingSnapshotTests.peaks))
        try app.meetings.save(Meeting(title: "Interview adviseur", date: Date() - 200_000, duration: 1_514, imported: true, peaks: MeetingSnapshotTests.peaks))
        try await both(MeetingsView(), app, "opnames")
    }

    func testDrawTasksAndLogs() async throws {
        let app = AppState()
        // none, then a few with their runs
        try await both(TasksView { _ in }, app, "taken-leeg")
        app.tasks.upsert(ScheduledTask(title: "Ochtendbriefing", prompt: "Geef me mijn agenda.", schedule: .daily(hour: 8, minute: 0, weekdaysOnly: true)))
        app.tasks.upsert(ScheduledTask(title: "Weekoverzicht", prompt: "Vat de week samen.", schedule: .weekly(weekday: 6, hour: 16, minute: 30)))
        var off = ScheduledTask(title: "Nieuws over llama.cpp", prompt: "Zoek het nieuws.", schedule: .every(hours: 4, from: 8, to: 22))
        off.enabled = false
        app.tasks.upsert(off)
        app.store.conversations = ["Ochtendbriefing", "Weekoverzicht", "Ochtendbriefing"].enumerated().map { i, title in
            var c = Conversation(title: title)
            c.task = app.tasks.tasks[i == 1 ? 1 : 0].id
            c.messages = [ChatMessage(role: .user, text: "x"), ChatMessage(role: .assistant, text: "Klaar.")]
            if i == 2 { c.messages[1].error = "De engine stopte." }
            return c
        }
        try await both(TasksView { _ in }, app, "taken")
        try await shot(TaskEditor(task: app.tasks.tasks[0], isNew: false) {}, app, "taak-bewerken", size: NSSize(width: 600, height: 600))
        app.store.conversations = []

        // logs: some lines of the app's own and of an engine
        let line = { (i: Int) in "2026-12-26 09:\(String(format: "%02d", i % 60)):12  Engine  slot \(i % 4) klaar, \(i * 37) tokens gelezen en \(i * 5) geschreven" }
        try (1...70).map(line).joined(separator: "\n").write(to: Paths.appSupport.appendingPathComponent("app.log"), atomically: true, encoding: .utf8)
        try (1...20).map(line).joined(separator: "\n").write(to: Paths.engineLog, atomically: true, encoding: .utf8)
        try await both(LogsView(), app, "logging")
    }

    /// The project, a new document and a draft; and the settings.
    func testDrawDocuments() async throws {
        let app = AppState()
        let project = FileManager.default.temporaryDirectory.appendingPathComponent("pages-\(UUID().uuidString)/Gemeente Voorbeeld")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let before = Settings.shared.documentFolder
        defer {
            Settings.shared.documentFolder = before
            try? FileManager.default.removeItem(at: project.deletingLastPathComponent())
        }
        app.documents.choose(folder: project)
        let template = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/sjabloon.docx")
        app.documents.useHouseStyle(template)
        app.documents.addAttachment(template)
        app.documents.page = .project
        try await both(DocumentsView(), app, "documenten-project")
        app.documents.page = .newDocument
        try await both(DocumentsView(), app, "documenten-nieuw")
        app.documents.newDocument(name: "Quick scan")
        app.documents.text = "---\ntitel: Quick scan\nKlant: Gemeente Voorbeeld\n---\n\n# Inleiding\n\nTekst van het concept.\n\n# Aanpak\n\n- Eerst lezen\n- Dan schrijven\n"
        try await both(DocumentsView(), app, "documenten-concept")

        try await shot(SettingsView(), app, "instellingen", size: NSSize(width: 900, height: 720))
    }

    /// The pages with the most beside each other, in every language, at the smallest window.
    func testDrawTheTightPagesInEveryLanguage() async throws {
        let app = AppState()
        let project = FileManager.default.temporaryDirectory.appendingPathComponent("pages-\(UUID().uuidString)/Gemeente Voorbeeld")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let before = (Settings.shared.documentFolder, Settings.shared.language)
        defer {
            (Settings.shared.documentFolder, Settings.shared.language) = before
            try? FileManager.default.removeItem(at: project.deletingLastPathComponent())
        }
        try "09:00 Start".write(to: Paths.appSupport.appendingPathComponent("app.log"), atomically: true, encoding: .utf8)
        app.documents.choose(folder: project)
        app.documents.newDocument(name: "Quick scan")
        for l in ["en", "de", "fr"] {
            Settings.shared.language = l
            try await shot(DocumentsView(), app, "taal-documenten-\(l)", size: Self.narrow)
            try await shot(LogsView(), app, "taal-logging-\(l)", size: Self.narrow)
            try await shot(TasksView { _ in }, app, "taal-taken-\(l)", size: Self.narrow)
        }
    }
}

/// The list beside a page's content (Logging, Hulp) walks with the arrow keys.
final class SideListTests: XCTestCase {
    func testTheArrowKeysWalkThroughTheGroups() {
        let groups = [SideList.Group(title: "a", items: [.init(id: "1", title: "1"), .init(id: "2", title: "2")]),
                      SideList.Group(title: "b", items: [.init(id: "3", title: "3")])]
        XCTAssertEqual(SideList.next(1, from: "2", in: groups), "3", "on into the next group")
        XCTAssertEqual(SideList.next(-1, from: "3", in: groups), "2")
        XCTAssertNil(SideList.next(1, from: "3", in: groups), "stays at the end")
        XCTAssertNil(SideList.next(-1, from: "1", in: groups))
        XCTAssertEqual(SideList.next(1, from: nil, in: groups), "1")
        XCTAssertEqual(SideList.next(1, from: "gone", in: groups), "1", "a line that is no longer there")
    }
}
