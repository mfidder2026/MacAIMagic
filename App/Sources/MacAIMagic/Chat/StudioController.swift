import Foundation

/// The Studio: a director (a conversation of its own) hands parts of a project to agents (conversations too) that work
/// at the same time in the same project folder. The team agents share the chat model on the app's own engine, which then
/// writes several answers at once; the design and the review go to a second model on an engine of its own, which makes
/// other mistakes than the team. Measured on the M4 Max (RESEARCH section 39): four agents on one Qwen4 write 146-162
/// tok/s together, two copies of Qwen4 add nothing, and two different models side by side lose about 20% each.
@MainActor
final class StudioController: ObservableObject, StudioHandling {
    /// Why the Studio could not start or the second model did not run.
    @Published var problem: String?
    /// The roles, read from their folder when a project starts.
    @Published private(set) var roles: [StudioRole]
    private let rolesFolder: URL

    /// The second engine, for the review model: on the port after the Documents' fast engine.
    let reviewEngine: EngineController
    /// Answers the review engine writes at once (the designer and the reviewer, rarely both).
    let reviewGate = ModelGate()
    private(set) var reviewContext = 65_536
    private unowned let app: AppState

    init(app: AppState, review: EngineController? = nil, rolesFolder: URL = Paths.studioRoles) {
        self.app = app
        self.rolesFolder = rolesFolder
        // the files are read (and the defaults written) when the Studio is opened or a project starts, not at launch
        roles = StudioDefaults.roles
        reviewEngine = review ?? EngineController(port: Settings.shared.port + 2,
                                                  logFile: Paths.appSupport.appendingPathComponent("engine-studio.log"))
        reviewGate.capacity = 2
        roles = withChoices(roles)
    }

    // MARK: - settings of a project

    /// The model of the second engine for the design and the review ("" = the team's own model for every role).
    var reviewModelID: String {
        get { UserDefaults.standard.string(forKey: "studioReviewModel") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "studioReviewModel"); objectWillChange.send() }
    }
    /// Answers the team's engine writes at once: the director and the team agents.
    var slots: Int {
        get { max(2, min(6, UserDefaults.standard.object(forKey: "studioSlots") as? Int ?? 4)) }
        set { UserDefaults.standard.set(newValue, forKey: "studioSlots"); objectWillChange.send() }
    }
    /// The agents write and run commands in the project folder without a card (the folder's rights still count).
    var autonomous: Bool {
        get { UserDefaults.standard.object(forKey: "studioAutonomous") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "studioAutonomous"); objectWillChange.send() }
    }

    /// The model the user chose per role in the Studio: "team" or "review", over what the role's file says.
    var roleModels: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "studioRoleModels") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "studioRoleModels") }
    }

    /// Puts a role on the team's model ("team") or the second model ("review").
    func setModel(_ model: String, for roleID: String) {
        var choices = roleModels
        choices[roleID] = model
        roleModels = choices
        roles = withChoices(roles)
    }

    private func withChoices(_ list: [StudioRole]) -> [StudioRole] {
        let choices = roleModels
        // the director always runs on the team's engine: it keeps the agents' slots in view
        return list.map { r in
            var r = r
            if r.id != StudioDefaults.lead, let m = choices[r.id], m == "team" || m == "review" { r.model = m }
            return r
        }
    }

    /// Reads the roles again (the user may have changed a file).
    func reloadRoles() { roles = withChoices(StudioRoles.load(folder: rolesFolder)) }

    var reviewModel: ModelInfo? {
        guard !reviewModelID.isEmpty, reviewModelID != app.selectedModelID else { return nil }
        return app.models.catalog.model(reviewModelID).flatMap { app.models.status($0.id).isComplete ? $0 : nil }
    }

    /// The downloaded models that can be the second one: not the team's, and small enough to fit beside it.
    var reviewChoices: [ModelInfo] {
        let team = app.selectedModel
        let teamMemory = team.map { $0.memory ?? $0.totalSize } ?? 0
        let room = app.system.physicalMemory > teamMemory ? app.system.physicalMemory - teamMemory : 0
        return app.models.catalog.models.filter { m in
            m.id != team?.id && app.models.status(m.id).isComplete
                && (m.memory ?? m.totalSize) + MemoryPlanner.minimumOverhead + MemoryPlanner.osHeadroom <= room
        }
    }

    // MARK: - projects

    /// The directors' conversations, newest first.
    var projects: [Conversation] { app.store.conversations.filter { $0.studioRole == StudioDefaults.lead && $0.studioLead == nil } }

    func agents(of lead: Conversation.ID) -> [Conversation] {
        app.store.conversations.filter { $0.studioLead == lead }.sorted { $0.title < $1.title }
    }

    /// A project: the director's conversation in `folder`, with the brief as its first question. The team's engine
    /// starts (again) with a slot per agent, and the second model on its own engine.
    func start(folder: URL, brief: String) async {
        problem = nil
        roles = withChoices(StudioRoles.load(folder: rolesFolder))
        guard let leadRole = roles.first(where: { $0.id == StudioDefaults.lead }) else { return }
        do {
            try await prepareEngines()
        } catch {
            problem = error.localizedDescription
            return
        }
        var c = Conversation()
        c.title = L("Studio: \(folder.lastPathComponent)")
        c.workspace = folder.path
        c.studioRole = leadRole.id
        app.store.conversations.insert(c, at: 0)
        app.store.selection = c.id
        if autonomous { app.chat.trust(c.id) }
        app.chat.send(text: brief, attachments: [], in: c.id, store: app.store, baseURL: app.engine.baseURL,
                      studio: leadRun(leadRole, lead: c.id))
    }

    /// Goes on with a project after a stop or a restart of the app: the director reads where it was.
    func resume(_ lead: Conversation.ID, text: String = L("Ga door waar je was. Kijk eerst met wait_for_agents of list_dir wat er al klaar is.")) async {
        roles = withChoices(StudioRoles.load(folder: rolesFolder))
        guard let leadRole = roles.first(where: { $0.id == StudioDefaults.lead }), !app.chat.isBusy(lead) else { return }
        do { try await prepareEngines() } catch { problem = error.localizedDescription; return }
        if autonomous { app.chat.trust(lead) }
        app.chat.send(text: text, attachments: [], in: lead, store: app.store, baseURL: app.engine.baseURL,
                      studio: leadRun(leadRole, lead: lead))
    }

    func stopAll(_ lead: Conversation.ID) {
        app.chat.stop(lead)
        for c in agents(of: lead) { app.chat.stop(c.id) }
    }

    /// Back to one answer at a time once no project works any more (at the engine's next start).
    func finished() {
        guard !projects.contains(where: { app.chat.isBusy($0.id) }) else { return }
        app.studioSlots = 1
    }

    private func leadRun(_ role: StudioRole, lead: Conversation.ID) -> StudioRun {
        StudioRun(role: role, lead: lead, isLead: true, team: roles.filter { $0.id != StudioDefaults.lead },
                  models: (app.selectedModel?.name ?? "", reviewModel?.name))
    }

    /// The team's engine with a slot per agent, and the review model on the second engine.
    private func prepareEngines() async throws {
        guard app.selectedModel != nil, app.canStart else { throw StudioError(L("Download eerst een model onder Modellen.")) }
        if app.studioSlots != slots || app.engine.parallel != slots || !(app.engine.state.isRunning || app.engine.state.isStarting) {
            app.studioSlots = slots
            if app.engine.state.isRunning || app.engine.state.isStarting { await app.engine.stopAndWait() }
            app.startEngine()
            await app.startBegun()
        }
        try await wait(app.engine)
        if let m = reviewModel { try await startReview(m) }
    }

    private func startReview(_ m: ModelInfo) async throws {
        if reviewEngine.state.isRunning, reviewEngine.model?.id == m.id { return }
        if reviewEngine.model?.id != m.id { await reviewEngine.stopAndWait() }
        if !reviewEngine.state.isStarting {
            let shards = app.models.shardURLs(m)
            let index = try GGUFIndex.load(shards: shards, sizes: m.files.map(\.size))
            // what is left beside the team's model
            let s = app.system
            let taken = app.plan?.resident ?? 0
            let rest = SystemInfo(chip: s.chip, physicalMemory: s.physicalMemory - min(taken, s.physicalMemory),
                                  performanceCores: s.performanceCores, gpuWorkingSet: s.effectiveGPULimit - min(taken, s.effectiveGPULimit),
                                  wiredLimitMB: 0, freeDisk: s.freeDisk)
            let context = min(index.contextLength > 0 ? index.contextLength : 65_536, 65_536) * reviewGate.capacity
            let plan = MemoryPlanner.plan(index: index, system: rest, contextSize: context, vision: false)
            guard plan.fitsInMemory else {
                throw StudioError(L("\(m.name) past niet meer naast \(app.selectedModel?.name ?? "het teammodel"). Kies onder Studio een kleiner tweede model, of geen."))
            }
            reviewContext = plan.contextSize / reviewGate.capacity
            reviewEngine.parallel = reviewGate.capacity
            reviewEngine.start(model: m, shards: shards, plan: plan, vision: nil, draft: app.models.draftURL(m))
        }
        try await wait(reviewEngine)
    }

    private func wait(_ engine: EngineController) async throws {
        let started = Date()
        while true {
            try Task.checkCancellation()
            switch engine.state {
            case .running: return
            case .failed(let why): throw StudioError(why)
            case .stopped, .stopping:
                if Date().timeIntervalSince(started) > 30 { throw StudioError(L("De engine is gestopt.")) }
                try await Task.sleep(for: .milliseconds(300))
            case .starting: try await Task.sleep(for: .milliseconds(300))
            }
            if Date().timeIntervalSince(started) > 1800 { throw StudioError(L("Het model startte niet binnen 30 minuten.")) }
        }
    }

    // MARK: - the director's tools

    func handle(_ call: ToolCall, lead: Conversation.ID) async -> String {
        let a = WorkspaceTools.args(call)
        switch call.name {
        case StudioTools.start:
            let files = (a["files"] as? [String]) ?? (a["files"] as? String).map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
            return await startAgent(role: a["role"] as? String ?? "", task: a["task"] as? String ?? "", name: a["agent"] as? String,
                                    files: files?.filter { !$0.isEmpty }, lead: lead)
        case StudioTools.wait:
            return await waitFor((a["agents"] as? [String]) ?? [], lead: lead)
        case StudioTools.stop:
            let name = a["agent"] as? String ?? ""
            guard let agent = agents(of: lead).first(where: { $0.studioAgent == name }) else { return "There is no agent called \(name)." }
            guard app.chat.isBusy(agent.id) else { return "\(name) is not working." }
            app.chat.stop(agent.id)
            return "\(name) is stopped. Its files stay as they are: look at git diff before the next agent continues."
        default:
            return "Unknown Studio tool \(call.name)."
        }
    }

    private func startAgent(role roleID: String, task: String, name: String?, files: [String]?, lead: Conversation.ID) async -> String {
        let id = roleID.lowercased().trimmingCharacters(in: .whitespaces)
        guard let leadConversation = app.store.conversations.first(where: { $0.id == lead }) else { return "The project is gone." }
        let existing = name.flatMap { n in agents(of: lead).first { $0.studioAgent == n } }
        guard let role = roles.first(where: { $0.id == (existing?.studioRole ?? id) }), role.id != StudioDefaults.lead else {
            return "There is no role \(roleID). Your team: " + roles.filter { $0.id != StudioDefaults.lead }.map(\.id).joined(separator: ", ")
        }
        guard !task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "Give the agent a task." }
        let conversation: Conversation.ID
        let agentName: String
        if let existing {
            if app.chat.isBusy(existing.id) { return "\(existing.studioAgent ?? "") is still working. Wait for it first (wait_for_agents)." }
            conversation = existing.id
            agentName = existing.studioAgent ?? role.id
            if let files, !files.isEmpty, let i = app.store.conversations.firstIndex(where: { $0.id == existing.id }) {
                app.store.conversations[i].studioWrites = files
            }
        } else {
            let n = agents(of: lead).filter { $0.studioRole == role.id }.count + 1
            agentName = "\(role.id)-\(n)"
            var c = Conversation()
            c.title = "\(URL(fileURLWithPath: leadConversation.workspace ?? "").lastPathComponent) · \(agentName)"
            c.workspace = leadConversation.workspace
            c.studioRole = role.id
            c.studioLead = lead
            c.studioAgent = agentName
            c.studioWrites = files.flatMap { $0.isEmpty ? nil : $0 }
            // after the director, so the director stays on top of the list
            let at = (app.store.conversations.firstIndex { $0.id == lead } ?? -1) + 1
            app.store.conversations.insert(c, at: at)
            conversation = c.id
        }
        if app.chat.isTrusted(lead) { app.chat.trust(conversation) }
        var engine: ChatClient.RunEngine?
        var base = app.engine.baseURL
        var model = app.selectedModel?.name ?? ""
        if role.onReviewModel, let m = reviewModel {
            do {
                try await startReview(m)
                engine = ChatClient.RunEngine(model: m, seesImages: false, contextLimit: reviewContext, gate: reviewGate)
                base = reviewEngine.baseURL
                model = m.name
            } catch {
                problem = error.localizedDescription
            }
        }
        var own = role
        if let writes = app.store.conversations.first(where: { $0.id == conversation })?.studioWrites { own.writes = writes }
        let run = StudioRun(role: own, lead: lead, isLead: false)
        app.chat.send(text: task, attachments: [], in: conversation, store: app.store, baseURL: base, engine: engine, studio: run)
        let may = own.writes.isEmpty ? "any file" : own.writes.joined(separator: ", ")
        return "\(agentName) (\(role.title), \(model)) started. It may write: \(may). If the task names a file outside that, start it again with files. It works on its own now; call wait_for_agents for its report."
    }

    /// How long wait_for_agents waits before the director hears how far the agents are.
    static var waitLimit: Duration = .seconds(20 * 60)

    private func progress(of busy: [Conversation]) -> String {
        "Still working after \(Int(Self.waitLimit.components.seconds / 60)) minutes:\n" + busy.map { c in
            let now = app.store.conversations.first { $0.id == c.id } ?? c
            let steps = now.messages.filter { $0.role == .assistant }.count
            let said = now.messages.last { $0.role == .assistant && !$0.text.isEmpty }?.text ?? ""
            let recent = now.messages.suffix(12).flatMap { $0.activities.map(\.label) }.suffix(5).joined(separator: "; ")
            return "## \(now.studioAgent ?? "") (\(steps) steps)\nLast said: \(String(said.suffix(600)))\nLast steps: \(recent)"
        }.joined(separator: "\n\n") + "\n\nCall wait_for_agents again to keep waiting, or stop_agent when an agent goes round in circles, and give the work to a new agent with a smaller task."
    }

    private func waitFor(_ names: [String], lead: Conversation.ID) async -> String {
        func targets() -> [Conversation] {
            let all = agents(of: lead)
            return names.isEmpty ? all.filter { app.chat.isBusy($0.id) } : all.filter { names.contains($0.studioAgent ?? "") }
        }
        let wanted = targets()
        if wanted.isEmpty { return names.isEmpty ? "No agent is working." : "There is no agent called \(names.joined(separator: ", "))." }
        // an agent that waits for the user's approval keeps the director waiting too: the user sees its card
        let deadline = ContinuousClock.now + Self.waitLimit
        while wanted.contains(where: { app.chat.isBusy($0.id) }) {
            if Task.isCancelled { return ChatClient.stoppedResult }
            // an agent can go round in circles for hours (seen: a programmer searching memory byte by byte for an hour):
            // the director hears how far it is, and decides
            if ContinuousClock.now >= deadline { return progress(of: wanted.filter { app.chat.isBusy($0.id) }) }
            try? await Task.sleep(for: .seconds(1))
        }
        return wanted.map { c in
            let now = app.store.conversations.first { $0.id == c.id } ?? c
            let last = now.messages.last { $0.role == .assistant && !$0.text.isEmpty }
            let error = now.messages.last?.error
            var report = last?.text ?? "(no report)"
            if report.count > 6000 { report = String(report.prefix(2500)) + "\n…\n" + String(report.suffix(3000)) }
            return "## \(now.studioAgent ?? "") (\(now.studioRole ?? ""))" + (error.map { "\nError: \($0)" } ?? "") + "\n" + report
        }.joined(separator: "\n\n")
    }
}

struct StudioError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

extension EngineController.State {
    var isStarting: Bool { if case .starting = self { return true }; return false }
}
