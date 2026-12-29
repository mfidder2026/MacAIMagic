import Foundation

struct Attachment: Codable, Identifiable, Hashable {
    var id = UUID()
    var filename: String
    /// JPEG, already scaled down for the vision tower.
    var jpeg: Data
}

struct ToolCall: Codable, Hashable {
    var id: String
    var name: String
    var arguments: String
}

struct Source: Codable, Hashable, Identifiable {
    var title: String
    var url: String
    var id: String { url }
}

/// One step of the agent loop that the user sees: "Zoeken: …", "Pagina lezen: …".
struct ToolActivity: Codable, Hashable, Identifiable {
    var id = UUID()
    var label: String
    var done: Bool
    /// What the tool returned (shortened), shown when the user opens the step.
    var output: String? = nil
    /// Small copies of the pictures the step made (an emulator screenshot), so the user can watch along.
    var images: [Attachment]? = nil
    var denied: Bool? = nil
    /// What the step changed in the work folder; it can be put back from the chat (FileSnapshots).
    var change: FileChange? = nil
    /// Why the step has no snapshot to put back.
    var noSnapshot: String? = nil
}

struct ChatMessage: Codable, Identifiable, Hashable {
    enum Role: String, Codable { case system, user, assistant, tool }

    var id = UUID()
    var role: Role
    var text: String
    var reasoning: String = ""
    var attachments: [Attachment] = []
    var toolCalls: [ToolCall] = []
    var toolCallId: String? = nil
    var activities: [ToolActivity] = []
    var sources: [Source] = []
    var tokensPerSecond: Double? = nil
    var promptTokensPerSecond: Double? = nil
    var error: String? = nil
    var date = Date()
    /// Sent by the app, not the user: the model stopped before its work was done and is told to go on.
    var automatic: Bool? = nil
    /// While the model writes a tool call: what it prepares ("Schrijft bestand demo.bas · 1.240 tekens").
    var preparing: String? = nil
    /// The answer stopped at its token limit: the model gets only its start and end back, not the whole monologue.
    var cutOff: Bool? = nil
    /// A long tool result far back in a full conversation: the model gets only its start and end back
    /// (`ChatClient.trimOldResults`), so the conversation fits again without a summary.
    var trimmed: Bool? = nil
    /// A picture the model looked at that an older version (up to 1.14.12) sent as a line of text: it stays text, so
    /// what the engine already read of the conversation does not change (`Conversation.keepLooksAsSent`).
    var lookAsText: Bool? = nil

    /// Assistant turns that only carry tool calls, and the tool results, are kept for the model but folded in the UI.
    var isHidden: Bool { role == .tool || role == .system || (role == .assistant && text.isEmpty && !toolCalls.isEmpty && activities.isEmpty) }
}

struct Conversation: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String = "Nieuw gesprek"
    var messages: [ChatMessage] = []
    /// The folder the model works in for this conversation (files and commands); nil = none.
    var workspace: String? = nil
    var updated = Date()
    /// Tokens the conversation took in the model's context at the last answer (prompt and answer).
    var contextTokens: Int? = nil
    /// Compacted: a summary of the messages up to and including `summaryUpTo`, sent instead of them.
    var summary: String? = nil
    var summaryUpTo: UUID? = nil
    /// Connectors whose tools the model loaded in this conversation (use_connector); they stay in its requests.
    var connectors: [String]? = nil
    /// The model's list of steps for a larger piece of work (task_list), shown above the composer.
    var steps: [WorkStep]? = nil
    /// The scheduled task this conversation is a run of (Taken), if any.
    var task: UUID? = nil
    /// Not in the sidebar: a heartbeat check that had nothing to report is removed, one that has stays under Taken.
    var hidden: Bool? = nil
    /// The Telegram account this conversation talks with (Instellingen → Telegram), if any.
    var telegram: Int64? = nil
    /// From the shared chat page (Instellingen → Delen): the browser that made it (a random id it keeps), so each
    /// colleague sees only their own conversations.
    var web: String? = nil
    /// The notes (MACAIMAGIC.md, general and per folder) as they were when this conversation began: its system prompt
    /// stays the same, so the engine reuses what it read (and a saved state still fits). "" is no file. A change counts for
    /// new conversations, and for this one after its summary.
    var notes: [String: String]? = nil
    /// Every picture the model looks at stays a picture. nil: a conversation of a version up to 1.14.12, which sent only
    /// the last 3 as pictures and the older ones as text.
    var looksKept: Bool? = true
    /// The model's earlier thinking goes back with each earlier answer (Qwen: its template keeps it, as the model was
    /// trained). nil: a conversation of a version up to 1.14.13, which sent empty thinking; it stays so, or the first
    /// question after the update would make the engine read the whole conversation again.
    var thinkingKept: Bool? = true
    /// The Studio: the role this conversation plays ("regisseur" for the director), and for an agent the director's
    /// conversation and the agent's name (programmeur-1).
    var studioRole: String? = nil
    var studioLead: UUID? = nil
    var studioAgent: String? = nil
    /// What the director let this agent write (patterns in the project folder); nil: its role's own list.
    var studioWrites: [String]? = nil
    /// An attempt (one of two or three at one step, StudioAttempts): its git branch; its worktree is `workspace`.
    var studioAttempt: String? = nil
    /// What became of an attempt: "chosen" (merged into the project) or "dropped".
    var studioOutcome: String? = nil
    /// The director said that the project is done; until the next question.
    var studioDone: Bool? = nil
    /// The project's fixed check (the director's conversation): a command the harness runs after each agent.
    var studioCheck: String? = nil

    /// A conversation of an older version keeps sending its older looks as text, as that version last did: otherwise
    /// the first question after the update would read the whole conversation again (Qwen3.6, 149K tokens: 11 minutes).
    /// New looks stay pictures.
    mutating func keepLooksAsSent() {
        guard looksKept == nil else { return }
        let looks = messages.indices.filter { messages[$0].automatic == true && !messages[$0].attachments.isEmpty }
        for i in looks.dropLast(3) { messages[i].lookAsText = true }
        looksKept = true
    }

    /// The title in the chosen language while it is still the default.
    var displayTitle: String { title == "Nieuw gesprek" ? L("Nieuw gesprek") : title }

    /// The messages that still go to the model (after the summary).
    var unsummarized: ArraySlice<ChatMessage> {
        guard let last = summaryUpTo, let i = messages.firstIndex(where: { $0.id == last }) else { return messages[...] }
        return messages[(i + 1)...]
    }
}

/// One step of the model's list: what, and how far (todo, doing, done).
struct WorkStep: Codable, Hashable {
    var title: String
    var status: String
    var isDone: Bool { status == "done" }
}

/// Conversations saved as one JSON file in Application Support.
@MainActor
final class ConversationStore: ObservableObject {
    @Published var conversations: [Conversation] = []
    @Published var selection: Conversation.ID?

    /// The file could not be read: it is kept as .bad and this says so to the user.
    @Published private(set) var loadProblem: String?

    /// Where the conversations are kept; the tests use a file of their own, so they never touch the user's.
    let file: URL
    /// The index for searching them, beside that file.
    let search: ConversationSearch

    init(file: URL = Paths.conversationsFile) {
        self.file = file
        search = ConversationSearch(file: file.deletingPathExtension().appendingPathExtension("search.sqlite"))
        if let data = try? Data(contentsOf: file) {
            if let list = try? JSONDecoder().decode([Conversation].self, from: data) {
                conversations = list.sorted { $0.updated > $1.updated }
                for i in conversations.indices { conversations[i].keepLooksAsSent() }
            } else {
                // the next save would overwrite it: what can still be rescued stays
                // (an earlier one stays: it may be the only copy)
                var bad = file.appendingPathExtension("bad"), n = 2
                while FileManager.default.fileExists(atPath: bad.path) { bad = file.appendingPathExtension("\(n).bad"); n += 1 }
                try? FileManager.default.moveItem(at: file, to: bad)
                loadProblem = L("De gesprekken konden niet worden gelezen. Het bestand is bewaard als \(bad.lastPathComponent).")
            }
        }
        if conversations.isEmpty { conversations = [Conversation()] }
        startInLastFolder()
        selection = conversations.first?.id
    }

    var current: Conversation? {
        get { conversations.first { $0.id == selection } }
    }

    func binding(_ id: Conversation.ID) -> Int? { conversations.firstIndex { $0.id == id } }

    /// A new chat starts in the folder chosen last; it can be changed per chat.
    private func startInLastFolder() {
        guard let first = conversations.first, first.messages.isEmpty, first.workspace == nil,
              !Settings.shared.workspace.isEmpty else { return }
        conversations[0].workspace = Settings.shared.workspace
    }

    func newConversation() {
        if conversations.first?.messages.isEmpty != true { conversations.insert(Conversation(), at: 0) }
        startInLastFolder()
        selection = conversations.first?.id
    }

    /// The agents of a Studio's director.
    func team(of id: Conversation.ID) -> [Conversation.ID] { conversations.filter { $0.studioLead == id }.map(\.id) }

    /// With a director go its agents: they stand only under it, so they stayed behind where nobody could reach them.
    func delete(_ id: Conversation.ID) {
        let gone = [id] + team(of: id)
        conversations.removeAll { gone.contains($0.id) }
        for g in gone {
            SlotKeeper.forgetAll(g)
            ChatDraft.forget(g)
            Task { [search] in await search.remove(g) }
        }
        if conversations.isEmpty { conversations = [Conversation()] }
        startInLastFolder()
        if let s = selection, gone.contains(s) { selection = conversations.first?.id }
        save()
    }

    func update(_ id: Conversation.ID, _ change: (inout Conversation) -> Void) {
        guard let i = binding(id) else { return }
        change(&conversations[i])
        conversations[i].updated = Date()
    }

    /// The last save did not reach the disk (a full disk): the user hears it while the conversations are still here.
    @Published private(set) var saveProblem: String?
    private let disk = DispatchQueue(label: "conversations.save", qos: .utility)
    private let newest = Latest()

    /// Writes the conversations, away from the main thread: 12 MB took a tenth of a second there, every ten seconds
    /// of an answer. In order, and a save that a newer one has overtaken is left out.
    func save() {
        lastSaved = Date()
        let list = conversations, file = file, newest = newest, number = newest.next()
        disk.async { [weak self] in
            guard newest.isLast(number) else { return }
            var problem: String?
            do { try JSONEncoder().encode(list).write(to: file, options: .atomic) } catch { problem = error.localizedDescription }
            let failed = problem
            DispatchQueue.main.async { self?.saved(failed) }
        }
    }

    /// The same, and it is on disk when this returns (the app quits).
    func saveNow() {
        save()
        waitForDisk()
    }
    func waitForDisk() { disk.sync {} }

    private func saved(_ problem: String?) {
        let text = problem.map { L("De gesprekken konden niet worden bewaard: \($0)") }
        guard text != saveProblem else { return }
        saveProblem = text
        if let problem { AppLog.error("Gesprek", "not saved: \(problem)") }
    }

    private final class Latest: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func next() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
        func isLast(_ n: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return n == value }
    }

    private var lastSaved = Date.distantPast
    /// A long answer saves on the way at most this often (4 MB of conversations took 24 ms to write on the M3 Max).
    static var saveEvery: TimeInterval = 10

    /// What an answer did so far, while it goes on: an answer can run for hours, and the conversation was written only
    /// at its end (the Terminator intro: two hours of steps in memory only, lost if the app had been killed).
    func saveOnTheWay() {
        guard Date().timeIntervalSince(lastSaved) >= Self.saveEvery else { return }
        save()
    }
}
