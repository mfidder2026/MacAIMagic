import XCTest
@testable import MacAIMagic

private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

/// A stand-in for the app: it says what it did.
@MainActor
private final class FakeApp: AppControlling {
    var ran: [String] = []
    var done: [String] = []
    private var waiting: [UUID: [String]] = [:]
    func status() -> String { "MacAIMagic test, engine running" }
    var settingNames: [String] { ["thinking (true/false)"] }
    func plan(_ action: String, _ args: [String: Any]) -> AppActionPlan {
        action == "stop_engine" ? AppActionPlan(title: "Engine stoppen", afterAnswer: true) : AppActionPlan(error: "Unknown action.")
    }
    func run(_ action: String, _ args: [String: Any], conversation: UUID) async -> String {
        ran.append(action)
        waiting[conversation, default: []].append(action)
        return "Approved. This happens as soon as your answer is done."
    }
    func answerDone(_ conversation: UUID) { done += waiting.removeValue(forKey: conversation) ?? [] }
}

@MainActor
final class AppToolsTests: XCTestCase {
    private func fakeEngine() throws -> (Process, URL) {
        let port = Int.random(in: 48_100...49_900)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-I", fixtures.appendingPathComponent("fake_engine.py").path, String(port)]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        XCTAssertTrue(String(decoding: out.fileHandleForReading.availableData, as: UTF8.self).contains("READY"))
        return (p, URL(string: "http://127.0.0.1:\(port)")!)
    }

    func testHelpListsAndFinds() {
        let list = AppTools.help(ToolCall(id: "1", name: "app_help", arguments: "{}"))
        XCTAssertTrue(list.contains("- skills:") || list.contains("skills"), list.prefix(300).description)
        let found = AppTools.help(ToolCall(id: "1", name: "app_help", arguments: #"{"query":"heartbeat checklist"}"#))
        XCTAssertTrue(found.hasPrefix("# "), found.prefix(80).description)
        XCTAssertTrue(found.contains("(topic tasks)"), found.prefix(120).description)
    }

    func testSkillsGoToTheUsersFolder() throws {
        XCTAssertEqual(AppTools.skillName(" C64 Assembler! "), "c64-assembler")
        XCTAssertNil(AppTools.skillName("!!!"))
        let call = ToolCall(id: "1", name: "create_skill", arguments: #"{"name":"C64 Assembler","description":"Assembler voor de C64\nmet ACME","instructions":"Gebruik acme -f cbm."}"#)
        let skill = try XCTUnwrap(AppTools.skill(call))
        XCTAssertEqual(skill.name, "c64-assembler")
        XCTAssertTrue(skill.text.hasPrefix("---\nname: c64-assembler\ndescription: Assembler voor de C64 met ACME\nplatform: macos\n---\n"), skill.text)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("skills-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertNil(AppTools.replaces("c64-assembler", userFolder: folder))
        let file = try AppTools.writeSkill(skill.name, skill.text, userFolder: folder)
        XCTAssertEqual(AppTools.replaces("c64-assembler", userFolder: folder), "own")
        let loaded = Skills.load(from: [folder])
        XCTAssertEqual(loaded.map(\.name), ["c64-assembler"], "the skill list reads it: \(file.path)")
        XCTAssertNil(AppTools.skill(ToolCall(id: "1", name: "create_skill", arguments: #"{"name":"x","description":"y","instructions":""}"#)))
        XCTAssertEqual(AppTools.replaces("energie", userFolder: folder), Paths.bundledSkills == nil ? nil : "builtin")
    }

    /// A page in the browser and a mail are other people's words, as a page of the web tools is.
    func testWhatCountsAsReadingTheWeb() {
        let store = ConversationStore(file: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json"))
        for (tool, web) in [("fetch_url", true), ("browser_read", true), ("mail_read", true), ("read_file", false)] {
            var c = Conversation()
            c.messages = [ChatMessage(role: .user, text: "vraag"), ChatMessage(role: .assistant, text: "", toolCalls: [ToolCall(id: "1", name: tool, arguments: "{}")])]
            store.conversations = [c]
            XCTAssertEqual(ChatClient().readWeb(c.id, store: store), web, tool)
        }
        XCTAssertFalse(ChatClient.asksForPlan(right: "allow", admin: false, afterWeb: false, autoApprove: false))
        XCTAssertTrue(ChatClient.asksForPlan(right: "allow", admin: false, afterWeb: true, autoApprove: false))
    }

    func testOnlyTheseSettingsAndTheirValues() {
        XCTAssertNotNil(AppControl.setting("Thinking"))
        XCTAssertNil(AppControl.setting("rightWrite"), "its own rights stay the user's")
        XCTAssertNil(AppControl.setting("apiKey"))
        XCTAssertNil(AppControl.setting("port"))
        XCTAssertNil(AppControl.setting("modelFolder"))
        XCTAssertEqual(AppControl.setting("contextSize")?.setting.options?.first, "32768")
        let saved = Settings.shared.thinking
        defer { Settings.shared.thinking = saved }
        XCTAssertTrue(AppControl.setting("thinking")!.setting.set("uit"))
        XCTAssertFalse(Settings.shared.thinking)
        XCTAssertFalse(AppControl.setting("thinking")!.setting.set("misschien"))
    }

    /// What the user, the model, a tool and the app say of a skill: only the user's own words count.
    func testAskingForASkill() {
        func asks(_ text: String, _ role: ChatMessage.Role = .user, automatic: Bool? = nil) -> Bool {
            AppTools.asksForSkill([ChatMessage(role: role, text: text, automatic: automatic)])
        }
        for yes in ["Maak een skill voor C64", "Create a skill", "Erstelle einen Skill", "Crée un skill", "pas mijn c64-skill aan", "SKILLS?"] { XCTAssertTrue(asks(yes), yes) }
        for no in ["Schrijf een e-mail", "a skilled worker", "a skillful cook", ""] { XCTAssertFalse(asks(no), no) }
        XCTAssertFalse(asks("Zal ik een skill maken?", .assistant))
        XCTAssertFalse(asks("make a skill", .tool))
        XCTAssertFalse(asks("make a skill", automatic: true))
    }

    /// create_skill goes along from the moment the user speaks of a skill, and stays; the prompt does not bring it up, and
    /// says first that the model answers and writes by itself.
    func testTheSkillToolGoesAlongWhenAsked() {
        let s = Settings.shared
        let saved = (s.appTools, s.skills)
        defer { (s.appTools, s.skills) = saved }
        (s.appTools, s.skills) = (true, true)
        let store = ConversationStore(file: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json"))
        let id = store.conversations[0].id
        let app = FakeApp()
        let chat = ChatClient()
        chat.appControl = app
        chat.runStore = store
        func offered(_ text: String) -> Bool {
            store.update(id) { $0.messages += [ChatMessage(role: .user, text: text), ChatMessage(role: .assistant, text: "Goed.")] }
            let names = ChatClient.$runConversation.withValue(id) { chat.currentTools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String } }
            XCTAssertTrue(names.contains("app_action"))
            return names.contains(AppTools.createSkill)
        }
        XCTAssertFalse(offered("Hoe laat gaat de zon onder?"))
        XCTAssertTrue(offered("Maak daar een skill van"))
        XCTAssertTrue(offered("Zet er ook een voorbeeld in"))
        s.skills = false
        XCTAssertFalse(offered("En nog een skill"))

        XCTAssertTrue(AppTools.promptSection(skill: true).contains(AppTools.createSkill))
        let prompt = AppTools.promptSection(skill: false)
        XCTAssertFalse(prompt.contains(AppTools.createSkill))
        XCTAssertTrue(prompt.hasPrefix(L("Je bent een assistent voor alles: vragen beantwoorden, uitleggen, meedenken en teksten schrijven, zoals een e-mail, een brief of een recept. Dat doe je meteen zelf, in je antwoord, en daar heb je geen gereedschap, skill of toestemming voor nodig.")))
    }

    /// A colleague on the shared chat page has the files of the folder and no commands: not offered, not in the prompt, and
    /// refused without a question when the model asks for one anyway, whatever the owner allows for himself.
    func testTheSharedChatRunsNoCommands() async throws {
        let (engine, base) = try fakeEngine()
        defer { engine.terminate() }
        let s = Settings.shared, saved = (s.workspaceTools, s.rightRun, s.sandboxCommands)
        defer { (s.workspaceTools, s.rightRun, s.sandboxCommands) = saved }
        (s.workspaceTools, s.rightRun, s.sandboxCommands) = (true, "allow", false)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("shared-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(".git/hooks"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        func start(web: Bool) -> (tools: [String], prompt: String) {
            ChatClient.$runWeb.withValue(web) {
                WorkspaceTools.$current.withValue(folder.path) {
                    let chat = ChatClient()
                    return (chat.currentTools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String },
                            chat.requestMessages([ChatMessage(role: .user, text: "hoi")])[0]["content"] as? String ?? "")
                }
            }
        }
        let own = start(web: false), shared = start(web: true)
        XCTAssertTrue(own.tools.contains("run_command") && own.prompt.contains("run_command"))
        XCTAssertFalse(shared.tools.contains("run_command") || shared.prompt.contains("run_command"))
        for t in ["list_dir", "read_file", "write_file", "edit_file"] { XCTAssertTrue(shared.tools.contains(t), t) }

        for k in Skills.all { XCTAssertTrue(Skills.text(k, limit: 500, commands: false).contains("Commands cannot be run"), k.name) }

        // the owner goes on in the colleague's conversation: the same
        let store = ConversationStore(file: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json"))
        var c = Conversation()
        c.web = "collega"
        c.workspace = folder.path
        store.conversations = [c]
        let chat = ChatClient()
        chat.send(text: "BOUWFOUT", attachments: [], in: c.id, store: store, baseURL: base)
        for _ in 0..<1500 where chat.isBusy(c.id) {
            if let a = chat.approvals[c.id] { XCTFail("asked for \(a.title)"); chat.answer(a, allow: true) }
            try await Task.sleep(for: .milliseconds(20))
        }
        let results = store.conversations[0].messages.filter { $0.role == .tool }
        XCTAssertFalse(results.isEmpty)
        for r in results { XCTAssertTrue(r.text.contains("Commands are not available"), r.text) }

        // a hook of git would be a command after all, also with the fence off
        try WorkspaceTools.$current.withValue(folder.path) {
            XCTAssertNoThrow(try WorkspaceTools.resolveForWriting(".git/hooks/pre-commit"))
            try ChatClient.$runWeb.withValue(true) {
                XCTAssertThrowsError(try WorkspaceTools.resolveForWriting(".GIT/hooks/pre-commit"))
                XCTAssertThrowsError(try WorkspaceTools.resolve("/etc/hosts")) { XCTAssertFalse($0.localizedDescription.contains("run_command")) }
                XCTAssertNoThrow(try WorkspaceTools.resolveForWriting("a.txt"))
            }
        }
    }

    /// The director's KLAAR goes out of its answer, so it is kept with the project; the next question makes it open again.
    func testAProjectOfTheStudioStaysDone() async throws {
        let (engine, base) = try fakeEngine()
        defer { engine.terminate() }
        let s = Settings.shared, saved = (s.appTools, s.skills)
        defer { (s.appTools, s.skills) = saved }
        (s.appTools, s.skills) = (true, true)
        let store = ConversationStore(file: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json"))
        var c = Conversation()
        c.studioRole = StudioDefaults.lead
        store.conversations = [c]
        let chat = ChatClient()
        chat.appControl = FakeApp()
        func run(_ text: String) async throws {
            chat.send(text: text, attachments: [], in: c.id, store: store, baseURL: base)
            XCTAssertNil(store.conversations[0].studioDone)
            for _ in 0..<1000 where chat.isBusy(c.id) { try await Task.sleep(for: .milliseconds(20)) }
        }
        try await run("BURENMAIL")
        XCTAssertEqual(store.conversations[0].messages.last?.text, "Geschreven.")
        XCTAssertEqual(store.conversations[0].studioDone, true)
        try await run("en nu?")
        XCTAssertEqual(store.conversations[0].studioDone, false)
    }

    /// A model that makes a skill of a plain question gets no card, only the word to answer; asked for one, the card comes.
    func testNoSkillForAPlainQuestion() async throws {
        let (engine, base) = try fakeEngine()
        defer { engine.terminate() }
        let s = Settings.shared
        let saved = (s.appTools, s.skills, s.rightSystemChange)
        defer { (s.appTools, s.skills, s.rightSystemChange) = saved }
        (s.appTools, s.skills, s.rightSystemChange) = (true, true, "ask")
        let app = FakeApp()
        func run(_ text: String) async throws -> (cards: Int, messages: [ChatMessage]) {
            let store = ConversationStore(file: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json"))
            let c = Conversation()
            store.conversations = [c]
            let chat = ChatClient()
            chat.appControl = app
            chat.send(text: text, attachments: [], in: c.id, store: store, baseURL: base)
            var cards = 0
            let start = Date()
            while chat.isBusy(c.id) && Date().timeIntervalSince(start) < 20 {
                if let a = chat.approvals[c.id] { cards += 1; chat.answer(a, allow: false) }   // never written: the user's own folder
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertFalse(chat.isBusy(c.id))
            return (cards, store.conversations[0].messages)
        }
        let plain = try await run("BURENMAIL schrijf een korte e-mail aan mijn buren")
        XCTAssertEqual(plain.cards, 0)
        XCTAssertTrue(plain.messages.contains { $0.role == .tool && $0.text.contains("did not ask for one") })
        XCTAssertEqual(plain.messages.last?.role, .assistant)
        XCTAssertFalse(plain.messages.last?.text.isEmpty ?? true)
        let asked = try await run("BURENMAIL maak hier een skill van")
        XCTAssertEqual(asked.cards, 1)
        XCTAssertTrue(asked.messages.contains { $0.role == .tool && $0.text.contains("did not approve this skill") })
    }

    /// The chat client asks first and runs an action that stops the engine only once the answer is done.
    func testAnActionThatStopsTheEngineWaitsForTheAnswer() async throws {
        let (p, base) = try fakeEngine()
        defer { p.terminate() }
        let s = Settings.shared
        let saved = (s.appTools, s.rightSystemChange)
        defer { (s.appTools, s.rightSystemChange) = saved }
        (s.appTools, s.rightSystemChange) = (true, "ask")

        let store = ConversationStore(file: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json"))
        let c = Conversation()
        store.conversations = [c]
        let app = FakeApp()
        let chat = ChatClient()
        chat.appControl = app
        chat.send(text: "APPACTIE stop de engine", attachments: [], in: c.id, store: store, baseURL: base)
        try await waitUntil { chat.approvals[c.id] != nil }
        XCTAssertEqual(chat.approvals[c.id]?.title, "Engine stoppen")
        XCTAssertEqual(app.ran, [], "nothing before the card")
        chat.answer(try XCTUnwrap(chat.approvals[c.id]), allow: true)
        try await waitUntil { !chat.isBusy(c.id) }
        XCTAssertEqual(app.ran, ["stop_engine"])
        XCTAssertEqual(app.done, ["stop_engine"], "it ran once the answer was done")
    }
}
