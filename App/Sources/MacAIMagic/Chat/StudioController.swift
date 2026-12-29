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
        // the director may run on the second model too: an architect that leads, with a programmer's model as the team
        return list.map { r in
            var r = r
            if let m = choices[r.id], m == "team" || m == "review" { r.model = m }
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

    /// The model a Studio conversation writes on: its role's, and the other one for a second attempt ("…b").
    func modelName(of c: Conversation) -> String {
        let role = roles.first { $0.id == c.studioRole }
        var onReview = role?.onReviewModel == true
        if c.studioAttempt != nil || c.studioOutcome != nil, c.studioAgent?.hasSuffix("b") == true { onReview.toggle() }
        let team = app.selectedModel?.name ?? ""
        return onReview ? (reviewModel?.name ?? team) : team
    }

    /// The role's title as the user named it ("Programmeur"), or its id.
    func roleTitle(_ id: String?) -> String {
        roles.first { $0.id == id }?.title ?? id ?? ""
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
        let (base, engine) = leadEngine(leadRole)
        app.chat.send(text: brief, attachments: [], in: c.id, store: app.store, baseURL: base, engine: engine,
                      studio: leadRun(leadRole, lead: c.id))
    }

    /// Where the director writes: on the second model when its role is put there (and that model is chosen), else on
    /// the team's engine.
    private func leadEngine(_ role: StudioRole) -> (URL, ChatClient.RunEngine?) {
        guard role.onReviewModel, let m = reviewModel, reviewEngine.state.isRunning else { return (app.engine.baseURL, nil) }
        return (reviewEngine.baseURL, ChatClient.RunEngine(model: m, seesImages: false, contextLimit: reviewContext, gate: reviewGate))
    }

    /// Goes on with a project after a stop or a restart of the app: the director reads where it was.
    /// False: it did not start, and `problem` says why; what the user typed goes back to the field then.
    @discardableResult
    func resume(_ lead: Conversation.ID, text: String = L("Ga door waar je was. Kijk eerst met wait_for_agents of list_dir wat er al klaar is.")) async -> Bool {
        roles = withChoices(StudioRoles.load(folder: rolesFolder))
        guard let leadRole = roles.first(where: { $0.id == StudioDefaults.lead }), !app.chat.isBusy(lead) else { return false }
        do { try await prepareEngines() } catch { problem = error.localizedDescription; return false }
        if autonomous { app.chat.trust(lead) }
        let (base, engine) = leadEngine(leadRole)
        app.chat.send(text: text, attachments: [], in: lead, store: app.store, baseURL: base, engine: engine,
                      studio: leadRun(leadRole, lead: lead))
        return true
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
                  models: (app.selectedModel?.name ?? "", reviewModel?.name), imageModel: drawingModel?.name)
    }

    /// The image model the agents draw with: the one chosen under Modellen, once all its files are there.
    var drawingModel: ModelInfo? {
        guard let m = app.imageModel, app.models.status(m.id).isComplete else { return nil }
        return m
    }

    /// The second model's index, read once per model.
    private var reviewIndex: (id: String, index: GGUFIndex)?

    private func loadedReviewIndex() -> GGUFIndex? {
        guard let m = reviewModel else { return nil }
        if let r = reviewIndex, r.id == m.id { return r.index }
        guard let index = try? GGUFIndex.load(shards: app.models.shardURLs(m), sizes: m.files.map(\.size)) else { return nil }
        reviewIndex = (m.id, index)
        return index
    }

    /// The context of one agent on each engine: what its model was made for, as far as memory goes with the second model
    /// and the image model beside it.
    func agentContexts(team: GGUFIndex?, vision: Bool) -> (team: Int, review: Int) {
        let reserve = drawingModel != nil ? ImagePlanner.wholeBytes(ImageSize(width: 512, height: 512)) + ImagePlanner.wholeMargin : 0
        return Self.contexts(team: team, teamSlots: slots, teamExtra: vision ? 1_500_000_000 : 0,
                             review: reviewModel == nil ? nil : loadedReviewIndex(), reviewSlots: reviewSlots,
                             physical: app.system.physicalMemory, gpuLimit: app.system.effectiveGPULimit, reserve: reserve)
    }

    /// Every agent gets its model's whole context when the weights, the contexts, macOS and `reserve` (the image model)
    /// fit in memory together; otherwise every agent gets the same number of tokens, never below 16,384.
    /// A model that does not fit whole, or of unknown length, keeps 65,536. Before this every agent had 65,536 at most,
    /// after five agents at 262,144 left the second model no room (2026-12-12): now the second model is counted in.
    /// Two limits hold: what the GPU may keep (Metal's working set, 112 of 128 GB on the M4 Max), which the weights, the
    /// contexts and the image model share, and the whole memory, where macOS and each engine's prompt cache in RAM come
    /// on top. Counting only the whole memory put 9 GB more on the GPU than it allows: the second engine ran out of GPU
    /// memory after an hour and answered only "Compute error." (2026-12-13).
    nonisolated static func contexts(team: GGUFIndex?, teamSlots: Int, teamExtra: UInt64 = 0, review: GGUFIndex?, reviewSlots: Int,
                                     physical: UInt64, gpuLimit: UInt64 = 0, reserve: UInt64) -> (team: Int, review: Int) {
        let fallback = AppState.studioAgentContext
        func most(_ i: GGUFIndex?) -> Int { (i?.contextLength ?? 0) > 0 ? i!.contextLength : fallback }
        guard let team, team.kvBytesPerToken > 0 else { return (min(most(team), fallback), min(most(review), fallback)) }
        func weights(_ i: GGUFIndex) -> UInt64 { i.denseBytes + i.expertBytesPerLayer.values.reduce(0, +) + MemoryPlanner.minimumOverhead + 400_000_000 }
        let onGPU = weights(team) + teamExtra + (review.map(weights) ?? 0) + reserve
        let inRAM = onGPU + MemoryPlanner.osHeadroom + promptCache * (review == nil ? 1 : 2)
        let gpu = gpuLimit > 0 ? min(gpuLimit, physical) : physical
        let (tMax, rMax) = (most(team), most(review))
        guard onGPU < gpu, inRAM < physical else { return (min(tMax, fallback), min(rMax, fallback)) }
        // every agent the same number of tokens, as many as fit, up to what its model was made for: a model made for a
        // million tokens (Qwen4) does not take the team's room
        let room = Double(min(gpu - onGPU, physical - inRAM))
        func bytes(_ t: Int) -> Double {
            Double(team.kvBytesPerToken) * Double(min(t, tMax) * teamSlots)
                + Double(review?.kvBytesPerToken ?? 0) * Double(min(t, rMax) * (review == nil ? 0 : reviewSlots))
        }
        var low = 16_384, high = max(tMax, review == nil ? 0 : rMax)
        if bytes(high) <= room { low = high }
        while high - low > 4096 {
            let mid = (low + high) / 2
            if bytes(mid) <= room { low = mid } else { high = mid }
        }
        let t = low / 4096 * 4096
        return (min(tMax, max(16_384, t)), min(rMax, max(16_384, t)))
    }

    /// llama-server keeps finished prompts in RAM to take up again (--cache-ram, 8 GiB by default): seen at 4-5 GB
    /// an entry in the Studio's logs.
    nonisolated static let promptCache: UInt64 = 8 << 30

    /// Answers the second engine writes at once: one per role on it (the designer and the reviewer, and the director
    /// when it runs there), at least 2.
    private var reviewSlots: Int {
        max(2, min(4, roles.filter(\.onReviewModel).count))
    }

    /// True while the Studio loads its models for a start or a resume: the screen shows both loads.
    @Published private(set) var preparing = false

    /// The team's engine with a slot per agent, and the review model on the second engine.
    private func prepareEngines() async throws {
        preparing = true
        defer { preparing = false }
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
        let wanted = reviewSlots
        if reviewEngine.state.isRunning, reviewEngine.model?.id == m.id, reviewGate.capacity == wanted { return }
        if reviewEngine.model?.id != m.id || reviewGate.capacity != wanted { await reviewEngine.stopAndWait() }
        reviewGate.capacity = wanted
        if !reviewEngine.state.isStarting {
            let shards = app.models.shardURLs(m)
            let index = try GGUFIndex.load(shards: shards, sizes: m.files.map(\.size))
            // what is left beside the team's model
            let s = app.system
            let taken = app.plan?.resident ?? 0
            let rest = SystemInfo(chip: s.chip, physicalMemory: s.physicalMemory - min(taken, s.physicalMemory),
                                  performanceCores: s.performanceCores, gpuWorkingSet: s.effectiveGPULimit - min(taken, s.effectiveGPULimit),
                                  wiredLimitMB: 0, freeDisk: s.freeDisk)
            reviewIndex = (m.id, index)
            let context = agentContexts(team: app.index, vision: app.index.map(app.useVision) ?? false).review * reviewGate.capacity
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

    /// The check results the harness already added to a report: per agent, the answer it checked and what it found.
    private var checked: [Conversation.ID: (answer: UUID, text: String)] = [:]
    /// Agents the director stopped: the next task of their role goes to another one.
    private var stopped: Set<Conversation.ID> = []

    func handle(_ call: ToolCall, lead: Conversation.ID, from: Conversation.ID) async -> String {
        let a = WorkspaceTools.args(call)
        switch call.name {
        case StudioTools.start:
            let files = (a["files"] as? [String]) ?? (a["files"] as? String).map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
            let attempts = (a["attempts"] as? Int) ?? Int(a["attempts"] as? String ?? "") ?? 1
            let fresh = (a["fresh"] as? Bool) ?? ((a["fresh"] as? String).map { $0 == "true" } ?? false)
            return await startAgent(role: a["role"] as? String ?? "", task: a["task"] as? String ?? "", name: a["agent"] as? String,
                                    files: files?.filter { !$0.isEmpty }, attempts: attempts, fresh: fresh, lead: lead)
        case StudioTools.wait:
            return await waitFor((a["agents"] as? [String]) ?? [], lead: lead)
        case StudioTools.stop:
            let name = a["agent"] as? String ?? ""
            guard let agent = agents(of: lead).first(where: { $0.studioAgent == name }) else { return "There is no agent called \(name)." }
            guard app.chat.isBusy(agent.id) else { return "\(name) is not working." }
            app.chat.stop(agent.id)
            stopped.insert(agent.id)   // its next task says the stopped one is dropped
            return "\(name) is stopped. Its files stay as they are: look at git diff before the next agent continues."
        case StudioTools.check:
            let command = (a["command"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            app.store.update(lead) { $0.studioCheck = command.isEmpty ? nil : command }
            guard !command.isEmpty, let folder = folder(of: lead) else { return "The check is off." }
            let r = await StudioCheck.run(command, in: folder)
            return "The check is set. It runs now as a first try:\n" + StudioCheck.report(r, command: command)
        case StudioTools.choose:
            return await choose(a["agent"] as? String ?? "", lead: lead)
        case StudioTools.lesson:
            return addLesson(a["lesson"] as? String ?? "", everywhere: a["all_projects"] as? Bool ?? false, lead: lead, from: from)
        case StudioTools.draw:
            guard from != lead else { return "Drawing is the designer's work: give it to the vormgever with start_agent." }
            let seed = (a["seed"] as? Int) ?? Int(a["seed"] as? String ?? "")
            return await draw(a["description"] as? String ?? "", path: a["path"] as? String ?? "",
                              sprite: (a["sprite"] as? String).flatMap { $0.isEmpty ? nil : $0 }, seed: seed)
        default:
            return "Unknown Studio tool \(call.name)."
        }
    }

    /// draw_image: the image model draws, beside the team's engines, and a sprite is made of the picture. Nothing is
    /// stopped for it: the agents need their engines, so without the room the agent hears why.
    func draw(_ description: String, path: String, sprite: String?, seed: Int?) async -> String {
        let what = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !what.isEmpty else { return "Say what to draw in description." }
        guard let m = drawingModel else { return "There is no image model on this Mac (Modellen → Afbeeldingen). Make the graphics by hand." }
        var format: SpriteFormat?
        if let sprite {
            guard let f = SpriteFormat.named(sprite) else {
                return "Unknown sprite format \(sprite); use \(SpriteFormat.all.map(\.name).joined(separator: " or "))."
            }
            format = f
        }
        let target: URL
        do { target = try WorkspaceTools.resolve(path.lowercased().hasSuffix(".png") ? path : path + ".png") } catch {
            return "Cannot write \(path): \(error.localizedDescription)"
        }
        // another agent, or the user on Afbeeldingen, may be drawing: one picture at a time
        let started = Date()
        while app.images.busy {
            if Date().timeIntervalSince(started) > 600 { return "The image model has been busy for 10 minutes. Try again later." }
            try? await Task.sleep(for: .seconds(1))
            if Task.isCancelled { return "Stopped." }
        }
        let size = ImageSize(width: 512, height: 512)
        let need = ImagePlanner.wholeBytes(size) + ImagePlanner.wholeMargin + MemoryPlanner.osHeadroom
        if SystemInfo.availableMemory() < need {
            return String(format: "Not enough free memory beside the team's models to draw (%.1f GB free, %.1f GB needed). Make the graphics by hand.",
                          Double(SystemInfo.availableMemory()) / 1e9, Double(need) / 1e9)
        }
        let prompt = format.map { SpriteConverter.prompt(what, format: $0) } ?? what
        let files = app.models.shardURLs(m).map(\.path)
        guard let made = await app.images.make(prompt: prompt, size: size, system: app.system, files: files, seed: seed, drawer: m.shortName) else {
            return "The image model did not draw it: \(app.images.error ?? "stopped")."
        }
        let fm = FileManager.default
        try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: target)
        do { try fm.copyItem(at: URL(fileURLWithPath: made.path), to: target) } catch {
            return "The picture was made (\(made.path)) but could not be copied to \(path): \(error.localizedDescription)"
        }
        let rel = WorkspaceTools.relative(target)
        var out = String(format: "Drawn in %.0f s (seed %d): \(rel), 512 x 512.", made.seconds, made.seed)
        guard let format else { return out }
        guard let picture = SpriteConverter.Picture(url: target), let s = SpriteConverter.convert(picture, format: format).map(SpriteConverter.tidy) else {
            return out + " No object could be found on its background, so there is no sprite; try another seed or a simpler description."
        }
        let base = target.deletingPathExtension().lastPathComponent
        let png = target.deletingLastPathComponent().appendingPathComponent(base + "-sprite.png")
        let txt = target.deletingLastPathComponent().appendingPathComponent(base + "-sprite.txt")
        try? SpriteConverter.png(s)?.write(to: png)
        let bytes = s.bytes.map { String(format: "$%02x", $0) }
        let rowsOfBytes = stride(from: 0, to: bytes.count, by: 3).map { bytes[$0..<min($0 + 3, bytes.count)].joined(separator: ",") }
        let file = "\(format.name) sprite of \(rel), seed \(made.seed)\n\(s.text)\n\nbytes (3 per row):\n" + rowsOfBytes.joined(separator: "\n") + "\n"
        try? file.write(to: txt, atomically: true, encoding: .utf8)
        out += "\nSprite (\(format.columns) x \(format.rows), \(format.name)): \(WorkspaceTools.relative(png)) and \(WorkspaceTools.relative(txt)).\n"
        out += s.text + "\n\nLoose pixels are already gone. Use it as it is: change at most a few pixels where something is clearly wrong, never redraw it (a model that redrew it made it worse). Then write it in the project's own format."
        return out
    }

    private func folder(of lead: Conversation.ID) -> URL? {
        guard let path = app.store.conversations.first(where: { $0.id == lead })?.workspace, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    func checkCommand(_ lead: Conversation.ID) -> String? { app.store.conversations.first { $0.id == lead }?.studioCheck }

    /// The project's check, set by the user on the Studio screen.
    func setCheck(_ command: String, lead: Conversation.ID) {
        let c = command.trimmingCharacters(in: .whitespacesAndNewlines)
        app.store.update(lead) { $0.studioCheck = c.isEmpty ? nil : c }
        app.store.save()
    }

    private func addLesson(_ lesson: String, everywhere: Bool, lead: Conversation.ID, from: Conversation.ID) -> String {
        guard let folder = folder(of: lead) else { return "The project has no folder." }
        let by = app.store.conversations.first { $0.id == from }?.studioAgent ?? StudioDefaults.lead
        // Only the director writes for every project: in RIVER (13 Dec 2026) a designer's guess ("the sprite pointer is
        // in $d008") went to every future project at once. An agent's lesson stays in its own project.
        let global = everywhere && from == lead
        let url = global ? StudioLessons.global : StudioLessons.file(in: folder)
        let title = global ? "Lessen van de Studio (elk project)" : "Lessen van het team"
        guard StudioLessons.add(lesson, by: by, to: url, title: title) else {
            return "Not added: the lesson is empty or the team already has it."
        }
        if everywhere && !global {
            return "Lesson added for this project. Only the director adds lessons for every project: say in your report why this one holds everywhere and how you tested it."
        }
        return "Lesson added. Every agent started from now on gets it with its task."
    }

    private func startAgent(role roleID: String, task: String, name: String?, files: [String]?, attempts: Int = 1,
                            fresh: Bool = false, lead: Conversation.ID) async -> String {
        let id = roleID.lowercased().trimmingCharacters(in: .whitespaces)
        guard let leadConversation = app.store.conversations.first(where: { $0.id == lead }) else { return "The project is gone." }
        var existing = name.flatMap { n in agents(of: lead).first { $0.studioAgent == n } }
        // No name: a free agent of the role that worked before gets the task. In RIVER (13 Dec 2026) every small fix
        // made a new agent, eleven programmers in an hour, and the owner found the list unreadable.
        // fresh only replaces an agent that went wrong (stopped, or ended on an error): after one loop the director in
        // RIVER asked fresh for every task, and the team grew again (13 Dec 2026)
        if existing == nil, name?.isEmpty ?? true, attempts < 2,
           let free = freeAgent(role: roleID.lowercased().trimmingCharacters(in: .whitespaces), lead: lead),
           !fresh || !wentWrong(free) {
            existing = free
        }
        let reused = existing != nil && (name?.isEmpty ?? true)
        guard let role = roles.first(where: { $0.id == (existing?.studioRole ?? id) }), role.id != StudioDefaults.lead else {
            return "There is no role \(roleID). Your team: " + roles.filter { $0.id != StudioDefaults.lead }.map(\.id).joined(separator: ", ")
        }
        guard !task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "Give the agent a task." }
        let projectFolder = URL(fileURLWithPath: leadConversation.workspace ?? "", isDirectory: true)
        // the lessons go with the task, not in the system prompt: that stays the same, for the engine's cache
        let wasStopped = existing.map { stopped.remove($0.id) != nil } ?? false
        let fullTask = (reused ? (wasStopped ? "Nieuwe taak; je vorige taak is gestopt, laat die rusten." : "Nieuwe taak; je vorige taak is af.")
                         + " Lees de bestanden opnieuw: ze kunnen sindsdien veranderd zijn.\n\n" : "")
            + task + StudioLessons.forTask(folder: projectFolder)
        if existing == nil, attempts >= 2 {
            return await startAttempts(role: role, task: fullTask, files: files, count: min(3, attempts), lead: lead, folder: projectFolder)
        }
        let conversation: Conversation.ID
        let agentName: String
        if let existing {
            if app.chat.isBusy(existing.id) { return "\(existing.studioAgent ?? "") is still working. Wait for it first (wait_for_agents)." }
            if existing.studioOutcome == "dropped" { return "\(existing.studioAgent ?? "") was an attempt that was not chosen; its copy is gone. Start a new agent." }
            conversation = existing.id
            agentName = existing.studioAgent ?? role.id
            if let files, !files.isEmpty, let i = app.store.conversations.firstIndex(where: { $0.id == existing.id }) {
                app.store.conversations[i].studioWrites = files
            }
        } else {
            agentName = "\(role.id)-\(nextNumber(role.id, lead: lead))"
            conversation = newAgent(role: role, name: agentName, folder: leadConversation.workspace, files: files, lead: lead)
        }
        let model = await run(role: role, task: fullTask, in: conversation, lead: lead, preferReview: role.onReviewModel)
        let own = app.store.conversations.first { $0.id == conversation }?.studioWrites ?? role.writes
        let may = own.isEmpty ? "any file" : own.joined(separator: ", ")
        return "\(agentName) (\(role.title), \(model)) started. It may write: \(may). If the task names a file outside that, start it again with files. It works on its own now; call wait_for_agents for its report."
    }

    /// The agent of `role` that worked last and is free now: not busy, not stopped, not an attempt.
    /// The agent's last task went wrong: it was stopped, or its run ended on an error.
    func wentWrong(_ c: Conversation) -> Bool {
        stopped.contains(c.id) || app.store.conversations.first { $0.id == c.id }?.messages.last?.error != nil
    }

    func freeAgent(role: String, lead: Conversation.ID) -> Conversation? {
        agents(of: lead).filter {
            // a stopped agent is free again too: the owner wants the team he knows, not a new name for every task
            $0.studioRole == role && $0.studioAttempt == nil && $0.studioOutcome == nil && !app.chat.isBusy($0.id)
        }.max { $0.updated < $1.updated }
    }

    /// The number for a new agent of a role: one more than the highest so far (attempts "programmeur-3a" count as 3).
    private func nextNumber(_ role: String, lead: Conversation.ID) -> Int {
        let used = agents(of: lead).filter { $0.studioRole == role }.compactMap { c -> Int? in
            let n = StudioAttempts.group(of: c.studioAgent ?? "").split(separator: "-").last.flatMap { Int($0) }
            return n
        }
        return (used.max() ?? 0) + 1
    }

    private func newAgent(role: StudioRole, name: String, folder: String?, files: [String]?, lead: Conversation.ID,
                          attempt: String? = nil) -> Conversation.ID {
        let project = URL(fileURLWithPath: app.store.conversations.first { $0.id == lead }?.workspace ?? "").lastPathComponent
        var c = Conversation()
        c.title = "\(project) · \(name)"
        c.workspace = folder
        c.studioRole = role.id
        c.studioLead = lead
        c.studioAgent = name
        c.studioWrites = files.flatMap { $0.isEmpty ? nil : $0 }
        c.studioAttempt = attempt
        // after the director, so the director stays on top of the list
        let at = (app.store.conversations.firstIndex { $0.id == lead } ?? -1) + 1
        app.store.conversations.insert(c, at: at)
        return c.id
    }

    /// Sends the task to an agent on its model; returns the model's name.
    private func run(role: StudioRole, task: String, in conversation: Conversation.ID, lead: Conversation.ID, preferReview: Bool) async -> String {
        if app.chat.isTrusted(lead) { app.chat.trust(conversation) }
        var engine: ChatClient.RunEngine?
        var base = app.engine.baseURL
        var model = app.selectedModel?.name ?? ""
        if preferReview, let m = reviewModel {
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
        let run = StudioRun(role: own, lead: lead, isLead: false, imageModel: drawingModel?.name)
        app.chat.send(text: task, attachments: [], in: conversation, store: app.store, baseURL: base, engine: engine, studio: run)
        return model
    }

    /// Two or three agents on one task, each in a worktree of its own; the second on the other model, so the attempts
    /// differ in more than chance.
    private func startAttempts(role: StudioRole, task: String, files: [String]?, count: Int, lead: Conversation.ID, folder: URL) async -> String {
        if let why = await StudioAttempts.refusal(folder) { return why }
        let group = "\(role.id)-\(nextNumber(role.id, lead: lead))"
        var lines: [String] = []
        for (i, letter) in ["a", "b", "c"].prefix(count).enumerated() {
            let name = group + letter
            do {
                let w = try await StudioAttempts.create(folder, project: lead.uuidString.prefix(8).lowercased(), name: name)
                let c = newAgent(role: role, name: name, folder: w.path.path, files: files, lead: lead, attempt: w.branch)
                // a: the role's own model; b: the other one (when there is a second model); c: the role's own again
                let other = i == 1 ? !role.onReviewModel : role.onReviewModel
                let model = await run(role: role, task: task, in: c, lead: lead, preferReview: other)
                lines.append("\(name) on \(model)")
            } catch {
                lines.append("\(name): could not start (\(error.localizedDescription))")
            }
        }
        return "\(count) attempts at the same task started, each in its own copy of the project: " + lines.joined(separator: ", ")
            + ". Call wait_for_agents; the harness then commits each attempt, runs the check on it and shows what it changed. Keep the best with choose_attempt."
    }

    private func choose(_ name: String, lead: Conversation.ID) async -> String {
        guard let folder = folder(of: lead) else { return "The project has no folder." }
        guard let chosen = agents(of: lead).first(where: { $0.studioAgent == name }), let branch = chosen.studioAttempt else {
            return "\(name) is not an attempt. The attempts: " + agents(of: lead).filter { $0.studioAttempt != nil }.compactMap(\.studioAgent).joined(separator: ", ")
        }
        let group = StudioAttempts.group(of: name)
        let siblings = agents(of: lead).filter { $0.studioAttempt != nil && StudioAttempts.group(of: $0.studioAgent ?? "") == group }
        if let busy = siblings.first(where: { app.chat.isBusy($0.id) }) {
            return "\(busy.studioAgent ?? "") is still working. Wait for it (wait_for_agents) or stop it (stop_agent) first."
        }
        if let path = chosen.workspace { _ = await StudioAttempts.commit(URL(fileURLWithPath: path), name: name) }
        if let why = await StudioAttempts.merge(folder, branch: branch, name: name) { return why }
        for s in siblings {
            if let path = s.workspace, let b = s.studioAttempt { await StudioAttempts.remove(folder, path: URL(fileURLWithPath: path), branch: b) }
            app.store.update(s.id) { c in
                c.studioOutcome = c.id == chosen.id ? "chosen" : "dropped"
                c.studioAttempt = nil
                // the chosen one goes on in the project folder itself (start_agent agent=<name>)
                c.workspace = folder.path
            }
        }
        app.store.save()
        var result = "\(name) is merged into the project folder; the other attempts are dropped. \(name) can go on with a follow-up (start_agent agent=\(name))."
        if let command = checkCommand(lead) {
            result += "\nThe check on the merged project: " + StudioCheck.report(await StudioCheck.run(command, in: folder), command: command)
        }
        return result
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
        var parts: [String] = []
        for c in wanted {
            let now = app.store.conversations.first { $0.id == c.id } ?? c
            let last = now.messages.last { $0.role == .assistant && !$0.text.isEmpty }
            let error = now.messages.last?.error
            var report = last?.text ?? "(no report)"
            if report.count > 6000 { report = String(report.prefix(2500)) + "\n…\n" + String(report.suffix(3000)) }
            let harness = await harnessNote(now, lead: lead)
            parts.append("## \(now.studioAgent ?? "") (\(now.studioRole ?? ""))" + (error.map { "\nError: \($0)" } ?? "") + "\n" + report
                         + (harness.isEmpty ? "" : "\n\n" + harness))
        }
        var text = parts.joined(separator: "\n\n")
        if let advice = attemptAdvice(wanted, lead: lead) { text += "\n\n" + advice }
        return text
    }

    /// What the harness itself saw of an agent's work: for an attempt the commit and its change, and the project's check
    /// when the agent changed files. Once per answer.
    private func harnessNote(_ c: Conversation, lead: Conversation.ID) async -> String {
        guard let answer = c.messages.last(where: { $0.role == .assistant })?.id else { return "" }
        if let done = checked[c.id], done.answer == answer { return done.text }
        var lines: [String] = []
        let folder = c.workspace.map { URL(fileURLWithPath: $0, isDirectory: true) }
        if c.studioAttempt != nil, let folder {
            lines.append("Attempt, committed in its own copy. Changed:\n" + (await StudioAttempts.commit(folder, name: c.studioAgent ?? "")))
        }
        if let command = checkCommand(lead), let folder, c.studioAttempt != nil || Self.changedFiles(c) {
            lines.append(StudioCheck.report(await StudioCheck.run(command, in: folder), command: command))
        }
        let text = lines.joined(separator: "\n")
        checked[c.id] = (answer, text)
        return text
    }

    /// Did the agent's last task write a file or run a command (which may write)?
    static func changedFiles(_ c: Conversation) -> Bool {
        guard let start = c.messages.lastIndex(where: { $0.role == .user }) else { return false }
        return c.messages[start...].flatMap(\.toolCalls).contains { WorkspaceTools.right(for: $0.name) == .write || $0.name == "run_command" }
    }

    /// When all attempts at one step are done: which passed the check.
    private func attemptAdvice(_ reported: [Conversation], lead: Conversation.ID) -> String? {
        let groups = Set(reported.filter { $0.studioAttempt != nil }.map { StudioAttempts.group(of: $0.studioAgent ?? "") })
        var out: [String] = []
        for g in groups.sorted() {
            let members = agents(of: lead).filter { $0.studioAttempt != nil && StudioAttempts.group(of: $0.studioAgent ?? "") == g }
            guard !members.contains(where: { app.chat.isBusy($0.id) }) else { continue }
            let passed = members.filter { checked[$0.id]?.text.contains(": PASSED") == true }.compactMap(\.studioAgent)
            if checkCommand(lead) == nil {
                out.append("Attempts \(g): there is no check set, so compare them yourself (or let the reviewer), then choose_attempt.")
            } else if passed.count == 1 {
                out.append("Attempts \(g): only \(passed[0]) passed the check. Keep it: choose_attempt agent=\(passed[0]).")
            } else if passed.isEmpty {
                out.append("Attempts \(g): none passed the check. Give the findings to the best one (start_agent agent=<name>) or try again smaller.")
            } else {
                out.append("Attempts \(g): \(passed.joined(separator: " and ")) passed the check. Choose the smaller, clearer change, or let the reviewer compare them first.")
            }
        }
        return out.isEmpty ? nil : out.joined(separator: "\n")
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
