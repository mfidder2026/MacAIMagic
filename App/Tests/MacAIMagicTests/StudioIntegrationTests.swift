import XCTest
@testable import MacAIMagic

/// The Studio end to end with real models: the director, its agents, the team's engine with a slot per agent and the
/// review model on its own engine, in a project folder. Runs for hours; set
///   MACAIMAGIC_STUDIO="<the brief>" MACAIMAGIC_STUDIO_DIR=<project folder>
///   MACAIMAGIC_STUDIO_TEAM=<model id> MACAIMAGIC_STUDIO_REVIEW=<model id or empty>
///   MACAIMAGIC_DATA=<a data folder of its own, with models/ and Skills/ linked to the app's>
/// The engines use ports 8110-8112, so an installed app on 8080 is left alone.
@MainActor
final class StudioIntegrationTests: XCTestCase {
    func testTheStudioMakesAProject() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let brief = env["MACAIMAGIC_STUDIO"], let dir = env["MACAIMAGIC_STUDIO_DIR"], let team = env["MACAIMAGIC_STUDIO_TEAM"] else {
            throw XCTSkip("no Studio project")
        }
        let s = Settings.shared
        s.port = 8110
        s.workspaceTools = true
        s.skills = true
        s.rightWrite = "allow"
        s.rightRun = "allow"
        s.thinking = true
        s.reasoningEffort = "high"
        s.vision = true
        s.contextSize = 65_536
        let app = AppState()
        app.selectedModelID = team
        app.studio.reviewModelID = env["MACAIMAGIC_STUDIO_REVIEW"] ?? ""
        app.studio.slots = Int(env["MACAIMAGIC_STUDIO_SLOTS"] ?? "") ?? 4
        app.studio.autonomous = true
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let started = Date()
        await app.studio.start(folder: folder, brief: brief)
        XCTAssertNil(app.studio.problem, app.studio.problem ?? "")
        guard let lead = app.studio.projects.first?.id else { return XCTFail("no project") }
        let limit = Double(env["MACAIMAGIC_STUDIO_HOURS"] ?? "") ?? 6
        var lastReport = Date.distantPast
        func working() -> Bool { app.chat.isBusy(lead) || app.studio.agents(of: lead).contains { app.chat.isBusy($0.id) } }
        while working() && Date().timeIntervalSince(started) < limit * 3600 {
            try await Task.sleep(for: .seconds(5))
            if Date().timeIntervalSince(lastReport) > 300 {
                lastReport = Date()
                let agents = app.studio.agents(of: lead).map { "\($0.studioAgent ?? "")\(app.chat.isBusy($0.id) ? "*" : "")" }
                print(String(format: "STUDIO %.0f min: agents %@", Date().timeIntervalSince(started) / 60, agents.joined(separator: " ")))
                app.store.save()
            }
        }
        app.store.save()
        let c = try XCTUnwrap(app.store.conversations.first { $0.id == lead })
        let last = c.messages.last { $0.role == .assistant && !$0.text.isEmpty }?.text ?? ""
        print(String(format: "STUDIO done after %.0f min, %d agents", Date().timeIntervalSince(started) / 60, app.studio.agents(of: lead).count))
        print("STUDIO director's last answer:\n" + last)
        for a in app.studio.agents(of: lead) {
            let n = a.messages.filter { $0.role == .assistant }.count
            print("STUDIO agent \(a.studioAgent ?? "") (\(a.studioRole ?? "")): \(n) steps, error: \(a.messages.last?.error ?? "none")")
        }
        app.studio.stopAll(lead)
        await app.engine.stopAndWait()
        await app.studio.reviewEngine.stopAndWait()
        XCTAssertFalse(working(), "still working after \(limit) hours")
    }
}
