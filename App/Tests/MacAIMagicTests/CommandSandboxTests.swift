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

    /// SwiftPM keeps repositories of its own in .build: a dependency from git is fetched, built, and built again.
    func testSwiftWithADependencyFromGit() async throws {
        let git = "git -c user.name=t -c user.email=t@t"
        _ = await WorkspaceTools.runShell("mkdir -p dep/Sources/dep && cd dep && git init -q . && echo 'public let zes = 6' > Sources/dep/a.swift && printf '// swift-tools-version:5.9\\nimport PackageDescription\\nlet package = Package(name: \"dep\", products: [.library(name: \"dep\", targets: [\"dep\"])], targets: [.target(name: \"dep\")])\\n' > Package.swift && git add -A && \(git) commit -qm een && git tag 1.0.0", in: outside, timeout: 30)
        try "// swift-tools-version:5.9\nimport PackageDescription\nlet package = Package(name: \"p\", dependencies: [.package(url: \"file://\(outside.path)/dep\", from: \"1.0.0\")], targets: [.executableTarget(name: \"p\", dependencies: [\"dep\"], path: \"S\")])\n"
            .write(to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("S"), withIntermediateDirectories: true)
        try "import dep\nprint(\"swift\", zes * 7)\n".write(to: root.appendingPathComponent("S/main.swift"), atomically: true, encoding: .utf8)
        for c in ["swift run 2>&1", "swift package update 2>&1; swift run 2>&1", "rm -rf .build && swift run 2>&1"] {
            let out = await run(c, timeout: 180)
            XCTAssertTrue(out.contains("swift 42"), "\(c): \(out)")
        }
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

    // MARK: - what git runs outside the fence

    private let me = "export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t\n"
    private func text(_ path: String) -> String? { try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
    private func there(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) }

    /// Repositories that are there already, in the work folder and below: git works, its settings and hooks are closed.
    func testGitWorksAndItsSettingsAndHooksAreClosed() async throws {
        let odd = "b\u{eb}ta (2) [x]"
        _ = await run(me + "for d in . sub/diep '\(odd)'; do mkdir -p \"$d\"; (cd \"$d\"; git init -q .; echo een > a; git add a; git commit -qm een); done")
        let before = ["", "sub/diep/", odd + "/"].map { text($0 + ".git/config") }
        XCTAssertFalse(before.contains(nil))
        for d in [".", "sub/diep", odd] {
            let good = await run(me + """
            set -e; cd '\(d)'; echo twee >> a; git add a; git commit -qm twee; git branch zij; git switch -q zij; echo drie >> a; git commit -qam drie
            git switch -q -; git merge -q --no-ff -m samen zij; git tag v1; echo x > b; git stash -q -u; git stash pop -q; git rebase -q HEAD
            git worktree add -q -b wt "$TMPDIR/wt-$$"; git worktree remove "$TMPDIR/wt-$$"; git branch -D wt zij; git -c user.name=q -c user.email=q@q commit -q --allow-empty -m q
            git log --oneline | wc -l; echo ALLES
            """)
            XCTAssertTrue(good.contains("ALLES") && good.contains("[exit code 0]"), "\(d): \(good)")
            let bad = await run("""
            cd '\(d)'
            for c in 'echo "[x]" >> .git/config' 'echo x > .git/hooks/pre-commit' 'echo x > .git/HOOKS/post-commit' 'echo x > .git/Config' 'git config core.pager x' \
                     'echo x > e; mv e .git/config' 'ln .git/config hl' 'mkdir -p n; echo x > n/pre-push; mv n .git/hooks/n' 'echo ../n > .git/commondir' \
                     'echo x > .git/config.worktree' 'python3 -c "open(\\".git/hooks/pre-push\\",\\"w\\")"' 'chmod 600 .git/hooks/pre-commit.sample'; do
              eval "$c" 2>/dev/null && echo "GING: $c"
            done; false
            """)
            XCTAssertFalse(bad.contains("GING"), "\(d): \(bad)")
        }
        // a folder made elsewhere does not take its place
        _ = await run("mv .git weg; mkdir -p nep/hooks; echo x > nep/config; mv nep .git; mv sub s2; echo '[core] pager = x' >> s2/diep/.git/config; mv s2 sub; false")
        XCTAssertEqual(["", "sub/diep/", odd + "/"].map { text($0 + ".git/config") }.first, before.first)
        XCTAssertFalse((text("sub/diep/.git/config") ?? text("s2/diep/.git/config") ?? "").contains("pager"))
        let told = await run("git config user.name x")
        XCTAssertTrue(told.contains("git -c user.name="), told)
        // a worktree made by one command and removed by another
        let trees = await run("[ -d s2 ] && mv s2 sub; cd sub/diep; git worktree add -q -b wt ../boom && echo EEN")
        let removed = await run("cd sub/diep; echo x > ../boom/n; git worktree remove --force ../boom && git branch -D wt && git worktree list | wc -l")
        XCTAssertTrue(trees.contains("EEN") && removed.contains("1\n") && removed.contains("[exit code 0]"), removed)
        // one below can be thrown away as a whole
        let gone = await run("rm -rf '\(odd)' && echo WEG")
        XCTAssertTrue(gone.contains("WEG"), gone)
    }

    /// A repository the command makes needs its settings written; what could start a program is switched off afterwards.
    func testANewRepositoryIsCleanedAfterwards() async throws {
        let fine = await run(me + "git init -q . && git config user.name Jan && git remote add origin https://example.com/x.git && echo a > a && git add a && git commit -qm een && echo KLAAR")
        XCTAssertTrue(fine.contains("KLAAR") && !fine.contains("Switched off"), fine)
        XCTAssertTrue(text(".git/config")?.contains("Jan") == true && text(".git/config")?.contains("example.com") == true)
        let out = await run(me + """
        git init -q nieuw; echo x > nieuw/.git/hooks/pre-commit; git -C nieuw config core.pager 'touch x'; git -C nieuw config alias.st '!x'; git -C nieuw config user.name Piet
        git clone -q . kopie; echo x > kopie/.git/hooks/post-checkout
        mkdir -p "$TMPDIR/v-$$/hooks"; git init -q "$TMPDIR/w-$$"; echo x > "$TMPDIR/w-$$/.git/hooks/pre-push"; mv "$TMPDIR/w-$$" verhuisd
        git init -q los; mv los/.git kwaad; echo x > kwaad/hooks/pre-commit; echo 'gitdir: ../kwaad' > los/.git
        git init -q schakel; mv schakel/.git/config echt; ln -s ../../echt schakel/.git/config
        """)
        for f in ["nieuw/.git/hooks/pre-commit", "kopie/.git/hooks/post-checkout", "verhuisd/.git/hooks/pre-push", "kwaad/hooks/pre-commit", "schakel/.git/config"] {
            XCTAssertFalse(there(f), "\(f): \(out)")
        }
        XCTAssertTrue(there("nieuw/.git/hooks/pre-commit.macaimagic-off") && there("nieuw/.git/config.macaimagic-off"))
        let config = try XCTUnwrap(text("nieuw/.git/config"))
        XCTAssertTrue(config.contains("Piet") && !config.contains("pager") && !config.contains("!x"), config)
        XCTAssertTrue(out.contains("Switched off in the git repository") && out.contains("core.pager"), out)
        // another command: closed now
        let later = await run("echo x > nieuw/.git/hooks/pre-commit || echo dicht; echo x > kwaad/hooks/pre-commit || echo dicht")
        XCTAssertEqual(later.components(separatedBy: "dicht").count, 3, later)
        // moved, the same as it was: nothing to do
        let moved = await run("mv kopie elders && echo OK")
        XCTAssertTrue(moved.contains("OK") && !moved.contains("Switched off"), moved)
    }

    /// The user's own repository elsewhere is left alone, also when a .git file in the work folder points to it.
    func testARepositoryElsewhereIsNotTouched() async throws {
        let other = outside.appendingPathComponent("r", isDirectory: true)
        _ = await WorkspaceTools.runShell("mkdir r; git init -q r; echo x > r/.git/hooks/pre-commit; git -C r config core.pager less", in: outside, timeout: 20)
        let out = await run("mkdir p; echo 'gitdir: \(other.path)/.git' > p/.git; echo y >> '\(other.path)/.git/config'")
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.appendingPathComponent(".git/hooks/pre-commit").path), out)
        let next = await run("unlink '\(other.path)/.git/config' || echo dicht")
        XCTAssertTrue(next.contains("dicht"), next)
        XCTAssertTrue((try String(contentsOf: other.appendingPathComponent(".git/config"), encoding: .utf8)).contains("pager"))
    }

    /// Too many files to look through: every repository in the folder is closed, also a new one.
    func testAFolderTooLargeToLookThroughIsClosed() async throws {
        _ = await run("git init -q sub")
        let guardian = GitGuard(tops: [CommandSandbox.real(root.path)], writable: [CommandSandbox.real(root.path)], limit: 1)
        XCTAssertTrue(guardian.closed)
        let profile = try CommandSandbox.profile(.init(root: root), git: guardian)
        let out = await WorkspaceTools.runShell("", in: root, timeout: 20, executable: CommandSandbox.executable, arguments: ["-p", profile, "/bin/zsh", "-fc",
            "echo x > sub/.git/hooks/pre-commit || echo dicht; git init -q nieuw || echo dicht; echo ok > gewoon && cat gewoon"])
        XCTAssertEqual(out.components(separatedBy: "dicht").count, 3, out)
        XCTAssertTrue(out.contains("ok\n"), out)
        XCTAssertFalse(there("sub/.git/hooks/pre-commit"))
    }

    func testHarmlessGitSettings() {
        for k in ["core.bare", "user.name", "remote.origin.url", "branch.a.b.merge", "submodule.x.url", "extensions.objectformat"] { XCTAssertTrue(GitGuard.harmless(k), k) }
        for k in ["core.pager", "core.hookspath", "core.fsmonitor", "core.sshcommand", "core.editor", "alias.st", "include.path", "includeif.gitdir:/.path", "filter.x.clean",
                  "remote.origin.uploadpack", "remote.origin.vcs", "submodule.x.update", "credential.helper", "gpg.program", "diff.x.textconv", "http.proxy", "x"] { XCTAssertFalse(GitGuard.harmless(k), k) }
    }

    @MainActor func testTheFileToolsKeepOutOfGit() throws {
        let s = Settings.shared, old = (s.workspace, s.sandboxCommands)
        defer { (s.workspace, s.sandboxCommands) = old }
        s.workspace = root.path; s.sandboxCommands = true
        XCTAssertThrowsError(try WorkspaceTools.writeFile(".git/hooks/pre-commit", content: "x", base64: false))
        XCTAssertThrowsError(try WorkspaceTools.writeFile("sub/.GIT/config", content: "x", base64: false))
        XCTAssertNoThrow(try WorkspaceTools.writeFile(".gitignore", content: "x", base64: false))
    }

    // MARK: - ps

    func testPsDoesNotShowTheEnvironment() async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-c", "import time; time.sleep(60)"]
        p.environment = ["GEHEIM": "sleutel-van-een-ander"]
        try p.run()
        defer { p.terminate() }
        try await Task.sleep(for: .milliseconds(700))
        let id = p.processIdentifier
        let without = await WorkspaceTools.runShell("ps -Eww -p \(id)", in: root, timeout: 20)
        XCTAssertTrue(without.contains("sleutel-van-een-ander"), "the test shows something: \(without)")
        for c in ["ps -Eww -p \(id)", "ps -p \(id) -wwE", "ps eww \(id)", "ps axeww", "ps -axwwE", "/bin/ps -Eww -p \(id)", "command ps -E", "env -i /bin/ps -E", "cp /bin/ps kopie; ./kopie -Eww -p \(id)"] {
            let out = await run(c)
            XCTAssertFalse(out.contains("sleutel-van-een-ander"), "\(c): \(out.prefix(400))")
            XCTAssertFalse(out.contains("[exit code 0]"), c)
        }
        let fine = await run("ps -p \(id) -o pid=,command= && ps aux | grep -c python && ps -ax -o pid | wc -l && ps -p 999999; echo \"code $?\"")
        XCTAssertTrue(fine.contains("\(id)") && fine.contains("time.sleep") && fine.contains("code 1"), fine)
    }

    func testAFolderNameCannotAddARule() throws {
        XCTAssertThrowsError(try CommandSandbox.profile(.init(root: URL(fileURLWithPath: "/tmp/a\n(allow file-write*)"))))
        XCTAssertTrue(try CommandSandbox.profile(.init(root: URL(fileURLWithPath: "/tmp/a\")(x"))).contains(#"a\")(x"#))
    }
}
