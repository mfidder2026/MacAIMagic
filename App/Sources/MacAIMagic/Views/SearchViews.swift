import SwiftUI

/// The field above the conversations in the sidebar.
struct SearchField: View {
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(.secondary)
            TextField(L("Zoek in alle gesprekken"), text: $text).textFieldStyle(.plain).font(.callout).focused($focused)
                .onExitCommand { text = "" }
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).help(L("Wis"))
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
        .help(L("Zoek in alle gesprekken (⇧⌘F)"))
        .onReceive(AppNavigator.shared.$searchRequest.dropFirst()) { _ in focused = true }
    }
}

/// What was found, per conversation; a click opens the conversation at that message.
struct SearchResults: View {
    let typed: String
    @Binding var pane: Pane?
    @EnvironmentObject var store: ConversationStore
    @State private var hits: [ConversationSearch.Hit] = []
    @State private var searched = false
    @State private var problem: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if let problem {
                    Text(problem).font(.callout).foregroundStyle(Theme.amber)
                } else if searched && hits.isEmpty {
                    Text(L("Niets gevonden")).font(.callout).foregroundStyle(.secondary)
                }
                ForEach(Self.grouped(hits), id: \.conversation) { group in
                    if let c = store.conversations.first(where: { $0.id == group.conversation }) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                if c.web != nil { Image(systemName: "globe").font(.caption2).foregroundStyle(.secondary) }
                                Text(c.displayTitle).font(.callout.weight(.semibold)).lineLimit(1)
                                Spacer(minLength: 4)
                                Text(c.updated, format: .dateTime.day().month(.abbreviated).year(.twoDigits)).font(.caption2).foregroundStyle(.tertiary)
                            }
                            ForEach(group.hits.prefix(4)) { hit in row(hit) }
                            if group.hits.count > 4 {
                                Text(L("en nog \(group.hits.count - 4)")).font(.caption2).foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: .infinity)
        // a short wait after each letter; an older search that is still busy is dropped
        .task(id: typed) {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            let conversations = store.conversations
            do {
                let sources = await Task.detached { conversations.compactMap(ConversationSearch.Source.init) }.value
                try await store.search.update(sources)
                let found = try await store.search.find(typed)
                guard !Task.isCancelled else { return }
                (hits, problem) = (found, nil)
            } catch {
                (hits, problem) = ([], L("Zoeken lukt nu niet."))
                AppLog.info("search", "\(error)")
            }
            searched = true
        }
    }

    private func row(_ hit: ConversationSearch.Hit) -> some View {
        Button {
            AppNavigator.shared.message = (hit.conversation, hit.message)
            pane = .chat(hit.conversation)
        } label: {
            HStack(alignment: .top, spacing: 5) {
                Image(systemName: hit.mine ? "person.fill" : "sparkles").font(.caption2).foregroundStyle(.tertiary).frame(width: 12).padding(.top, 2)
                Text(Self.marked(hit.snippet)).font(.caption).foregroundStyle(.secondary).lineLimit(3).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Hits per conversation, the best conversation first.
    static func grouped(_ hits: [ConversationSearch.Hit]) -> [(conversation: UUID, hits: [ConversationSearch.Hit])] {
        var order: [UUID] = []
        var by: [UUID: [ConversationSearch.Hit]] = [:]
        for h in hits {
            if by[h.conversation] == nil { order.append(h.conversation) }
            by[h.conversation, default: []].append(h)
        }
        return order.map { ($0, by[$0]!) }
    }

    /// The found words bold; line ends as spaces.
    static func marked(_ snippet: String) -> AttributedString {
        var out = AttributedString()
        for (n, part) in snippet.replacingOccurrences(of: "\n", with: " ").components(separatedBy: "\u{2}").enumerated() {
            let halves = part.components(separatedBy: "\u{3}")
            guard n > 0, halves.count > 1 else { out += AttributedString(part); continue }
            var hit = AttributedString(halves[0])
            hit.inlinePresentationIntent = .stronglyEmphasized
            hit.foregroundColor = .primary
            out += hit + AttributedString(halves.dropFirst().joined())
        }
        return out
    }
}

/// Settings, Chat: the memory across conversations, off by default.
struct MemorySection: View {
    @EnvironmentObject var settings: Settings
    @State private var items: [Memory.Item] = []
    @State private var deleting: Memory.Item?

    var body: some View {
        Section(L("Geheugen")) {
            DetailToggle(L("Onthoud dingen over gesprekken heen"),
                         detail: L("Vertel je het model iets dat ook later geldt, dan bewaart het dat in een leesbaar bestand op deze Mac en geeft het mee aan nieuwe gesprekken. Een gesprek dat al loopt verandert niet. Niet in gedeelde chats, Telegram, taken en de Studio, en nooit in een beurt die het web las."),
                         isOn: $settings.memory)
            if settings.memory || !items.isEmpty {
                ForEach(items) { item in
                    HStack(alignment: .firstTextBaseline) {
                        Text(item.text).font(.callout).lineLimit(3).textSelection(.enabled)
                        Spacer()
                        Button { deleting = item } label: { Image(systemName: "trash") }.buttonStyle(.plain).foregroundStyle(.secondary).help(L("Vergeet dit"))
                    }
                }
                let fitting = Memory.fitting(items).count
                if fitting < items.count {
                    Text(L("De nieuwste \(fitting) van \(items.count) gaan mee met een gesprek; de rest past niet.")).font(.caption).foregroundStyle(Theme.amber)
                }
                HStack {
                    Text(items.isEmpty ? L("Nog niets onthouden.") : L("Je mag de bestanden zelf aanpassen of toevoegen.")).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("Toon in Finder")) {
                        try? FileManager.default.createDirectory(at: Memory.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                        NSWorkspace.shared.open(Memory.folder)
                    }
                    .controlSize(.small)
                }
            }
        }
        .onAppear { items = Memory.all() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in items = Memory.all() }
        .confirmationDialog(L("Dit vergeten?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { item in
            Button(L("Vergeet dit"), role: .destructive) {
                try? FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
                items = Memory.all()
            }
        } message: { item in Text(item.text + "\n\n" + L("Het bestand gaat naar de prullenmand.")) }
    }
}
