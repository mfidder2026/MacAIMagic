import Foundation

/// What one step (or one answer) changed in the work folder: per file the content before and after, as objects in the
/// app's own git store (FileSnapshots). Kept with the step, so the chat shows it and can put it back after a restart.
struct FileChange: Codable, Hashable {
    struct File: Codable, Hashable, Identifiable {
        var path: String
        /// "100644 <object>": git's mode and the content; nil: the file was not there.
        var before: String?
        var after: String?
        /// Lines added and removed; nil for a binary file.
        var added: Int?
        var removed: Int?
        var id: String { path }
    }

    var folder: String
    var files: [File]
    /// Changed files that are too large to keep, so they cannot be put back.
    var skipped: [String]? = nil
    /// This change is itself a putting back.
    var restore: Bool? = nil

    /// Several changes as one: per file the first content before and the last content after. A file that ended as it
    /// began is left out.
    static func total(_ changes: [FileChange]) -> [FileChange] {
        var folders: [String] = []
        var files: [String: [String: File]] = [:]
        var order: [String: [String]] = [:]
        var skipped: [String: [String]] = [:]
        for c in changes {
            if !folders.contains(c.folder) { folders.append(c.folder) }
            for f in c.files {
                if var known = files[c.folder]?[f.path] {
                    known.after = f.after
                    known.added = nil
                    known.removed = nil
                    files[c.folder]?[f.path] = known
                } else {
                    files[c.folder, default: [:]][f.path] = f
                    order[c.folder, default: []].append(f.path)
                }
            }
            for s in c.skipped ?? [] where skipped[c.folder]?.contains(s) != true { skipped[c.folder, default: []].append(s) }
        }
        return folders.compactMap { folder in
            let list = (order[folder] ?? []).compactMap { files[folder]?[$0] }.filter { $0.before != $0.after }
            let big = skipped[folder]
            return list.isEmpty && big == nil ? nil : FileChange(folder: folder, files: list, skipped: big)
        }
    }
}

/// Snapshots of the work folder in a git store of the app's own (Application Support/MacAIMagic/Snapshots), taken before
/// and after each step that can change files. The user's own .git is never read or written, and nothing of the project's
/// git settings (hooks, filters, attributes) runs here.
///
/// The idea is that of ShellSnapshotStore.swift in Grux (github.com/dotcomjack/grux, MIT: a git folder apart from the
/// project, which is its work tree). Unlike there, putting back touches only the files a step changed: no reset and no
/// clean over the whole folder, so what the user changed elsewhere meanwhile stays.
final class FileSnapshots: @unchecked Sendable {
    static let shared = FileSnapshots()

    let store: URL
    let maxFile: Int64
    let maxFiles: Int
    let maxTotal: Int64

    /// The limits: a file above 50 MB is not kept (a model, a disk image), and a folder with more than 20,000 files or
    /// 1 GB gets no snapshot around a command, only of the files the model writes itself.
    init(store: URL = AppLog.underTests ? FileManager.default.temporaryDirectory.appendingPathComponent("macaimagic-test-snapshots") : Paths.appSupport.appendingPathComponent("Snapshots", isDirectory: true),
         maxFile: Int64 = 50 << 20, maxFiles: Int = 20_000, maxTotal: Int64 = 1 << 30) {
        self.store = store
        self.maxFile = maxFile
        self.maxFiles = maxFiles
        self.maxTotal = maxTotal
    }

    struct Failure: LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }

    /// Folders that a build or an install makes again: not kept.
    static let regenerated: Set<String> = [".git", "node_modules", ".build", "DerivedData", ".venv", "venv", "__pycache__", ".next", ".gradle", "Pods", ".Trash", ".tox", ".mypy_cache", ".pytest_cache"]

    /// The folder before a step: git's tree, and the large files left out with their size and date.
    struct Mark {
        fileprivate var tree: String
        fileprivate var large: [String: String]
    }

    // MARK: - around a step

    /// Runs `step` with a snapshot before and after it. `paths`: only these files (the model writes one itself); nil: the
    /// whole folder (a command). Gives what changed, or why there is no snapshot. A snapshot that fails never stops the step.
    func around<T>(folder: URL, paths: [String]?, _ step: () async -> T) async -> (result: T, change: FileChange?, problem: String?) {
        let root = URL(fileURLWithPath: CommandSandbox.real(folder.path), isDirectory: true)
        do {
            let before = try await onQueue(root) { try self.mark(root, paths: paths) }
            let result = await step()
            do {
                let change = try await onQueue(root) { () -> FileChange? in
                    let after = try self.mark(root, paths: paths)
                    return try self.change(root, from: before, to: after)
                }
                return (result, change, nil)
            } catch {
                AppLog.info("snapshots", "after a step: \(error.localizedDescription)")
                return (result, nil, error.localizedDescription)
            }
        } catch {
            AppLog.info("snapshots", "before a step: \(error.localizedDescription)")
            return (await step(), nil, error.localizedDescription)
        }
    }

    // MARK: - putting back

    struct Plan: Equatable {
        /// Files that changed again after the step: that work goes too (it is kept in a new snapshot).
        var changedLater: [String]
    }

    func plan(_ change: FileChange) async throws -> Plan {
        let root = URL(fileURLWithPath: change.folder, isDirectory: true)
        return try await onQueue(root) {
            let now = try self.entries(root, tree: self.mark(root, paths: change.files.map(\.path)).tree, paths: change.files.map(\.path))
            return Plan(changedLater: change.files.filter { now[$0.path] != $0.after && now[$0.path] != $0.before }.map(\.path))
        }
    }

    /// Puts the files of a change back as they were before it. Gives that as a change of its own, so it can be undone
    /// the same way, and the files that could not be put back.
    func restore(_ change: FileChange) async throws -> (change: FileChange?, failed: [String]) {
        let root = URL(fileURLWithPath: change.folder, isDirectory: true)
        return try await onQueue(root) {
            let paths = change.files.map(\.path)
            let before = try self.mark(root, paths: paths)
            let now = try self.entries(root, tree: before.tree, paths: paths)
            var failed: [String] = []
            // what goes first, then what comes: Name.txt back to name.txt is one file on this disk
            for f in change.files.sorted(by: { ($0.before == nil ? 0 : 1) < ($1.before == nil ? 0 : 1) }) where now[f.path] != f.before {
                do { try self.put(f, now: now[f.path], root: root) } catch {
                    AppLog.info("snapshots", "\(f.path) not put back: \(error.localizedDescription)")
                    failed.append(f.path)
                }
            }
            var made = try self.change(root, from: before, to: self.mark(root, paths: paths))
            made?.restore = true
            return (made, failed)
        }
    }

    private func put(_ f: FileChange.File, now: String?, root: URL) throws {
        let url = root.appendingPathComponent(f.path)
        // a folder on the way that became a link must not lead outside the work folder
        let parent = CommandSandbox.real(url.deletingLastPathComponent().path)
        guard !f.path.split(separator: "/").contains(".."), parent == root.path || parent.hasPrefix(root.path == "/" ? "/" : root.path + "/") else {
            throw Failure(text: "outside the folder")
        }
        let fm = FileManager.default
        var st = stat()
        let exists = lstat(url.path, &st) == 0
        // what stands there now must be in the snapshot just made, or it would be lost
        if exists, now == nil { throw Failure(text: "it is not in the snapshot (a folder, or too large)") }
        guard let before = f.before else {
            if exists { try fm.removeItem(at: url) }
            return
        }
        let parts = before.split(separator: " ")
        guard parts.count == 2 else { throw Failure(text: "an unknown entry") }
        let data = try git(root, ["cat-file", "blob", String(parts[1])])
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let isLink = st.st_mode & S_IFMT == S_IFLNK
        if parts[0] == "120000" {
            if exists { try fm.removeItem(at: url) }
            try fm.createSymbolicLink(atPath: url.path, withDestinationPath: String(decoding: data, as: UTF8.self))
            return
        }
        if exists && isLink { try fm.removeItem(at: url) }
        try data.write(to: url, options: .atomic)
        let mode = exists && !isLink ? st.st_mode & 0o777 : 0o644
        try fm.setAttributes([.posixPermissions: Int(parts[0] == "100755" ? mode | 0o111 : mode & ~0o111)], ofItemAtPath: url.path)
    }

    // MARK: - showing

    /// The change of one file as text (a unified diff), at most `limit` lines.
    func diff(_ f: FileChange.File, folder: String, limit: Int = 600) async throws -> String {
        let root = URL(fileURLWithPath: folder, isDirectory: true)
        return try await onQueue(root) {
            let empty = String(decoding: try self.git(root, ["hash-object", "-w", "--stdin"], input: Data()), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let id = { (e: String?) in e.flatMap { $0.split(separator: " ").last }.map(String.init) ?? empty }
            let out = try self.git(root, ["diff", "--no-color", "--no-ext-diff", "--no-textconv", "-U3", id(f.before), id(f.after)])
            let lines = String(decoding: out, as: UTF8.self).components(separatedBy: "\n")
            guard let start = lines.firstIndex(where: { $0.hasPrefix("@@") }) else {
                if lines.contains(where: { $0.hasPrefix("Binary files") }) { return L("Binair bestand; de inhoud is veranderd.") }
                return L("Alleen de rechten van het bestand zijn veranderd.")
            }
            let body = lines[start...]
            return body.prefix(limit).joined(separator: "\n") + (body.count > limit ? "\n… " + L("nog \(body.count - limit) regels") : "")
        }
    }

    // MARK: - keeping it small

    /// How long a change can be put back.
    static let days = 30

    /// At the app's start: what is older than 30 days goes, and a store of a folder not used since then.
    func tidy(now: Date = Date()) async {
        let fm = FileManager.default
        let today = Self.day(now)
        for repo in (try? fm.contentsOfDirectory(at: store, includingPropertiesForKeys: nil)) ?? [] where repo.pathExtension == "git" {
            guard let folder = try? String(contentsOf: repo.appendingPathComponent("macaimagic-folder"), encoding: .utf8) else { continue }
            let root = URL(fileURLWithPath: folder, isDirectory: true)
            try? await onQueue(root) {
                let refs = String(decoding: try self.git(root, ["for-each-ref", "--format=%(refname)", "refs/snap"]), as: UTF8.self).split(separator: "\n").map(String.init)
                let old = refs.filter { today - (Int($0.split(separator: "/").dropFirst(2).first ?? "") ?? today) > Self.days }
                if old.count == refs.count { try fm.removeItem(at: repo); return }
                if !old.isEmpty {
                    _ = try self.git(root, ["update-ref", "--stdin"], input: Data(old.map { "delete \($0)\n" }.joined().utf8))
                }
                _ = try self.git(root, ["gc", "--quiet", "--prune=now"])
            }
        }
    }

    func removeAll() { try? FileManager.default.removeItem(at: store) }

    func sizeOnDisk() -> UInt64 {
        guard let e = FileManager.default.enumerator(at: store, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        var total: UInt64 = 0
        for case let url as URL in e { total += UInt64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0) }
        return total
    }

    private static func day(_ d: Date) -> Int { Int(d.timeIntervalSince1970 / 86_400) }

    // MARK: - git

    private let lock = NSLock()
    private var queues: [String: DispatchQueue] = [:]

    /// One thing at a time per folder: several Studio agents work in one folder.
    private func onQueue<T>(_ root: URL, _ work: @escaping () throws -> T) async throws -> T {
        lock.lock()
        let q = queues[root.path] ?? DispatchQueue(label: "snapshots.\(root.lastPathComponent)", qos: .userInitiated)
        queues[root.path] = q
        lock.unlock()
        return try await withCheckedThrowingContinuation { cont in q.async { cont.resume(with: Result(catching: work)) } }
    }

    func repo(_ root: URL) -> URL {
        var hash: UInt64 = 0xcbf29ce484222325      // FNV-1a: the same at every start, unlike Swift's own hash
        for b in root.path.utf8 { hash = (hash ^ UInt64(b)) &* 0x100000001b3 }
        return store.appendingPathComponent(String(format: "%@-%016llx.git", String(root.lastPathComponent.filter { $0.isLetter || $0.isNumber }.prefix(24)), hash))
    }

    private func prepare(_ root: URL) throws {
        let fm = FileManager.default
        let dir = repo(root)
        if !fm.fileExists(atPath: dir.appendingPathComponent("macaimagic-folder").path) {
            guard SystemCheck.hasDeveloperTools else { throw Failure(text: L("voor momentopnamen zijn de ontwikkeltools van Apple nodig (git)")) }
            try fm.createDirectory(at: store, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            _ = try git(root, ["init", "-q", "--bare", dir.path], bare: true)
            for (k, v) in [("core.bare", "false"), ("core.autocrlf", "false"), ("core.precomposeunicode", "false"), ("core.ignorecase", "false"),
                           ("core.hooksPath", "/dev/null"), ("core.looseCompression", "1"), ("gc.auto", "0"), ("core.logAllRefUpdates", "false")] {
                _ = try git(root, ["config", k, v])
            }
            // the project's own .gitattributes may ask for other line ends or a filter: files are kept byte for byte
            try fm.createDirectory(at: dir.appendingPathComponent("info"), withIntermediateDirectories: true)
            try "* -text -filter -ident -working-tree-encoding\n".write(to: dir.appendingPathComponent("info/attributes"), atomically: true, encoding: .utf8)
            try root.path.write(to: dir.appendingPathComponent("macaimagic-folder"), atomically: true, encoding: .utf8)
        }
        // left by a crash: git would refuse every next snapshot
        let stale = dir.appendingPathComponent("index.lock")
        if let made = (try? fm.attributesOfItem(atPath: stale.path))?[.modificationDate] as? Date, made < Date(timeIntervalSinceNow: -600) {
            try? fm.removeItem(at: stale)
        }
    }

    @discardableResult
    private func git(_ root: URL, _ args: [String], input: Data? = nil, bare: Bool = false) throws -> Data {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = (bare ? [] : ["--git-dir=" + repo(root).path, "--work-tree=" + root.path]) + args
        p.currentDirectoryURL = root
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        env["GIT_CONFIG_GLOBAL"] = "/dev/null"
        env["GIT_CONFIG_NOSYSTEM"] = "1"
        env["GIT_ATTR_NOSYSTEM"] = "1"
        env["GIT_LITERAL_PATHSPECS"] = "1"
        env["LC_ALL"] = "C"
        p.environment = env
        let out = Pipe(), err = Pipe(), into = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = input == nil ? FileHandle.nullDevice : into
        try p.run()
        if let input {
            DispatchQueue.global(qos: .userInitiated).async {
                try? into.fileHandleForWriting.write(contentsOf: input)
                try? into.fileHandleForWriting.close()
            }
        }
        var problem = Data()
        let group = DispatchGroup()
        DispatchQueue.global(qos: .userInitiated).async(group: group) { problem = err.fileHandleForReading.readDataToEndOfFile() }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw Failure(text: "git \(args.first ?? ""): " + String(decoding: problem.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return data
    }

    // MARK: - reading the folder

    /// The folder (or only `paths`) in the store as it is now.
    private func mark(_ root: URL, paths: [String]?) throws -> Mark {
        try prepare(root)
        var present: [String] = []
        var gone: [String] = []
        var large: [String: String] = [:]
        if let paths {
            for path in paths {
                var st = stat()
                guard lstat(root.appendingPathComponent(path).path, &st) == 0 else { gone.append(path); continue }
                let kind = st.st_mode & S_IFMT
                guard kind == S_IFREG || kind == S_IFLNK else { gone.append(path); continue }
                if Int64(st.st_size) > maxFile { large[path] = Self.stamp(st); gone.append(path) } else { present.append(path) }
            }
        } else {
            let found = try walk(root)
            present = found.files
            large = found.large
            let here = Set(present.map { Data($0.utf8) })
            gone = try git(root, ["ls-files", "-z"]).split(separator: 0).filter { !here.contains(Data($0)) }.map { String(decoding: $0, as: UTF8.self) }
        }
        let list = { (p: [String]) in Data(p.joined(separator: "\0").utf8) + Data([0]) }
        if !gone.isEmpty { try git(root, ["update-index", "--force-remove", "-z", "--stdin"], input: list(gone)) }
        if !present.isEmpty { try git(root, ["update-index", "--add", "--replace", "-z", "--stdin"], input: list(present)) }
        let tree = String(decoding: try git(root, ["write-tree"]), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        // a name for it, or tidying up would throw it away; per day, so it knows what is old
        let ref = "refs/snap/\(Self.day(Date()))/\(tree)"
        if !FileManager.default.fileExists(atPath: repo(root).appendingPathComponent(ref).path) { try git(root, ["update-ref", ref, tree]) }
        return Mark(tree: tree, large: large)
    }

    private static func stamp(_ st: stat) -> String { "\(st.st_size) \(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)" }

    /// Every file and link in the folder, without the folders a build makes again. It does not follow links and stays on
    /// this disk. Throws when the folder is too large to do this around every command.
    private func walk(_ root: URL) throws -> (files: [String], large: [String: String]) {
        let home = CommandSandbox.real(FileManager.default.homeDirectoryForCurrentUser.path)
        // the home folder holds everything, and reading it makes macOS ask for photos, contacts and more
        guard root.path != "/", !(home + "/").hasPrefix(root.path + "/") else { throw Failure(text: L("de werkmap is je hele thuismap")) }
        var files: [String] = []
        var large: [String: String] = [:]
        var total: Int64 = 0
        let skip = root.path.utf8.count + 1
        var argv: [UnsafeMutablePointer<CChar>?] = [strdup(root.path), nil]
        defer { free(argv[0]) }
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { throw Failure(text: L("de map is niet te lezen")) }
        defer { fts_close(fts) }
        while let e = fts_read(fts) {
            let info = Int32(e.pointee.fts_info)
            guard e.pointee.fts_level > 0 else {
                if info == FTS_DNR || info == FTS_ERR { throw Failure(text: L("de map is niet te lezen")) }
                continue
            }
            if info == FTS_D {
                let name = String(cString: UnsafeRawPointer(e).advanced(by: MemoryLayout<FTSENT>.offset(of: \FTSENT.fts_name)!).assumingMemoryBound(to: CChar.self))
                if Self.regenerated.contains(name) || name == "Meetings" && Paths.isMeeting(URL(fileURLWithPath: String(cString: e.pointee.fts_path))) { fts_set(fts, e, FTS_SKIP) }
                continue
            }
            guard info == FTS_F || info == FTS_SL || info == FTS_SLNONE, let st = e.pointee.fts_statp?.pointee else { continue }
            let path = String(cString: e.pointee.fts_path.advanced(by: skip))
            if path == ".git" || path.hasSuffix("/.git") || path == ".DS_Store" || path.hasSuffix("/.DS_Store") { continue }
            if Int64(st.st_size) > maxFile { large[path] = Self.stamp(st); continue }
            files.append(path)
            total += Int64(st.st_size)
            guard files.count <= maxFiles, total <= maxTotal else {
                throw Failure(text: L("de werkmap is te groot (meer dan \(maxFiles) bestanden of \(UInt64(maxTotal).gb))"))
            }
        }
        return (files, large)
    }

    // MARK: - comparing

    /// "mode object" per path in a tree, for these paths.
    private func entries(_ root: URL, tree: String, paths: [String]) throws -> [String: String] {
        var out: [String: String] = [:]
        // (in portions: a command line has a limit)
        for start in stride(from: 0, to: paths.count, by: 500) {
            let some = Array(paths[start..<min(start + 500, paths.count)])
            for line in try git(root, ["ls-tree", "-z", tree, "--"] + some).split(separator: 0) {
                // <mode> <type> <object>\t<path>
                guard let tab = line.firstIndex(of: 9) else { continue }
                let head = String(decoding: line[..<tab], as: UTF8.self).split(separator: " ")
                if head.count == 3, head[1] == "blob" { out[String(decoding: line[line.index(after: tab)...], as: UTF8.self)] = head[0] + " " + head[2] }
            }
        }
        return out
    }

    private func change(_ root: URL, from a: Mark, to b: Mark) throws -> FileChange? {
        let big = Set(a.large.keys).union(b.large.keys).filter { a.large[$0] != b.large[$0] }
        var files: [FileChange.File] = []
        if a.tree != b.tree {
            // :<mode> <mode> <object> <object> <letter>\0<path>\0
            let raw = try git(root, ["diff-tree", "-r", "-z", "--no-renames", "--raw", "--no-abbrev", a.tree, b.tree]).split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
            var counts: [String: (Int, Int)] = [:]
            for line in try git(root, ["diff-tree", "-r", "-z", "--no-renames", "--no-ext-diff", "--no-textconv", "--numstat", a.tree, b.tree]).split(separator: 0) {
                let p = String(decoding: line, as: UTF8.self).split(separator: "\t", maxSplits: 2)
                if p.count == 3, let plus = Int(p[0]), let minus = Int(p[1]) { counts[String(p[2])] = (plus, minus) }
            }
            for i in stride(from: 0, to: raw.count - 1, by: 2) {
                let p = raw[i].dropFirst().split(separator: " ")
                guard p.count == 5, !big.contains(raw[i + 1]) else { continue }
                let n = counts[raw[i + 1]]
                files.append(.init(path: raw[i + 1], before: p[0] == "000000" ? nil : "\(p[0]) \(p[2])", after: p[1] == "000000" ? nil : "\(p[1]) \(p[3])",
                                   added: n?.0, removed: n?.1))
            }
        }
        guard !files.isEmpty || !big.isEmpty else { return nil }
        return FileChange(folder: root.path, files: files, skipped: big.isEmpty ? nil : big.sorted())
    }
}
