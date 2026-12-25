import XCTest
@testable import MacAIMagic

/// A skill larger than the conversation can hold, and the context a Mac with 32 GB gets for Qwen3.6.
final class SkillSizeTests: XCTestCase {
    private func bigSkill() -> Skill {
        var lines = ["# Start", "Read this first."]
        for i in 1...200 { lines.append("## Section \(i)"); lines.append(String(repeating: "x", count: 300)) }
        var s = Skill(name: "big", description: "a big one", platform: "macos", body: lines.joined(separator: "\n"))
        s.folder = URL(fileURLWithPath: "/tmp/skills/big")
        return s
    }

    func testALongSkillKeepsItsStartAndSaysWhereTheRestIs() {
        let s = bigSkill()
        XCTAssertGreaterThan(s.body.count, 60_000)
        let text = Skills.text(s, limit: 26_000)
        XCTAssertLessThan(text.count, 26_000 + 6_000, "the start plus the note and headings")
        XCTAssertTrue(text.contains("Read this first."))
        XCTAssertTrue(text.contains("/tmp/skills/big/SKILL.md"))
        XCTAssertTrue(text.contains("## Section 150"), "the headings of the part left out are listed")
        XCTAssertTrue(text.contains("more headings"))
        XCTAssertFalse(text.contains(String(repeating: "x", count: 300) + "\n## Section 200\n" + String(repeating: "x", count: 300)))
    }

    func testAShortSkillOrNoLimitIsWhole() {
        let s = bigSkill()
        XCTAssertEqual(Skills.text(s), Skills.text(s, limit: 1_000_000))
        XCTAssertFalse(Skills.text(s).contains("longer than this conversation"))
    }

    /// Qwen3.6's real KV (22.5 KB per token with its MTP layer) gives a Mac with 32 GB 32K of context again.
    func testQwen36On32GBGets32K() throws {
        var idx = GGUFIndex()
        idx.metadata["general.architecture"] = "qwen35moe"
        idx.metadata["qwen35moe.block_count"] = UInt32(41)
        idx.tensors = [GGUFIndex.Tensor(name: "token_embd.weight", bytes: 2_597_331_456)]
            + (0..<40).map { GGUFIndex.Tensor(name: "blk.\($0).ffn_up_exps.weight", bytes: (22_652_396_032 - 2_597_331_456) / 40) }
        let m = SystemInfo(chip: "Apple M1 Max", physicalMemory: 32 << 30, performanceCores: 8,
                           gpuWorkingSet: (32 << 30) * 2 / 3, wiredLimitMB: 0, freeDisk: 500_000_000_000)
        XCTAssertEqual(MemoryPlanner.contextRoom(index: idx, system: m, vision: false), 32_768)
    }
}

/// The test version beside the installed app (the tests run as a normal app: there it changes nothing).
final class TestBuildTests: XCTestCase {
    func testTheNormalAppKeepsItsNames() throws {
        XCTAssertFalse(TestBuild.isActive)
        XCTAssertEqual(TestBuild.folderName, "MacAIMagic")
        XCTAssertEqual(MCPKeychain.service, "MacAIMagic connectors")
        XCTAssertFalse(try CommandSandbox.profile(.init(root: FileManager.default.temporaryDirectory)).contains("macaimagic.test"))
    }

    func testItsStartValuesTurnOffWhatWorksByItself() throws {
        let name = "macaimagic-testbuild", d = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        for k in TestBuild.off { d.set(true, forKey: k) }
        TestBuild.start(d)
        for k in TestBuild.off { XCTAssertFalse(d.bool(forKey: k), k) }
        // the engines take the port and the two after it: none may be the installed app's
        let own = Set([d.integer(forKey: "port"), d.integer(forKey: "port") + 1, d.integer(forKey: "port") + 2, d.integer(forKey: "sharePort")])
        XCTAssertEqual(own.count, 4)
        XCTAssertTrue(own.isDisjoint(with: [8080, 8081, 8082, 8090, 8091, 8092]))
    }

    func testTheInstalledAppsDataIsClosed() throws {
        let home = URL(fileURLWithPath: "/Users/iemand")
        XCTAssertTrue(TestBuild.isInstalledData("/Users/iemand/Library/Application Support/MacAIMagic/conversations.json", home: home))
        XCTAssertTrue(TestBuild.isInstalledData("/Users/iemand/Library/Application Support/macaimagic", home: home))
        XCTAssertFalse(TestBuild.isInstalledData("/Users/iemand/Library/Application Support/MacAIMagic Test/models", home: home))
        let p = try CommandSandbox.profile(.init(root: FileManager.default.temporaryDirectory), closed: TestBuild.installedData(home: home))
        XCTAssertTrue(p.contains("(subpath \"/Users/iemand/Library/Application Support/MacAIMagic\")"))
    }

    func testItLeavesTheInstalledAppsEnginesAlone() {
        let list = """
          100 1 /Applications/MacAIMagic.app/Contents/Resources/engine/llama-server --port 8080
          200 1 /Users/iemand/Applications/MacAIMagic Test.app/Contents/Resources/engine/llama-server --port 8180
        """
        XCTAssertEqual(EngineOrphans.pids(inProcessList: list, app: "/Users/iemand/Applications/MacAIMagic Test.app"), [200])
        XCTAssertEqual(EngineOrphans.pids(inProcessList: list), [100, 200])
    }
}

/// The portable build's folder and start values (the tests run as a normal app, so portable mode itself is off).
final class PortableTests: XCTestCase {
    func testTheDataFolderSitsNextToTheAppAndStartsOffline() {
        XCTAssertFalse(Portable.isActive)
        XCTAssertNil(Portable.dataRoot)
        let app = URL(fileURLWithPath: "/Volumes/KINGSTON/MacAIMagic Portable/MacAIMagic Portable.app")
        XCTAssertEqual(Portable.folder(nextTo: app).path, "/Volumes/KINGSTON/MacAIMagic Portable/MacAIMagic-data")
        let d = Portable.startDefaults(root: URL(fileURLWithPath: "/Volumes/KINGSTON/x/MacAIMagic-data"))
        for key in ["webSearch", "featureBrowser", "featureTelegram", "featureMail", "featureComputerUse", "heartbeat", "clusterAllowLAN"] {
            XCTAssertEqual(d[key] as? Bool, false, key)
        }
        XCTAssertEqual(d["port"] as? Int, 8090, "beside an installed MacAIMagic on 8080")
        XCTAssertEqual(d["workspace"] as? String, "/Volumes/KINGSTON/x/MacAIMagic-data/Werkmap")
        XCTAssertEqual(Portable.original(app), app, "a path that is not translocated stays as it is")
    }
}
