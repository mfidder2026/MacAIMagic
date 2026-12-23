import SwiftUI

/// The working folder's files beside the chat (the </> button next to the folder): folders open with a click, a file
/// shows below the tree (text read only, a picture as a picture). What the model writes shows within a second, also in
/// the open file, which keeps its place, and a file it just changed carries a dot for a while. Taken over from WinAIMagic.
struct FilesPanel: View {
    let folder: URL
    var maxWidth: Double = 900
    @AppStorage("filesPanelWidth") private var width: Double = 360
    @AppStorage("filesPanelTree") private var treeHeight: Double = 280
    @State private var open: Set<URL> = []
    @State private var selected: URL?
    @State private var content: WorkspaceFiles.Content?
    @State private var tick = 0
    @State private var dragStart: Double?
    @State private var splitStart: Double?
    @State private var cursorPushed = false
    @State private var now = Date()
    /// Read away from the main thread (`watch`): the body listed every open folder again at each move of the pointer.
    @State private var seen = WorkspaceFiles.Snapshot()
    @State private var picture: NSImage?
    @State private var detail = ""
    /// The file that `content`, `picture` and `detail` belong to.
    @State private var loaded: URL?

    /// A file changed within this time carries a dot: what the model is working on.
    private static let fresh: TimeInterval = 90

    var body: some View {
        HStack(spacing: 0) {
            edge
            VStack(spacing: 0) {
                header
                Divider().opacity(0.5)
                tree
                    .frame(minHeight: 120, maxHeight: selected == nil ? .infinity : treeHeight)
                if let selected {
                    splitter
                    viewer(selected)
                }
            }
            .frame(width: min(width, maxWidth))
        }
        .background(Theme.glass)
        .background(.ultraThinMaterial.opacity(0.4))
        .task(id: Watched(folder: folder, open: open, file: selected)) { await watch() }
        // closed while the pointer was on the edge: the arrow comes back
        .onDisappear { if cursorPushed { NSCursor.pop(); cursorPushed = false } }
        .onChange(of: folder) { _, _ in open = []; selected = nil; content = nil }
    }

    // MARK: - parts

    /// The left edge drags the panel wider.
    private var edge: some View {
        Rectangle().fill(.white.opacity(0.08)).frame(width: 1)
            .overlay(Color.clear.frame(width: 8).contentShape(Rectangle())
                .onHover { inside in
                    if inside && !cursorPushed { NSCursor.resizeLeftRight.push(); cursorPushed = true }
                    if !inside && cursorPushed { NSCursor.pop(); cursorPushed = false }
                }
                .gesture(DragGesture(minimumDistance: 1)
                    .onChanged { g in
                        if dragStart == nil { dragStart = width }
                        width = min(maxWidth, max(240, (dragStart ?? width) - g.translation.width))
                    }
                    .onEnded { _ in dragStart = nil }))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "folder.fill").foregroundStyle(Theme.amber)
            VStack(alignment: .leading, spacing: 1) {
                Text(folder.lastPathComponent).font(.callout.weight(.semibold)).lineLimit(1)
                Text(folder.deletingLastPathComponent().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head)
            }
            .help(folder.path)
            Spacer(minLength: 4)
            if !open.isEmpty {
                iconButton("arrow.up.left.and.arrow.down.right", L("Alles inklappen")) { open = [] }
            }
            iconButton("magnifyingglass", L("Toon in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
            iconButton("terminal", L("Open in Terminal")) {
                if let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
                    NSWorkspace.shared.open([folder], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
    }

    private var tree: some View {
        ScrollView {
            if let root = seen.folders[folder], root.entries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray").font(.title2).foregroundStyle(.tertiary)
                    Text(L("Deze map is nog leeg.")).font(.callout).foregroundStyle(.secondary)
                    Text(L("Wat het model hier maakt, zie je meteen.")).font(.caption).foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity).padding(.top, 40)
            } else {
                // only the tree is drawn again when the folder changed; the open file keeps its place
                LazyVStack(alignment: .leading, spacing: 1) { rows(folder, depth: 0) }
                    .padding(.vertical, 6).padding(.horizontal, 6)
                    .id(tick)
            }
        }
    }

    /// The line between the tree and the open file drags up and down.
    private var splitter: some View {
        Rectangle().fill(.white.opacity(0.08)).frame(height: 1)
            .overlay(Color.clear.frame(height: 8).contentShape(Rectangle())
                .onHover { inside in
                    if inside && !cursorPushed { NSCursor.resizeUpDown.push(); cursorPushed = true }
                    if !inside && cursorPushed { NSCursor.pop(); cursorPushed = false }
                }
                .gesture(DragGesture(minimumDistance: 1)
                    .onChanged { g in
                        if splitStart == nil { splitStart = treeHeight }
                        treeHeight = min(700, max(100, (splitStart ?? treeHeight) + g.translation.height))
                    }
                    .onEnded { _ in splitStart = nil }))
    }

    private func rows(_ dir: URL, depth: Int) -> AnyView {
        let entries = seen.folders[dir]?.entries ?? [], more = seen.folders[dir]?.more ?? 0
        return AnyView(Group {
            ForEach(entries) { e in
                row(e, depth: depth)
                if e.isFolder && open.contains(e.url) { rows(e.url, depth: depth + 1) }
            }
            if more > 0 {
                Text(L("… en nog \(more)")).font(.caption).foregroundStyle(.tertiary)
                    .padding(.leading, CGFloat(26 + depth * 14)).padding(.vertical, 3)
            }
        })
    }

    private func row(_ e: WorkspaceFiles.Entry, depth: Int) -> some View {
        let isOpen = open.contains(e.url)
        let icon = WorkspaceFiles.icon(for: e.name)
        let recent = !e.isFolder && e.modified.map { now.timeIntervalSince($0) < Self.fresh } == true
        let isSelected = selected == e.url
        return Button {
            if e.isFolder {
                withAnimation(.easeOut(duration: 0.15)) { if isOpen { open.remove(e.url) } else { open.insert(e.url) } }
            } else {
                selected = e.url
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold)).frame(width: 10).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .opacity(e.isFolder ? 1 : 0)
                Image(systemName: e.isFolder ? "folder.fill" : icon.symbol)
                    .font(.system(size: 12)).frame(width: 16)
                    .foregroundStyle(e.isFolder ? Theme.amber : Self.tint(icon.tint))
                Text(e.name).lineLimit(1).truncationMode(.middle)
                if recent {
                    Circle().fill(Theme.mint).frame(width: 6, height: 6).help(L("Net gewijzigd"))
                }
                Spacer(minLength: 6)
                if !e.isFolder {
                    Text(WorkspaceFiles.size(e.size)).font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
                }
            }
            .font(.callout)
            .padding(.leading, CGFloat(6 + depth * 14)).padding(.trailing, 8).padding(.vertical, 4)
            .modifier(RowGround(selected: isSelected))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if !e.isFolder { Button(L("Openen")) { NSWorkspace.shared.open(e.url) } }
            Button(L("Toon in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([e.url]) }
            Button(L("Kopieer pad")) { copy(e.url.path) }
        }
    }

    private func viewer(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                let icon = WorkspaceFiles.icon(for: url.lastPathComponent)
                Image(systemName: icon.symbol).foregroundStyle(Self.tint(icon.tint))
                VStack(alignment: .leading, spacing: 1) {
                    Text(url.lastPathComponent).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    Text(detail).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                }
                Spacer()
                if let text = content?.text { iconButton("doc.on.doc", L("Kopieer")) { copy(text) } }
                iconButton("arrow.up.forward.app", L("Openen")) { NSWorkspace.shared.open(url) }
                iconButton("xmark", L("Sluiten")) { selected = nil; content = nil }
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            if let note = content?.note {
                Label(note, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.bottom, 6)
            }
            Divider().opacity(0.4)
            if loaded != url {
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let image = picture {
                ImagePreview(image: image).id(tick)
            } else if let text = content?.text {
                // a text view of its own: a file of 1 MB in a SwiftUI Text made every redraw slow
                ReadOnlyText(text: text)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "doc.questionmark").font(.title2).foregroundStyle(.tertiary)
                    Text(L("Hier valt niets te tonen.")).font(.callout).foregroundStyle(.secondary)
                    Button(L("Open met de standaardapp")) { NSWorkspace.shared.open(url) }.controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: - helpers

    private func iconButton(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.secondary).help(help)
    }

    nonisolated private static func details(_ url: URL) -> String {
        let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        var parts = [WorkspaceFiles.size(Int64(v?.fileSize ?? 0))]
        if let d = v?.contentModificationDate { parts.append(d.formatted(.relative(presentation: .named))) }
        if WorkspaceFiles.isImage(url), let rep = NSImageRep(contentsOf: url) { parts.append("\(rep.pixelsWide) × \(rep.pixelsHigh)") }
        return parts.joined(separator: " · ")
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func tint(_ name: String) -> Color {
        switch name {
        case "accent": return Theme.accent
        case "violet": return Theme.violet
        case "pink": return Theme.pink
        case "mint": return Theme.mint
        case "amber": return Theme.amber
        case "cyan": return Theme.cyan
        default: return .secondary
        }
    }

    private struct Watched: Hashable { let folder: URL; let open: Set<URL>; let file: URL? }

    /// Once a second: did the open folders or the open file change? Then redraw (the open file keeps its place: only its
    /// text is replaced). The clock moves on too, so a dot goes away once a file is no longer new. It starts again at a
    /// click on a folder or a file.
    private func watch() async {
        var ticks = 0
        while !Task.isCancelled {
            if NSApp?.occlusionState.contains(.visible) != false || ticks == 0 {
                let (folders, file) = ([folder] + open, selected)
                let new = await Task.detached { WorkspaceFiles.snapshot(folders: folders, file: file) }.value
                if Task.isCancelled { return }
                let changed = new != seen
                if let file, changed || loaded != file {
                    let (text, image, about) = await Task.detached { () -> (WorkspaceFiles.Content?, NSImage?, String) in
                        let image = WorkspaceFiles.isImage(file) ? NSImage(contentsOf: file) : nil
                        return (image == nil ? WorkspaceFiles.read(file) : nil, image, Self.details(file))
                    }.value
                    if Task.isCancelled { return }
                    content = text; picture = image; detail = about; loaded = file
                }
                if changed {
                    seen = new
                    now = Date()
                    tick &+= 1
                }
            }
            try? await Task.sleep(for: .seconds(1))
            ticks += 1
            if ticks % 10 == 0 { now = Date() }
        }
    }
}

/// A row's ground, lighter under the pointer: the row's own business, not the whole panel's.
private struct RowGround: ViewModifier {
    let selected: Bool
    @State private var hovered = false
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(selected ? Theme.accent.opacity(0.28) : hovered ? Color.white.opacity(0.06) : .clear))
            .onHover { hovered = $0 }
    }
}

/// A picture on a checkered ground (transparency shows), sharp for pixel art: a C64 sprite of 24 × 21 pixels is drawn
/// larger without blurring.
private struct ImagePreview: View {
    let image: NSImage

    var body: some View {
        GeometryReader { geo in
            let size = image.size
            let fit = size.width > 0 && size.height > 0
                ? min((geo.size.width - 24) / size.width, (geo.size.height - 24) / size.height) : 1
            // small pictures grow by whole steps, so every pixel stays square
            let scale = fit >= 1 ? max(1, floor(min(fit, 8))) : fit
            ZStack {
                Checkerboard().opacity(0.25)
                Image(nsImage: image)
                    .interpolation(scale >= 1 ? .none : .high)
                    .resizable()
                    .frame(width: size.width * scale, height: size.height * scale)
                    .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

private struct Checkerboard: View {
    var body: some View {
        Canvas { ctx, size in
            let cell: CGFloat = 8
            for y in stride(from: 0, to: size.height, by: cell) {
                for x in stride(from: 0, to: size.width, by: cell) where (Int(x / cell) + Int(y / cell)) % 2 == 0 {
                    ctx.fill(Path(CGRect(x: x, y: y, width: cell, height: cell)), with: .color(.gray))
                }
            }
        }
    }
}

/// Read-only monospaced text that keeps its place when the text changes, or follows the end when it was at the end
/// (a log the model writes to).
struct ReadOnlyText: NSViewRepresentable {
    let text: String
    /// A log: starts at its end, and stays there or not as the user chose. Nil: stays where it is, at the end too.
    var follow: Bool? = nil
    var wraps = false

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.drawsBackground = false
        view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        view.textColor = .labelColor
        view.textContainerInset = NSSize(width: 10, height: 10)
        // long lines scroll sideways instead of wrapping, as in an editor
        view.isHorizontallyResizable = !wraps
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        if !wraps {
            view.textContainer?.widthTracksTextView = false
            view.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        }
        view.string = text
        if follow != nil { DispatchQueue.main.async { view.scrollToEndOfDocument(nil) } }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView, view.string != text else { return }
        let clip = scroll.contentView
        let atEnd = clip.bounds.maxY >= (scroll.documentView?.frame.height ?? 0) - 4
        let origin = clip.bounds.origin
        view.string = text
        if follow ?? (atEnd && origin.y > 0) {
            view.scrollToEndOfDocument(nil)
        } else {
            clip.scroll(to: origin)
            scroll.reflectScrolledClipView(clip)
        }
    }
}
