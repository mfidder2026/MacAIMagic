import SwiftUI

@main
struct MacAIMagicApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var app = AppState()
    @ObservedObject private var settings = Settings.shared

    var body: some Scene {
        WindowGroup(TestBuild.folderName, id: "main") {
            RootView()
                // a new language redraws every view, and dates follow it
                .id(settings.language)
                .environment(\.locale, Locale(identifier: settings.language))
                .environmentObject(app)
                .environmentObject(app.engine)
                .environmentObject(app.models)
                .environmentObject(app.store)
                .environmentObject(app.chat)
                .environmentObject(app.metrics)
                .environmentObject(app.bench)
                .environmentObject(app.cluster)
                .environmentObject(app.check)
                .environmentObject(app.documents)
                .environmentObject(app.images)
                .environmentObject(app.tasks)
                .environmentObject(app.meetings)
                .environmentObject(app.recorder)
                .environmentObject(app.meetingWork)
                .environmentObject(Settings.shared)
                .background(MainWindow.Capture())
                .frame(minWidth: 1000, minHeight: 680)
                .tint(Theme.accent)
                .preferredColorScheme(.dark)
                .onAppear {
                    delegate.app = app
                    app.startTasks()
                    app.share.apply()
                    NSApp.setActivationPolicy(.regular)
                    if Settings.shared.autoStart && app.canStart { app.startEngine() }
                }
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(L("Nieuw gesprek")) {
                    app.store.newConversation()
                    // (without this the old conversation stayed on screen, under the new one's folder and context)
                    if let id = app.store.selection { AppNavigator.shared.pane = .chat(id) }
                }.keyboardShortcut("n")
                Button(L("Zoek in alle gesprekken")) { AppNavigator.shared.searchRequest += 1 }.keyboardShortcut("f", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .help) {
                Button(L("MacAIMagic-hulp")) { HelpCenter.shared.open("start") }.keyboardShortcut("?", modifiers: .command)
                Button(L("Problemen oplossen")) { HelpCenter.shared.open("troubleshooting") }
                LogsMenuButton()
                Button(L("Sneltoetsen")) { HelpCenter.shared.open("shortcuts") }
            }
        }

        Window(L("Logging"), id: "logs") {
            ZStack { AuroraBackground(); LogsView() }
                .environmentObject(app.metrics)
                .tint(Theme.accent)
                .environment(\.locale, Locale(identifier: settings.language))
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 980, height: 620)

        // while tasks or a heartbeat can run with the window closed (Instellingen → Taken), and always during a recording
        MenuBarExtra(isInserted: Binding(get: { app.recorder.isActive || settings.stayInMenuBar && app.hasBackgroundWork }, set: { _ in })) {
            MenuBarView()
                .environment(\.locale, Locale(identifier: settings.language))
                .environmentObject(app)
                .environmentObject(app.engine)
                .environmentObject(app.chat)
                .environmentObject(app.tasks)
                .environmentObject(Settings.shared)
        } label: {
            if app.recorder.isActive { RecordingMark.menuBar }
            else { Image(systemName: app.taskRuns.isEmpty ? "sparkles" : "sparkles.rectangle.stack") }
        }

        SwiftUI.Settings {
            SettingsView()
                .id(settings.language)
                .environment(\.locale, Locale(identifier: settings.language))
                .environmentObject(app)
                .environmentObject(Settings.shared)
        }
    }
}

/// Stops the engine with the app, so 115 GB of wired memory is never left behind.
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var app: AppState?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppLog.info("Start", "MacAIMagic \(Paths.appVersion ?? "(source)"), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        EngineOrphans.stop()
    }

    /// An answer or a document that is being written stops with the app: then it asks first. Not when macOS itself logs
    /// out or restarts, which this would hold up.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let system = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
            guard let app, !system, let work = app.workInProgress else { return .terminateNow }
            if Confirm.ask(L("MacAIMagic stoppen?"), L("\(work) Dat stopt dan ook."), yes: L("Stoppen")) { return .terminateNow }
            // the window may be what was closed: it comes back
            DispatchQueue.main.async { MainWindow.show() }
            return .terminateCancel
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            app?.recorder.finished = nil
            app?.recorder.stop()
            app?.store.saveNow()
            app?.engine.stopForQuit()
            app?.documentEngines.fast.stop()
            app?.studio.reviewEngine.stop()
            app?.share.stop()
            app?.cluster.stopHelper()
            app?.documents.save()
            MCPManager.shared.stopAll()
        }
        BackgroundPrograms.stopStudio()
        Portable.finish()
    }

    /// The window closed: the app stops, unless tasks or a heartbeat should go on; then it stays in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        MainActor.assumeIsolated {
            // a recording goes on, whatever the setting says; the menu bar shows it
            guard let app, app.recorder.isActive || Settings.shared.stayInMenuBar && app.hasBackgroundWork else { return true }
            app.windowClosed()
            return false
        }
    }

    /// A click on the Dock icon (or opening the app again) with no window: it comes back. Returning true alone did not
    /// bring it back once the app had stayed in the menu bar (seen 2026-11-09): the window is opened here.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !flag else { return true }
        MainActor.assumeIsolated { MainWindow.show() }
        return false
    }
}
