import Foundation
import AppKit
import UniformTypeIdentifiers

/// The fence around the commands the model runs (run_command, and the Studio's checks and git): macOS's own sandbox,
/// through `sandbox-exec`. The kernel keeps it, for the command and everything it starts, so an absolute path, a script
/// or a link does not get around it.
/// - Writing: only in the work folder, the temporary folders and the build caches.
/// - Reading: everything except keys, passwords, browser profiles, mail and the app's own data.
/// - Outside the fence: no app started by `open` or an Apple event (it would run without the fence), no launchd job.
///   `open` still works: a small script passes the request to the app, which opens documents and web addresses itself.
///   So does `ps`, which macOS runs in no sandbox: the app runs it, and refuses to show the environment of programs.
/// - The settings and hooks of git repositories: GitGuard.
///
/// After ShellSandboxProfile.swift of osaurus (github.com/osaurus-ai/osaurus, MIT: everything allowed, writes refused
/// outside the folder, paths as the kernel sees them) and the refused folders of sandbox-shell
/// (github.com/agentic-dev3o/sandbox-shell, MIT). See THIRD_PARTY_NOTICES.md.
enum CommandSandbox {
    static let executable = "/usr/bin/sandbox-exec"

    struct Policy: Equatable {
        /// The work folder: the command may write there.
        var root: URL
        /// More folders it may write in (the Studio's attempts).
        var writable: [URL] = []
        /// The internet; without it only this Mac (a test server, VICE's monitor).
        var network = true
        /// For system_read and the checks of a plan: the whole Mac may be read except the secrets, and only temporary
        /// folders written.
        var readOnly = false
    }

    /// The fence for a command in `root` as the user set it, or nil when it is switched off.
    static func policy(_ root: URL, writable: [URL] = []) -> Policy? {
        Settings.shared.sandboxCommands ? Policy(root: root, writable: writable, network: Settings.shared.sandboxNetwork) : nil
    }

    /// The fence for a command that only looks at this Mac, or nil when the fence is switched off.
    static func reading(in root: URL) -> Policy? {
        Settings.shared.sandboxCommands ? Policy(root: root, readOnly: true) : nil
    }

    // MARK: - folders

    /// Under the home folder: never read, never written.
    static let secrets = [
        // keys and sign-ins of tools
        ".ssh", ".gnupg", ".aws", ".azure", ".kube", ".docker", ".netrc", ".git-credentials", ".npmrc", ".yarnrc.yml", ".pypirc",
        ".password-store", ".vault-token", ".terraform.d", ".boto", ".s3cfg", ".pgpass", ".my.cnf", ".mongodb", ".railway",
        ".config/gh", ".config/gcloud", ".config/op", ".config/hub", ".config/sops", ".config/age", ".config/rclone", ".config/git/credentials",
        ".cargo/credentials", ".cargo/credentials.toml", ".gem/credentials", ".m2/settings.xml", ".gradle/gradle.properties", ".nuget/NuGet",
        ".cache/huggingface/token", ".cache/huggingface/stored_tokens", ".huggingface",
        // other assistants: their sign-ins and conversations
        ".claude", ".claude.json", ".claude.json.backup", ".codex", ".gemini", ".copilot", ".openclaw", ".pi", ".local/share/opencode",
        // what was typed in a terminal often holds a password
        ".zsh_history", ".zsh_sessions", ".bash_history", ".bash_sessions", ".python_history", ".node_repl_history", ".psql_history",
        // macOS: passwords, mail, messages, accounts, and the data of sandboxed apps (Safari, password managers)
        "Library/Keychains", "Library/Mail", "Library/Messages", "Library/Safari", "Library/Cookies", "Library/HTTPStorages",
        "Library/WebKit", "Library/Containers", "Library/Group Containers", "Library/Daemon Containers", "Library/Accounts",
        "Library/Calendars", "Library/Reminders", "Library/Passes", "Library/Finance", "Library/IdentityServices", "Library/Biome",
        "Library/Metadata/CoreSpotlight", "Library/Suggestions", "Library/PersonalizationPortrait",
        "Library/Application Support/AddressBook", "Library/Application Support/CallHistoryDB", "Library/Application Support/Knowledge",
        "Library/Preferences/app.fremen.macaimagic.plist", "Library/Preferences/app.fremen.macaimagic.portable.plist",
        // password managers, mail and chat apps outside a container
    ] + ["1Password", "Bitwarden", "KeePassXC", "LastPass", "Dashlane", "Enpass", "Proton Pass", "NordPass", "Thunderbird", "Signal",
         "Telegram Desktop", "Slack", "discord", "Claude", "Code/User/globalStorage", "Cursor/User/globalStorage", "OpenClaw", "ai.opencode.desktop",
         // browser profiles: cookies, saved passwords, history
         "Google", "Chromium", "BraveSoftware", "Firefox", "Mozilla", "zen", "LibreWolf", "Microsoft Edge", "Arc", "Dia", "Comet", "Vivaldi",
         "Orion", "com.operasoftware.Opera", "com.operasoftware.OperaGX"].map { "Library/Application Support/" + $0 }
      + ["Google", "Chromium", "BraveSoftware", "Firefox", "Mozilla", "Microsoft Edge", "Arc", "com.apple.Safari"].map { "Library/Caches/" + $0 }

    /// Under the home folder: what builds and package managers keep between two builds, and VICE's own settings.
    static let caches = [
        ".swiftpm", "Library/org.swift.swiftpm", "Library/Caches/org.swift.swiftpm", "Library/Developer/Xcode/DerivedData",
        ".npm", "Library/Caches/node-gyp", "Library/Caches/node", "Library/Caches/Yarn", ".yarn/berry", "Library/pnpm", "Library/Caches/pnpm",
        ".cache", "Library/Caches/pip", "Library/Caches/uv", "Library/Caches/pypoetry", "Library/Caches/ms-playwright", "Library/Caches/deno",
        "Library/Caches/go-build", "go/pkg", ".cargo/registry", ".cargo/git", ".gradle/caches", ".gradle/daemon", ".gradle/wrapper",
        ".m2/repository", ".nuget/packages", ".config/vice", ".local/state/vice", "Library/Caches/vice",
    ]

    /// Under the home folder: what another program runs or reads at its start. Refused also when the work folder is the
    /// home folder itself: a line in .zshrc would run outside the fence the next time the user opens Terminal.
    static let startup = [
        ".zshrc", ".zprofile", ".zshenv", ".zlogin", ".zlogout", ".bashrc", ".bash_profile", ".bash_login", ".profile", ".gitconfig", ".config/git",
        ".vimrc", ".hammerspoon", "Library/LaunchAgents", "Library/Preferences", "Library/Services", "Library/Scripts",
        "Library/Application Scripts", "Library/QuickLook", "Library/Input Methods", "Library/Internet Plug-Ins", "Library/ColorPickers",
    ]

    /// The path as the kernel matches it: /tmp is /private/tmp (resolvingSymlinksInPath leaves that out). The part that
    /// does not exist yet is kept.
    static func real(_ path: String) -> String {
        if let r = realpath(path, nil) { defer { free(r) }; return String(cString: r) }
        let url = URL(fileURLWithPath: path)
        guard url.pathComponents.count > 1 else { return path }
        let parent = real(url.deletingLastPathComponent().path)
        return (parent == "/" ? "" : parent) + "/" + url.lastPathComponent
    }

    private static func systemFolder(_ name: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(name, &buffer, buffer.count) > 0 else { return nil }
        return real(String(cString: buffer))
    }

    static var temporary: [String] {
        [systemFolder(_CS_DARWIN_USER_TEMP_DIR), systemFolder(_CS_DARWIN_USER_CACHE_DIR), real(NSTemporaryDirectory()), "/private/tmp", "/private/var/tmp"]
            .compactMap { $0 }
    }

    /// The git folder of a worktree, which lies outside the work folder (the Studio's attempts, `git worktree add`): git
    /// writes there. The `.git` file in the work folder is the model's to change, so it only counts when the git folder
    /// itself names this worktree, which nothing inside the fence can write.
    static func worktreeGitFolder(_ root: URL) -> String? {
        let link = root.appendingPathComponent(".git")
        guard let text = try? String(contentsOf: link, encoding: .utf8), text.hasPrefix("gitdir:") else { return nil }
        let own = real(text.dropFirst(7).trimmingCharacters(in: .whitespacesAndNewlines))
        let ownURL = URL(fileURLWithPath: own)
        let common = ownURL.deletingLastPathComponent().deletingLastPathComponent()
        guard ownURL.deletingLastPathComponent().lastPathComponent == "worktrees",
              let back = try? String(contentsOf: ownURL.appendingPathComponent("gitdir"), encoding: .utf8),
              real(back.trimmingCharacters(in: .whitespacesAndNewlines)) == real(link.path),
              FileManager.default.fileExists(atPath: common.appendingPathComponent("HEAD").path) else { return nil }
        return common.path
    }

    // MARK: - profile

    /// The profile in sandbox-exec's language. The last rule that fits an action decides.
    static func profile(_ policy: Policy, git guardian: GitGuard? = nil, home: URL = FileManager.default.homeDirectoryForCurrentUser, appData: URL = Paths.appSupport,
                        closed: [String] = TestBuild.isActive ? TestBuild.installedData() : []) throws -> String {
        func quoted(_ path: String) throws -> String {
            guard !path.contains(where: \.isNewline), !path.contains("\0") else { throw Failure.path(path) }
            return "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        func folders(_ paths: [String]) throws -> String { try paths.map { "(subpath \(try quoted($0)))" }.joined(separator: " ") }
        let home = real(home.path)
        let root = real(policy.root.path)
        let data = real(appData.path)
        let inHome = { (paths: [String]) in paths.map { home + "/" + $0 } }
        var writable = policy.readOnly ? temporary : [root] + policy.writable.map { real($0.path) } + temporary + inHome(caches)
        let git = policy.readOnly ? nil : worktreeGitFolder(policy.root)
        if let git { writable.append(git) }

        var p = """
        (version 1)
        (allow default)
        (deny file-write*)
        (allow file-write* \(try folders(writable)))
        (allow file-write* (literal "/dev/null") (literal "/dev/zero") (literal "/dev/dtracehelper") (literal "/dev/ptmx") (literal "/dev/tty") (regex #"^/dev/ttys[0-9]+$") (regex #"^/dev/fd/"))

        """
        if let g = guardian ?? gitGuard(policy) { p += try g.rules(quoted: quoted) }
        p += "(deny file-write* \(try folders(inHome(startup))))\n"
        // the app's own data (conversations, connectors with their keys): only what a command needs of it
        p += "(deny file-read* file-write* \(try folders([data])))\n"
        p += "(allow file-read* (literal \(try quoted(data))) \(try folders(["Skills", "Studio", "StudioAttempts", "Sandbox", "models"].map { data + "/" + $0 })))\n"
        let inside = policy.readOnly ? [] : ([root] + policy.writable.map { real($0.path) }).filter { $0.hasPrefix(data + "/") }
        if !inside.isEmpty { p += "(allow file-read* file-write* \(try folders(inside)))\n" }
        // recorded conversations are closed whatever the work folder is
        p += "(deny file-read* file-write* \(try folders([data + "/Meetings"])) (prefix \(try quoted(data + "/meetings.search.sqlite"))))\n"
        p += "(deny file-read* file-write* \(try folders(inHome(secrets))))\n"
        if !closed.isEmpty { p += "(deny file-read* file-write* \(try folders(closed.map(real))))\n(deny user-preference-read (preference-domain \"app.fremen.macaimagic.test\"))\n" }
        // the ways out: an app or a job started by another process runs without the fence
        p += """
        (deny lsopen)
        (deny appleevent-send)
        (deny job-creation)
        (deny user-preference-write)
        (deny user-preference-read (preference-domain "app.fremen.macaimagic") (preference-domain "app.fremen.macaimagic.portable"))
        (deny mach-lookup (global-name "com.apple.SecurityServer") (global-name "com.apple.securityd.xpc") (global-name "com.apple.securityd") (global-name "com.apple.secd"))
        (deny network-outbound (remote unix-socket (path-regex #"/(docker|com\\.apple\\.launchd\\.[^/]*/Listeners|agent\\.[0-9]+|S\\.gpg-agent.*)(\\.sock)?$")))
        \(policy.readOnly ? "(allow process-exec (with no-sandbox) (literal \"/usr/bin/top\"))" : "")

        """
        if !policy.network {
            p += """
            (deny network-outbound)
            (allow network-outbound (remote ip "localhost:*"))
            (allow network-outbound (remote unix-socket \(try folders([root] + temporary))))
            (deny network-inbound)
            (allow network-inbound (local ip "localhost:*"))
            (allow network-inbound (local unix-socket))

            """
        }
        return p
    }

    /// The git repositories this command can reach, looked up before it starts. Only looking needs none.
    static func gitGuard(_ policy: Policy) -> GitGuard? {
        guard !policy.readOnly else { return nil }
        let tops = [real(policy.root.path)] + policy.writable.map { real($0.path) }
        return GitGuard(tops: tops, writable: tops + temporary + (worktreeGitFolder(policy.root).map { [$0] } ?? []))
    }

    enum Failure: LocalizedError {
        case missing, path(String)
        var errorDescription: String? {
            switch self {
            case .missing: return "The sandbox of macOS (\(executable)) is missing, so the command was not run. The user can switch the sandbox off in Settings → Work folder."
            case .path(let p): return "The folder name \(p.debugDescription) cannot be used in the sandbox (a line break), so the command was not run."
            }
        }
    }

    // MARK: - starting

    /// What to start instead of `executable arguments`, with its environment. It throws rather than run without the fence.
    static func wrapped(_ exe: String, _ arguments: [String], policy: Policy, git: GitGuard? = nil, shims: URL?, requests: URL?,
                        environment: [String: String] = ProcessInfo.processInfo.environment) throws -> (exe: String, arguments: [String], environment: [String: String]) {
        guard FileManager.default.isExecutableFile(atPath: executable) else { throw Failure.missing }
        var env = environment
        // the key agent would sign with a key that cannot be read
        env["SSH_AUTH_SOCK"] = nil
        // npm stops when it may not read ~/.npmrc; without it it uses its defaults
        env["NPM_CONFIG_USERCONFIG"] = "/dev/null"
        env["MACAIMAGIC_SANDBOX"] = "1"
        env["MACAIMAGIC_ROOT"] = policy.root.path
        env["MACAIMAGIC_SHIMS"] = shims?.path
        env["MACAIMAGIC_OPEN"] = requests?.path
        return (executable, ["-p", try profile(policy, git: git), exe] + arguments, env)
    }

    /// zsh's login files put their own folders first, so the scripts come in front after them. On a line of its own:
    /// the command may start with anything.
    static func commandLine(_ command: String) -> String {
        "[[ -n $MACAIMAGIC_SHIMS ]] && export PATH=\"$MACAIMAGIC_SHIMS:$PATH\"\n" + command
    }

    /// What the model is told when the fence may be why a command failed. In the result, not in the system prompt: that
    /// would change the start of every conversation.
    static func note(_ output: String, policy: Policy) -> String? {
        let text = output.lowercased()
        if text.contains("could not lock config file") || text.contains(".git/hooks") || text.contains(".git/config") {
            return "[In a git repository that was already there, .git/config and .git/hooks cannot be changed from here: git would run what they name outside the sandbox. add, commit, branch, merge and worktree work. For a name in a commit use git -c user.name=... -c user.email=... commit. For a remote, a setting or a hook, tell the user the command; do not try to get around it.]"
        }
        if policy.readOnly {
            guard text.contains("operation not permitted") else { return nil }
            return "[Reading the system cannot open keys, passwords, browser profiles, mail or MacAIMagic's own data. If this command needs one of those, do not try to get around it: tell the user what you wanted to look at.]"
        }
        var signs = ["operation not permitted", "sandbox_apply", "error -54", "could not read username", "eperm", "permission denied (publickey"]
        if !policy.network { signs += ["could not resolve", "enotfound", "network is unreachable", "nodename nor servname", "eai_again"] }
        guard signs.contains(where: text.contains) else { return nil }
        return "[Commands run in a sandbox: they write only in the work folder, temporary folders and build caches"
            + (policy.network ? "" : ", have no internet")
            + ", and cannot read keys, passwords, browser data or mail (so git push with a stored login does not work). If this command needs more, do not try to get around it: tell the user what you wanted to run; they can run it themselves, or change it in Settings → Work folder.]"
    }

    // MARK: - scripts

    /// The scripts that stand in for `open`, `ps`, `swift` and `xcodebuild` inside the fence, in the app's data folder, where a
    /// command cannot change them.
    static func installShims(in folder: URL = shimFolder) -> URL? {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for (name, text) in shims {
                let url = folder.appendingPathComponent(name)
                if (try? String(contentsOf: url, encoding: .utf8)) != text { try text.write(to: url, atomically: true, encoding: .utf8) }
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            }
            return folder
        } catch {
            AppLog.info("sandbox", "the scripts could not be written: \(error.localizedDescription)")
            return nil
        }
    }

    static var shimFolder: URL {
        (AppLog.underTests ? FileManager.default.temporaryDirectory.appendingPathComponent("macaimagic-test-shims") : Paths.appSupport.appendingPathComponent("Sandbox"))
            .appendingPathComponent("bin", isDirectory: true)
    }

    /// The program behind a script: the first of that name in PATH outside the scripts' own folder.
    private static let findReal = #"""
    real=""
    for d in $path; do [[ "$d" != "${0:A:h}" && "$d" != "$MACAIMAGIC_SHIMS" && -x "$d/${0:t}" ]] && { real="$d/${0:t}"; break }; done
    [[ -n "$real" ]] || { print -u2 -r -- "${0:t}: not found"; exit 127 }

    """#

    static let shims: [String: String] = [
        // SwiftPM starts sandbox-exec itself, and macOS does not allow a sandbox inside a sandbox
        "swift": "#!/bin/zsh -f\n" + findReal + #"""
        case "$1" in
          build|test|run|package) sub="$1"; shift; exec "$real" "$sub" --disable-sandbox "$@" ;;
          *) exec "$real" "$@" ;;
        esac

        """#,
        "xcodebuild": "#!/bin/zsh -f\n" + findReal + #"""
        exec "$real" -IDEPackageSupportDisableManifestSandbox=1 -IDEPackageSupportDisablePluginExecutionSandbox=1 "$@" 'OTHER_SWIFT_FLAGS=$(inherited) -disable-sandbox' ENABLE_USER_SCRIPT_SANDBOXING=NO

        """#,
        // ps is setuid, and macOS runs that in no sandbox: the app runs it (SandboxOpener)
        "ps": #"""
        #!/bin/zsh -f
        [[ -d "$MACAIMAGIC_OPEN" ]] || { print -u2 "ps: only while a command of MacAIMagic runs"; exit 1 }
        r="$MACAIMAGIC_OPEN/$$-$RANDOM"
        print -rNn -- "$PWD" "$@" > "$r.tmp" && mv "$r.tmp" "$r.psreq" || exit 1
        for ((i = 0; i < 300; i++)); do
          if [[ -f "$r.done" ]]; then
            read -r code < "$r.done"
            if [[ "$code" == 0 ]]; then cat "$r.res"; else cat "$r.res" >&2; fi
            exit $code
          fi
          sleep 0.05
        done
        print -u2 "ps: no answer from MacAIMagic"; exit 1

        """#,
        // An app with arguments, or one from the work folder, starts here, inside the fence. The rest is asked of MacAIMagic.
        "open": #"""
        #!/bin/zsh -f
        app=""; withargs=0; bundle=""
        for ((i = 1; i <= $#; i++)); do
          case "${@[i]}" in
            --args) withargs=1; break ;;
            -a) app="${@[i+1]}"; ((i++)) ;;
            -b) ((i++)) ;;
            *.app|*.app/) [[ -z "$app" ]] && bundle="${@[i]}" ;;
          esac
        done
        rest=(); (( withargs )) && rest=("${@[i+1,-1]}")
        if [[ -n "$app" ]] && (( withargs )); then
          if [[ -d "$app" ]]; then bundle="$app"; else
            for d in /Applications /Applications/Utilities /System/Applications "$HOME/Applications"; do
              [[ -d "$d/${app%.app}.app" ]] && { bundle="$d/${app%.app}.app"; break }
            done
          fi
        fi
        if [[ -n "$bundle" ]] && { (( withargs )) || [[ "${bundle:A}" == "${MACAIMAGIC_ROOT:A}"/* ]] }; then
          exe=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$bundle/Contents/Info.plist" 2>/dev/null)
          [[ -n "$exe" && -x "$bundle/Contents/MacOS/$exe" ]] || { print -u2 "open: $bundle has no program to start"; exit 1 }
          "$bundle/Contents/MacOS/$exe" "${rest[@]}" >/dev/null 2>&1 </dev/null &!
          exit 0
        fi
        [[ -d "$MACAIMAGIC_OPEN" ]] || { print -u2 "open: only while a command of MacAIMagic runs"; exit 1 }
        r="$MACAIMAGIC_OPEN/$$-$RANDOM"
        print -rNn -- "$PWD" "$@" > "$r.tmp" && mv "$r.tmp" "$r.req" || exit 1
        for ((i = 0; i < 100; i++)); do
          if [[ -f "$r.res" ]]; then
            answer=$(<"$r.res")
            [[ "$answer" == ok ]] && exit 0
            print -u2 -r -- "open: $answer"; exit 1
          fi
          sleep 0.1
        done
        print -u2 "open: no answer from MacAIMagic"; exit 1

        """#,
    ]
}

/// `open` for a command inside the fence: the app reads the request, and opens it when it is a document, a folder, a web
/// address or an installed app. Never a script or a program from the work folder: that would run without the fence.
final class SandboxOpener: @unchecked Sendable {
    let folder: URL
    private let fd: Int32
    private let network: Bool
    private let perform: (Request) -> Bool

    struct Request: Equatable {
        var items: [URL] = []
        var app: URL?
        var background = false
        var reveal = false
    }

    enum Decision: Equatable { case open(Request), refuse(String) }

    init?(network: Bool, perform: @escaping (Request) -> Bool = SandboxOpener.openForReal) {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("macaimagic-open-\(UUID().uuidString)", isDirectory: true)
        self.network = network
        self.perform = perform
        guard mkdir(folder.path, 0o700) == 0 else { return nil }
        // the folder is the command's to write in: everything goes through this descriptor and never follows a link, so
        // the app does not read or overwrite a file elsewhere for it
        fd = Darwin.open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        if fd < 0 { return nil }
    }

    func finish() {
        close(fd)
        // (a path with an identifier of its own; when the command put a link there, only the link goes)
        try? FileManager.default.removeItem(at: folder)
    }

    /// Answers the requests waiting now.
    func poll() {
        let copy = openat(fd, ".", O_RDONLY | O_DIRECTORY)
        guard copy >= 0 else { return }
        guard let dir = fdopendir(copy) else { close(copy); return }
        var names: [String] = []
        while let e = readdir(dir), names.count < 32 {
            let name = withUnsafePointer(to: &e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) } }
            if name.hasSuffix(".req") || name.hasSuffix(".psreq") { names.append(name) }
        }
        closedir(dir)
        for name in names {
            let words = read(name)
            unlinkat(fd, name, 0)
            if name.hasSuffix(".psreq") {
                let r = words.map { Self.ps(Array($0.dropFirst())) } ?? (Data("ps: the request could not be read\n".utf8), 1)
                answer(name.dropLast(6) + ".res", r.0)
                answer(name.dropLast(6) + ".done", Data("\(r.1)\n".utf8)) // last: then the whole list is there
                continue
            }
            var answer = "the request could not be read"
            if let words, let cwd = words.first {
                switch Self.decide(Array(words.dropFirst()), cwd: cwd, network: network) {
                case .open(let r): answer = perform(r) ? "ok" : "macOS could not open it"
                case .refuse(let why): answer = why
                }
            }
            self.answer(name.dropLast(4) + ".res", Data(answer.utf8))
        }
    }

    private func answer(_ name: String, _ data: Data) {
        let out = openat(fd, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard out >= 0 else { return }
        try? FileHandle(fileDescriptor: out, closeOnDealloc: true).write(contentsOf: data)
    }

    /// Whether ps would show the environment of programs, where keys are often kept: -E, or e among the letters
    /// without a dash.
    static func showsEnvironment(_ args: [String]) -> Bool {
        args.contains { $0.hasPrefix("-") && $0.contains("E") } || (args.first.map { !$0.hasPrefix("-") && $0.contains("e") } ?? false)
    }

    /// The list of programs, asked by a command inside the fence.
    static func ps(_ args: [String]) -> (Data, Int32) {
        guard !showsEnvironment(args) else {
            return (Data("ps: the environment of programs (-E, or e without a dash) is not shown inside the sandbox: keys are often kept there. Leave that option out; -A or -ax lists every program.\n".utf8), 1)
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return (Data("ps: could not be started\n".utf8), 1) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (data, p.terminationStatus)
    }

    private func read(_ name: String) -> [String]? {
        let f = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard f >= 0 else { return nil }
        defer { close(f) }
        var st = stat()
        // (one link only: a hard link to a file elsewhere is not a request)
        guard fstat(f, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1, st.st_size > 0, st.st_size < 64_000 else { return nil }
        var bytes = [UInt8](repeating: 0, count: Int(st.st_size))
        guard Darwin.read(f, &bytes, bytes.count) == bytes.count else { return nil }
        return bytes.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    }

    /// What a double click only shows. Not here: scripts, programs, installers, projects.
    static let documents: Set<String> = [
        "html", "htm", "pdf", "txt", "md", "log", "csv", "tsv", "json", "xml", "yaml", "yml", "rtf", "docx", "xlsx", "pptx", "pages", "numbers",
        "png", "jpg", "jpeg", "gif", "tif", "tiff", "bmp", "webp", "heic", "svg", "mp3", "wav", "m4a", "aiff", "mp4", "mov",
        "prg", "d64", "d71", "d81", "t64", "tap", "crt", "sid", "g64",
    ]
    /// Apps that run what they are given.
    static let runners: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty", "org.alacritty",
        "com.github.wez.wezterm", "com.apple.ScriptEditor2", "com.apple.Automator", "com.apple.shortcuts", "com.apple.installer",
        "org.python.PythonLauncher", "com.apple.archiveutility", "com.apple.systemevents",
    ]

    static func decide(_ args: [String], cwd: String, network: Bool) -> Decision {
        var r = Request()
        var i = 0
        while i < args.count {
            let a = args[i]
            i += 1
            switch a {
            case "-g", "--background": r.background = true
            case "-n", "--new", "-F", "--fresh", "-j", "--hide", "-W", "--wait-apps": break
            case "-R", "--reveal": r.reveal = true
            case "-e", "-t": r.app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit")
            case "-a", "-b":
                guard i < args.count else { return .refuse("\(a) needs an app") }
                guard let app = a == "-a" ? installed(args[i], cwd: cwd) : NSWorkspace.shared.urlForApplication(withBundleIdentifier: args[i]) else {
                    return .refuse("that app is not installed in an Applications folder")
                }
                r.app = app
                i += 1
            default:
                if a.hasPrefix("-") { return .refuse("this option is not available inside the sandbox") }
                if let scheme = URL(string: a)?.scheme?.lowercased(), a.contains(":"), !a.hasPrefix("/") {
                    guard let url = URL(string: a) else { return .refuse("not an address") }
                    switch scheme {
                    case "http", "https":
                        guard network else { return .refuse("the internet is switched off for commands") }
                        r.items.append(url)
                    case "x-apple.systempreferences": r.items.append(url)
                    default: return .refuse("only web addresses, documents and folders can be opened from inside the sandbox")
                    }
                    continue
                }
                let path = CommandSandbox.real(a.hasPrefix("/") ? a : cwd + "/" + a)
                var isFolder: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) else { return .refuse("the file does not exist") }
                let url = URL(fileURLWithPath: path, isDirectory: isFolder.boolValue)
                if r.reveal { r.items.append(url); continue }
                if isFolder.boolValue {
                    if url.pathExtension == "app" {
                        guard let app = installed(path, cwd: cwd) else { return .refuse("only an installed app can be opened from inside the sandbox") }
                        r.app = app
                        continue
                    }
                    guard (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage != true else {
                        return .refuse("this kind of file cannot be opened from inside the sandbox; the user can open it")
                    }
                } else if !documents.contains(url.pathExtension.lowercased()) {
                    return .refuse("this kind of file cannot be opened from inside the sandbox (a script or program would run without it). Run it directly, or let the user open it")
                }
                r.items.append(url)
            }
        }
        guard !r.items.isEmpty || r.app != nil else { return .refuse("nothing to open") }
        if !r.items.isEmpty, let app = r.app, let id = Bundle(url: app)?.bundleIdentifier, runners.contains(id) {
            return .refuse("that app runs what it is given, so it cannot be used from inside the sandbox")
        }
        return .open(r)
    }

    /// An app by its name or path, in a folder for apps: a command cannot write there.
    static func installed(_ name: String, cwd: String) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let folders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities", "/System/Library/CoreServices", home + "/Applications"]
        let fm = FileManager.default
        if name.contains("/") {
            let path = CommandSandbox.real(name.hasPrefix("/") ? name : cwd + "/" + name)
            let known = folders + ["/System/Volumes/Preboot/Cryptexes/App/System/Applications"]
            guard path.hasSuffix(".app"), fm.fileExists(atPath: path), known.contains(where: { path.hasPrefix($0 + "/") }) else { return nil }
            return URL(fileURLWithPath: path)
        }
        let file = name.hasSuffix(".app") ? name : name + ".app"
        return folders.map { $0 + "/" + file }.first { fm.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    /// Opens it from the app. The program for a document is chosen by the kind it was checked on, so a file swapped
    /// for a link to a script meanwhile still opens in a viewer.
    static func openForReal(_ r: Request) -> Bool {
        if r.reveal {
            DispatchQueue.main.async { NSWorkspace.shared.activateFileViewerSelecting(r.items) }
            return true
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = !r.background
        if r.items.isEmpty, let app = r.app {
            NSWorkspace.shared.openApplication(at: app, configuration: config)
            return true
        }
        var all = true
        for item in r.items {
            var app = r.app
            if app == nil, item.isFileURL {
                app = item.hasDirectoryPath ? URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
                    : UTType(filenameExtension: item.pathExtension).flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }
                guard let chosen = app, !runners.contains(Bundle(url: chosen)?.bundleIdentifier ?? "") else { all = false; continue }
            }
            if let app { NSWorkspace.shared.open([item], withApplicationAt: app, configuration: config) } else { all = NSWorkspace.shared.open(item) && all }
        }
        return all
    }
}
