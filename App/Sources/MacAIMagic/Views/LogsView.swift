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
        HSplitView {
            List(selection: $selection) {
                Section(L("Logbestanden")) {
                    ForEach(files, id: \.path) { f in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(f.lastPathComponent)
                            Text(Self.caption(f)).font(.caption2).foregroundStyle(.secondary)
                        }.tag(f.path)
                    }
                }
                if !mcp.logs.isEmpty {
                    Section(L("Connectors")) {
                        ForEach(mcp.logs.keys.sorted(), id: \.self) { name in Text(name).tag("mcp:" + name) }
                    }
                }
            }
            .frame(minWidth: 180, idealWidth: 230, maxWidth: 320)
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(text.isEmpty ? L("(leeg)") : text)
                            .font(.caption.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                        Color.clear.frame(height: 1).id("end")
                    }
                    .onChange(of: text) { if follow { proxy.scrollTo("end", anchor: .bottom) } }
                    .onChange(of: selection) { proxy.scrollTo("end", anchor: .bottom) }
                }
                Divider()
                HStack {
                    Toggle(L("Volg het einde"), isOn: $follow).toggleStyle(.checkbox)
                    if let notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Button(L("Kopieer")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        notice = L("Gekopieerd")
                    }
                    Button(L("Toon in Finder")) {
                        if let f = selectedFile { NSWorkspace.shared.activateFileViewerSelecting([f]) }
                        else { NSWorkspace.shared.open(Paths.appSupport) }
                    }
                    Button(L("Bewaar alle logs…")) { saveAll() }
                }
                .padding(10)
            }
        }
        .frame(minWidth: 600, minHeight: 400)
        .onAppear { reload(); if selection == nil { selection = files.first?.path } ; show() }
        .onChange(of: selection) { notice = nil; show() }
        .onReceive(timer) { _ in reload(); show() }
    }

    private var selectedFile: URL? { files.first { $0.path == selection } }

    private func reload() {
        AppLog.flush()
        let now = AppLog.files()
        if now != files { files = now }
    }

    private func show() {
        let new: String
        if let s = selection, s.hasPrefix("mcp:") { new = mcp.logs[String(s.dropFirst(4))] ?? "" }
        else if let f = selectedFile { new = AppLog.tail(f) }
        else { new = "" }
        if new != text { text = new }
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
