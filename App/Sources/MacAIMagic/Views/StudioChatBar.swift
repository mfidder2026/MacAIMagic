import SwiftUI

/// Above a Studio conversation: that this is not an ordinary chat, but the director or one of its agents, on which
/// model, in which project. The director's bar also shows its team; a click on an agent opens its conversation.
struct StudioChatBar: View {
    let conversation: Conversation
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: ConversationStore
    @EnvironmentObject var chat: ChatClient

    private var studio: StudioController { app.studio }
    private var isLead: Bool { conversation.studioLead == nil }
    private var lead: Conversation? {
        isLead ? conversation : store.conversations.first { $0.id == conversation.studioLead }
    }
    private var project: String {
        let folder = lead?.workspace ?? conversation.workspace ?? ""
        return folder.isEmpty ? "" : URL(fileURLWithPath: folder).lastPathComponent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                PaneIcon(symbol: StudioLook.symbol(conversation.studioRole), color: StudioLook.color(conversation.studioRole), size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(isLead ? L("Regisseur") : (conversation.studioAgent ?? studio.roleTitle(conversation.studioRole)))
                            .font(.callout.weight(.semibold))
                        if !isLead { Text(studio.roleTitle(conversation.studioRole)).font(.caption).foregroundStyle(.secondary) }
                        if conversation.studioAttempt != nil { Badge(text: L("poging"), color: Theme.pink) }
                        if conversation.studioOutcome == "chosen" { Badge(text: L("gekozen"), icon: "trophy.fill", color: Theme.mint) }
                        if conversation.studioOutcome == "dropped" { Badge(text: L("vervallen")) }
                    }
                    Text(L("Studio-project \(project)")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Badge(text: studio.modelName(of: conversation), icon: "cpu", color: StudioLook.color(conversation.studioRole))
                if !isLead, let lead {
                    Button { show(lead.id) } label: { Label(L("Regisseur"), systemImage: "megaphone") }
                        .controlSize(.small)
                        .help(L("Naar het gesprek van de regisseur"))
                }
                Button { AppNavigator.shared.pane = .studio } label: { Label(L("Studio"), systemImage: "person.3") }
                    .controlSize(.small)
                    .help(L("Het overzicht van het project: team, controles, lessen en rondes"))
            }
            StudioEnginesStrip(team: app.engine, second: studio.reviewEngine, secondModel: studio.reviewModel,
                               teamModel: app.selectedModel, busy: chat.isBusy(lead?.id ?? conversation.id))
            if isLead {
                let agents = studio.agents(of: conversation.id)
                if !agents.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(agents) { a in agentChip(a) }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(StudioLook.color(conversation.studioRole).opacity(0.07))
        .overlay(alignment: .bottom) { Divider() }
    }

    private func agentChip(_ a: Conversation) -> some View {
        Button { show(a.id) } label: {
            HStack(spacing: 5) {
                Image(systemName: StudioLook.symbol(a.studioRole)).font(.caption2).foregroundStyle(StudioLook.color(a.studioRole))
                Text(a.studioAgent ?? "").font(.caption)
                state(a)
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Capsule().fill(Color.primary.opacity(chat.isBusy(a.id) ? 0.10 : 0.05)))
            .opacity(a.studioOutcome == "dropped" ? 0.5 : 1)
        }
        .buttonStyle(.plain)
        .help(L("\(a.studioAgent ?? "") op \(studio.modelName(of: a)): open het gesprek"))
    }

    @ViewBuilder private func state(_ a: Conversation) -> some View {
        if chat.approvals[a.id] != nil {
            Circle().fill(Theme.amber).frame(width: 6, height: 6)
        } else if chat.isBusy(a.id) {
            ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 10, height: 10)
        } else if a.messages.last?.error != nil {
            Circle().fill(.red).frame(width: 6, height: 6)
        } else {
            Circle().fill(Theme.mint.opacity(0.8)).frame(width: 6, height: 6)
        }
    }

    private func show(_ id: Conversation.ID) {
        store.selection = id
        AppNavigator.shared.pane = .chat(id)
    }
}

/// While the Studio's engines load: which model, how far, and that the team waits for it. The team's model loads first
/// and the second model after it; without this the Studio looked idle for minutes while the second one loaded.
struct StudioEnginesStrip: View {
    @ObservedObject var team: EngineController
    @ObservedObject var second: EngineController
    /// The second model when one is chosen: it loads after the team's.
    let secondModel: ModelInfo?
    let teamModel: ModelInfo?
    /// A project is working: the second model is wanted now, also once the team's model is there.
    var busy = false

    var body: some View {
        let rows = rowsNow
        if !rows.isEmpty {
            TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(rows, id: \.label) { r in row(r, now: ctx.date) }
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.amber.opacity(0.08)))
            }
        }
    }

    private struct Row { let label: String; let engine: EngineController?; let note: String }

    private var rowsNow: [Row] {
        var rows: [Row] = []
        let teamLoading: Bool = { if case .starting = team.state { return true }; return false }()
        if teamLoading {
            rows.append(Row(label: L("Teammodel \(teamModel?.name ?? "") laden"), engine: team, note: phase(team)))
        }
        if let secondModel {
            switch second.state {
            case .starting:
                rows.append(Row(label: L("Tweede model \(secondModel.name) laden"), engine: second, note: phase(second)))
            case .running where second.model?.id == secondModel.id:
                break
            default:
                // after the team's model: say that it comes, so a still Studio is not mistaken for a stuck one
                if teamLoading || busy { rows.append(Row(label: L("Tweede model \(secondModel.name) laden"), engine: nil, note: teamLoading ? L("na het teammodel") : L("start zo"))) }
            }
        }
        return rows
    }

    private func phase(_ e: EngineController) -> String {
        if case .starting(let what) = e.state { return what }
        return ""
    }

    private func row(_ r: Row, now: Date) -> some View {
        HStack(spacing: 8) {
            if let e = r.engine {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(r.label).font(.caption.weight(.medium))
                        Spacer()
                        Text(remaining(e, now: now)).font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                    }
                    ProgressView(value: e.phaseFraction(at: now)).tint(Theme.amber)
                    if !r.note.isEmpty { Text(r.note).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                }
            } else {
                Image(systemName: "hourglass").foregroundStyle(.secondary).frame(width: 16)
                Text(r.label).font(.caption.weight(.medium))
                Text(r.note).font(.caption2).foregroundStyle(.secondary)
                Spacer()
            }
        }
    }

    private func remaining(_ e: EngineController, now: Date) -> String {
        let pct = Int((e.phaseFraction(at: now) * 100).rounded())
        if let left = e.phaseRemaining(at: now), left >= 1 { return L("\(pct)% · nog ongeveer \(left) s") }
        return "\(pct)%"
    }
}
