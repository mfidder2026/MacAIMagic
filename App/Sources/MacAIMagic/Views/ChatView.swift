import SwiftUI
import UniformTypeIdentifiers

struct ChatView: View {
    let conversationID: Conversation.ID
    /// false shows the start of the conversation (README screenshots)
    var scrollToEnd = true
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: ConversationStore
    @EnvironmentObject var chat: ChatClient
    // not LiveMetrics and not the EngineController: the metrics change every 0.5-2 s and the engine with every line of
    // its log, and this view would draw the whole conversation anew each time (see MetricBanners). The banners that
    // need them watch them themselves.
    private var draft: ChatDraft { .of(conversationID) }      // not watched here: see ChatDraft
    /// False once the user scrolled up to read: the view then stays where it is while the model writes.
    @State private var following = true
    /// The row of a search hit, while the chat goes there.
    @State private var searchTarget: UUID?

    private var conversation: Conversation? { store.conversations.first { $0.id == conversationID } }

    @EnvironmentObject var settings: Settings
    @AppStorage("filesPanel") private var showFiles = false

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                chatColumn
                // the working folder's files beside the chat (</> next to the folder); never wider than leaves the chat
                // 420 points, so on a small window the panel does not push its own buttons out of sight
                if showFiles, settings.workspaceTools, let folder = conversation?.workspace, !folder.isEmpty {
                    FilesPanel(folder: URL(fileURLWithPath: folder, isDirectory: true), maxWidth: max(240, geo.size.width - 420))
                        .transition(.move(edge: .trailing))
                }
            }
        }
        .navigationTitle(conversation?.displayTitle ?? TestBuild.folderName)
    }

    private var chatColumn: some View {
        VStack(spacing: 0) {
            LiveStrip(conversationID: conversationID)
            // a Studio conversation says so: who writes here, on which model, in which project
            if let c = conversation, c.studioRole != nil { StudioChatBar(conversation: c) }
            if let c = conversation, !c.messages.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        // The older items in a lazy stack (fast for long conversations), the last ones in a plain stack:
                        // a lazy stack guesses the heights of rows it has not drawn, and with a long answer growing at
                        // the end, that guess left the view blank below the messages (the scroll geometry agreed with
                        // the guess, so a check on it saw nothing wrong). The end now always has its real height.
                        let items = ChatItem.group(c.messages.filter { !$0.isHidden })
                        let split = ChatView.liveTail(items.count)
                        let summarized = lastShownSummarized(c)
                        VStack(alignment: .leading, spacing: 20) {
                            if split > 0 {
                                LazyVStack(alignment: .leading, spacing: 20) {
                                    ForEach(items[..<split]) { item in row(item, c, isLast: false, summarized: summarized) }
                                }
                            }
                            ForEach(items[split...]) { item in row(item, c, isLast: item.id == items.last?.id, summarized: summarized) }
                            // the room under the last message belongs to it: a scroll to a mark above that room stopped 20
                            // points short of the end that the scroll view itself keeps to, and the two took turns
                            Color.clear.frame(height: 21).id("bottom")
                        }
                        // a new question or answer slides in, without a bounce. By row, not by message: each round of a
                        // working model is a message, and every one made the whole conversation spring
                        .animation(.easeOut(duration: 0.2), value: items.count)
                        .frame(maxWidth: 860)
                        .padding(.horizontal, 24).padding(.top, 20)
                        .frame(maxWidth: .infinity)
                    }
                    .scrollContentBackground(.hidden)
                    .modifier(OpenAtEnd(enabled: scrollToEnd, following: following))
                    .modifier(FollowsEnd(following: $following, enabled: scrollToEnd))
                    .modifier(BackFromPastTheEnd(proxy: proxy, enabled: scrollToEnd))
                    .onChange(of: c.messages.last?.text) { _, _ in if following { proxy.scrollTo("bottom", anchor: .bottom) } }
                    .onChange(of: c.messages.last?.preparing) { _, _ in if following { proxy.scrollTo("bottom", anchor: .bottom) } }
                    // the step card or an approval card below takes room: keep the last message above it
                    .onChange(of: belowKey) { _, _ in if following { Self.scrollSoon(proxy) } }
                    .onChange(of: (c.messages.last?.reasoning.count ?? 0) / 400) { _, _ in if following { proxy.scrollTo("bottom", anchor: .bottom) } }
                    // not animated: an animated scroll in the lazy stack aims with estimated heights and can end past the end
                    .onChange(of: c.messages.count) { _, _ in
                        // the user's own question always comes into view
                        if c.messages.suffix(2).contains(where: { $0.role == .user && $0.automatic != true }) { following = true }
                        if following { proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                    .overlay(alignment: .bottom) {
                        if !following {
                            Button {
                                following = true
                                proxy.scrollTo("bottom", anchor: .bottom)
                            } label: {
                                Label(L("Naar het einde"), systemImage: "arrow.down").font(.callout.weight(.medium))
                                    .padding(.horizontal, 12).padding(.vertical, 7)
                                    .background(.regularMaterial, in: Capsule())
                                    .overlay(Capsule().stroke(.white.opacity(0.15)))
                            }
                            .buttonStyle(.plain).padding(.bottom, 10).transition(.opacity)
                        }
                    }
                    // back from another page: the anchor alone can land at the top while the lazy stack still guesses
                    // its heights; after the pane transition, go to the end once more, and again when heights are known
                    .task(id: conversationID) {
                        guard scrollToEnd else { return }
                        for wait in [350, 450] {
                            try? await Task.sleep(for: .milliseconds(wait))
                            // a hit of the search: its message, not the end (below)
                            if Task.isCancelled || searchTarget != nil { return }
                            proxy.scrollTo("bottom", anchor: .bottom)
                        }
                    }
                    .modifier(GoToHit(proxy: proxy, conversation: c, row: $searchTarget))
                }
            } else {
                EmptyChat(draft: draft)
            }
            if let problem = store.saveProblem ?? store.loadProblem {
                Text(problem).font(.callout).foregroundStyle(Theme.amber).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 8)
            }
            MetricBanners()
            if let note = app.splashNote { SplashNoteBanner(note: note) { app.splashNote = nil } }
            GateBanner(gate: chat.gate, conversationID: conversationID)
            // a finished list goes with the next question (ChatClient.send)
            if let steps = conversation?.steps, !steps.isEmpty {
                StepsCard(steps: steps, busy: chat.isBusy(conversationID))
            }
            if let a = chat.approvals[conversationID] { WatchedApproval(approval: a, draft: draft) }
            // right above the input field, as wide as it: it is about what happens when you send
            EngineBanner(fast: app.documentEngines.fast)
            Composer(conversationID: conversationID, draft: draft)
        }
    }

    /// What sits between the messages and the input field (the step card, an approval card): when it changes, the
    /// view gets smaller and the end has to come into view again.
    private var belowKey: String {
        let steps = conversation?.steps?.map { $0.title + $0.status }.joined() ?? ""
        return steps + (chat.approvals[conversationID]?.id.uuidString ?? "")
    }

    /// One row: a question, or an answer with all its rounds, and the summary divider under it when it is the last
    /// one the summary replaces.
    @ViewBuilder
    private func row(_ item: ChatItem, _ c: Conversation, isLast: Bool, summarized: UUID?) -> some View {
        Group {
            switch item {
            case .question(let m): MessageRow(message: m, streaming: false)
            case .answer(let rounds):
                AnswerView(rounds: rounds, streaming: chat.isBusy(conversationID) && isLast)
                    // not while the model works in this conversation: it would change the files under it
                    .environment(\.restoreFiles, chat.isBusy(conversationID) ? nil : rounds.last { $0.role == .assistant }.map { m in
                        RestoreFiles { [store] change in try await store.restore(change, message: m.id, in: c.id) }
                    })
            }
        }
        .id(item.id)
        .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
        if let last = summarized, item.contains(last), let summary = c.summary { SummaryDivider(summary: summary) }
    }

    /// Where the plain stack at the end begins: the last 6 items (three questions with their answers) are always drawn.
    nonisolated static func liveTail(_ count: Int) -> Int { max(0, count - 6) }

    private static func scrollSoon(_ proxy: ScrollViewProxy) {
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }

    /// The last visible message that the summary replaces (the divider goes under it).
    private func lastShownSummarized(_ c: Conversation) -> UUID? {
        guard let upTo = c.summaryUpTo, let i = c.messages.firstIndex(where: { $0.id == upTo }) else { return nil }
        return c.messages[...i].last { !$0.isHidden }?.id
    }
}

/// The approval card, which leaves Return and Escape alone while the user types.
private struct WatchedApproval: View {
    let approval: ChatClient.Approval
    @ObservedObject var draft: ChatDraft
    var body: some View { ApprovalCard(approval: approval, typing: !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
}

/// Whether the view follows the end. It let go of a user who scrolled up only to be pulled down again at the next word.
private struct FollowsEnd: ViewModifier {
    @Binding var following: Bool
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled, #available(macOS 15.0, *) {
            content.onScrollGeometryChange(for: ChatView.ScrollPlace.self) { g in
                ChatView.ScrollPlace(top: g.visibleRect.minY, bottom: g.visibleRect.maxY, height: g.contentSize.height)
            } action: { old, new in
                let next = ChatView.follows(following, from: old, to: new)
                if next != following { withAnimation(.easeOut(duration: 0.15)) { following = next } }
            }
        } else {
            content
        }
    }
}

extension ChatView {
    struct ScrollPlace: Equatable { var top: CGFloat, bottom: CGFloat, height: CGFloat }

    /// Near the end it follows; moving up in a text that did not change is the user, and it lets go. A text that grows,
    /// however fast, only moves the end further away and is no reason to stop.
    nonisolated static func follows(_ now: Bool, from old: ScrollPlace, to new: ScrollPlace) -> Bool {
        if new.height - new.bottom < 40 { return true }
        if new.top < old.top - 0.5, abs(new.height - old.height) < 0.5, abs((new.bottom - new.top) - (old.bottom - old.top)) < 0.5 { return false }
        return now
    }
}

/// The banners that follow the live metrics, in a view of their own. The metrics change every 2 s, every 0.5 s while
/// the model works (and the engine with each line of its log); when ChatView watched them itself, it drew the whole
/// conversation anew at each change, and in a long conversation the list then estimated the heights of the messages
/// out of view again: its end moved up 10-20 points, and came back at the next change of the answer. While the model
/// writes that is hidden; while it reads a long conversation, the chat jumped up and down (the owner, with Qwen4 on
/// Splash and 200,000 tokens, 2026-12-20).
private struct MetricBanners: View {
    @EnvironmentObject var engine: EngineController
    @EnvironmentObject var metrics: LiveMetrics
    @EnvironmentObject var chat: ChatClient

    var body: some View {
        if engine.state.isRunning && metrics.engineBusy && !chat.busy { OtherRequestBanner() }
        if engine.state.isRunning, let slow = metrics.slowdown { SlowdownBanner(slowdown: slow) { metrics.closeSlowdown() } }
    }
}

/// The engine answers one request at a time: a request from elsewhere (the API, a test) makes a new message wait.
private struct OtherRequestBanner: View {
    var body: some View {
        Label(L("De engine werkt aan een ander verzoek (bijvoorbeeld via de API). Een nieuw bericht wacht tot dat klaar is."),
              systemImage: "hourglass")
            .font(.callout).foregroundStyle(Theme.amber)
            .padding(.horizontal, 20).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.amber.opacity(0.08))
    }
}

/// Splash did not run the model: the own engine took it over, and this says why until it is closed.
private struct SplashNoteBanner: View {
    let note: String
    let close: () -> Void
    var body: some View {
        HStack(alignment: .top) {
            Label(note, systemImage: "bolt.slash").lineLimit(3).textSelection(.enabled)
            Spacer()
            Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.plain).help(L("Sluiten"))
        }
        .font(.callout).foregroundStyle(Theme.amber)
        .padding(.horizontal, 20).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.amber.opacity(0.08))
    }
}

/// Something outside the app slows the model down: another program on the GPU, the battery, a weak charger.
private struct SlowdownBanner: View {
    let slowdown: Slowdown
    let close: () -> Void
    var body: some View {
        HStack(alignment: .top) {
            Label(slowdown.text, systemImage: slowdown.symbol).lineLimit(4).textSelection(.enabled)
            Spacer()
            Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.plain).help(L("Sluiten"))
        }
        .font(.callout).foregroundStyle(Theme.amber)
        .padding(.horizontal, 20).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.amber.opacity(0.08))
    }
}

/// This conversation waits while the model writes for another one of ours (a task, another chat).
private struct GateBanner: View {
    @ObservedObject var gate: ModelGate
    @EnvironmentObject var store: ConversationStore
    let conversationID: Conversation.ID

    var body: some View {
        if gate.waiting.contains(conversationID), let other = gate.holder, other != conversationID {
            let title = store.conversations.first { $0.id == other }?.displayTitle ?? ""
            Label(other == ChatClient.startOwner ? L("Het model leest eerst zijn instructies. Daarna is dit gesprek aan de beurt.")
                  : L("Wacht op het model: het schrijft nu in '\(title)'. Daarna is dit gesprek aan de beurt."), systemImage: "hourglass")
                .font(.callout).foregroundStyle(Theme.amber)
                .padding(.horizontal, 20).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.amber.opacity(0.08))
        }
    }
}

/// Where a conversation was compacted: the messages above go to the model as a summary.
private struct SummaryDivider: View {
    let summary: String
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Rectangle().fill(Theme.amber.opacity(0.4)).frame(height: 1)
                Button { open.toggle() } label: {
                    Label(L("Hierboven samengevat om context vrij te maken"), systemImage: "rectangle.compress.vertical")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.plain).foregroundStyle(Theme.amber)
                Rectangle().fill(Theme.amber.opacity(0.4)).frame(height: 1)
            }
            if open {
                MarkdownText(text: summary).font(.callout)
                    .padding(12).background(Theme.glass, in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}

/// How full the model's context is for this conversation, with a button to compact it.
private struct ContextMeter: View {
    let conversationID: Conversation.ID
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: ConversationStore
    @EnvironmentObject var chat: ChatClient
    @EnvironmentObject var engine: EngineController
    @State private var open = false

    private static func short(_ n: Int) -> String { n >= 1_048_576 ? "\(n / 1_048_576)M" : n >= 1000 ? "\(n / 1024)K" : "\(n)" }

    var body: some View {
        let used = store.conversations.first { $0.id == conversationID }?.contextTokens ?? 0
        // the engine sets the limit when it starts; before that the plan's context, not the 64K the client begins with
        // (a 97K conversation showed red against 64K while the model would get 120K)
        let planned = engine.state == .stopped ? app.plan.map { $0.contextSize / max(1, app.studioSlots) } : nil
        let limit = max(planned ?? chat.contextLimit, 1)
        let share = min(Double(used) / Double(limit), 1)
        let color = share > 0.9 ? Color.red : share > ChatClient.compactAt * 0.85 ? Theme.amber : Theme.mint
        Button { open.toggle() } label: {
            HStack(spacing: 6) {
                if chat.compacting || chat.learning { ProgressView().controlSize(.mini) }
                Text(chat.compacting ? L("Samenvatten…") : chat.learning ? L("Noteert wat het geleerd heeft…") : "\(Self.short(used)) / \(Self.short(limit))")
                    .font(.caption.monospacedDigit().weight(.semibold)).lineLimit(1)
                Capsule().fill(.white.opacity(0.12)).frame(width: 46, height: 5)
                    .overlay(alignment: .leading) { Capsule().fill(color).frame(width: 46 * share, height: 5) }
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Theme.glass, in: Capsule())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("Context")).font(.headline)
                Text(L("\(used) van \(limit) tokens gebruikt in dit gesprek")).font(.callout)
                Text(L("Bij \(Int(ChatClient.compactAt * 100))% wordt het begin automatisch samengevat; de berichten blijven zichtbaar."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button(L("Nu samenvatten")) {
                    open = false
                    Task { await chat.compact(conversationID, store: store, baseURL: engine.baseURL) }
                }
                .disabled(chat.isBusy(conversationID) || chat.compacting || !engine.state.isRunning)
            }
            .padding(14).frame(width: 300)
        }
        .help(L("Context van het model in dit gesprek"))
    }
}

/// Opens a conversation at its last message and keeps the end in view as it grows. A scrollTo when the view appears
/// runs during the pane transition, while the lazy stack only has estimated heights, and lands in the middle of a long
/// conversation; the scroll anchor does not. A short conversation still starts at the top (macOS 15 and later).
private struct OpenAtEnd: ViewModifier {
    let enabled: Bool
    var following = true

    func body(content: Content) -> some View {
        if !enabled {
            content
        } else if #available(macOS 15.0, *) {
            content.defaultScrollAnchor(.bottom, for: .initialOffset).defaultScrollAnchor(following ? .bottom : nil, for: .sizeChanges)
        } else {
            content.defaultScrollAnchor(.bottom)
        }
    }
}

/// Goes to the message that was clicked in the search results.
private struct GoToHit: ViewModifier {
    let proxy: ScrollViewProxy
    let conversation: Conversation
    @Binding var row: UUID?

    func body(content: Content) -> some View {
        content
            .onReceive(AppNavigator.shared.$message) { m in
                row = m?.conversation == conversation.id ? ChatItem.row(of: m?.message, in: conversation.messages) : nil
            }
            // the lazy stack aims with guessed heights: again when they are known, as at the end
            .task(id: row) {
                guard let target = row else { return }
                for wait in [100, 350, 450] {
                    try? await Task.sleep(for: .milliseconds(wait))
                    if Task.isCancelled { return }
                    proxy.scrollTo(target, anchor: .top)
                }
                row = nil
                AppNavigator.shared.message = nil
            }
    }
}

/// The chat went blank while the model worked, without the user doing anything: the scroll position had ended below the
/// messages (scrolling up showed them). The lazy stack guesses the heights of messages out of view, and a scroll or a
/// card that shrinks can leave the visible area past the end. When the view shows (almost) nothing, go to the end.
private struct BackFromPastTheEnd: ViewModifier {
    let proxy: ScrollViewProxy
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled, #available(macOS 15.0, *) {
            content.onScrollGeometryChange(for: Bool.self) { g in
                ChatView.isPastTheEnd(visibleTop: g.visibleRect.minY, visibleHeight: g.visibleRect.height, contentHeight: g.contentSize.height)
            } action: { _, past in
                guard past else { return }
                proxy.scrollTo("bottom", anchor: .bottom)
                // the first jump may still aim with guessed heights: once more when they are known
                Task {
                    try? await Task.sleep(for: .milliseconds(200))
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
        } else {
            content
        }
    }
}

extension ChatView {
    /// True when the visible area shows less than a fifth of itself of the messages (at most 120 points): it is past the
    /// end. A bounce at the end of a scroll stays far below that.
    nonisolated static func isPastTheEnd(visibleTop: CGFloat, visibleHeight: CGFloat, contentHeight: CGFloat) -> Bool {
        guard visibleHeight > 0, contentHeight > 0 else { return false }
        let shown = contentHeight - visibleTop
        return shown < min(120, visibleHeight / 5)
    }
}

/// This chat's folder, always visible: click to open it in the Finder.
private struct WorkspaceChip: View {
    let conversationID: Conversation.ID
    @EnvironmentObject var store: ConversationStore
    @EnvironmentObject var settings: Settings
    @AppStorage("filesPanel") private var showFiles = false

    var body: some View {
        if settings.workspaceTools, let folder = store.conversations.first(where: { $0.id == conversationID })?.workspace {
            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder)]) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "folder.fill").foregroundStyle(Theme.amber)
                    Text((folder as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                }
                .font(.callout)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Theme.glass, in: Capsule())
            }
            .buttonStyle(.plain)
            .help(L("Werkmap van dit gesprek: klik om hem in de Finder te openen"))
            Button { withAnimation(.easeOut(duration: 0.2)) { showFiles.toggle() } } label: {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.callout.weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(showFiles ? AnyShapeStyle(Theme.accent.opacity(0.35)) : AnyShapeStyle(Theme.glass), in: Capsule())
            }
            .buttonStyle(.plain)
            .help(showFiles ? L("Verberg de bestanden van de werkmap") : L("Toon de bestanden van de werkmap naast de chat"))
            .accessibilityLabel(L("Bestanden van de werkmap"))
        }
    }
}

/// Model chip and a live speed line while the model writes.
private struct LiveStrip: View {
    let conversationID: Conversation.ID
    @EnvironmentObject var app: AppState
    @EnvironmentObject var engine: EngineController
    @EnvironmentObject var metrics: LiveMetrics
    @EnvironmentObject var chat: ChatClient

    var body: some View {
        HStack(spacing: 12) {
            let m = engine.model ?? app.selectedModel
            HStack(spacing: 6) {
                // the dot says whether the model is loaded, like the status at the top
                Circle().fill(Theme.status(engine.state)).frame(width: 9, height: 9)
                Text(m?.name ?? L("Geen model")).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.tail)
            }
            .help(Theme.statusText(engine.state))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Theme.glass, in: Capsule())
            WorkspaceChip(conversationID: conversationID)
            Spacer(minLength: 0)
            ContextMeter(conversationID: conversationID).layoutPriority(2)
            if chat.busy || (metrics.current?.tokensPerSec ?? 0) > 0 {
                // One line, whatever the width: with the files beside the chat the line was too narrow for the graph,
                // the model's name went one letter per line, and the line grew and shrank with every speed it showed,
                // so the chat below it jumped. Now the graph goes first, then the speed, when there is no room.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { sparkline; speed }
                    speed
                    Color.clear.frame(width: 0, height: 0)
                }
                .layoutPriority(1)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 8)
        .animation(.easeInOut, value: chat.busy)
    }

    private var sparkline: some View {
        Sparkline(values: metrics.samples.suffix(60).map(\.tokensPerSec)).frame(width: 160, height: 22)
    }

    private var speed: some View {
        Text(String(format: "%.1f tok/s", metrics.current?.tokensPerSec ?? 0))
            .font(.system(.callout, design: .rounded).monospacedDigit().weight(.semibold))
            .foregroundStyle(Theme.cool)
            .lineLimit(1).fixedSize()
            .contentTransition(.numericText()).animation(.snappy, value: metrics.current?.tokensPerSec ?? 0)
    }
}

struct Sparkline: View {
    let values: [Double]

    var body: some View {
        GeometryReader { geo in
            let maxV = max(values.max() ?? 1, 1)
            let step = geo.size.width / CGFloat(max(values.count - 1, 1))
            let points = values.enumerated().map { i, v in CGPoint(x: CGFloat(i) * step, y: geo.size.height * (1 - CGFloat(v / maxV))) }
            ZStack {
                Path { p in
                    guard let first = points.first else { return }
                    p.move(to: CGPoint(x: first.x, y: geo.size.height))
                    points.forEach { p.addLine(to: $0) }
                    p.addLine(to: CGPoint(x: points.last!.x, y: geo.size.height))
                }
                .fill(LinearGradient(colors: [Theme.violet.opacity(0.45), .clear], startPoint: .top, endPoint: .bottom))
                Path { p in
                    guard let first = points.first else { return }
                    p.move(to: first)
                    points.dropFirst().forEach { p.addLine(to: $0) }
                }
                .stroke(Theme.brand, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .shadow(color: Theme.violet, radius: 3)
            }
        }
    }
}

private struct EmptyChat: View {
    let draft: ChatDraft
    @EnvironmentObject var app: AppState
    private let suggestions = [
        ("globe", L("Wat is het laatste nieuws over Apple Silicon?")),
        ("chevron.left.forwardslash.chevron.right", L("Schrijf een Swift-functie die priemgetallen zoekt")),
        ("brain", L("Leg uit hoe een mixture-of-experts model werkt")),
        ("photo", L("Sleep een afbeelding hierheen en vraag wat erop staat")),
    ]

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            BrandMark(size: 84, active: false)
            Text(app.selectedModel?.name ?? L("MacAIMagic"))
                .font(.system(size: 36, weight: .bold, design: .rounded))
                .foregroundStyle(Theme.brand)
            Text(L("Volledig lokaal op je Mac. Niets verlaat je computer, behalve zoekopdrachten als je web zoeken aanzet."))
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 480)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                ForEach(suggestions, id: \.1) { icon, text in
                    Button { draft.text = text } label: {
                        HStack(spacing: 10) {
                            Image(systemName: icon).foregroundStyle(Theme.cyan).frame(width: 20)
                            Text(text).multilineTextAlignment(.leading).foregroundStyle(.primary)
                            Spacer(minLength: 0)
                        }
                        .padding(14)
                        .background(Theme.glass, in: RoundedRectangle(cornerRadius: 14))
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: 640)
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct EngineBanner: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var images: ImageMaker
    @EnvironmentObject var engine: EngineController
    /// The second engine: the chat's model may run there already, as the fast model.
    @ObservedObject var fast: EngineController

    /// Only while the engine does not run: it is about what happens when you send.
    var body: some View {
        if !engine.state.isRunning { banner }
    }

    private var banner: some View {
        HStack {
            switch engine.state {
            case .starting(let s):
                LoadGauge(engine: engine, size: 34)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s).fontWeight(.medium)
                        if let left = engine.phaseRemaining(at: context.date) {
                            Text(L("nog ongeveer \(left) s")).foregroundStyle(.secondary)
                        } else {
                            // only a large model takes minutes; a small one is there in seconds
                            let gb = Int((app.selectedModel?.files.reduce(UInt64(0)) { $0 + $1.size } ?? 0) / 1_000_000_000)
                            if gb >= 50 { Text(L("Het eerste laden van \(gb) GB duurt enkele minuten.")).foregroundStyle(.secondary) }
                        }
                    }
                }
            case .stopping:
                LoadGauge(engine: engine, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Model ontladen…")).fontWeight(.medium)
                    Text(L("Het geheugen komt vrij zodra het model gestopt is.")).foregroundStyle(.secondary)
                }
            case .failed(let e):
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                Text(e).lineLimit(2)
                Spacer()
                Button(L("Opnieuw")) { app.startEngine() }.disabled(!app.canStart)
            default:
                Image(systemName: "power").foregroundStyle(.secondary)
                Text(images.busy ? L("Er wordt een afbeelding gemaakt; daarna kan het model weer starten.") : !app.canStart ? L("Het gekozen model staat er nog niet: kies of download er een bij Modellen.")
                     : app.chatModelOnFast.map { L("\($0.shortName) draait nu alleen als snel model, voor Documenten en Beeld. Start het om ermee te chatten; dan stopt het snelle exemplaar.") }
                     ?? L("Er is geen model gestart. Je vraag start het vanzelf, of klik op Start."))
                Spacer()
                Button(L("Start \(app.selectedModel?.shortName ?? L("model"))")) { app.startEngine() }.buttonStyle(MainButton()).disabled(!app.canStart)
            }
        }
        .font(.callout)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.glass, in: RoundedRectangle(cornerRadius: 12))
        // the input field's width and margins (Composer), so the two line up
        .frame(maxWidth: 860)
        .padding(.horizontal, 24).padding(.top, 4)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - message

/// The chat as rows: a question of the user, or one answer with all its rounds. An answer of a model that works is
/// many messages (a round of thinking, text and tool calls each, and the app's own "go on" and pictures in between);
/// shown as one, in the order it came, the user can read along instead of seeing parts jump away.
enum ChatItem: Identifiable {
    case question(ChatMessage)
    case answer([ChatMessage])

    var id: UUID {
        switch self {
        case .question(let m): return m.id
        case .answer(let rounds): return rounds[0].id
        }
    }

    func contains(_ id: UUID) -> Bool {
        switch self {
        case .question(let m): return m.id == id
        case .answer(let rounds): return rounds.contains { $0.id == id }
        }
    }

    /// The row a message is shown in; nil when it is not in this chat (or it is the title that was found).
    static func row(of message: UUID?, in messages: [ChatMessage]) -> UUID? {
        guard let message else { return nil }
        return group(messages.filter { !$0.isHidden }).first { $0.contains(message) }?.id
    }

    /// Visible messages in order: each question of the user starts a new row, everything after it is the answer.
    static func group(_ messages: [ChatMessage]) -> [ChatItem] {
        var items: [ChatItem] = []
        var rounds: [ChatMessage] = []
        for m in messages {
            if m.role == .user && m.automatic != true {
                if !rounds.isEmpty { items.append(.answer(rounds)); rounds = [] }
                items.append(.question(m))
            } else {
                rounds.append(m)
            }
        }
        if !rounds.isEmpty { items.append(.answer(rounds)) }
        return items
    }
}

/// A question of the user.
struct MessageRow: View {
    @State private var showAll = false
    let message: ChatMessage
    let streaming: Bool

    /// A very long text as its start and its end, cut at line ends; nil when it is short enough to show whole.
    /// The end starts at a multiple of `step` characters: while the model writes, that start stays put for `step`
    /// characters. When it moved with every character, a line left the top of the end each time one came at the bottom,
    /// and the answer grew and shrank a line several times a second, which made the chat jump.
    nonisolated static func folded(_ text: String, above: Int = 12_000, keep: Int = 4000, step: Int = 1000) -> (head: String, hidden: Int, tail: String)? {
        guard text.count > above else { return nil }
        var head = String(text.prefix(keep))
        if let nl = head.lastIndex(of: "\n") { head = String(head[..<nl]) }
        let start = (text.count - keep + step - 1) / step * step
        var tail = String(text.suffix(text.count - start))
        if let nl = tail.firstIndex(of: "\n") { tail = String(tail[tail.index(after: nl)...]) }
        return (head, text.count - head.count - tail.count, tail)
    }

    var body: some View {
        HStack {
            Spacer(minLength: 80)
            VStack(alignment: .trailing, spacing: 8) {
                if !message.attachments.isEmpty {
                    HStack {
                        ForEach(message.attachments) { a in
                            if let img = Thumbnail.of(a) {
                                Image(nsImage: img).resizable().scaledToFill()
                                    .frame(width: 140, height: 140).clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                        }
                    }
                }
                if !message.text.isEmpty {
                    // a long paste is folded like a long answer: a view that tall made the chat go blank
                    let folded = showAll ? nil : Self.folded(message.text)
                    if let folded {
                        Button(L("… \(folded.hidden.formatted()) tekens verborgen · Toon alles")) { showAll = true }
                            .buttonStyle(.link).font(.callout)
                    }
                    Text(folded.map { $0.head + "\n\n…\n\n" + $0.tail } ?? message.text).textSelection(.enabled).foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.vertical, 11)
                        .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 18))
                        .overlay(RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.15)))
                        .shadow(color: Theme.violet.opacity(0.35), radius: 12, y: 4)
                }
            }
        }
    }
}

/// One piece of an answer, in the order it came.
enum AnswerPart: Identifiable {
    case thought(id: String, text: String, live: Bool)
    case step(ToolActivity)
    case text(id: String, text: String)
    case looked(id: String, attachments: [Attachment])
    case resumed(id: String)
    case error(id: String, text: String)

    var id: String {
        switch self {
        case .thought(let id, _, _), .text(let id, _), .looked(let id, _), .resumed(let id), .error(let id, _): return id
        case .step(let a): return a.id.uuidString
        }
    }

    /// A text that stays as it is when the model goes on to the next one: folding a few lines away only made the chat jump.
    var isShortText: Bool {
        guard case .text(_, let text) = self, text.utf8.count <= 1000 else { return false }
        return text.utf8.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 } <= 12
    }

    var isStep: Bool { if case .step = self { return true } else { return false } }

    nonisolated static let maxPictures = 8

    /// The pictures among these parts, in order: what the steps made and what the model looked at, each file once (its
    /// newest copy, so a screenshot made again shows how it looks now).
    static func pictures(_ parts: [AnswerPart]) -> [Attachment] {
        var out: [Attachment] = []
        for p in parts {
            let found: [Attachment]
            switch p {
            case .step(let a): found = a.images ?? []
            case .looked(_, let attachments): found = attachments
            default: found = []
            }
            for a in found {
                out.removeAll { $0.filename == a.filename }
                out.append(a)
            }
        }
        return out
    }

    /// A finished answer: what folds away, and what stays in view. The last text stays in view with what came after
    /// it: the steps after the answer, such as "MACAIMAGIC.md bijgewerkt" from learning, folded the answer itself
    /// away in 1.14.10 (only "Gedachtegang en 28 stappen" was left).
    static func split(_ parts: [AnswerPart]) -> (work: [AnswerPart], tail: [AnswerPart]) {
        let isText: (AnswerPart) -> Bool = { if case .text = $0 { return true }; return false }
        let isThought: (AnswerPart) -> Bool = { if case .thought = $0 { return true }; return false }
        // a text the model wrote before more work is no answer: then only a step or two may follow it
        if let t = parts.lastIndex(where: isText), !parts[(t + 1)...].contains(where: isThought), parts.count - t - 1 <= 2 {
            return (Array(parts[..<t]), Array(parts[t...]))
        }
        let start = parts.lastIndex { if case .text = $0 { return false }; if case .error = $0 { return false }; return true }
            .map { $0 + 1 } ?? 0
        return (Array(parts[..<start]), Array(parts[start...]))
    }

    /// The parts of the rounds; the last round's thinking is live while the model has not started its text.
    static func of(_ rounds: [ChatMessage], streaming: Bool) -> [AnswerPart] {
        var parts: [AnswerPart] = []
        for (n, m) in rounds.enumerated() {
            let key = m.id.uuidString
            if m.role == .user {
                parts.append(m.attachments.isEmpty ? .resumed(id: key) : .looked(id: key, attachments: m.attachments))
                continue
            }
            if !m.reasoning.isEmpty {
                parts.append(.thought(id: key + "r", text: m.reasoning, live: streaming && n == rounds.count - 1 && m.text.isEmpty))
            }
            // the text of a round comes before its tool calls: the model writes it, then asks for the tools
            if !m.text.isEmpty { parts.append(.text(id: key + "t", text: m.text)) }
            parts += m.activities.map { .step($0) }
            if let e = m.error { parts.append(.error(id: key + "e", text: e)) }
        }
        return parts
    }
}

/// One answer of the model: thinking, text and steps of all its rounds in one card, in the order they came. While
/// the model works you see the latest parts as they come; when it is done the work folds into one line above the
/// answer, since the chat is about the answer.
struct AnswerView: View {
    let rounds: [ChatMessage]
    let streaming: Bool
    @State private var showWork = false
    @State private var showEarlier = false
    /// While working, at most this many of the latest parts.
    private static let live = 14

    private var last: ChatMessage? { rounds.last { $0.role == .assistant } }

    var body: some View {
        let parts = AnswerPart.of(rounds, streaming: streaming)
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                PulseRing(active: streaming).frame(width: 30, height: 30)
                BrandMark(size: 30, active: streaming)
            }
            SteadyHeight(active: streaming) { VStack(alignment: .leading, spacing: 10) {
                if streaming {
                    let hidden = showEarlier ? 0 : parts.count - Self.live
                    if hidden > 0 {
                        Button { showEarlier = true } label: {
                            Label((hidden == 1 ? L("1 eerdere stap") : L("\(hidden) eerdere stappen")), systemImage: "list.bullet").font(.callout).foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                    // only the newest text in full: a card of earlier texts of code grew past 8,000 points, more than
                    // macOS draws in one view, and shrank by thousands when one left the window: the chat went blank
                    let newest = parts.last { if case .text = $0 { return true }; return false }?.id
                    ForEach(Array(parts.suffix(hidden > 0 ? Self.live : parts.count))) { part in
                        PartView(part: part, compact: part.id != newest && !part.isShortText)
                    }
                    working
                } else {
                    finished(parts)
                    let steps = rounds.flatMap(\.activities)
                    let changes = steps.compactMap(\.change)
                    let without = steps.compactMap(\.noSnapshot)
                    if !changes.isEmpty || !without.isEmpty { ChangesCard(steps: changes, missing: without.first.map { (without.count, $0) }) }
                }
                if let m = last, !m.sources.isEmpty { SourceChips(sources: m.sources) }
                if let m = last, let tps = m.tokensPerSecond, !streaming {
                    HStack(spacing: 10) {
                        Text(String(format: "%.1f tok/s", tps))
                        if let p = m.promptTokensPerSecond { Text(String(format: "prompt %.0f tok/s", p)) }
                        Button { copy(m.text) } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.plain).help(L("Kopieer"))
                        if Settings.shared.featureVoice {
                            SpeakButton(message: m)
                        }
                    }
                    .font(.caption).foregroundStyle(.tertiary)
                }
            } }
            .padding(16)
            .background(Theme.glass.opacity(0.7), in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(streaming ? AnyShapeStyle(Theme.brand.opacity(0.6)) : AnyShapeStyle(.white.opacity(0.07))))
            Spacer(minLength: 0)
        }
    }

    /// What the model does right now, when the parts do not show it yet.
    @ViewBuilder private var working: some View {
        if let m = rounds.last, m.role == .assistant, m.error == nil {
            if let p = m.preparing {
                // the model writes a tool call (a file, a command): say what, so the chat does not look idle
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    // digits of one width: "Leest het gesprek… 61% (123.456 van 202.073 tokens)" keeps its width as it counts
                    Text(p).font(.callout.monospacedDigit()).foregroundStyle(.secondary).shimmer(true)
                }
            } else if m.text.isEmpty && m.reasoning.isEmpty && m.activities.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L("Bezig…")).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// A finished answer: its last text and error stay in view, all that came before folds into one line.
    @ViewBuilder private func finished(_ parts: [AnswerPart]) -> some View {
        let (work, tail) = AnswerPart.split(parts)
        if work.count == 1, case .thought = work[0] {
            PartView(part: work[0], compact: true)
        } else if work.count > 0 && work.count <= 3 && !work.contains(where: { if case .thought = $0 { return true }; return false }) {
            ForEach(work) { part in PartView(part: part, compact: true) }
        } else if !work.isEmpty {
            let steps = work.filter(\.isStep).count
            DisclosureGroup(isExpanded: $showWork) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(work) { part in PartView(part: part, compact: true) }
                }
                .padding(.top, 6)
            } label: {
                Label(steps == 0 ? L("Gedachtegang") : steps == 1 ? L("Gedachtegang en 1 stap") : L("Gedachtegang en \(steps) stappen"),
                      systemImage: steps == 0 ? "brain" : "list.bullet")
                    .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            // what the model saw on the way (emulator screenshots) stays in view while the steps are folded
            let pictures = AnswerPart.pictures(work)
            if !showWork && !pictures.isEmpty { Thumbnails(images: Array(pictures.suffix(AnswerPart.maxPictures))) }
        }
        ForEach(tail) { part in PartView(part: part) }
    }
}

/// Small pictures in a row (screenshots a step made); a click shows one larger.
struct Thumbnails: View {
    let images: [Attachment]
    @State private var shown: Attachment.ID?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(images) { a in
                    if let img = Thumbnail.of(a) {
                        Button { shown = a.id } label: {
                            Image(nsImage: img).resizable().interpolation(.none).scaledToFit()
                                .frame(maxWidth: 190, maxHeight: 135)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.white.opacity(0.12)))
                        }
                        .buttonStyle(.plain)
                        .help(a.filename)
                        .popover(isPresented: Binding(get: { shown == a.id }, set: { if !$0 { shown = nil } })) {
                            VStack(alignment: .leading, spacing: 6) {
                                Image(nsImage: img).resizable().interpolation(.none).scaledToFit().frame(width: 540)
                                Text(a.filename).font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(10)
                        }
                    }
                }
            }
        }
        .frame(height: 135)
    }
}

/// One part of an answer. `compact`: a text shows its first lines only (an earlier text while the model works, and the
/// texts in the folded work), until the user asks for all of it.
struct PartView: View {
    let part: AnswerPart
    var compact = false
    @State private var open = false
    @State private var showAll = false

    var body: some View {
        switch part {
        case .thought(_, let text, let live):
            DisclosureGroup(isExpanded: $open) {
                Text(text.count > 12_000 ? "…\n" + String(text.suffix(8000)) : text)
                    .font(.callout).foregroundStyle(.secondary)
                    .textSelection(.enabled).padding(.top, 4)
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 2) }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Label(live ? L("Denkt na…") : L("Gedachte"), systemImage: "brain").font(.callout.weight(.medium))
                        .foregroundStyle(live ? AnyShapeStyle(Theme.brand) : AnyShapeStyle(.secondary))
                        .shimmer(live)
                    if !open {
                        // what it thinks now, or what it thought: the gist without opening it
                        Group {
                            if live { LiveThought(text: text) } else { Text(Self.gist(text)).lineLimit(1).truncationMode(.tail) }
                        }
                        .font(.caption).foregroundStyle(.tertiary)
                    }
                }
            }
        case .step(let a):
            ActivityRow(activity: a)
        case .text(_, let text):
            if compact, !showAll, let p = Self.preview(text) {
                Text(p.shown).font(.callout).foregroundStyle(.secondary).lineLimit(Self.previewLines).truncationMode(.tail)
                Button(L("… \(p.hidden.formatted()) tekens verborgen · Toon alles")) { showAll = true }
                    .buttonStyle(.link).font(.caption)
            } else if !showAll, let f = MessageRow.folded(text) {
                // a monologue of 100,000 characters is one view taller than macOS draws: the chat went blank
                MarkdownText(text: f.head)
                Button(L("… \(f.hidden.formatted()) tekens verborgen · Toon alles")) { showAll = true }
                    .buttonStyle(.link).font(.callout)
                MarkdownText(text: f.tail)
            } else {
                MarkdownText(text: text)
            }
        case .looked(_, let attachments):
            // a picture the model asked to look at (view_image): small, so the user sees what it saw
            HStack(spacing: 8) {
                ForEach(attachments) { a in
                    if let img = Thumbnail.of(a) {
                        Image(nsImage: img).resizable().interpolation(.none).scaledToFit()
                            .frame(maxWidth: 220, maxHeight: 160).clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                }
                Label(L("Het model bekijkt \(attachments.map(\.filename).joined(separator: ", "))"), systemImage: "eye")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .resumed:
            Label(L("Het model was nog niet klaar en gaat automatisch door"), systemImage: "arrow.triangle.2.circlepath")
                .font(.caption).foregroundStyle(.secondary)
        case .error(_, let text):
            Label(text, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout)
        }
    }

    /// Lines of thinking shown while the model thinks, and how long each may be (WinAIMagic's numbers).
    nonisolated static let gistLines = 4, gistWidth = 120
    nonisolated static let previewLines = 3

    /// The first lines of a text (without a code fence), and how many characters are not shown; nil when it is short.
    nonisolated static func preview(_ text: String) -> (shown: String, hidden: Int)? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.hasPrefix("```") && !$0.isEmpty }
        let shown = lines.prefix(previewLines).map { String($0.prefix(gistWidth)) }.joined(separator: "\n")
        let hidden = text.count - shown.count
        return hidden > 200 ? (shown, hidden) : nil
    }

    /// A finished thought without opening it: its start as one line. (While the model thinks: `LiveThought`.)
    nonisolated static func gist(_ text: String) -> String {
        let lines = text.prefix(2000).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return String(lines.joined(separator: " ").prefix(200))
    }
}

struct SourceChips: View {
    let sources: [Source]
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(sources.prefix(10)) { s in
                    if let url = URL(string: s.url) {
                        Link(destination: url) {
                            HStack(spacing: 4) {
                                Image(systemName: "globe")
                                Text(url.host?.replacingOccurrences(of: "www.", with: "") ?? s.title).lineLimit(1)
                            }
                            .font(.caption).padding(.horizontal, 8).padding(.vertical, 4)
                            .background(.quaternary, in: Capsule())
                        }
                        .help(s.title)
                    }
                }
            }
        }
    }
}

/// Markdown with code blocks: fenced blocks get a monospaced card with a copy button, the rest inline markdown.
struct MarkdownText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Self.blocks(text).enumerated()), id: \.offset) { _, b in
                switch b {
                case .code(let lang, let code):
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text(lang.isEmpty ? "code" : lang).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button { copy(code) } label: { Label(L("Kopieer"), systemImage: "doc.on.doc").font(.caption) }
                                .buttonStyle(.plain).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        Divider()
                        ScrollView(.horizontal) {
                            CodeText(code: code, language: lang).font(.system(.callout, design: .monospaced)).textSelection(.enabled).padding(10)
                        }
                    }
                    .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.accent.opacity(0.25)))
                case .heading(let level, let s):
                    Text(Self.inline(s)).font(level <= 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
                        .padding(.top, 4)
                case .text(let s):
                    Text(Self.inline(s)).textSelection(.enabled).lineSpacing(3)
                case .table(let header, let rows):
                    TableBlock(header: header, rows: rows)
                }
            }
        }
    }

    enum Block: Equatable { case text(String), code(String, String), heading(Int, String), table([String]?, [[String]]) }

    /// A Markdown table row: "| a | b |" → ["a", "b"]; nil for any other line.
    static func tableCells(_ line: String) -> [String]? {
        let s = line.trimmingCharacters(in: .whitespaces)
        guard s.count > 1, s.hasPrefix("|"), s.hasSuffix("|") else { return nil }
        return s.dropFirst().dropLast().components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// The line under the header: |---|:--:|
    static func isSeparator(_ cells: [String]) -> Bool {
        cells.allSatisfy { !$0.isEmpty && $0.allSatisfy { "-: ".contains($0) } } && cells.contains { $0.contains("-") }
    }

    /// Rows of a table: the header (the row above the separator, unless it is empty) and the body without empty rows.
    static func table(_ lines: [[String]]) -> Block {
        var header: [String]?
        var rows = lines
        if let sep = rows.firstIndex(where: isSeparator) {
            if sep == 1 { header = rows[0]; rows.removeFirst(2) } else { rows.remove(at: sep) }
        }
        if header?.allSatisfy(\.isEmpty) == true { header = nil }
        return .table(header, rows.filter { !$0.allSatisfy(\.isEmpty) })
    }

    static func blocks(_ s: String) -> [Block] {
        var out: [Block] = []
        var para: [String] = []
        var code: [String]? = nil
        var lang = ""
        var rows: [[String]] = []
        func flush() {
            if !para.isEmpty { out.append(.text(para.joined(separator: "\n"))); para = [] }
            if !rows.isEmpty { out.append(table(rows)); rows = [] }
        }
        for line in s.components(separatedBy: "\n") {
            if code == nil, let cells = tableCells(line) {
                if !para.isEmpty { out.append(.text(para.joined(separator: "\n"))); para = [] }
                rows.append(cells)
                continue
            }
            if !rows.isEmpty { out.append(table(rows)); rows = [] }
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if let c = code {
                    out.append(.code(lang, c.joined(separator: "\n"))); code = nil
                } else {
                    flush(); code = []
                    lang = line.trimmingCharacters(in: .whitespaces).dropFirst(3).trimmingCharacters(in: .whitespaces)
                }
            } else if code != nil {
                code!.append(line)
            } else if line.hasPrefix("#"), let sp = line.firstIndex(of: " "), line[..<sp].allSatisfy({ $0 == "#" }) {
                flush()
                out.append(.heading(line.distance(from: line.startIndex, to: sp), String(line[line.index(after: sp)...])))
            } else if line.trimmingCharacters(in: .whitespaces).isEmpty {
                flush()
            } else {
                // markdown bullets read better as real bullets
                var l = line
                if let at = l.firstIndex(where: { !$0.isWhitespace }), l[at] == "-" || l[at] == "*", l[l.index(after: at)...].first == " " {
                    l.replaceSubrange(at...at, with: "•")
                }
                para.append(l)
            }
        }
        if let c = code { out.append(.code(lang, c.joined(separator: "\n"))) }
        flush()
        return out
    }

    private final class Kept { let text: AttributedString; init(_ t: AttributedString) { text = t } }
    private static let kept: NSCache<NSString, Kept> = { let c = NSCache<NSString, Kept>(); c.countLimit = 3000; return c }()

    /// Kept: a growing answer is drawn ten times a second, and only its last paragraph is new.
    static func inline(_ s: String) -> AttributedString {
        if let hit = kept.object(forKey: s as NSString) { return hit.text }
        let made = parsed(s)
        kept.setObject(Kept(made), forKey: s as NSString)
        return made
    }

    private static func parsed(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
    }
}

/// A Markdown table as a grid: the header bold, a line under it, columns as wide as they need.
struct TableBlock: View {
    let header: [String]?
    let rows: [[String]]
    private var columns: Int { max(header?.count ?? 0, rows.map(\.count).max() ?? 0) }

    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                if let header {
                    GridRow { cells(header, bold: true) }
                    Divider().gridCellUnsizedAxes(.horizontal)
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow { cells(row, bold: false) }
                }
            }
            .padding(10)
        }
        .background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.accent.opacity(0.18)))
        .textSelection(.enabled)
    }

    @ViewBuilder private func cells(_ row: [String], bold: Bool) -> some View {
        ForEach(0..<columns, id: \.self) { i in
            Text(MarkdownText.inline(i < row.count ? row[i] : "")).fontWeight(bold ? .semibold : nil)
        }
    }
}

/// Reads an answer aloud, or stops.
struct SpeakButton: View {
    let message: ChatMessage
    @ObservedObject private var voice = Voice.shared
    var body: some View {
        Button { voice.speak(message.text, id: message.id) } label: {
            Image(systemName: voice.speaking == message.id ? "speaker.slash.fill" : "speaker.wave.2")
        }
        .buttonStyle(.plain)
        .help(voice.speaking == message.id ? L("Stop met voorlezen") : L("Lees voor"))
    }
}

func copy(_ s: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
}

/// One tool step; opens to show what the tool returned (command output, file listing, …).
struct ActivityRow: View {
    let activity: ToolActivity
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { if activity.output != nil { withAnimation(.snappy) { open.toggle() } } } label: {
                HStack(spacing: 6) {
                    if activity.denied == true { Image(systemName: "hand.raised.fill").foregroundStyle(Theme.amber) }
                    else if activity.done { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.mint) }
                    else { ProgressView().controlSize(.mini) }
                    Text(activity.label).font(.callout).foregroundStyle(.secondary).lineLimit(open ? nil : 1).multilineTextAlignment(.leading).help(activity.label)
                    if activity.output != nil {
                        Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(open ? 90 : 0))
                    }
                }
            }
            .buttonStyle(.plain)
            if let images = activity.images, !images.isEmpty { Thumbnails(images: images) }
            if open, let out = activity.output {
                ScrollView([.vertical, .horizontal]) {
                    Text(out).font(.caption.monospaced()).textSelection(.enabled).padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
                .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                if let change = activity.change {
                    ChangedFiles(change: change)
                    RestoreButton(changes: [change], title: change.restore == true ? L("Maak ongedaan") : L("Zet deze stap terug"))
                }
            }
        }
    }
}

/// "May the model write this file / run this command?"
private struct ApprovalCard: View {
    let approval: ChatClient.Approval
    /// The user types a message below the card.
    var typing = false
    @EnvironmentObject var chat: ChatClient
    @State private var contentHeight: CGFloat = 0

    private struct ContentHeight: PreferenceKey {
        static var defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
    }

    private var icon: String {
        if approval.call.name.hasPrefix("system_") { return approval.admin ? "lock.shield.fill" : "gearshape.2.fill" }
        if approval.call.name.contains("__") { return "puzzlepiece.extension.fill" }
        if let set = AgentTools.all.first(where: { $0.names.contains(approval.call.name) }) { return set.icon }
        return approval.call.name == "run_command" ? "terminal.fill" : "doc.badge.plus"
    }

    @ViewBuilder private var cardContent: some View {
        if approval.steps.isEmpty {
            Text(approval.detail).font(.callout.monospaced()).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(approval.steps.enumerated()), id: \.element.id) { i, step in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(i + 1). \(step.title)" + (step.admin ? "  🔑" : "")).font(.callout.bold())
                        if let current = step.current {
                            Text(L("Nu: \(current)")).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                        }
                        Text(step.command).font(.caption.monospaced()).textSelection(.enabled).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(Theme.amber)
                Text(approval.title).font(.system(.headline, design: .rounded))
                Spacer()
                if approval.admin {
                    Label(L("Beheerder"), systemImage: "key.fill").font(.caption.bold()).foregroundStyle(.orange)
                }
            }
            if !approval.warnings.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(approval.warnings, id: \.self) { w in
                        Label(w, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
            // as high as what it shows, and scrolling only from 160/240 points on
            ScrollView {
                cardContent.background(GeometryReader { g in
                    Color.clear.preference(key: ContentHeight.self, value: g.size.height)
                })
            }
            .frame(height: min(max(contentHeight, 24), approval.steps.isEmpty ? 160 : 240))
            .onPreferenceChange(ContentHeight.self) { contentHeight = $0 }
            .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            if approval.admin {
                Toggle(L("Maak eerst een lokale snapshot (Time Machine), zodat je altijd terug kunt"), isOn: $chat.snapshot)
                    .font(.callout)
                Text(L("Na Toestaan vraagt macOS om je wachtwoord. MacAIMagic en het model zien dat wachtwoord niet."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                // Return and Escape answer the card only while nothing is typed below it: a message typed while the
                // model waits (it goes with the next step) must not allow or refuse the step with its Return
                Button(L("Weigeren"), role: .cancel) { chat.answer(approval, allow: false) }
                    .keyboardShortcut(typing ? nil : KeyboardShortcut(.escape, modifiers: []))
                Spacer()
                if !approval.admin && !approval.everyTime {
                    Button(L("Altijd in dit gesprek")) { chat.answer(approval, allow: true, always: true) }
                }
                Button { chat.answer(approval, allow: true) } label: { Label(L("Toestaan"), systemImage: "checkmark") }
                    .buttonStyle(MainButton()).tint(approval.warnings.isEmpty ? Theme.amber : .red)
                    .keyboardShortcut(typing ? nil : KeyboardShortcut(.return, modifiers: []))
            }
        }
        .padding(14)
        .background(Theme.glass, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke((approval.warnings.isEmpty ? Theme.amber : Color.red).opacity(0.6), lineWidth: 1.5))
        .shadow(color: Theme.amber.opacity(0.25), radius: 14)
        .frame(maxWidth: 860)
        .padding(.horizontal, 24)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
