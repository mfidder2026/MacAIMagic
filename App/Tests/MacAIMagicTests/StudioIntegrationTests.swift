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
    /// An engine of another process: llama-server or Splash's serve-native.
    static func otherEngine() -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-fl", "llama-server|splash serve-native"]
        let out = Pipe()
        p.standardOutput = out
        try? p.run()
        p.waitUntilExit()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return text.split(separator: "\n").first.map { String($0.prefix(120)) }
    }

    func testTheStudioMakesAProject() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let brief = env["MACAIMAGIC_STUDIO"], let dir = env["MACAIMAGIC_STUDIO_DIR"], let team = env["MACAIMAGIC_STUDIO_TEAM"] else {
            throw XCTSkip("no Studio project")
        }
        // Another engine on this Mac (the installed app's llama-server or Splash) holds its model in GPU memory: a
        // second one beside it ran both out of memory on 2026-12-12 (Splash with Qwen3.8-Flash-Next, 92 GB wired, and
        // this test's Qwen4), and the owner's chat failed. Stop that engine first, or set MACAIMAGIC_STUDIO_BESIDE=1.
        if env["MACAIMAGIC_STUDIO_BESIDE"] != "1", let other = Self.otherEngine() {
            throw XCTSkip("another engine is running (\(other)); stop it first so both do not run out of GPU memory")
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
        // e.g. "programmeur=team,tester=team,regisseur=review"
        for pair in (env["MACAIMAGIC_STUDIO_ROLES"] ?? "").split(separator: ",") {
            let p = pair.split(separator: "=").map(String.init)
            if p.count == 2 { app.studio.setModel(p[1], for: p[0]) }
        }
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
