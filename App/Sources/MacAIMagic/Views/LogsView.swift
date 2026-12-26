import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Logging (in the sidebar, and Help → Logging): the app's own log of errors, the engines' logs and the connectors', to see what went wrong.
struct LogsView: View {
    @ObservedObject private var mcp = MCPManager.shared
    @State private var files: [URL] = []
    @State private var selection: String?
    @State private var text = ""
    @State private var follow = true
    @State private var notice: String?
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        SplitPage {
            PageHeader(L("Logging"), icon: "doc.text.magnifyingglass", subtitle: L("Wat de app, de engines en de connectors deden, om te zien wat er misging.")) {
                Button { saveAll() } label: { Label(L("Bewaar alle logs…"), systemImage: "square.and.arrow.down") }
            }
        } side: {
            SideList(groups: groups, selection: $selection)
        } main: {
            VStack(alignment: .leading, spacing: 12) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { name; Spacer(minLength: 12); controls }
                    VStack(alignment: .leading, spacing: 8) { name; HStack(spacing: 10) { controls } }
                }
                // a text view of its own: 300 kB in a SwiftUI Text was laid out again at every new line
                ReadOnlyText(text: text.isEmpty ? L("(leeg)") : text, follow: follow, wraps: true).id(selection)
                    .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 10))
            }
            .padding(18)
            .glassSurface(shadow: false)
        }
        .frame(minWidth: 600, minHeight: 400)
        .onAppear { reload(); if selection == nil { selection = files.first?.path } ; show() }
        .onChange(of: selection) { notice = nil; show() }
        .onReceive(timer) { _ in reload(); show() }
    }

    private var groups: [SideList.Group] {
        var o = [SideList.Group(title: L("Logbestanden"), items: files.map { .init(id: $0.path, title: $0.lastPathComponent, icon: "doc.text", detail: Self.caption($0)) })]
        if !mcp.logs.isEmpty {
            o.append(.init(title: L("Connectors"), items: mcp.logs.keys.sorted().map { .init(id: "mcp:" + $0, title: $0, icon: "puzzlepiece.extension") }))
        }
        return o
    }

    private var name: some View {
        HStack(spacing: 8) {
            Text(selectedFile?.lastPathComponent ?? selection.map { String($0.dropFirst(4)) } ?? "")
                .font(.system(.headline, design: .rounded)).lineLimit(1)
            if let notice { Text(notice).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
        }
    }

    @ViewBuilder private var controls: some View {
        Toggle(L("Volg het einde"), isOn: $follow).toggleStyle(.checkbox).fixedSize()
        Button(L("Kopieer")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            notice = L("Gekopieerd")
        }
        .fixedSize()
        Button(L("Toon in Finder")) {
            if let f = selectedFile { NSWorkspace.shared.activateFileViewerSelecting([f]) }
            else { NSWorkspace.shared.open(Paths.appSupport) }
        }
        .fixedSize()
    }

    private var selectedFile: URL? { files.first { $0.path == selection } }

    private func reload() {
        AppLog.flush()
        let now = AppLog.files()
        if now != files { files = now }
    }

    /// Which version of which file is on screen: it is read again only when it changed, away from the main thread.
    @State private var shown = ""

    private func show() {
        if let s = selection, s.hasPrefix("mcp:") {
            shown = ""
            let new = mcp.logs[String(s.dropFirst(4))] ?? ""
            if new != text { text = new }
            return
        }
        guard let f = selectedFile else { shown = ""; text = ""; return }
        var fresh = f
        fresh.removeAllCachedResourceValues()
        let v = try? fresh.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let stamp = "\(f.path) \(v?.fileSize ?? 0) \(v?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        guard stamp != shown else { return }
        shown = stamp
        Task {
            let new = await Task.detached { AppLog.tail(f) }.value
            if shown == stamp { text = new }
        }
    }

    static func caption(_ f: URL) -> String {
        let v = try? f.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let size = ByteCountFormatter.string(fromByteCount: Int64(v?.fileSize ?? 0), countStyle: .file)
        let date = v?.contentModificationDate.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
        return "\(size) · \(date)"
    }

    /// All logs in one zip, with the system and the app's version, to send along with a problem.
    private func saveAll() {
        let panel = NSSavePanel()
        let stamp = Date().formatted(.iso8601.year().month().day())
        panel.nameFieldStringValue = "MacAIMagic-logs-\(stamp).zip"
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let target = panel.url else { return }
        AppLog.flush()
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("MacAIMagic-logs-\(UUID().uuidString)", isDirectory: true)
        let inner = dir.appendingPathComponent("MacAIMagic-logs", isDirectory: true)
        do {
            try fm.createDirectory(at: inner, withIntermediateDirectories: true)
            for f in files { try? fm.copyItem(at: f, to: inner.appendingPathComponent(f.lastPathComponent)) }
            for (name, log) in mcp.logs {
                try? Data(log.utf8).write(to: inner.appendingPathComponent("connector-\(name.replacingOccurrences(of: "/", with: "-")).log"))
            }
            let about = "MacAIMagic \(Paths.appVersion ?? "(source)")\nmacOS \(ProcessInfo.processInfo.operatingSystemVersionString)\n"
            try Data(about.utf8).write(to: inner.appendingPathComponent("about.txt"))
            try? fm.removeItem(at: target)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-c", "-k", "--keepParent", inner.path, target.path]
            try p.run(); p.waitUntilExit()
            try? fm.removeItem(at: dir)
            notice = p.terminationStatus == 0 ? L("Bewaard") : L("Bewaren mislukt")
            if p.terminationStatus == 0 { NSWorkspace.shared.activateFileViewerSelecting([target]) }
        } catch {
            try? fm.removeItem(at: dir)
            notice = L("Bewaren mislukt") + ": " + error.localizedDescription
        }
    }
}

/// The menu item: a Commands body can't read openWindow itself.
struct LogsMenuButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button(L("Logging")) { openWindow(id: "logs") }.keyboardShortcut("l", modifiers: [.command, .option])
    }
}
