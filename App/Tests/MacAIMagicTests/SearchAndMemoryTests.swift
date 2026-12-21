import XCTest
@testable import MacAIMagic

final class ConversationSearchTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("zoek-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func talk(_ title: String, _ texts: [(ChatMessage.Role, String)]) -> Conversation {
        var c = Conversation(title: title)
        c.messages = texts.map { ChatMessage(role: $0.0, text: $0.1) }
        return c
    }
    private func search(_ s: ConversationSearch, _ list: [Conversation], _ q: String) async throws -> [ConversationSearch.Hit] {
        try await s.update(list.compactMap(ConversationSearch.Source.init))
        return try await s.find(q)
    }

    func testFindsWordsInAllConversations() async throws {
        let s = ConversationSearch(file: dir.appendingPathComponent("s.sqlite"))
        var hidden = talk("Hartslag", [(.assistant, "rasterlijn")])
        hidden.hidden = true
        var auto = talk("Auto", [(.user, "ga door met rasterlijn")])
        auto.messages[0].automatic = true
        let list = [talk("C64-demo", [(.user, "Zet de kleur in $D020 op zwart"), (.assistant, "Een café met een rasterlijn op 100"), (.tool, "rasterlijn uitvoer")]),
                    talk("Recept", [(.user, "Hoe maak ik erwtensoep?"), (.assistant, "Met \"spek\" en rookworst")]), hidden, auto]
        var hits = try await search(s, list, "raster")
        XCTAssertEqual(hits.map(\.message), [list[0].messages[1].id], "half a word; not tools, hidden checks or the app's own notes")
        XCTAssertTrue(hits[0].snippet.contains("\u{2}rasterlijn\u{3}"))
        hits = try await s.find("cafe")
        XCTAssertEqual(hits.count, 1, "without the accent")
        hits = try await s.find("$d020 zwart")
        XCTAssertEqual(hits.first?.mine, true)
        hits = try await s.find("zwart erwtensoep")
        XCTAssertEqual(hits, [], "every word in one message")
        hits = try await s.find("recept")
        XCTAssertEqual(hits.first?.conversation, list[1].id, "a title")
        for odd in ["\"", "spek\" OR text:*", "NEAR(", "-", "*", "a", "' ; DROP TABLE texts"] { _ = try await s.find(odd) }
        hits = try await s.find("spek")
        XCTAssertEqual(hits.count, 1)
        let mode = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("s.sqlite").path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testFollowsChangesAndForgetsWhatIsDeleted() async throws {
        let file = dir.appendingPathComponent("s.sqlite")
        let s = ConversationSearch(file: file)
        var list = [talk("Een", [(.user, "geheimwoordalfa")]), talk("Twee", [(.user, "tweede")])]
        var hits = try await search(s, list, "geheimwoordalfa")
        XCTAssertEqual(hits.count, 1)
        list[1].messages.append(ChatMessage(role: .assistant, text: "antwoordbeta"))
        hits = try await search(s, list, "antwoordbeta")
        XCTAssertEqual(hits.count, 1)
        await s.remove(list[0].id)
        hits = try await s.find("geheimwoordalfa")
        XCTAssertEqual(hits, [])
        XCTAssertNil(try Data(contentsOf: file).range(of: Data("geheimwoordalfa".utf8)), "nor in the file itself")
        // a damaged index is made again
        let broken = dir.appendingPathComponent("b.sqlite")
        try Data(repeating: 7, count: 9000).write(to: broken)
        hits = try await search(ConversationSearch(file: broken), list, "tweede")
        XCTAssertEqual(hits.count, 1)
    }

    func testSpeed() async throws {
        let words = (0..<4000).map { "woord\($0)" }
        let list = (0..<300).map { n in talk("G\(n)", (0..<40).map { m in (m % 2 == 0 ? .user : .assistant, (0..<120).map { words[(n * 31 + m * 17 + $0 * 7) % 4000] }.joined(separator: " ")) }) }
        let s = ConversationSearch(file: dir.appendingPathComponent("s.sqlite"))
        let sources = list.compactMap(ConversationSearch.Source.init)
        let t0 = Date()
        try await s.update(sources)
        let t1 = Date()
        try await s.update(sources)
        let hits = try await s.find("woord12 woord19")
        print(String(format: "SEARCH 12,000 messages: index %.2f s, again and a search %.3f s, %d hits", t1.timeIntervalSince(t0), Date().timeIntervalSince(t1), hits.count))
        XCTAssertFalse(hits.isEmpty)
        XCTAssertLessThan(Date().timeIntervalSince(t1), 1)
    }

    func testTheRowOfAHit() {
        let q = ChatMessage(role: .user, text: "v"), a = ChatMessage(role: .assistant, text: "a"), b = ChatMessage(role: .assistant, text: "b")
        XCTAssertEqual(ChatItem.row(of: b.id, in: [q, a, b]), a.id)
        XCTAssertEqual(ChatItem.row(of: q.id, in: [q, a, b]), q.id)
        XCTAssertNil(ChatItem.row(of: UUID(), in: [q, a, b]))
        XCTAssertEqual(String(SearchResults.marked("een \u{2}twee\u{3} drie\nvier").characters), "een twee drie vier")
    }
}

@MainActor final class MemoryTests: XCTestCase {
    private var dir: URL!
    private var was = false
    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("geheugen-\(UUID().uuidString)")
        Memory.testFolder = dir
        was = Settings.shared.memory
    }
    override func tearDown() async throws {
        Settings.shared.memory = was
        try? FileManager.default.removeItem(at: dir)
    }

    func testReadableFiles() throws {
        let a = try Memory.add("De gebruiker schrijft\n  het liefst in KickAssembler.\u{202E}", conversation: "C64 \"demo\"")
        XCTAssertEqual(a.text, "De gebruiker schrijft het liefst in KickAssembler.")
        let raw = try String(contentsOf: a.url, encoding: .utf8)
        XCTAssertTrue(raw.hasPrefix("---\ndatum: 20") && raw.contains("gesprek: \"C64 'demo'\"") && raw.hasSuffix("KickAssembler.\n"), raw)
        XCTAssertEqual(a.url.lastPathComponent, "de-gebruiker-schrijft-het-liefst-in.md")
        let b = try Memory.add("De gebruiker schrijft het liefst in ACME.", replaces: a.name)
        XCTAssertEqual(Memory.all().map(\.text), [b.text])
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Oud/\(a.name).md").path), "the old one is kept")
        // a file the user wrote, without a header
        try "Ik woon in Utrecht.\n".write(to: dir.appendingPathComponent("zelf.md"), atomically: true, encoding: .utf8)
        XCTAssertEqual(Set(Memory.all().map(\.text)), [b.text, "Ik woon in Utrecht."])
        _ = try Memory.add("Iets", replaces: "../../weg")
        XCTAssertEqual(Memory.all().count, 3)
    }

    func testOnlyTheUsersOwnConversations() {
        XCTAssertTrue(Memory.belongs(to: Conversation()))
        var c = Conversation(); c.web = "x"; XCTAssertFalse(Memory.belongs(to: c))
        c = Conversation(); c.telegram = 1; XCTAssertFalse(Memory.belongs(to: c))
        c = Conversation(); c.task = UUID(); XCTAssertFalse(Memory.belongs(to: c))
        c = Conversation(); c.studioLead = UUID(); XCTAssertFalse(Memory.belongs(to: c))
    }

    func testNothingFromATurnThatReadTheWeb() {
        func turn(_ names: [String]) -> [ChatMessage] {
            var a = ChatMessage(role: .assistant, text: "")
            a.toolCalls = names.map { ToolCall(id: UUID().uuidString, name: $0, arguments: "{}") }
            return [ChatMessage(role: .user, text: "v"), a]
        }
        func rule(_ turns: [[String]], offline: Bool = false) -> Memory.Rule {
            var c = Conversation(); c.messages = turns.flatMap(turn)
            return Memory.rule(c, commandsOffline: offline)
        }
        XCTAssertEqual(rule([["remember"]]), .allow)
        XCTAssertEqual(rule([["list_dir", "write_file", "remember"]]), .allow)
        for web in ["web_search", "fetch_url", "browser_open", "mail_read", "mcp__x__y", "system_read", "run_command"] {
            XCTAssertEqual(rule([[web, "remember"]]), .refuse, web)
            XCTAssertEqual(rule([[web], ["remember"]]), .ask, "\(web) in an earlier turn: the user sees it first")
        }
        XCTAssertEqual(rule([["run_command", "remember"]], offline: true), .ask)
        XCTAssertEqual(rule([["read_file", "remember"]]), .ask)
    }

    func testNoSecrets() {
        for s in ["Mijn wachtwoord is hunter2", "api key: abc", "sk-abcdefghijklmnopqrstuv", "ghp_abcdefghijklmnopqrstuvwxyz"] { XCTAssertTrue(Memory.looksSecret(s), s) }
        for s in ["De gebruiker houdt van korte antwoorden", "Het project gebruikt tokens van 4 tekens"] { XCTAssertFalse(Memory.looksSecret(s), s) }
    }

    func testOnlyWhatFits() throws {
        let items = (0..<40).map { Memory.Item(name: "n\($0)", text: String(repeating: "x", count: 400), date: Date(), url: dir) }
        XCTAssertLessThanOrEqual(Memory.promptSection(items).count, Memory.maxPromptCharacters + 1200)
        XCTAssertEqual(Memory.fitting(items).first?.name, "n0")
        XCTAssertLessThan(Memory.fitting(items).count, 16)
    }

    /// The start of a prompt that is under way never changes: not by switching the memory on or off, not by a new memory.
    func testTheStartOfARunningPromptStays() async throws {
        let store = ConversationStore(file: dir.appendingPathComponent("c.json"))
        let client = ChatClient()
        client.runStore = store
        func start(_ id: UUID) -> (system: String, tools: [String]) {
            ChatClient.$runConversation.withValue(id) {
                let c = store.conversations.first { $0.id == id }!
                let m = client.requestMessages(c.messages)
                return (m[0]["content"] as! String, client.currentTools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String })
            }
        }
        func fresh() -> UUID {
            var c = Conversation(); c.messages = [ChatMessage(role: .user, text: "hoi")]
            store.conversations.insert(c, at: 0)
            return c.id
        }
        Settings.shared.memory = false
        let off = fresh()
        let before = start(off)
        XCTAssertFalse(before.tools.contains("remember"))
        Settings.shared.memory = true
        try Memory.add("De gebruiker heet Test.")
        XCTAssertEqual(start(off).system, before.system)
        XCTAssertEqual(start(off).tools, before.tools)
        // an old conversation of a version without this
        let old = fresh()
        store.update(old) { $0.messages.append(ChatMessage(role: .assistant, text: "dag")) }
        XCTAssertFalse(start(old).tools.contains("remember"))

        let on = fresh()
        let with = start(on)
        XCTAssertTrue(with.system.contains("De gebruiker heet Test.") && with.tools.contains("remember"))
        try Memory.add("Nog iets.")
        Settings.shared.memory = false
        XCTAssertEqual(start(on).system, with.system)
        XCTAssertEqual(start(on).tools, with.tools)
        // the memory off: a new conversation is as before
        XCTAssertEqual(start(fresh()).system, before.system)
        // shared chats never
        Settings.shared.memory = true
        let web = fresh()
        store.update(web) { $0.web = "collega" }
        XCTAssertFalse(start(web).system.contains("heet Test"))
    }
}
