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
