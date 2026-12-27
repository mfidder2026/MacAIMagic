import XCTest
import AppKit
import SwiftUI
@testable import MacAIMagic

/// A window that draws itself as the active one, also when another program is in front.
private final class ActiveWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    @objc(_hasActiveAppearance) var activeLook: Bool { true }
    @objc(_hasKeyAppearance) var keyLook: Bool { true }
}

/// The pictures of the README and the release page: the whole window, as macOS draws it, in English or in Dutch.
/// MACAIMAGIC_SHOT_LANGUAGE=en|nl (one a run; scripts/readme_shots.sh gives the dates that language) MACAIMAGIC_README_SHOTS=<dir for the pictures> MACAIMAGIC_DATA=<a folder of its own, with models/ and benchmarks.json>.
/// The conversations, tasks and documents are invented; the measurements are those of the benchmarks.json it is given.
/// It needs a display that is not locked, and a terminal that may record the screen. No model is loaded.
@MainActor
final class ReadmeShotsTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let d = env["MACAIMAGIC_README_SHOTS"], env["MACAIMAGIC_DATA"]?.isEmpty == false else { throw XCTSkip("no folder for the pictures and data folder") }
        dir = URL(fileURLWithPath: d)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func window(_ app: AppState, _ language: String) -> NSWindow {
        let root = RootView()
            .environment(\.locale, Locale(identifier: language))
            .environmentObject(app).environmentObject(app.engine).environmentObject(app.models).environmentObject(app.store)
            .environmentObject(app.chat).environmentObject(app.metrics).environmentObject(app.bench).environmentObject(app.cluster)
            .environmentObject(app.check).environmentObject(app.documents).environmentObject(app.images).environmentObject(app.tasks)
            .environmentObject(app.meetings).environmentObject(app.recorder).environmentObject(app.meetingWork)
            .environmentObject(Settings.shared)
            .tint(Theme.accent).preferredColorScheme(.dark)
        let host = NSHostingController(rootView: root)
        host.sceneBridgingOptions = .all
        let w = ActiveWindow(contentViewController: host)
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        w.toolbarStyle = .unified
        w.title = "MacAIMagic"
        w.appearance = NSAppearance(named: .darkAqua)
        w.isReleasedWhenClosed = false
        w.setContentSize(NSSize(width: 1180, height: 800))
        w.center()
        return w
    }

    private func take(_ w: NSWindow, _ name: String) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-l\(w.windowNumber)", dir.appendingPathComponent(name + ".png").path]
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
    }

    /// A click in the window itself, `y` from its top.
    private func click(_ w: NSWindow, x: CGFloat, y: CGFloat) {
        let at = NSPoint(x: x, y: w.frame.height - y)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { w.sendEvent(e) }
        }
    }

    /// Every scroll view of the page, the sidebar's left out, moved down.
    private func scroll(_ w: NSWindow, by y: CGFloat) {
        func all(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(all) }
        for v in all(w.contentView!) where v.frame.width > 500 {
            v.contentView.scroll(to: NSPoint(x: 0, y: v.contentView.bounds.minY + y))
            v.reflectScrolledClipView(v.contentView)
        }
    }

    func testTakeThePictures() async throws {
        let s = Settings.shared, before = (s.language, s.systemCheckSeen, s.documentFolder, s.meetingsFileVaultSeen)
        defer { (s.language, s.systemCheckSeen, s.documentFolder, s.meetingsFileVaultSeen) = before }
        (s.systemCheckSeen, s.meetingsFileVaultSeen) = (true, true)
        NSApplication.shared.setActivationPolicy(.regular)
        for language in [ProcessInfo.processInfo.environment["MACAIMAGIC_SHOT_LANGUAGE"] ?? "en"] {
            s.language = language
            let nl = language == "nl", app = AppState()
            let chosen = app.selectedModelID
            app.selectedModelID = "qwen3.8-flash-next-q4"
            defer { app.selectedModelID = chosen; try? FileManager.default.removeItem(at: app.meetings.root.deletingLastPathComponent()) }

            app.store.conversations = []
            for t in app.tasks.tasks { app.tasks.remove(t.id) }
            app.tasks.upsert(ScheduledTask(title: nl ? "Ochtendbriefing" : "Morning briefing", prompt: nl ? "Vat het nieuws van vandaag samen." : "Sum up today's news.",
                                           schedule: .daily(hour: 8, minute: 0, weekdaysOnly: true)))
            app.tasks.upsert(ScheduledTask(title: nl ? "Weekoverzicht" : "Weekly overview", prompt: nl ? "Vat de week samen uit mijn notities." : "Sum up the week from my notes.",
                                           schedule: .weekly(weekday: 6, hour: 16, minute: 30)))
            app.tasks.upsert(ScheduledTask(title: nl ? "Nieuws over llama.cpp" : "News about llama.cpp", prompt: nl ? "Zoek nieuwe versies en meld wat er veranderde." : "Look for new versions and say what changed.",
                                           schedule: .every(hours: 4, from: 8, to: 22)))

            var (report, meeting, transcript) = try MeetingFindTests.trial()
            meeting.date = Date() - 7_200
            meeting.peaks = MeetingSnapshotTests.peaks
            report.transcript = transcript.revision
            try app.meetings.save(meeting)
            try app.meetings.write(transcript, meeting.id, MeetingStore.transcriptName)
            try app.meetings.write(report, meeting.id, MeetingStore.reportName)
            try app.meetings.save(Meeting(title: nl ? "Overleg nieuw magazijn" : "New warehouse", date: Date() - 90_000, duration: 3_725, stage: .reported, peaks: MeetingSnapshotTests.peaks))
            try app.meetings.save(Meeting(title: nl ? "Kennismaking leverancier" : "Meeting a supplier", date: Date() - 260_000, duration: 1_514, imported: true, peaks: MeetingSnapshotTests.peaks))

            let project = FileManager.default.temporaryDirectory.appendingPathComponent("shots-\(UUID().uuidString)/" + (nl ? "Tuincentrum De Linde" : "Garden centre"))
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: project.deletingLastPathComponent()) }
            app.documents.choose(folder: project)
            app.documents.newDocument(name: nl ? "Plan open dag" : "Open day plan")
            app.documents.text = nl
                ? "---\ntitel: Plan open dag\n---\n\n# Inleiding\n\nOp de open dag laten we klanten zien hoe de kwekerij werkt.\n\n# Aanpak\n\n- De tent komt op het veld naast de kas.\n- De bakker verzorgt de koffie.\n- De poster hangt twee weken van tevoren.\n\n# Planning\n\n| Wat | Wie | Wanneer |\n|---|---|---|\n| Tent huren | Inkoop | januari |\n| Poster | Marketing | februari |\n"
                : "---\ntitle: Open day plan\n---\n\n# Introduction\n\nOn the open day we show customers how the nursery works.\n\n# Approach\n\n- The tent stands on the field beside the greenhouse.\n- The baker takes care of the coffee.\n- The poster goes up two weeks before.\n\n# Planning\n\n| What | Who | When |\n|---|---|---|\n| Hire the tent | Purchasing | January |\n| Poster | Marketing | February |\n"

            XCTAssertEqual(Locale.current.language.languageCode?.identifier, language, "the dates would be in another language")
            let w = window(app, language)
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            // the system check decides which page comes first; after it the page is ours
            try await Task.sleep(for: .seconds(4))
            for (pane, name) in [(Pane.models, "models"), (.compare, "compare"), (.documents, "documents"), (.tasks, "tasks"),
                                 (.cluster, "cluster"), (.meetings, "recordings")] {
                AppNavigator.shared.pane = pane
                try await Task.sleep(for: .seconds(1.5))
                if pane == .compare {
                    // past the list of models, to the charts
                    scroll(w, by: 585)
                    try await Task.sleep(for: .seconds(1))
                }
                try take(w, "\(name)-\(language)")
            }
            // the newest recording is the first of the list
            click(w, x: 620, y: CGFloat(Double(ProcessInfo.processInfo.environment["MACAIMAGIC_ROW_Y"] ?? "") ?? 264))
            try await Task.sleep(for: .seconds(2))
            try take(w, "recording-\(language)")
            w.close()
        }
    }
}
