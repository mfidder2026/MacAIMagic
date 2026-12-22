import Foundation

/// The settings and hooks of the git repositories a command can reach. git runs what they name (a hook, core.pager, an
/// alias) as the user, outside the fence, the next time the user types git in that folder. So:
/// - of a repository that is there when the command starts, the kernel refuses every change to them (`rules`);
/// - a repository the command made or brought in (git init, git clone, a renamed folder) needs them written, so after
///   the command its hooks are switched off, and settings that can start a program are taken out (`check`).
/// Folders that a build makes again (.build, node_modules) are left out: their tools keep repositories of their own there.
struct GitGuard {
    /// The work folder and the Studio's attempts, as the kernel sees them.
    let tops: [String]
    /// Everything the command can write: only there is a git folder looked after once the command is over.
    let writable: [String]
    /// Too many files to look through, or the home folder: then every repository in it is closed, new ones too.
    let closed: Bool
    private let known: Set<String>
    private let seen: Set<Data>
    private let places: [Place]

    /// A `.git` in the folder, and the git folders it leads to (a worktree has its own and a shared one).
    private struct Place {
        var link: String
        var folders: [String]
    }

    static let names = ["hooks", "config", "config.worktree", "commondir"]
    /// What a switched-off hook, or the settings as they were, are called afterwards.
    static let off = ".macaimagic-off"

    init(tops: [String], writable: [String], limit: Int = 300_000) {
        self.tops = tops
        self.writable = writable
        let home = CommandSandbox.real(FileManager.default.homeDirectoryForCurrentUser.path) + "/"
        var all: [Place]? = []
        for t in tops {
            // (reading the whole home folder would also make macOS ask for photos, contacts and more)
            guard t != "/", !home.hasPrefix(t + "/"), let found = Self.find(t, limit: limit) else { all = nil; break }
            all?.append(contentsOf: found)
        }
        closed = all == nil
        places = all ?? tops.compactMap { Self.place($0 + "/.git") }
        let folders = Set(places.flatMap(\.folders))
        known = folders.union(places.map(\.link))
        seen = Set(folders.map(Self.fingerprint))
    }

    // MARK: - looking

    /// Every `.git` under `top`; nil when there are more than `limit` files. Links are not followed.
    private static func find(_ top: String, limit: Int) -> [Place]? {
        var out: [Place] = [], todo = [top], count = 0
        while let dir = todo.popLast() {
            guard let d = opendir(dir) else { continue }
            defer { closedir(d) }
            while let e = readdir(d) {
                let name = withUnsafePointer(to: &e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) } }
                if name == "." || name == ".." { continue }
                count += 1
                if count > limit { return nil }
                let path = dir + "/" + name
                if name.lowercased() == ".git" { if let p = place(path) { out.append(p) }; continue }
                var kind = Int32(e.pointee.d_type)
                if kind == DT_UNKNOWN { var st = stat(); if lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR { kind = Int32(DT_DIR) } }
                if kind == DT_DIR, !FileSnapshots.regenerated.contains(name) { todo.append(path) }
            }
        }
        return out
    }

    private static func place(_ link: String) -> Place? {
        var st = stat()
        guard lstat(link, &st) == 0 else { return nil }
        var folder = CommandSandbox.real(link)
        if stat(link, &st) == 0, st.st_mode & S_IFMT == S_IFREG {
            guard let to = pointer(link, prefix: "gitdir:") else { return Place(link: link, folders: []) }
            folder = to
        }
        var folders = [folder]
        // the settings and hooks of a worktree are those of the shared folder
        if let common = pointer(folder + "/commondir", prefix: "") { folders.append(common) }
        return Place(link: link, folders: folders)
    }

    /// The path in a small file of git (`gitdir: …`, commondir), against the folder the file is in.
    private static func pointer(_ file: String, prefix: String) -> String? {
        guard let data = small(file), let text = String(data: data, encoding: .utf8), text.hasPrefix(prefix) else { return nil }
        let p = text.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty else { return nil }
        let full = p.hasPrefix("/") ? p : CommandSandbox.real((file as NSString).deletingLastPathComponent) + "/" + p
        return CommandSandbox.real(URL(fileURLWithPath: full).standardizedFileURL.path)
    }

    /// A normal file of at most 1 MB (not a pipe, on which reading would wait).
    private static func small(_ path: String) -> Data? {
        var st = stat()
        guard stat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size < 1 << 20 else { return nil }
        return FileManager.default.contents(atPath: path)
    }

    private static func hooks(_ folder: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder + "/hooks")) ?? []).filter { !$0.hasSuffix(".sample") && !$0.hasSuffix(off) }.sorted()
    }

    /// The settings and hooks as one value: a folder that was only moved or copied is no news.
    private static func fingerprint(_ folder: String) -> Data {
        var all = Data()
        for f in ["hooks", "config", "config.worktree"] {
            var st = stat()
            guard lstat(folder + "/" + f, &st) == 0 else { continue }
            // a link, or a file with a second name, can still be written from elsewhere: never the same as another
            if st.st_mode & S_IFMT == S_IFLNK || (st.st_mode & S_IFMT == S_IFREG && st.st_nlink > 1) { all += Data(UUID().uuidString.utf8) }
        }
        for f in ["config", "config.worktree"] { all += Data("\(f)\0".utf8) + (small(folder + "/" + f) ?? Data([0])) }
        for h in hooks(folder) { all += Data("\0\(h)\0".utf8) + (small(folder + "/hooks/" + h) ?? Data([0])) }
        return all
    }

    // MARK: - during the command

    /// Rules for the sandbox, after the ones that allow writing.
    func rules(quoted: (String) throws -> String) throws -> String {
        // the disk does not tell .git/HOOKS from .git/hooks, the sandbox does
        func anyCase(_ s: String) -> String { s.map { $0.isLetter ? "[\($0.lowercased())\($0.uppercased())]" : $0 == "." ? "\\." : String($0) }.joined() }
        func escaped(_ s: String) -> String { s.map { #"\^$.|?*+()[]{}""#.contains($0) ? "\\" + String($0) : String($0) }.joined() }
        let inside = "(" + Self.names.map { $0 == "hooks" ? anyCase($0) + "(/|$)" : anyCase($0) + #"(\.[lL][oO][cC][kK])?$"# }.joined(separator: "|") + ")"
        func regex(_ s: String) throws -> String { _ = try quoted(s); return "(regex #\"\(s)\")" }
        // a quote would end the pattern, so such a name is matched with a dot for it
        func pattern(_ path: String) -> String { escaped(path).replacingOccurrences(of: "\\\"", with: ".") }
        var p = ""
        if closed {
            for t in tops {
                p += "(deny file-write* \(try regex("^" + pattern(t) + "/(.*/)?" + anyCase(".git") + "/" + inside)))\n"
                p += "(deny file-write-create \(try regex("^" + pattern(t) + "/(.*/)?" + anyCase(".git") + "$")))\n"
            }
        }
        for place in places {
            let main = tops.contains((place.link as NSString).deletingLastPathComponent)
            let links = "(literal \(try quoted(place.link)))"
            let folders = try place.folders.map { try regex("^" + pattern($0) + "/" + inside) }.joined(separator: " ")
            // a folder made elsewhere must not take its place, nor that of a folder it is in
            var above: [String] = []
            for f in [place.link] + place.folders {
                guard let top = writable.filter({ f.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count }) else { continue }
                var dir = f
                while dir.count > top.count { above.append(dir); dir = (dir as NSString).deletingLastPathComponent }
            }
            if !folders.isEmpty { p += "(deny file-write* \(folders))\n" }
            var st = stat()
            let isFile = lstat(place.link, &st) == 0 && st.st_mode & S_IFMT != S_IFDIR
            if isFile { p += "(deny file-write* \(links))\n" }
            if !above.isEmpty { p += "(deny file-write-create \(try Set(above).sorted().map { "(literal \(try quoted($0)))" }.joined(separator: " ")))\n" }
            if main { p += "(deny file-write-unlink \(links))\n" }
            // a repository in a folder below can still be thrown away as a whole; not one elsewhere that a .git file names
            else if isFile {
                p += "(allow file-write-unlink \(links))\n"
                // git worktree remove throws away the worktree's own git folder too
                if place.folders.count > 1, writable.contains(where: { place.folders[0].hasPrefix($0 + "/") }) {
                    p += "(allow file-write-unlink \(try regex("^" + pattern(place.folders[0]) + "/" + inside)))\n"
                }
            }
            else { p += "(allow file-write-unlink \(try regex("^" + pattern(place.link) + "/" + inside)))\n" }
        }
        return p
    }

    // MARK: - after the command

    /// Looks at the repositories that were not there before. Gives what was switched off, for the model, or nil.
    func check() -> String? {
        guard !closed else { return nil }
        var told: [String] = []
        for t in tops {
            guard let found = Self.find(t, limit: 600_000) else {
                AppLog.info("sandbox", "too many files in \(t) to look for new git repositories")
                continue
            }
            for place in found {
                for folder in place.folders where !known.contains(folder) && writable.contains(where: { folder.hasPrefix($0 + "/") }) {
                    guard !seen.contains(Self.fingerprint(folder)) else { continue }
                    let gone = Self.clean(folder)
                    if !gone.isEmpty { told.append("\(folder.hasPrefix(t + "/") ? String(folder.dropFirst(t.count + 1)) : folder): \(gone.joined(separator: ", "))") }
                }
            }
        }
        guard !told.isEmpty else { return nil }
        AppLog.info("sandbox", "switched off in a new git repository: \(told.joined(separator: "; "))")
        return "[Switched off in the git repository this command made, because git would run it outside the sandbox: \(told.joined(separator: "; ")). It is kept beside it with \(Self.off) behind its name. Do not try to get around it: tell the user, who can put it back.]"
    }

    /// Switches off the hooks of a git folder and takes out the settings that can start a program.
    private static func clean(_ folder: String) -> [String] {
        var gone: [String] = []
        func aside(_ path: String) -> Bool {
            var to = path + off, n = 2
            var st = stat()
            while lstat(to, &st) == 0 { to = path + "-\(n)" + off; n += 1 }
            return rename(path, to) == 0 // (a link: the link itself)
        }
        var st = stat()
        let folderHooks = folder + "/hooks"
        if lstat(folderHooks, &st) == 0, st.st_mode & S_IFMT != S_IFDIR { if aside(folderHooks) { gone.append("hooks") } }
        else { for h in hooks(folder) where aside(folderHooks + "/" + h) { gone.append("hook \(h)") } }
        for name in ["config", "config.worktree"] {
            let file = folder + "/" + name
            guard lstat(file, &st) == 0 else { continue }
            // a link, or a file with a second name, can still be written from elsewhere
            guard st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1, let keys = keys(file) else { if aside(file) { gone.append(name) }; continue }
            let bad = Set(keys.filter { !harmless($0) })
            guard !bad.isEmpty else { continue }
            var copy = file + off, n = 2
            while lstat(copy, &st) == 0 { copy = file + "-\(n)" + off; n += 1 }
            try? FileManager.default.copyItem(atPath: file, toPath: copy)
            for k in bad { _ = git(["config", "--file", file, "--unset-all", k]) }
            if let left = Self.keys(file), left.allSatisfy(harmless) { gone.append(contentsOf: bad.sorted().map { "setting \($0)" }) }
            else if aside(file) { gone.append(name) }
        }
        return gone
    }

    private static func keys(_ file: String) -> [String]? {
        guard let out = git(["config", "--file", file, "--no-includes", "--null", "--list"]) else { return nil }
        return out.split(separator: 0).map { String(decoding: $0.prefix { $0 != 10 }, as: UTF8.self) }
    }

    /// Settings that name no program and no other file with settings. Everything else goes: git gets new ones.
    static func harmless(_ key: String) -> Bool {
        let parts = key.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return false }
        let section = parts[0].lowercased(), last = parts[parts.count - 1].lowercased()
        let allowed: [String: Set<String>] = [
            "core": ["repositoryformatversion", "filemode", "bare", "logallrefupdates", "ignorecase", "precomposeunicode", "symlinks", "worktree",
                     "autocrlf", "eol", "safecrlf", "quotepath", "sparsecheckout", "sparsecheckoutcone", "sharedrepository", "compression", "longpaths"],
            "extensions": ["objectformat", "compatobjectformat", "refstorage", "worktreeconfig", "partialclone", "relativeworktrees", "preciousobjects", "noop"],
            "user": ["name", "email"], "author": ["name", "email"], "committer": ["name", "email"],
            "remote": ["url", "pushurl", "fetch", "push", "tagopt", "prune", "mirror", "promisor", "partialclonefilter"],
            "branch": ["remote", "merge", "pushremote", "rebase", "description"],
            "submodule": ["url", "active", "branch"],
            "pull": ["rebase", "ff"], "push": ["default", "autosetupremote", "followtags"], "fetch": ["prune", "prunetags"],
            "merge": ["ff", "conflictstyle"], "init": ["defaultbranch"], "rerere": ["enabled"], "commit": ["gpgsign"], "tag": ["gpgsign"],
            "advice": [last], "color": [last],
        ]
        return allowed[section]?.contains(last) ?? false
    }

    /// git on one file with settings, in no repository.
    private static func git(_ args: [String]) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = args
        p.currentDirectoryURL = URL(fileURLWithPath: "/")
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        env["GIT_CONFIG_GLOBAL"] = "/dev/null"
        env["GIT_CONFIG_NOSYSTEM"] = "1"
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? data : nil
    }
}
