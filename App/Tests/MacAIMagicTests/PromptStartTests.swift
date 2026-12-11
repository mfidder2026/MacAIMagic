import XCTest
@testable import MacAIMagic

/// Another folder chosen while a conversation goes on changes only its end: the start of the prompt keeps the folder
/// it had, so the engine does not read 242,000 tokens again (seen with Qwen4 on the M4 Max: five minutes).
@MainActor
final class PromptStartTests: XCTestCase {
    func testAnotherFolderGoesAtTheEndNotAtTheStart() throws {
        let tmp = FileManager.default.temporaryDirectory
        let a = tmp.appendingPathComponent("folder-a-\(UUID().uuidString)", isDirectory: true)
        let b = tmp.appendingPathComponent("folder-b-\(UUID().uuidString)", isDirectory: true)
        for d in [a, b] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        defer { for d in [a, b] { try? FileManager.default.removeItem(at: d) } }
        let s = Settings.shared
        let keep = (s.workspaceTools, s.learnFromChats)
        s.workspaceTools = true; s.learnFromChats = false
        defer { s.workspaceTools = keep.0; s.learnFromChats = keep.1 }

        let store = ConversationStore(file: tmp.appendingPathComponent(UUID().uuidString + ".json"))
        let id = store.conversations[0].id
        store.update(id) { c in c.messages = [ChatMessage(role: .user, text: "Maak een spel.")] }
        let chat = ChatClient()
        chat.runStore = store
        func prompt(in folder: URL) -> [[String: Any]] {
            ChatClient.$runConversation.withValue(id) {
                WorkspaceTools.$current.withValue(folder.path) {
                    chat.noteChanges(id, store: store)
                    return chat.requestMessages(store.conversations.first { $0.id == id }!.messages)
                }
            }
        }
        let first = prompt(in: a)
        let system = first[0]["content"] as? String ?? ""
        XCTAssertTrue(system.contains(a.resolvingSymlinksInPath().path))

        // a step later, in another folder
        store.update(id) { c in c.messages += [ChatMessage(role: .assistant, text: "Klaar met stap 1."), ChatMessage(role: .user, text: "ga door")] }
        let later = prompt(in: b)
        XCTAssertEqual(later[0]["content"] as? String, system, "the start stays as the engine read it")
        let last = later.last?["content"] as? String ?? ""
        XCTAssertTrue(last.hasPrefix("ga door"))
        XCTAssertTrue(last.contains(b.resolvingSymlinksInPath().path), last)

        // said once: the next round adds nothing
        store.update(id) { c in c.messages += [ChatMessage(role: .assistant, text: "Ok."), ChatMessage(role: .user, text: "verder")] }
        XCTAssertEqual(prompt(in: b).last?["content"] as? String, "verder")
    }
}
