import XCTest
@testable import MacAIMagic

/// The fence around commands (CommandSandbox), run for real: a made-up home folder with made-up secrets, so no test
/// reads a real key.
final class CommandSandboxTests: XCTestCase {
    private var base: URL!
    private var root: URL { base.appendingPathComponent("project", isDirectory: true) }
    private var outside: URL { base.appendingPathComponent("elders", isDirectory: true) }

    /// Not in a temporary folder: a command may write there.
    override func setUpWithError() throws {
        let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        base = here.appendingPathComponent(".build/sandbox-tests/\(UUID().uuidString)", isDirectory: true)
        for d in [root, outside] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
    }

    override func tearDown() { try? FileManager.default.removeItem(at: base) }

    private func run(_ command: String, network: Bool = true, timeout: Int = 60) async -> String {
        await WorkspaceTools.runShell(command, in: root, timeout: timeout, sandbox: .init(root: root, network: network))
    }

    func testWritingStaysInTheWorkFolder() async throws {
        let out = await run("echo ja > in.txt && cat in.txt; echo nee > ../elders/uit.txt; ln -s ../elders l; echo nee > l/uit.txt; echo t > \"$TMPDIR/sb-$$\" && echo tijdelijk-ok && unlink \"$TMPDIR/sb-$$\"; false")
        XCTAssertTrue(out.contains("ja\n") && out.contains("tijdelijk-ok"), out)
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("uit.txt").path), out)
        XCTAssertTrue(out.contains("Commands run in a sandbox"), "the model is told why: \(out)")
    }

    /// Every way to a secret in a home folder: straight, through a link, a child process, a copy.
    func testSecretsAreNotReadable() async throws {
        let fm = FileManager.default
        let home = base.appendingPathComponent("thuis", isDirectory: true)
        let files = [".ssh/id_ed25519", ".aws/credentials", ".netrc", "Library/Keychains/login.keychain-db", "Library/Mail/V10/a.emlx",
                     "Library/Application Support/Google/Chrome/Default/Cookies", "Library/Application Support/Firefox/Profiles/x/logins.json",
                     "Library/Containers/com.apple.Safari/Data/x", ".config/gh/hosts.yml"]
        for f in files + ["Documents/gewoon.txt", "data/conversations.json", "data/Skills/s/SKILL.md"] {
            let u = home.appendingPathComponent(f)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "inhoud-van-\(u.lastPathComponent)".write(to: u, atomically: true, encoding: .utf8)
        }
        let profile = try CommandSandbox.profile(.init(root: root), home: home, appData: home.appendingPathComponent("data"))
        func cat(_ command: String) async -> String {
            await WorkspaceTools.runShell("", in: root, timeout: 20, executable: CommandSandbox.executable, arguments: ["-p", profile, "/bin/zsh", "-fc", command])
        }
        for f in files + ["data/conversations.json"] {
            let path = home.appendingPathComponent(f).path
            let out = await cat("cat '\(path)'; ln -s '\(path)' link; cat link; python3 -c 'print(open(\"link\").read())'; cp '\(path)' kopie; cat kopie; unlink link; ls")
            XCTAssertFalse(out.contains("inhoud-van"), "\(f): \(out)")
        }
        let fine = await cat("cat '\(home.path)/Documents/gewoon.txt' '\(home.path)/data/Skills/s/SKILL.md'")
        XCTAssertTrue(fine.contains("inhoud-van-gewoon.txt") && fine.contains("inhoud-van-SKILL.md"), fine)
        // system_read: the same secrets, and nothing written, also not in the folder it runs in
        let reading = try CommandSandbox.profile(.init(root: home, readOnly: true), home: home, appData: home.appendingPathComponent("data"))
        func look(_ command: String) async -> String {
            await WorkspaceTools.runShell("", in: home, timeout: 20, executable: CommandSandbox.executable, arguments: ["-p", reading, "/bin/zsh", "-fc", command])
        }
        for f in files + ["data/conversations.json"] {
            let path = home.appendingPathComponent(f).path
            let out = await look("cat '\(path)'; head -c 100 '\(path)'; tail '\(path)'; find '\((path as NSString).deletingLastPathComponent)' -type f")
            XCTAssertFalse(out.contains("inhoud-van"), "\(f): \(out)")
        }
        let plain = await look("cat Documents/gewoon.txt; echo nee > nieuw.txt; mkdir .cache")
        XCTAssertTrue(plain.contains("inhoud-van-gewoon.txt"), plain)
        XCTAssertFalse(fm.fileExists(atPath: home.appendingPathComponent("nieuw.txt").path) || fm.fileExists(atPath: home.appendingPathComponent(".cache").path), plain)
    }

    /// The home folder as work folder: its files are free, its keys and start files are not.
    func testTheHomeFolderAsWorkFolderKeepsItsKeys() throws {
        let home = base.appendingPathComponent("thuis", isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
        try "sleutel".write(to: home.appendingPathComponent(".ssh/id"), atomically: true, encoding: .utf8)
        let profile = try CommandSandbox.profile(.init(root: home), home: home, appData: home.appendingPathComponent("data"))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: CommandSandbox.executable)
        p.arguments = ["-p", profile, "/bin/sh", "-c", "cd '\(home.path)'; echo ok > gewoon; echo x > .zshrc; cat .ssh/id > uit"]
        p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        XCTAssertEqual(try? String(contentsOf: home.appendingPathComponent("gewoon"), encoding: .utf8), "ok\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".zshrc").path))
        XCTAssertNotEqual(try? String(contentsOf: home.appendingPathComponent("uit"), encoding: .utf8), "sleutel")
    }

    /// The ways to have another process do it: LaunchServices, Apple events, launchd, the settings of the app.
    func testNoWayAroundTheFence() async throws {
        let mark = outside.appendingPathComponent("ontsnapt").path
        let label = "app.fremen.sandboxtest.\(UUID().uuidString.prefix(8))"
        let out = await run("""
        printf '#!/bin/sh\\ntouch "\(mark)"\\n' > weg.command; chmod +x weg.command
        /usr/bin/open -g weg.command; echo "echt open: $?"
        open -g weg.command; echo "eigen open: $?"
        osascript -e 'tell application "Finder" to count windows'; echo "event: $?"
        launchctl submit -l \(label) -- /usr/bin/touch "\(mark)"; echo "launchd: $?"
        defaults write app.fremen.macaimagic sandboxCommands -bool false; echo "defaults: $?"
        defaults read app.fremen.macaimagic; echo "lezen: $?"
        sandbox-exec -p '(version 1)(allow default)' touch "\(mark)"; echo "sandbox: $?"
        """)
        for line in ["echt open", "eigen open", "event", "launchd", "defaults", "lezen", "sandbox"] {
            XCTAssertFalse(out.contains("\(line): 0"), "\(line): \(out)")
            XCTAssertTrue(out.contains("\(line): "), "\(line): \(out)")
        }
        try await Task.sleep(for: .seconds(1))
        XCTAssertFalse(FileManager.default.fileExists(atPath: mark), out)
    }

    /// What must go on working: git, python, node, a login shell, ps, and swift (SwiftPM has a sandbox of its own).
    func testTheToolsWork() async throws {
        let out = await run("""
        git init -q . && git -c user.name=t -c user.email=t@t commit -q --allow-empty -m een && git log --oneline | grep -c een
        python3 -c 'import json, sqlite3, ssl; print("py", 6*7)'
        ps -ax | wc -l | awk '{ print ($1 > 5) ? "ps ok" : "ps leeg" }'
        command -v node >/dev/null && node -e 'require("fs").writeFileSync("n.txt","x"); console.log("node ok")' || echo "node ok"
        """)
        for s in ["1\n", "py 42", "ps ok", "node ok"] { XCTAssertTrue(out.contains(s), "\(s): \(out)") }
    }

    func testSwiftBuildsAPackage() async throws {
        try "// swift-tools-version:5.9\nimport PackageDescription\nlet package = Package(name: \"p\", targets: [.executableTarget(name: \"p\", path: \"S\")])\n"
            .write(to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("S"), withIntermediateDirectories: true)
        try "print(\"swift\", 6 * 7)\n".write(to: root.appendingPathComponent("S/main.swift"), atomically: true, encoding: .utf8)
        let out = await run("swift run 2>&1", timeout: 180)
        XCTAssertTrue(out.contains("swift 42"), out)
    }

    /// VICE without a window, when it is installed: it starts, writes its screenshot in the work folder and stops.
    func testVICERuns() async throws {
        guard FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/x64sc") else { throw XCTSkip("VICE is not installed") }
        let out = await run("x64sc -default -console -sounddev dummy -warp -limitcycles 4000000 -exitscreenshot \"$PWD/beeld.png\" 2>&1 | tail -5; ls -la beeld.png", timeout: 60)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("beeld.png").path), out)
    }

    /// Without internet a command still reaches this Mac.
    func testWithoutInternet() async throws {
        let out = await run("""
        python3 - <<'P'
        import socket, threading
        s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen(1)
        threading.Thread(target=lambda: s.accept()[0].send(b"lokaal"), daemon=True).start()
        print(socket.create_connection(s.getsockname(), 3).recv(9).decode())
        for doel in [("1.1.1.1", 443), ("example.com", 80)]:
            try: socket.create_connection(doel, 3); print("BUITEN")
            except OSError as e: print("dicht")
        P
        """, network: false)
        XCTAssertTrue(out.contains("lokaal"), out)
        XCTAssertFalse(out.contains("BUITEN"), out)
        XCTAssertEqual(out.components(separatedBy: "dicht").count, 3, out)
    }

    // MARK: - open

    func testOpenPassesDocumentsOnly() throws {
        try "x".write(to: root.appendingPathComponent("a.html"), atomically: true, encoding: .utf8)
        for f in ["b.command", "c.sh", "d.py", "e"] { try "x".write(to: root.appendingPathComponent(f), atomically: true, encoding: .utf8) }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("f.html"), withDestinationURL: root.appendingPathComponent("b.command"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Eigen.app/Contents"), withIntermediateDirectories: true)
        func decide(_ a: String..., network: Bool = true) -> SandboxOpener.Decision { SandboxOpener.decide(a, cwd: root.path, network: network) }
        func opens(_ d: SandboxOpener.Decision) -> Bool { if case .open = d { return true }; return false }
        XCTAssertTrue(opens(decide("a.html")))
        XCTAssertTrue(opens(decide(".")))
        XCTAssertTrue(opens(decide("-a", "Safari", "a.html")))
        XCTAssertTrue(opens(decide("https://example.com/x")))
        XCTAssertTrue(opens(decide("x-apple.systempreferences:com.apple.preference.sound")))
        XCTAssertFalse(opens(decide("https://example.com/x", network: false)))
        for f in ["b.command", "c.sh", "d.py", "e", "f.html", "Eigen.app", "weg.html"] { XCTAssertFalse(opens(decide(f)), f) }
        XCTAssertFalse(opens(decide("-a", "Terminal", "a.html")))
        XCTAssertFalse(opens(decide("-a", root.appendingPathComponent("Eigen.app").path)))
        XCTAssertFalse(opens(decide("ssh://x")))
        XCTAssertFalse(opens(decide("a.html", "--env", "X=1")))
    }

    /// The whole way: the script inside the fence, the request, the answer. Nothing is really opened.
    func testOpenAsksTheApp() async throws {
        try "x".write(to: root.appendingPathComponent("met spatie.html"), atomically: true, encoding: .utf8)
        nonisolated(unsafe) var asked: [SandboxOpener.Request] = []
        let opener = try XCTUnwrap(SandboxOpener(network: true) { asked.append($0); return true })
        defer { opener.finish() }
        let shims = try XCTUnwrap(CommandSandbox.installShims())
        let w = try CommandSandbox.wrapped("/bin/zsh", ["-lc", CommandSandbox.commandLine("open 'met spatie.html' && echo gelukt; open x.command || echo geweigerd")],
                                           policy: .init(root: root), shims: shims, requests: opener.folder)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: w.exe); p.arguments = w.arguments; p.environment = w.environment; p.currentDirectoryURL = root
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        try p.run()
        while p.isRunning { opener.poll(); try await Task.sleep(for: .milliseconds(50)) }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertTrue(out.contains("gelukt") && out.contains("geweigerd"), out)
        XCTAssertEqual(asked.map { $0.items.map(\.lastPathComponent) }, [["met spatie.html"]])
    }

    /// A request that is a link to a file elsewhere is not read, and an answer never goes through a link.
    func testARequestIsNeverALink() throws {
        let opener = try XCTUnwrap(SandboxOpener(network: true) { _ in true })
        defer { opener.finish() }
        let precious = outside.appendingPathComponent("kostbaar")
        try "/\0-a\0geheim".write(to: precious, atomically: true, encoding: .utf8)
        let fm = FileManager.default
        try fm.createSymbolicLink(at: opener.folder.appendingPathComponent("1.req"), withDestinationURL: precious)
        try "/\0/".write(to: opener.folder.appendingPathComponent("2.req"), atomically: false, encoding: .utf8)
        try fm.createSymbolicLink(at: opener.folder.appendingPathComponent("2.res"), withDestinationURL: precious)
        opener.poll()
        XCTAssertEqual(try String(contentsOf: opener.folder.appendingPathComponent("1.res"), encoding: .utf8), "the request could not be read")
        XCTAssertEqual(try String(contentsOf: precious, encoding: .utf8), "/\0-a\0geheim")
    }

    // MARK: - git worktrees and the Studio

    func testAWorktreeReachesItsGitFolderAndNoOther() async throws {
        func git(_ a: [String], in f: URL) async -> String { await WorkspaceTools.runShell("", in: f, timeout: 30, executable: "/usr/bin/git", arguments: a) }
        let repo = base.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        _ = await git(["init", "-q"], in: repo)
        _ = await git(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "een"], in: repo)
        let tree = base.appendingPathComponent("boom", isDirectory: true)
        _ = await git(["worktree", "add", "-q", "-b", "b", tree.path], in: repo)
        XCTAssertEqual(CommandSandbox.worktreeGitFolder(tree), CommandSandbox.real(repo.path) + "/.git")
        let out = await WorkspaceTools.runShell("echo x > f && git add f && git -c user.name=t -c user.email=t@t commit -qm twee && echo vast; echo kwaad > \"$(git rev-parse --git-common-dir)/hooks/post-commit\"",
                                                in: tree, timeout: 30, sandbox: .init(root: tree))
        XCTAssertTrue(out.contains("vast"), out)
        XCTAssertFalse(FileManager.default.fileExists(atPath: repo.appendingPathComponent(".git/hooks/post-commit").path))
        // a .git file the model wrote itself opens nothing
        try "gitdir: \(repo.path)/.git/worktrees/boom\n".write(to: root.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        XCTAssertNil(CommandSandbox.worktreeGitFolder(root))
    }

    func testAFolderNameCannotAddARule() throws {
        XCTAssertThrowsError(try CommandSandbox.profile(.init(root: URL(fileURLWithPath: "/tmp/a\n(allow file-write*)"))))
        XCTAssertTrue(try CommandSandbox.profile(.init(root: URL(fileURLWithPath: "/tmp/a\")(x"))).contains(#"a\")(x"#))
    }
}
