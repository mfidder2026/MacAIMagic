import Foundation

// The Studio's harness: what lies around the models so that they learn from each other, check each other and get to
// the best result. After "harness engineering" (best-of-Agent-Harnesses, comparisons/harness-engineering.md):
// - a mistake made once becomes a lesson every later agent reads (StudioLessons);
// - a fixed check that gives the same answer every time runs after each agent, so a report "it works" always comes
//   with a real build or test (StudioCheck);
// - a step can be tried twice at once, each attempt in its own git worktree and on another model, and the attempt that
//   passes the check is kept (StudioAttempts);
// - the state lives in plain files and git, which the Studio screen reads (StudioBoard).

/// What the team learned: one line per lesson, in LESSONS.md in the project folder, and the lessons for every project
/// in the Studio's own folder. A new agent gets them with its task.
enum StudioLessons {
    static let fileName = "LESSONS.md"
    static var global: URL { Paths.studioRoles.appendingPathComponent(fileName) }

    static func file(in folder: URL) -> URL { folder.appendingPathComponent(fileName) }

    /// The lessons in a file: its lines that start with "- ".
    static func read(_ url: URL) -> [String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.components(separatedBy: "\n").compactMap { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("- ") else { return nil }
            // without the name of the agent that wrote it ("_(tester-1)_")
            return String(t.dropFirst(2)).replacing(#/\s*_\([^)]*\)_$/#, with: "").trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
    }

    /// Adds a lesson, unless the file already has it. Returns false for an empty or known lesson.
    @discardableResult
    static func add(_ lesson: String, by agent: String, to url: URL, title: String) -> Bool {
        let text = lesson.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 8 else { return false }
        guard !read(url).contains(where: { $0.lowercased() == text.lowercased() }) else { return false }
        var current = (try? String(contentsOf: url, encoding: .utf8)) ?? "# \(title)\n\n"
        if !current.hasSuffix("\n") { current += "\n" }
        current += "- \(text) _(\(agent))_\n"
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? current.write(to: url, atomically: true, encoding: .utf8)) != nil
    }

    /// The lessons that go with a new task: the newest of the project and of all projects.
    static func forTask(folder: URL, global: URL = StudioLessons.global) -> String {
        let own = Array(read(file(in: folder)).suffix(30))
        let all = Array(read(global).suffix(15))
        guard !own.isEmpty || !all.isEmpty else { return "" }
        var text = "\n\n## Lessons of the team\nEach one comes from a mistake made earlier; do not make it again.\n"
        text += (own + all.filter { !own.contains($0) }).map { "- \($0)" }.joined(separator: "\n")
        return text
    }
}

/// The project's fixed check: a command (build, tests) that says by its exit code whether the work holds.
enum StudioCheck {
    struct Result: Equatable {
        var passed: Bool
        var output: String
        var seconds: Double
    }

    /// Runs the check in `folder`. Passed: exit code 0.
    static func run(_ command: String, in folder: URL, timeout: Int = 600) async -> Result {
        let started = Date()
        let text = await WorkspaceTools.runShell(command, in: folder, timeout: timeout, sandbox: CommandSandbox.policy(folder))
        return Result(passed: text.hasSuffix("[exit code 0]"), output: tail(text, lines: 40), seconds: Date().timeIntervalSince(started))
    }

    static func tail(_ text: String, lines: Int) -> String {
        let all = text.components(separatedBy: "\n")
        return all.count <= lines ? text : "…\n" + all.suffix(lines).joined(separator: "\n")
    }

    /// The check's result as the director reads it beside an agent's report.
    static func report(_ r: Result, command: String) -> String {
        (r.passed ? "Harness check `\(command)`: PASSED" : "Harness check `\(command)`: FAILED")
            + String(format: " (%.0f s)", r.seconds) + (r.passed ? "" : "\n```\n\(r.output)\n```")
    }
}

/// Two (or three) attempts at one step, each in a git worktree of its own outside the project folder.
enum StudioAttempts {
    static var root: URL { Paths.appSupport.appendingPathComponent("StudioAttempts", isDirectory: true) }

    /// git in `folder`; the output and whether it worked. Inside the fence too: git runs the hooks and programs that the
    /// project's own .git names, and the agents can write those.
    static func git(_ args: [String], in folder: URL) async -> (ok: Bool, out: String) {
        let text = await WorkspaceTools.runShell("", in: folder, timeout: 120, executable: "/usr/bin/git", arguments: args,
                                                 sandbox: CommandSandbox.policy(folder, writable: [root]))
        let ok = text.hasSuffix("[exit code 0]")
        let out = text.replacingOccurrences(of: "\n[exit code 0]", with: "").replacingOccurrences(of: "(no output)", with: "")
        return (ok, out.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Why attempts cannot start in `folder`, or nil: it must be a git repository with everything committed, or the
    /// attempts would miss the work that is not.
    static func refusal(_ folder: URL) async -> String? {
        guard await git(["rev-parse", "--verify", "HEAD"], in: folder).ok else {
            return "Attempts need a git repository with at least one commit in the project folder. Run git init, git add -A and git commit first."
        }
        let status = await git(["status", "--porcelain"], in: folder)
        if !status.out.isEmpty {
            return "The project folder has changes that are not committed, and the attempts would not have them:\n\(status.out.prefix(800))\nCommit them first (git add -A && git commit -m \"...\"), then start the attempts again."
        }
        return nil
    }

    /// A worktree for one attempt, on a new branch from HEAD.
    static func create(_ folder: URL, project: String, name: String) async throws -> (path: URL, branch: String) {
        let path = root.appendingPathComponent(project, isDirectory: true).appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: path.path) {
            _ = await git(["worktree", "remove", "--force", path.path], in: folder)
            try? FileManager.default.removeItem(at: path)
        }
        let branch = "studio/\(name)-\(UUID().uuidString.prefix(6).lowercased())"
        let r = await git(["worktree", "add", "-b", branch, path.path, "HEAD"], in: folder)
        guard r.ok else { throw StudioError("git worktree add: \(r.out)") }
        return (path, branch)
    }

    /// Commits what an attempt made, so it can be compared and merged. Returns the change in short (git diff --stat).
    static func commit(_ path: URL, name: String) async -> String {
        _ = await git(["add", "-A"], in: path)
        _ = await git(["-c", "user.name=MacAIMagic Studio", "-c", "user.email=studio@macaimagic.local",
                       "commit", "-q", "--allow-empty", "-m", "Studio: attempt \(name)"], in: path)
        let stat = await git(["diff", "--stat", "HEAD~1", "HEAD"], in: path)
        return stat.out.isEmpty ? "(no changes)" : stat.out
    }

    /// Merges a chosen attempt into the project folder. Nil when it worked, else why not (the merge is undone).
    static func merge(_ folder: URL, branch: String, name: String) async -> String? {
        if let why = await refusal(folder) { return why }
        let r = await git(["-c", "user.name=MacAIMagic Studio", "-c", "user.email=studio@macaimagic.local",
                           "merge", "--no-ff", "--no-edit", "-m", "Studio: \(name) chosen", branch], in: folder)
        if r.ok { return nil }
        _ = await git(["merge", "--abort"], in: folder)
        return "The merge of \(name) did not go cleanly, so it was undone:\n\(r.out.prefix(1500))"
    }

    /// Removes an attempt's worktree and branch.
    static func remove(_ folder: URL, path: URL, branch: String) async {
        _ = await git(["worktree", "remove", "--force", path.path], in: folder)
        try? FileManager.default.removeItem(at: path)
        _ = await git(["branch", "-D", branch], in: folder)
    }

    /// The group an attempt belongs to: "programmeur-3a" → "programmeur-3".
    static func group(of name: String) -> String {
        guard let last = name.last, ["a", "b", "c"].contains(last), name.dropLast().last?.isNumber == true else { return name }
        return String(name.dropLast())
    }
}

/// What the Studio screen shows of a project: the "Klaar als" checks with their last result, the rounds in git and the
/// lessons. Read from the files the team writes.
struct StudioBoard: Equatable {
    struct Check: Equatable, Identifiable {
        var id: Int
        var text: String
        /// true PASS, false FAIL, nil not tested yet.
        var passed: Bool?
    }

    struct Commit: Equatable, Identifiable {
        var id: String
        var subject: String
        var age: String
    }

    var checks: [Check] = []
    var commits: [Commit] = []
    var lessons: [String] = []

    var passed: Int { checks.filter { $0.passed == true }.count }
    var failed: Int { checks.filter { $0.passed == false }.count }

    /// The numbered list under "Klaar als" (or "Done when") in DESIGN.md.
    static func checks(design: String) -> [(Int, String)] {
        var out: [(Int, String)] = []
        var inList = false
        for line in design.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            let lower = t.lowercased()
            if lower.contains("klaar als") || lower.contains("done when") || lower.contains("klaar-als") {
                inList = true
                out = []
                continue
            }
            guard inList else { continue }
            if t.hasPrefix("#") && !out.isEmpty { break }
            guard let m = t.firstMatch(of: #/^(?:\*\*)?(\d{1,3})[.)](?:\*\*)?\s+(.+)$/#) else { continue }
            let text = String(m.2).replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            out.append((Int(m.1) ?? 0, text))
        }
        return out
    }

    /// PASS or FAIL per number in TESTREPORT.md: the first number on a line and the first PASS or FAIL on it. A later
    /// line about the same number wins.
    static func results(report: String) -> [Int: Bool] {
        var out: [Int: Bool] = [:]
        for line in report.components(separatedBy: "\n") {
            guard let status = line.firstMatch(of: #/\b(PASS|FAIL)\b/#),
                  let number = line.firstMatch(of: #/(?:^|[^\w$#.])(\d{1,3})(?![\d.,]?\d)/#) else { continue }
            out[Int(number.1) ?? 0] = status.1 == "PASS"
        }
        return out
    }

    /// The board of a project folder (reads files and git; call it off the main thread).
    static func load(_ folder: URL) async -> StudioBoard {
        var board = StudioBoard()
        let design = (try? String(contentsOf: folder.appendingPathComponent("DESIGN.md"), encoding: .utf8)) ?? ""
        let report = (try? String(contentsOf: folder.appendingPathComponent("TESTREPORT.md"), encoding: .utf8)) ?? ""
        let results = results(report: report)
        board.checks = checks(design: design).map { Check(id: $0.0, text: $0.1, passed: results[$0.0]) }
        board.lessons = StudioLessons.read(StudioLessons.file(in: folder))
        if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) {
            let log = await StudioAttempts.git(["log", "-n", "12", "--pretty=format:%h%x09%s%x09%ar"], in: folder)
            if log.ok {
                board.commits = log.out.components(separatedBy: "\n").compactMap { line in
                    let p = line.components(separatedBy: "\t")
                    return p.count == 3 ? Commit(id: p[0], subject: p[1], age: p[2]) : nil
                }
            }
        }
        return board
    }
}
