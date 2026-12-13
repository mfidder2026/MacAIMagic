import XCTest
@testable import MacAIMagic

private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

/// The Studio's roles, what they may write, and the model gate with several slots.
@MainActor
final class StudioRoleTests: XCTestCase {
    /// The director writes notes, never code: in RIVER it repaired main.asm itself for 75 minutes (13 Dec 2026).
    func testTheDirectorWritesNoCode() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lead-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let lead = StudioDefaults.roles.first { $0.id == StudioDefaults.lead }!
        let run = StudioRun(role: lead, lead: UUID(), isLead: true, imageModel: nil)
        func call(_ tool: String, _ path: String) -> ToolCall {
            ToolCall(id: "1", name: tool, arguments: "{\"path\":\"\(path)\",\"content\":\"x\"}")
        }
        WorkspaceTools.$current.withValue(folder.path) {
            XCTAssertNotNil(run.refusal(for: call("write_file", "main.asm")))
            XCTAssertNotNil(run.refusal(for: call("edit_file", "tools/mkmap.py")))
            XCTAssertNil(run.refusal(for: call("write_file", "DESIGN.md")))
            XCTAssertNil(run.refusal(for: call("read_file", "main.asm")))
        }
        XCTAssertTrue(lead.prompt.contains("iets meet aan het draaiende programma"))
        XCTAssertTrue(lead.prompt.contains("pas door als je hem zelf in de huidige code hebt gelezen of nagemeten"))
    }

    /// An agent cut off for length three times without writing a file stops: it goes in circles (RIVER, 13 Dec 2026).
    func testAnAgentCutOffThreeTimesStops() {
        XCTAssertEqual(ChatClient.maxCutOffs, 3)
        XCTAssertFalse(L("Het antwoord werd \(ChatClient.maxCutOffs) keer te lang zonder dat er een bestand veranderde: het model draait in een kringetje en is gestopt. Geef een kleinere taak met de oplossing erin.").isEmpty)
    }

    /// The director's shell may build, run and read, but not change code in place (RIVER: sed -i on main.asm).
    func testTheDirectorsShellChangesNoCode() {
        for c in ["sed -i '' 's/lda #0$/lda scrollAcc/' main.asm", "perl -pi -e 's/a/b/' main.asm", "sed -E -i '' 's/x/y/' tools/mkmap.py",
                  "cat > main.asm <<'EOF'\nx\nEOF", "python3 gen.py >> figuren.asm", "echo x | tee main.asm"] {
            XCTAssertTrue(StudioRole.leadEditsCode(c), c)
        }
        for c in ["./build.sh main.asm 2>&1 | tail -3", "sed -n '284,302p' main.asm", "git diff main.asm > /dev/null",
                  "python3 \"$R\" build/main.prg --shot build/x.png > /tmp/run.txt 2>&1", "git log --oneline > notes.txt",
                  "grep -n x main.asm 2> err.log", "echo ok >&2"] {
            XCTAssertFalse(StudioRole.leadEditsCode(c), c)
        }
    }

    func testARoleFileReadsBack() throws {
        let r = StudioRole(id: "tester", title: "Tester", model: "team", writes: ["tests/*", "TESTREPORT.md"],
                           summary: "speelt het", prompt: "Je bent de tester.\nTweede regel.")
        XCTAssertEqual(StudioRole.parse(r.fileText, id: "x"), r)
        XCTAssertNil(StudioRole.parse("geen voorwerk", id: "x"))
    }

    func testWhatARoleMayWrite() {
        let r = StudioRole(id: "graphics", title: "", model: "team", writes: ["assets/*", "src/gfx*"], summary: "", prompt: "")
        XCTAssertTrue(r.allows("assets/sprites/ship.bin"), "* goes into folders")
        XCTAssertTrue(r.allows("./src/gfx.asm"))
        XCTAssertFalse(r.allows("src/main.asm"))
        XCTAssertFalse(r.allows("DESIGN.md"))
        XCTAssertTrue(StudioRole(id: "a", title: "", model: "team", writes: [], summary: "", prompt: "").allows("anything"))
    }

    func testTheDefaultsAreWrittenOnceAndTheUsersChangeStays() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("studio-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = StudioRoles.load(folder: dir)
        XCTAssertEqual(first.map(\.id), StudioDefaults.roles.map(\.id))
        XCTAssertEqual(first.first { $0.id == "reviewer" }?.model, "review")
        // the user gives the programmer the review model and adds a role
        let file = dir.appendingPathComponent("programmeur.md")
        let text = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "model: team", with: "model: review")
        try text.write(to: file, atomically: true, encoding: .utf8)
        try "---\nname: muzikant\ntitle: Muzikant\nmodel: team\nwrites: music/*\nsummary: muziek\n---\nJe maakt muziek.\n"
            .write(to: dir.appendingPathComponent("muzikant.md"), atomically: true, encoding: .utf8)
        let again = StudioRoles.load(folder: dir)
        XCTAssertEqual(again.first { $0.id == "programmeur" }?.model, "review")
        XCTAssertEqual(again.last?.id, "muzikant")
        XCTAssertEqual(again.last?.writes, ["music/*"])
    }

    func testANewerDefaultReplacesOnlyAnUnchangedRole() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("studio-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = StudioRoles.load(folder: dir)
        // as if an older app wrote these: the file and the app's copy say "oud"
        for id in ["tester", "reviewer"] {
            let old = "---\nname: \(id)\ntitle: Oud\nmodel: team\nwrites:\nsummary: oud\n---\nOude tekst.\n"
            try old.write(to: dir.appendingPathComponent("\(id).md"), atomically: true, encoding: .utf8)
            try old.write(to: dir.appendingPathComponent(".standaard/\(id).md"), atomically: true, encoding: .utf8)
        }
        // the user changed the reviewer
        try "---\nname: reviewer\ntitle: Mijn reviewer\nmodel: review\nwrites: REVIEW.md\nsummary: eigen\n---\nMijn tekst.\n"
            .write(to: dir.appendingPathComponent("reviewer.md"), atomically: true, encoding: .utf8)
        let roles = StudioRoles.load(folder: dir)
        XCTAssertEqual(roles.first { $0.id == "tester" }?.prompt, StudioDefaults.roles.first { $0.id == "tester" }?.prompt)
        XCTAssertEqual(roles.first { $0.id == "reviewer" }?.prompt, "Mijn tekst.")
    }

    /// The Studio makes any kind of project: no role names a platform; the tools come from a skill that fits.
    func testEveryRoleFindsItsToolsInASkillAndNamesNoPlatform() {
        for r in StudioDefaults.roles {
            XCTAssertTrue(r.prompt.contains("use_skill"), r.id)
            for word in ["Commodore", "C64", "VICE", "Kick Assembler", "6502", "$02a7"] {
                XCTAssertFalse(r.prompt.contains(word) || r.summary.contains(word) || r.title.contains(word), "\(r.id): \(word)")
            }
        }
    }

    /// The old default graphics role goes when it is unchanged, and stays as the user's own role when they changed it.
    func testARetiredRoleGoesOnlyWhenUnchanged() throws {
        for changed in [false, true] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("studio-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            try FileManager.default.createDirectory(at: dir.appendingPathComponent(".standaard"), withIntermediateDirectories: true)
            let old = "---\nname: graphics\ntitle: Graphics\nmodel: team\nwrites: gfx/*\nsummary: oud\n---\nOude tekst.\n"
            try (changed ? old + "Mijn regel.\n" : old).write(to: dir.appendingPathComponent("graphics.md"), atomically: true, encoding: .utf8)
            try old.write(to: dir.appendingPathComponent(".standaard/graphics.md"), atomically: true, encoding: .utf8)
            let roles = StudioRoles.load(folder: dir)
            XCTAssertEqual(roles.contains { $0.id == "graphics" }, changed)
            XCTAssertTrue(roles.contains { $0.id == "vormgever" })
        }
    }

    func testTheGateLetsAsManyInAsItHasSlots() async {
        let gate = ModelGate()
        gate.capacity = 2
        let a = UUID(), b = UUID(), c = UUID()
        let ga = await gate.acquire(a), gb = await gate.acquire(b)
        XCTAssertTrue(ga && gb)
        var cIn = false
        let tc = Task { cIn = await gate.acquire(c) }
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(gate.waiting, [c], "a third waits")
        gate.release(b)
        await tc.value
        XCTAssertTrue(cIn)
        XCTAssertEqual(Set(gate.holders), [a, c])
        gate.release(a); gate.release(c)
        XCTAssertNil(gate.holder)
    }

    /// An agent can go round in circles for hours: the director hears after a while how far it is, and can stop it.
    func testTheDirectorCanStopAStuckAgent() {
        XCTAssertTrue(StudioTools.names.contains(StudioTools.stop))
        let names = StudioTools.definitions.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
        // draw_image is the agents' own, not the director's
        XCTAssertEqual(Set(names), StudioTools.names.subtracting([StudioTools.draw]))
        let director = StudioDefaults.roles.first { $0.id == StudioDefaults.lead }!
        XCTAssertTrue(director.prompt.contains("stop_agent"))
        XCTAssertGreaterThanOrEqual(StudioController.waitLimit, .seconds(60))
    }

    func testOnlyTheDirectorGetsTheStudioTools() {
        let chat = ChatClient()
        let roles = StudioDefaults.roles
        let lead = StudioRun(role: roles[0], lead: UUID(), isLead: true, team: Array(roles.dropFirst()))
        let agent = StudioRun(role: roles[2], lead: UUID(), isLead: false)
        func names() -> Set<String> { Set(chat.currentTools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }) }
        ChatClient.$runStudio.withValue(lead) {
            XCTAssertTrue(names().isSuperset(of: StudioTools.names.subtracting([StudioTools.draw])))
            XCTAssertFalse(names().contains(StudioTools.draw), "the director hands drawing to the designer")
        }
        // an agent has only add_lesson of the Studio's tools: the lessons come from everyone
        ChatClient.$runStudio.withValue(agent) { XCTAssertEqual(names().intersection(StudioTools.names), [StudioTools.lesson]) }
        // and draw_image when there is an image model
        let drawing = StudioRun(role: roles[2], lead: UUID(), isLead: false, imageModel: "FLUX.2 klein 4B")
        ChatClient.$runStudio.withValue(drawing) { XCTAssertEqual(names().intersection(StudioTools.names), StudioTools.agentNames) }
        let leadWithImages = StudioRun(role: roles[0], lead: UUID(), isLead: true, team: Array(roles.dropFirst()), imageModel: "FLUX.2 klein 4B")
        XCTAssertTrue(leadWithImages.promptSection.contains("draw_image"), "the director knows the team can draw")
        XCTAssertFalse(lead.promptSection.contains("draw_image"))
        XCTAssertTrue(names().isDisjoint(with: StudioTools.names))
        XCTAssertTrue(lead.promptSection.contains("programmeur"), "the director knows its team")
        XCTAssertTrue(agent.promptSection.contains("src/*"), "an agent knows what it may write")
    }
}

/// The director and an agent against a stand-in for the engine.
@MainActor
final class StudioRunTests: XCTestCase {
    private var server: Process?
    private var port = 0
    private var saved: (tools: Bool, write: String)!
    private var dirs: [URL] = []

    private final class FakeStudio: StudioHandling {
        var calls: [String] = []
        func handle(_ call: ToolCall, lead: Conversation.ID, from: Conversation.ID) async -> String {
            calls.append(call.name)
            return call.name == StudioTools.start ? "programmeur-1 started." : "## programmeur-1\nKLAAR: src/main.asm geschreven."
        }
    }

    override func setUp() async throws {
        port = Int.random(in: 48_100...49_900)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-I", fixtures.appendingPathComponent("fake_engine.py").path, String(port)]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        server = p
        XCTAssertTrue(String(decoding: out.fileHandleForReading.availableData, as: UTF8.self).contains("READY"))
        saved = (Settings.shared.workspaceTools, Settings.shared.rightWrite)
        Settings.shared.workspaceTools = true
        Settings.shared.rightWrite = "allow"
    }

    override func tearDown() async throws {
        server?.terminate()
        Settings.shared.workspaceTools = saved.tools
        Settings.shared.rightWrite = saved.write
        for d in dirs { try? FileManager.default.removeItem(at: d) }
    }

    private func folder() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("studio-run-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        dirs.append(d)
        return d.resolvingSymlinksInPath()
    }

    private var base: URL { URL(string: "http://127.0.0.1:\(port)")! }

    func testTheDirectorHandsWorkOutAndWaits() async throws {
        let store = ConversationStore(file: try folder().appendingPathComponent("c.json"))
        let chat = ChatClient()
        let studio = FakeStudio()
        chat.studio = studio
        var c = Conversation()
        c.workspace = try folder().path
        store.conversations = [c]
        let roles = StudioDefaults.roles
        chat.send(text: "STUDIO maak een spel", attachments: [], in: c.id, store: store, baseURL: base,
                  studio: StudioRun(role: roles[0], lead: c.id, isLead: true, team: Array(roles.dropFirst())))
        try await waitUntil { !chat.isBusy(c.id) }
        XCTAssertEqual(studio.calls, [StudioTools.start, StudioTools.wait])
        let last = store.conversations[0].messages.last { $0.role == .assistant && !$0.text.isEmpty }?.text ?? ""
        XCTAssertTrue(last.lowercased().contains("geschreven"), last)
    }

    func testAnAgentWritesOnlyItsOwnFiles() async throws {
        let dir = try folder()
        let store = ConversationStore(file: try folder().appendingPathComponent("c.json"))
        let chat = ChatClient()
        var c = Conversation()
        c.workspace = dir.path
        store.conversations = [c]
        let programmer = StudioDefaults.roles.first { $0.id == "programmeur" }!
        // the fake model writes x.txt, which is not the programmer's
        chat.send(text: "SCHRIJF", attachments: [], in: c.id, store: store, baseURL: base,
                  studio: StudioRun(role: programmer, lead: UUID(), isLead: false))
        try await waitUntil { !chat.isBusy(c.id) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("x.txt").path))
        let result = store.conversations[0].messages.first { $0.role == .tool }?.text ?? ""
        XCTAssertTrue(result.contains("may only write"), result)
    }
}
