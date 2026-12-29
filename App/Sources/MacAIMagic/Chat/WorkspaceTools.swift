import Foundation

/// Tools that let the model work in one folder the user chose: list, read, write and edit files, and run commands.
/// Every path is resolved inside the workspace; anything that points outside it is refused.
enum WorkspaceTools {
    static let names: Set<String> = ["list_dir", "read_file", "write_file", "edit_file", "run_command", imageTool]
    /// Looks at a picture in the workspace (a screenshot of a game, an emulator, a chart): offered only while the
    /// engine runs with vision, since a model without it cannot see the image.
    static let imageTool = "view_image"
    /// Tools that change something: these ask the user first.
    /// The kinds of action the user gives rights for (allow, ask, deny).
    enum Right: String, CaseIterable {
        case read, write, run
        var letter: String { self == .read ? L("L") : self == .write ? L("S") : L("U") }
        var title: String { self == .read ? L("Lezen") : self == .write ? L("Schrijven") : L("Uitvoeren") }
        var detail: String {
            switch self {
            case .read: return L("Mappen bekijken en bestanden lezen")
            case .write: return L("Bestanden maken en aanpassen")
            case .run: return L("Commando's, scripts en apps starten")
            }
        }
    }

    static func right(for name: String) -> Right {
        switch name {
        case "write_file", "edit_file": return .write
        case "run_command": return .run
        default: return .read
        }
    }

    static let definitions: [[String: Any]] = [
        function("list_dir", "List the files and folders in a folder of the workspace, with sizes. Use \".\" for the workspace itself.",
                 ["path": ["type": "string", "description": "Folder, relative to the workspace"]], required: ["path"]),
        function("read_file", "Read a text file from the workspace. For long files or logs, use tail to read only the last lines, or offset/limit for a range of lines.",
                 ["path": ["type": "string", "description": "File, relative to the workspace"],
                  "offset": ["type": "integer", "description": "First line to read (1-based), optional"],
                  "limit": ["type": "integer", "description": "Number of lines, optional"],
                  "tail": ["type": "integer", "description": "Read only the last N lines (for log files), optional"]],
                 required: ["path"]),
        function("write_file", "Create or overwrite a file in the workspace. Folders are created as needed. For binary files (for example a C64 .prg, an image or a zip), pass the bytes as base64 and set encoding to \"base64\".",
                 ["path": ["type": "string", "description": "File, relative to the workspace"],
                  "content": ["type": "string", "description": "The full file content (text, or base64 when encoding is base64)"],
                  "encoding": ["type": "string", "enum": ["text", "base64"], "description": "text (default) or base64"]],
                 required: ["path", "content"]),
        function("edit_file", "Replace one exact piece of text in a file of the workspace. old_text must occur exactly once.",
                 ["path": ["type": "string"], "old_text": ["type": "string"], "new_text": ["type": "string"]],
                 required: ["path", "old_text", "new_text"]),
        function("run_command", "Run a shell command (zsh) in the workspace folder and return its output and exit code. Use it to run scripts, build or test code, start programs (open file.ext), or inspect the system. Commands that never end (servers) are stopped after the timeout.",
                 ["command": ["type": "string", "description": "The command line"],
                  "timeout": ["type": "integer", "description": "Seconds before the command is stopped (default 120, max 1800)"]],
                 required: ["command"]),
    ]

    /// For the shared chat page: the files, without commands.
    static let fileNames = names.subtracting(["run_command"])
    static let fileDefinitions = definitions.filter { (($0["function"] as? [String: Any])?["name"] as? String) != "run_command" }

    static let imageDefinition = function(imageTool, "Look at an image file in the workspace (PNG, JPEG, GIF, TIFF): you get to see the picture itself. Use it to check what a program with a window shows, for example an emulator screenshot saved to a file, a chart or a rendered page.",
                                          ["path": ["type": "string", "description": "Image file, relative to the workspace"]], required: ["path"])

    /// The image a view_image call asks for, scaled down for the vision tower, or an error for the model.
    @MainActor static func image(_ call: ToolCall) -> Result<Attachment, Error> {
        let path = args(call)["path"] as? String ?? ""
        do {
            let url = try resolve(path)
            guard FileManager.default.fileExists(atPath: url.path) else { throw ToolError.notFound(path) }
            guard let a = ImageAttachment.make(from: url, minSide: 1024) else { throw ToolError.notImage(path) }
            return .success(a)
        } catch {
            return .failure(error)
        }
    }

    private static func function(_ name: String, _ description: String, _ properties: [String: Any], required: [String]) -> [String: Any] {
        ["type": "function", "function": ["name": name, "description": description,
                                          "parameters": ["type": "object", "properties": properties, "required": required]]]
    }

    // MARK: - paths

    enum ToolError: LocalizedError {
        case noWorkspace, meeting, notThere, gitSettings(String), outside(String), notFound(String), notUnique(Int), tooBig(String), badBase64, notImage(String), outsideShared(String)
        var errorDescription: String? {
            switch self {
            case .noWorkspace: return "No workspace folder is set. Ask the user to choose one (Werkmap in the chat)."
            case .meeting: return "Recorded conversations (Opnames) are closed to every tool. Do not try another way; the user reads them in the app."
            case .gitSettings(let p): return "\(p) belongs to git's own settings or hooks, which git runs outside the sandbox, so this tool does not write it. Tell the user what you wanted to change."
            case .outsideShared(let p): return "\(p) is outside the shared folder, and nothing outside it is open to this conversation. Do not try another way."
            case .outside(let p): return "\(p) is outside the workspace; this tool only works inside it. Elsewhere on this Mac, use run_command (ls, mdfind, cat)."
            case .notFound(let p): return "\(p) does not exist."
            case .notThere: return "old_text is not in the file. It must match exactly, spaces and line ends too: read the file again and copy it from there (without the line numbers)."
            case .notUnique(let n): return "old_text occurs \(n) times; it must occur exactly once. Include more surrounding text."
            case .tooBig(let p): return "\(p) is larger than 2 MB; read it with offset/limit or tail."
            case .badBase64: return "content is not valid base64."
            case .notImage(let p): return "\(p) is not an image this app can read (use PNG or JPEG)."
            }
        }
    }

    nonisolated static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "tif", "tiff", "bmp", "webp", "heic"]

    /// The pictures a command made: image files in the work folder (two folders deep) changed since it started, and
    /// image files its command line or output names (a screenshot in /tmp too). The newest `limit`, oldest first.
    static func newImages(in root: URL?, since start: Date, mentioned: String, limit: Int = 4) -> [URL] {
        var found: [String: (URL, Date)] = [:]
        func consider(_ url: URL) {
            guard imageExtensions.contains(url.pathExtension.lowercased()),
                  let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  v.isRegularFile == true, let date = v.contentModificationDate, date >= start.addingTimeInterval(-1) else { return }
            let real = url.resolvingSymlinksInPath()
            guard !Paths.isMeeting(real) else { return }
            found[real.path] = (real, date)
        }
        if let root, let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .isDirectoryKey],
                                                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
            var seen = 0
            for case let url as URL in e {
                seen += 1
                if seen > 5000 { break }
                // a/b/shot.png is two folders deep; deeper folders are not read
                if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    if e.level >= 3 { e.skipDescendants() }
                    continue
                }
                consider(url)
            }
        }
        let names = try? NSRegularExpression(pattern: #"[^\s'"`<>|;=(){}\[\]]+\.(?:png|jpe?g|gif|tiff?|bmp|webp|heic)\b"#, options: .caseInsensitive)
        let ns = mentioned as NSString
        for m in names?.matches(in: mentioned, range: NSRange(location: 0, length: ns.length)) ?? [] {
            let path = (ns.substring(with: m.range) as NSString).expandingTildeInPath
            if path.hasPrefix("/") { consider(URL(fileURLWithPath: path)) }
            else if let root { consider(root.appendingPathComponent(path)) }
        }
        return found.values.sorted { $0.1 < $1.1 }.suffix(limit).map(\.0)
    }

    /// The conversation's own folder while the chat client runs its tools; falls back to the last chosen folder.
    /// A task-local value: each conversation's run carries its own, so two runs at once never use each other's folder.
    @TaskLocal static var current: String?

    @MainActor static var workspace: URL? {
        let p = current ?? Settings.shared.workspace
        guard !p.isEmpty else { return nil }
        return URL(fileURLWithPath: p, isDirectory: true).resolvingSymlinksInPath()
    }

    /// A path inside the workspace, or an error. Symlinks are resolved first, so a link cannot lead outside.
    @MainActor static func resolve(_ path: String) throws -> URL {
        guard let root = workspace else { throw ToolError.noWorkspace }
        let expanded = (path as NSString).expandingTildeInPath
        let url = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : root.appendingPathComponent(expanded)
        let resolved = resolvingExisting(url.standardizedFileURL)
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard resolved.path == root.path || resolved.path.hasPrefix(rootPath) else { throw ChatClient.runWeb ? ToolError.outsideShared(path) : ToolError.outside(path) }
        guard !Paths.isMeeting(resolved) else { throw ToolError.meeting }
        return resolved
    }

    /// The same for a file the model writes: git's settings and hooks are closed, as for a command (GitGuard). For the
    /// shared chat page always: a hook would be a command after all.
    @MainActor static func resolveForWriting(_ path: String) throws -> URL {
        let url = try resolve(path)
        let parts = url.pathComponents.map { $0.lowercased() }
        if Settings.shared.sandboxCommands || ChatClient.runWeb, parts.contains(".git") { throw ToolError.gitSettings(path) }
        return url
    }

    /// Resolves the links in the deepest part of `url` that exists, then adds the rest. resolvingSymlinksInPath leaves a
    /// path that does not exist yet as it is, so "link/new/a.txt" with link -> ~/Other passed the check, and
    /// write_file created ~/Other/new/a.txt outside the work folder.
    nonisolated static func resolvingExisting(_ url: URL) -> URL {
        var existing = url
        var rest: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.pathComponents.count > 1 {
            rest.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        var resolved = existing.resolvingSymlinksInPath()
        for part in rest { resolved.appendPathComponent(part) }
        return resolved
    }

    @MainActor static func relative(_ url: URL) -> String {
        guard let root = workspace?.path else { return url.path }
        let p = url.path
        return p == root ? "." : (p.hasPrefix(root + "/") ? String(p.dropFirst(root.count + 1)) : p)
    }

    // MARK: - run

    static func args(_ call: ToolCall) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(call.arguments.utf8))) as? [String: Any] ?? [:]
    }

    static func label(for call: ToolCall) -> String {
        let a = args(call)
        let path = a["path"] as? String ?? ""
        switch call.name {
        case "list_dir": return L("Map bekijken: \(path)")
        case "read_file": return L("Lezen: \(path)")
        case "write_file": return L("Schrijven: \(path)")
        case "edit_file": return L("Aanpassen: \(path)")
        case "run_command": return L("Uitvoeren: \(a["command"] as? String ?? "")")
        case imageTool: return L("Afbeelding bekijken: \(path)")
        default: return call.name
        }
    }

    /// The start of a text on the approval card, which says so when there is more: the user decides on all of it.
    private static func shown(_ text: String, _ most: Int) -> String {
        let more = text.count - most
        return more > 0 ? String(text.prefix(most)) + "\n… " + L("nog \(more.formatted()) tekens, hier niet getoond") : text
    }

    /// What the user is asked to approve, in plain words.
    static func approvalText(for call: ToolCall) -> (title: String, detail: String) {
        let a = args(call)
        switch call.name {
        case "write_file":
            let content = a["content"] as? String ?? ""
            let binary = (a["encoding"] as? String) == "base64"
            return (L("Bestand schrijven: \(a["path"] as? String ?? "")"),
                    binary ? L("Binair bestand, \(Data(base64Encoded: content)?.count ?? 0) bytes") : shown(content, 1500))
        case "edit_file":
            return (L("Bestand aanpassen: \(a["path"] as? String ?? "")"),
                    "− \(shown(a["old_text"] as? String ?? "", 600))\n+ \(shown(a["new_text"] as? String ?? "", 600))")
        case "run_command":
            return (L("Commando uitvoeren in de werkmap"), a["command"] as? String ?? "")
        default:
            return (call.name, call.arguments)
        }
    }

    @MainActor static func run(_ call: ToolCall) async -> String {
        let a = args(call)
        do {
            switch call.name {
            case "list_dir": return try listDir(a["path"] as? String ?? ".")
            case "read_file":
                let path = a["path"] as? String ?? ""
                let url = try resolve(path), offset = a["offset"] as? Int, limit = a["limit"] as? Int, tail = a["tail"] as? Int
                return try await Task.detached { try readFile(path, at: url, offset: offset, limit: limit, tail: tail) }.value
            case "write_file": return try writeFile(a["path"] as? String ?? "", content: a["content"] as? String ?? "", base64: (a["encoding"] as? String) == "base64")
            case "edit_file": return try editFile(a["path"] as? String ?? "", old: a["old_text"] as? String ?? "", new: a["new_text"] as? String ?? "")
            case "run_command": return try await runCommand(a["command"] as? String ?? "", timeout: min(max(a["timeout"] as? Int ?? 120, 1), 1800))
            default: return "Unknown tool \(call.name)"
            }
        } catch {
            return "Error: \(error.localizedDescription)"
        }
    }

    /// Where a snapshot is needed before this call: the file it writes, or the whole folder for a command. Nil when the
    /// call changes nothing (or its path is refused).
    @MainActor static func snapshotScope(_ call: ToolCall) -> (folder: URL, paths: [String]?)? {
        guard let root = workspace else { return nil }
        switch right(for: call.name) {
        case .read: return nil
        case .run: return (root, nil)
        case .write:
            guard let url = try? resolve(args(call)["path"] as? String ?? ""), url.path != root.path else { return nil }
            return (root, [relative(url)])
        }
    }

    @MainActor static func listDir(_ path: String) throws -> String {
        let url = try resolve(path)
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]) else {
            throw ToolError.notFound(path)
        }
        let df = ISO8601DateFormatter()
        let lines = items.sorted { $0.lastPathComponent < $1.lastPathComponent }.prefix(500).map { item -> String in
            let v = try? item.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
            let date = v?.contentModificationDate.map { df.string(from: $0) } ?? ""
            return v?.isDirectory == true ? "\(item.lastPathComponent)/  \(date)" : "\(item.lastPathComponent)  \(v?.fileSize ?? 0) bytes  \(date)"
        }
        return lines.isEmpty ? "(empty folder) \(relative(url))" : "\(relative(url)):\n" + lines.joined(separator: "\n")
    }

    /// The part of a large file that was asked for, read in pieces: line `first` and on, or the last `tail` lines.
    private static func part(of url: URL, size: Int, first: Int, tail: Int?) throws -> (data: Data, first: Int) {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        let most = 2_000_000
        // the place to read from, and how many lines come before it
        var from = tail == nil ? size : max(0, size - most), before = 0, at = 0
        while at < from, let d = try fh.read(upToCount: min(1 << 20, from - at)), !d.isEmpty {
            var found: Int?
            d.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                var p = 0
                while p < b.count, let hit = memchr(b.baseAddress! + p, 10, b.count - p) {
                    p = b.baseAddress!.distance(to: UnsafeRawPointer(hit)) + 1
                    before += 1
                    if tail == nil, before == first - 1 { found = at + p; return }
                }
            }
            if let found { from = found; break }
            at += d.count
        }
        if tail == nil {
            if first <= 1 { from = 0; before = 0 } else if before < first - 1 { return (Data(), before + 1) }
        }
        try fh.seek(toOffset: UInt64(from))
        return (try fh.read(upToCount: most) ?? Data(), before + 1)
    }

    static func readFile(_ path: String, at url: URL, offset: Int?, limit: Int?, tail: Int?) throws -> String {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { throw ToolError.notFound(path) }
        // (a pipe or a device never ends)
        guard attrs[.type] as? FileAttributeType == .typeRegular else { return "\(path) is a folder or another thing that is not a file; use list_dir." }
        let size = attrs[.size] as? Int ?? 0
        // a negative tail or limit stopped the whole app (suffix(-50) is a fatal error in Swift)
        let tail = tail.flatMap { $0 > 0 ? $0 : nil }
        let limit = limit.map { max(1, $0) }
        let data: Data
        var start = 1     // the line number of the first line in `data`
        if size > 2_000_000 {
            guard tail != nil || offset != nil || limit != nil else { throw ToolError.tooBig(path) }
            (data, start) = try part(of: url, size: size, first: max(1, offset ?? 1), tail: tail)
            if data.isEmpty { return "\(path) has \(start) lines; there is no line \(offset ?? 1)." }
        } else {
            data = try Data(contentsOf: url)
        }
        let text = String(decoding: data, as: UTF8.self)
        if data.prefix(8000).contains(0) {
            return "\(path) is a binary file (\(size) bytes). Its first bytes as hex: " + data.prefix(64).map { String(format: "%02x", $0) }.joined(separator: " ")
        }
        var lines = text.components(separatedBy: "\n")
        var first = start
        if let tail { first = start + max(0, lines.count - tail); lines = Array(lines.suffix(tail)) }
        else if offset != nil || limit != nil {
            first = max(1, offset ?? 1)
            if first > start + lines.count - 1 { return "\(path) has \(start + lines.count - 1) lines; there is no line \(first)." }
            lines = Array(lines.dropFirst(first - start).prefix(limit ?? 400))
        }
        var out = lines.enumerated().map { "\(first + $0.offset)\t\($0.element)" }.joined(separator: "\n")
        if out.count > 40_000 { out = String(out.prefix(40_000)) + "\n… (truncated; use offset/limit)" }
        return out
    }

    @MainActor static func writeFile(_ path: String, content: String, base64: Bool) throws -> String {
        let url = try resolveForWriting(path)
        let data: Data
        if base64 {
            guard let d = Data(base64Encoded: content, options: .ignoreUnknownCharacters) else { throw ToolError.badBase64 }
            data = d
        } else {
            data = Data(content.utf8)
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return "Wrote \(data.count) bytes to \(relative(url))"
    }

    @MainActor static func editFile(_ path: String, old: String, new: String) throws -> String {
        let url = try resolveForWriting(path)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { throw ToolError.notFound(path) }
        guard !old.isEmpty else { throw ToolError.notThere }
        let count = text.components(separatedBy: old).count - 1
        guard count > 0 else { throw ToolError.notThere }
        guard count == 1 else { throw ToolError.notUnique(count) }
        try text.replacingOccurrences(of: old, with: new).write(to: url, atomically: true, encoding: .utf8)
        return "Edited \(relative(url))"
    }

    /// Runs in the workspace with the user's login shell environment; output is capped so it fits the context.
    @MainActor static func runCommand(_ command: String, timeout: Int) async throws -> String {
        guard let root = workspace else { throw ToolError.noWorkspace }
        return await runShell(command, in: root, timeout: timeout, owner: ChatClient.runConversation, studio: ChatClient.runStudio != nil,
                              sandbox: CommandSandbox.policy(root))
    }

    /// A zsh command line in a folder, stopped after the timeout or when the user presses stop. Also used by the
    /// system tools, which work in the home folder. With `sandbox` it runs inside the fence (CommandSandbox).
    static func runShell(_ command: String, in root: URL, timeout: Int, executable: String = "/bin/zsh", arguments: [String]? = nil,
                         owner: Conversation.ID? = nil, studio: Bool = false, sandbox: CommandSandbox.Policy? = nil) async -> String {
        let stopped = StopFlag()
        return await withTaskCancellationHandler(operation: { await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: executable)
                p.arguments = arguments ?? ["-lc", command]
                p.currentDirectoryURL = root
                var opener: SandboxOpener?
                let git = sandbox.flatMap { CommandSandbox.gitGuard($0) }
                if let sandbox {
                    let shims = arguments == nil ? CommandSandbox.installShims() : nil
                    opener = shims == nil ? nil : SandboxOpener(network: sandbox.network)
                    do {
                        let w = try CommandSandbox.wrapped(executable, arguments ?? ["-lc", CommandSandbox.commandLine(command)], policy: sandbox,
                                                           git: git, shims: shims, requests: opener?.folder)
                        p.executableURL = URL(fileURLWithPath: w.exe)
                        p.arguments = w.arguments
                        p.environment = w.environment
                    } catch {
                        opener?.finish()
                        cont.resume(returning: "Error: \(error.localizedDescription)\n[exit code 71]")
                        return
                    }
                }
                defer { opener?.finish() }
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = pipe
                p.standardInput = FileHandle.nullDevice
                var output = CommandOutput()
                let lock = NSLock()
                // everything the command wrote is in when the pipe closes; the program itself may live on without it
                let closed = DispatchSemaphore(value: 0), ended = DispatchSemaphore(value: 0)
                pipe.fileHandleForReading.readabilityHandler = { h in
                    let d = h.availableData
                    if d.isEmpty { h.readabilityHandler = nil; closed.signal(); return }
                    lock.lock(); output.append(d); lock.unlock()
                }
                p.terminationHandler = { _ in ended.signal() }
                do { try p.run() } catch {
                    cont.resume(returning: "Error: could not start the command: \(error.localizedDescription)")
                    return
                }
                let deadline = Date().addingTimeInterval(TimeInterval(timeout))
                var timedOut = false
                while p.isRunning {
                    opener?.poll()
                    if Date() > deadline { timedOut = true; stopTree(p.processIdentifier); break }
                    if stopped.isSet { stopTree(p.processIdentifier); break }
                    // (a short command is over at once, not at the next look)
                    if ended.wait(timeout: .now() + 0.05) == .success { break }
                }
                // a program that ignores SIGTERM held the conversation for good (waitUntilExit without a limit)
                let grace = Date().addingTimeInterval(3)
                while p.isRunning && Date() < grace { Thread.sleep(forTimeInterval: 0.1) }
                if p.isRunning { stopTree(p.processIdentifier, signal: SIGKILL) }
                p.waitUntilExit()
                let switchedOff = git?.check()
                // what the command started with & lives on in its process group (the shell led it): remembered, so it
                // is stopped later and does not pile up (the Studio's agents left ten emulators open)
                let leftover = BackgroundPrograms.register(group: p.processIdentifier, owner: owner, studio: studio)
                // a program started with & keeps this pipe open: what it writes later is read and dropped, so it keeps
                // running and the command is over now
                _ = closed.wait(timeout: .now() + 0.1)
                pipe.fileHandleForReading.readabilityHandler = { h in
                    if h.availableData.isEmpty { h.readabilityHandler = nil }
                }
                lock.lock()
                var text = output.text
                let missing = output.dropped
                lock.unlock()
                if text.count > 30_000 { text = String(text.prefix(12_000)) + "\n… (\(text.count - 24_000 + missing) characters cut) …\n" + String(text.suffix(12_000)) }
                let status = timedOut ? "stopped after \(timeout) s (timeout)" : stopped.isSet ? "stopped by the user" : "exit code \(p.terminationStatus)"
                let note = !leftover ? "" : studio
                    ? "\n[the program started in the background keeps running until you start the next one in the background, or your task ends; start at most one emulator and reuse it]"
                    : "\n[the program started in the background keeps running until you start the next one in the background]"
                let fence = p.terminationStatus == 0 ? nil : sandbox.flatMap { CommandSandbox.note(text, policy: $0) }
                cont.resume(returning: (text.isEmpty ? "(no output)" : text) + note + (fence.map { "\n" + $0 } ?? "") + (switchedOff.map { "\n" + $0 } ?? "") + "\n[\(status)]")
            }
        } }, onCancel: { stopped.set() })
    }

    /// What a command wrote: its start and its end. Only the first 400 kB used to be kept, so of a long build log the
    /// end was gone, where the error stands.
    struct CommandOutput {
        static let keep = 200_000
        private var head = Data(), tail = Data()
        private(set) var dropped = 0

        mutating func append(_ d: Data) {
            let room = max(0, Self.keep - head.count)
            head.append(d.prefix(room))
            guard d.count > room else { return }
            tail.append(d.dropFirst(room))
            // (cut now and then, not at every piece)
            if tail.count > Self.keep * 2 {
                dropped += tail.count - Self.keep
                tail = Data(tail.suffix(Self.keep))
            }
        }

        var text: String {
            dropped == 0 ? String(decoding: head + tail, as: UTF8.self) : String(decoding: head, as: UTF8.self) + String(decoding: tail, as: UTF8.self)
        }
    }

    /// Stop pressed while a command runs.
    private final class StopFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
        func set() { lock.lock(); value = true; lock.unlock() }
    }

    /// The command and everything it started, children first. Programs detached with `open` are not among them.
    private static func stopTree(_ pid: pid_t, signal: Int32 = SIGTERM) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-P", String(pid)]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        if (try? p.run()) != nil {
            let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            for child in out.split(separator: "\n").compactMap({ pid_t($0) }) { stopTree(child, signal: signal) }
        }
        kill(pid, signal)
    }
}

/// Programs a command left running in the background (`x64sc … &`), with the conversation that started them. A
/// conversation keeps one: its next background program stops the one before. What a Studio agent leaves is stopped
/// when its task ends; in an ordinary chat the program stays for the user to use.
enum BackgroundPrograms {
    private struct Group { var id: pid_t; var owner: Conversation.ID?; var studio: Bool }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var groups: [Group] = []

    /// After a command: is anything of its process group still running? Then it is remembered, and what the same
    /// conversation left running before is stopped.
    static func register(group: pid_t, owner: Conversation.ID?, studio: Bool) -> Bool {
        guard alive(group) else { return false }
        lock.lock()
        groups.removeAll { !alive($0.id) }
        let older = owner == nil ? [] : groups.filter { $0.owner == owner }.map(\.id)
        groups.removeAll { owner != nil && $0.owner == owner }
        groups.append(Group(id: group, owner: owner, studio: studio))
        lock.unlock()
        older.forEach { stop($0) }
        return true
    }

    /// Stops what this conversation left running (a Studio agent whose task is done).
    static func stop(owner: Conversation.ID) {
        lock.lock()
        let mine = groups.filter { $0.owner == owner }.map(\.id)
        groups.removeAll { $0.owner == owner }
        lock.unlock()
        mine.forEach { stop($0) }
    }

    /// The app quits: what the Studio left running goes with it.
    static func stopStudio() {
        lock.lock()
        let studio = groups.filter(\.studio).map(\.id)
        groups.removeAll(where: \.studio)
        lock.unlock()
        studio.forEach { stop($0, wait: false) }
    }

    static var count: Int { lock.lock(); defer { lock.unlock() }; return groups.filter { alive($0.id) }.count }

    static func alive(_ group: pid_t) -> Bool { group > 1 && kill(-group, 0) == 0 }

    /// The whole group: a polite stop, and after 2 s one it cannot ignore.
    static func stop(_ group: pid_t, wait: Bool = true) {
        guard alive(group) else { return }
        kill(-group, SIGTERM)
        guard wait else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if alive(group) { kill(-group, SIGKILL) }
        }
    }
}
