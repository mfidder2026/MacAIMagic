import SwiftUI

// What every page of the app is built from, so they all look alike: the header, the scrolling page of cards, and the page
// with a list beside its content (Documenten, Logging, Hulp). A new page starts from these, not from a Form or a List of
// its own: those bring macOS's grey background along.

/// The top of a page: its icon, its name, one line about it, and its buttons at the right.
struct PageHeader<Actions: View>: View {
    let title: String
    let icon: String
    let subtitle: String
    @ViewBuilder var actions: Actions

    init(_ title: String, icon: String, subtitle: String, @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.title = title
        self.icon = icon
        self.subtitle = subtitle
        self.actions = actions()
    }

    var body: some View {
        HStack(spacing: 14) {
            // one width for every symbol: the names of all pages start at the same place
            Image(systemName: icon).resizable().scaledToFit().fontWeight(.bold).foregroundStyle(Theme.brand)
                .frame(width: 34, height: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 30, weight: .bold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.6)
                    .accessibilityAddTraits(.isHeader)
                // not fixedSize: measured at no width at all, it gave the window a minimum height of 1782 points
                Text(subtitle).foregroundStyle(.secondary).lineLimit(3)
            }
            Spacer(minLength: 12)
            actions
        }
    }
}

/// A page that scrolls: the header and the cards under it.
struct Page<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) { content }
                .padding(28)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollContentBackground(.hidden)
    }
}

/// A page with a list at the left and what is chosen in it beside that; the two scroll apart.
struct SplitPage<Header: View, Side: View, Main: View>: View {
    @ViewBuilder var header: Header
    @ViewBuilder var side: Side
    @ViewBuilder var main: Main

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header.layoutPriority(1)
            HStack(alignment: .top, spacing: 18) {
                side
                    .padding(12)
                    .frame(width: 260)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .glassSurface(glow: Theme.violet, shadow: false)
                main.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .padding(28)
    }
}

extension View {
    /// The surface of a GlassCard. Without the shadow for a panel that holds a text view: a shadow is worked out again
    /// from everything on it at each change, on the GPU the model needs.
    func glassSurface(glow: Color = Theme.accent, shadow: Bool = true) -> some View {
        background(Theme.glass, in: RoundedRectangle(cornerRadius: 18))
            .overlay(
                RoundedRectangle(cornerRadius: 18)
                    .stroke(LinearGradient(colors: [glow.opacity(0.55), .white.opacity(0.06), glow.opacity(0.15)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                    .allowsHitTesting(false)
            )
            .shadow(color: glow.opacity(shadow ? 0.12 : 0), radius: shadow ? 18 : 0, y: shadow ? 6 : 0)
    }
}

/// One line of the list at the left of a SplitPage.
struct SideRow: View {
    let title: String
    var icon: String? = nil
    var detail: String? = nil
    var lines = 1
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon).foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(Theme.accent)).frame(width: 20) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).lineLimit(lines).truncationMode(.middle).multilineTextAlignment(.leading)
                    if let detail { Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .font(.callout)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(selected ? Theme.accent.opacity(0.28) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The list of a SplitPage where one line is always chosen; the arrow keys walk through it.
struct SideList: View {
    struct Item: Identifiable, Equatable {
        let id: String
        let title: String
        var icon: String? = nil
        var detail: String? = nil
    }
    struct Group: Identifiable {
        var title: String? = nil
        let items: [Item]
        var id: String { title ?? "" }
    }

    let groups: [Group]
    @Binding var selection: String?
    @FocusState private var focused: Bool

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(groups) { g in
                        if let title = g.title { SideCaption(title).padding(.top, g.id == groups.first?.id ? 0 : 10) }
                        ForEach(g.items) { i in
                            SideRow(title: i.title, icon: i.icon, detail: i.detail, selected: i.id == selection) {
                                selection = i.id
                                focused = true
                            }
                            .id(i.id)
                        }
                    }
                }
            }
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onMoveCommand { way in
                guard way == .up || way == .down, let next = Self.next(way == .up ? -1 : 1, from: selection, in: groups) else { return }
                selection = next
                proxy.scrollTo(next)
            }
        }
    }

    /// The line above or below; nil at the end of the list.
    nonisolated static func next(_ step: Int, from: String?, in groups: [Group]) -> String? {
        let ids = groups.flatMap { $0.items.map(\.id) }
        guard let from, let i = ids.firstIndex(of: from) else { return ids.first }
        return ids.indices.contains(i + step) ? ids[i + step] : nil
    }
}

/// A small heading in the list of a SplitPage.
struct SideCaption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.bottom, 2) }
}

/// A field for text of several lines, with an example while it is empty.
struct PromptBox: View {
    @Binding var text: String
    let placeholder: String
    var height: CGFloat = 96

    var body: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $text).font(.body).scrollContentBackground(.hidden)
            if text.isEmpty {
                Text(placeholder).foregroundStyle(.tertiary).padding(.horizontal, 6).padding(.vertical, 1).allowsHitTesting(false)
            }
        }
        .padding(8)
        .frame(height: height)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.08)).allowsHitTesting(false))
    }
}

/// The top of a sheet, as the panes of the settings have it.
struct SheetHeader: View {
    let title: String
    let symbol: String
    let color: Color
    var subtitle: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            PaneIcon(symbol: symbol, color: color, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title2.weight(.semibold))
                if let subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
        }
    }
}

/// The main button of a page or a card, and the ordinary one: macOS's own, but the text stays readable while the button
/// cannot be used yet (the owner asked for that in Documenten; it holds for every page).
struct MainButton: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View { ReadableButton(configuration: configuration).buttonStyle(.borderedProminent) }
}

struct PlainButton: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View { ReadableButton(configuration: configuration).buttonStyle(.bordered) }
}

private struct ReadableButton: View {
    let configuration: PrimitiveButtonStyleConfiguration
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(role: configuration.role, action: configuration.trigger) {
            if enabled { configuration.label } else { configuration.label.foregroundStyle(.white.opacity(0.62)) }
        }
    }
}
