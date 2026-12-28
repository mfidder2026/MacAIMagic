import Foundation

/// Keeps a conversation's place in the engine across a switch and a restart.
///
/// The engine has one slot: what it read of a conversation (its KV cache) is lost when another conversation, a task,
/// the heartbeat or Documents uses it, and when the engine stops. Reading it again costs minutes on a large model
/// (DeepSeek-V4.1-Flash reads ~145 tokens/s: a conversation of 30,000 tokens is 3.5 minutes). llama-server can write a
/// slot to a file and read it back (`--slot-save-path`, `/slots/0?action=save|restore`): measured with Ling-3.0-tiny,
/// a 6,820-token prompt took 23 s to read, 0.05 s to save and 0.02 s to restore, also in an engine started anew.
///
/// So: when another conversation gets the engine, the one that had it is saved; a conversation that comes back is
/// restored first. Before the engine stops, the conversation in it is saved. The engine compares the restored tokens
/// with the new prompt itself, so a conversation that changed meanwhile only reuses what is still the same.
@MainActor
final class SlotKeeper {
    /// The engine's address, and what the saved state belongs to: model, context and vision (a state only fits the
    /// same setup). Nil: the engine does not keep states (stopped, a cluster, or switched off).
    private(set) var baseURL: URL?
    private(set) var key: String?
    /// The conversation whose state is in the engine now, and whether it changed since it was saved or restored.
    private(set) var current: UUID?
    private var unsaved = false
    /// The start of a new conversation's prompt (instructions and tools) as a request that reads only that, with the name
    /// its state is kept under. The same start gives the same bytes, so the same name.
    struct Start: Sendable {
        let id: String
        let body: Data
    }
    /// A start that was asked for and not there yet: read and kept once the engine has nothing else to do.
    private(set) var missing: Start?
    /// Starts kept: each folder, day and set of tools has its own. The newest stay, and none unused for a week (it holds the
    /// notes and the memory as they were).
    nonisolated static let keptStarts = 6
    nonisolated static let startAge: TimeInterval = 7 * 86_400
    /// The conversation in the engine changed since it was saved.
    var hasUnsaved: Bool { current != nil && unsaved && Settings.shared.keepEngineMemory }
    /// Saves and restores, in order, for the tests.
    private(set) var log: [String] = []
    /// A line for the engine's log: what was saved or restored, how large and how fast, or why not.
    var note: ((String) -> Void)?
    let folder: URL

    nonisolated static var defaultFolder: URL { Paths.appSupport.appendingPathComponent("EngineMemory", isDirectory: true) }

    init(folder: URL = SlotKeeper.defaultFolder) {
        self.folder = folder
        Self.all.append(Weak(self))
    }

    /// The engine started with `--slot-save-path folder`: states fit this key from now on.
    func started(baseURL: URL, key: String) {
        reader = nil
        self.baseURL = baseURL
        self.key = key
        going = false
        current = nil
        unsaved = false
        missing = nil
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// The engine has been told to stop: nothing more is saved (a run that ends because of the stop would try).
    private var going = false
    func willStop() { going = true }

    /// Splash runs: it has no slots and keeps what conversations share itself, on the SSD too. A start is only read there.
    func reads(baseURL: URL) {
        stopped()
        reader = baseURL
    }
    private var reader: URL?
    /// A new conversation's start can be read beforehand.
    var takesStarts: Bool { baseURL != nil || reader != nil }

    /// The engine stopped: nothing is in it any more.
    func stopped() {
        going = false
        reader = nil
        baseURL = nil
        key = nil
        current = nil
        unsaved = false
        missing = nil
    }

    nonisolated static func fileName(key: String, conversation: UUID) -> String {
        // llama-server takes a plain file name: no slashes, no spaces
        let safe = key.map { $0.isLetter || $0.isNumber || "-_.".contains($0) ? $0 : "_" }
        return String(safe) + "--" + conversation.uuidString + ".bin"
    }

    nonisolated static func startName(key: String, start: String) -> String {
        let safe = key.map { $0.isLetter || $0.isNumber || "-_.".contains($0) ? $0 : "_" }
        return String(safe) + "--start-" + start + ".bin"
    }

    private func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) }

    /// `owner` gets the engine for an answer: the conversation that had it is saved, and `owner`'s state comes back.
    /// `start`: for the first question of a conversation, which has no state yet: the kept start of its prompt comes back
    /// instead, so the engine reads only the question. A start that is not kept yet is remembered (`keepMissingStart`).
    func enter(_ owner: UUID, start: Start? = nil) async {
        guard let key, baseURL != nil, Settings.shared.keepEngineMemory else { return }
        if current == owner { unsaved = true; return }
        await saveCurrent()
        current = owner
        unsaved = true
        let name = Self.fileName(key: key, conversation: owner)
        if exists(name) {
            if await call("restore", name, owner) {
                log.append("restore " + owner.uuidString)
                touch(name)
            }
            return
        }
        guard let start else { return }
        let kept = Self.startName(key: key, start: start.id)
        guard exists(kept) else { missing = start; return }
        if await call("restore", kept, owner) {
            log.append("restore start")
            touch(kept)
        } else {
            // a file the engine cannot use (cut off, another build): made again
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(kept))
            missing = start
        }
    }

    /// Is this start kept already?
    func hasStart(_ start: Start) -> Bool { key.map { exists(Self.startName(key: $0, start: start.id)) } ?? false }

    /// Reads the start of a prompt and keeps it for the conversations to come. The caller holds the model's gate. After an
    /// answer the engine still has that start (a hybrid model in a context checkpoint), so little is read again; right after
    /// loading it is read whole, before the first question.
    func keep(_ start: Start) async {
        guard !going, Settings.shared.keepEngineMemory else { return }
        if let reader {
            if await read(start, at: reader) != nil { log.append("read start") }
            return
        }
        guard let key, let baseURL else { return }
        if missing?.id == start.id { missing = nil }
        let name = Self.startName(key: key, start: start.id)
        guard !exists(name) else { return }
        await saveCurrent()
        // its state could not be written: it stays in the engine
        guard !unsaved else { return }
        current = nil
        guard let tokens = await read(start, at: baseURL), !going, self.key == key else { return }
        guard await call("save", name, nil) else { return }
        // Documents or another program may have got the engine in between: then this is not the start
        if tokens > 0, let savedTokens, !(tokens - 1...tokens + 2).contains(savedTokens) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            return
        }
        log.append("save start")
        prune()
    }

    /// Has the engine read a start: its tokens (0 when the engine does not say), or nil when that failed.
    private func read(_ start: Start, at url: URL) async -> Int? {
        var req = URLRequest(url: url.appendingPathComponent("v1/chat/completions"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !Settings.shared.apiKey.isEmpty { req.setValue("Bearer \(Settings.shared.apiKey)", forHTTPHeaderField: "Authorization") }
        req.httpBody = start.body
        req.timeoutInterval = 600
        guard let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let usage = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["usage"] as? [String: Any]
        return usage?["prompt_tokens"] as? Int ?? 0
    }

    /// Something else uses the engine (Documents, an image description): the conversation in it is saved first.
    func yield() async {
        await saveCurrent()
        current = nil
    }

    /// Is the engine writing an answer right now? llama-server holds a save back until the slot is free, so a save then
    /// waits for the whole answer (and a stop with it). Nil when the engine does not answer.
    func engineBusy() async -> Bool? {
        guard let baseURL else { return nil }
        var req = URLRequest(url: baseURL.appendingPathComponent("slots"))
        req.timeoutInterval = 2
        if !Settings.shared.apiKey.isEmpty { req.setValue("Bearer \(Settings.shared.apiKey)", forHTTPHeaderField: "Authorization") }
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let slots = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        return slots.contains { ($0["is_processing"] as? Bool) == true }
    }

    /// Writes the state of the conversation in the engine to its file, when it changed. `onlyWhenIdle`: not while the
    /// engine writes an answer (a stop must not wait for it; the last finished answer was saved already).
    func saveCurrent(onlyWhenIdle: Bool = false) async {
        guard let key, let owner = current, unsaved, !going, Settings.shared.keepEngineMemory else { return }
        if onlyWhenIdle, await engineBusy() != false {
            note?("MacAIMagic: gesprek \(owner.uuidString.prefix(8)) niet bewaard: de engine was nog bezig")
            return
        }
        unsaved = false
        let name = Self.fileName(key: key, conversation: owner)
        if await call("save", name, owner) {
            log.append("save " + owner.uuidString)
            prune()
        } else if current == owner {
            // not saved: the next chance (another conversation, the engine stopping, quitting) tries again. It stayed
            // "saved", so after a failed save a quit skipped it too.
            unsaved = true
        }
    }

    private func request(_ action: String, _ name: String) -> URLRequest? {
        guard let baseURL, var parts = URLComponents(url: baseURL.appendingPathComponent("slots/0"), resolvingAgainstBaseURL: false)
        else { return nil }
        parts.queryItems = [URLQueryItem(name: "action", value: action)]
        guard let url = parts.url else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !Settings.shared.apiKey.isEmpty { req.setValue("Bearer \(Settings.shared.apiKey)", forHTTPHeaderField: "Authorization") }
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["filename": name])
        // a DeepSeek state is ~5 GB: a few seconds on the SSD
        req.timeoutInterval = 60
        return req
    }

    /// How many tokens the engine said it wrote, at the last save.
    private var savedTokens: Int?

    private func call(_ action: String, _ name: String, _ owner: UUID?) async -> Bool {
        let start = Date()
        guard let req = request(action, name) else { return false }
        do {
            // in a task of its own: a stop cancels the run that saves at its end, and URLSession then cancelled the save
            // too ("save mislukt: cancelled"); a 164K-token conversation had to be read again, about 12 minutes
            let (data, resp) = try await Task { try await URLSession.shared.data(for: req) }.value
            let ok = (resp as? HTTPURLResponse)?.statusCode == 200
            savedTokens = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["n_saved"] as? Int
            note?(Self.describe(action, owner, ok: ok, data: data, seconds: Date().timeIntervalSince(start)))
            return ok
        } catch {
            note?("MacAIMagic: \(Self.label(owner)) \(action) mislukt: \(error.localizedDescription)")
            return false
        }
    }

    nonisolated static func label(_ owner: UUID?) -> String { owner.map { "gesprek " + $0.uuidString.prefix(8) } ?? "begin van een gesprek" }

    /// "MacAIMagic: gesprek 1A2B3C4D save: 19917 tokens, 81 MB in 0.03 s" or the engine's error.
    nonisolated static func describe(_ action: String, _ owner: UUID?, ok: Bool, data: Data, seconds: Double) -> String {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let head = "MacAIMagic: \(label(owner)) \(action)"
        guard ok else {
            let err = (json["error"] as? [String: Any])?["message"] as? String ?? String(decoding: data.prefix(200), as: UTF8.self)
            return head + " mislukt: " + err
        }
        let tokens = json["n_saved"] ?? json["n_restored"] ?? "?"
        let bytes = (json["n_written"] ?? json["n_read"]) as? Int ?? 0
        return head + String(format: ": %@ tokens, %.0f MB in %.2f s", "\(tokens)", Double(bytes) / 1e6, seconds)
    }

    /// For quitting the app, where nothing async runs any more: saves within `timeout` seconds, blocking.
    func saveBlocking(timeout: TimeInterval = 20) {
        guard let key, let owner = current, unsaved, Settings.shared.keepEngineMemory else { return }
        let name = Self.fileName(key: key, conversation: owner)
        guard var req = request("save", name) else { return }
        // while an answer is being written the engine holds the save back until it is done: then nothing is saved
        if let baseURL {
            var check = URLRequest(url: baseURL.appendingPathComponent("slots"))
            check.timeoutInterval = 2
            if !Settings.shared.apiKey.isEmpty { check.setValue("Bearer \(Settings.shared.apiKey)", forHTTPHeaderField: "Authorization") }
            let checked = DispatchSemaphore(value: 0)
            var busy = true
            URLSession.shared.dataTask(with: check) { data, _, _ in
                let slots = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] }
                busy = slots.map { $0.contains { ($0["is_processing"] as? Bool) == true } } ?? true
                checked.signal()
            }.resume()
            _ = checked.wait(timeout: .now() + 3)
            if busy {
                note?("MacAIMagic: gesprek \(owner.uuidString.prefix(8)) niet bewaard bij afsluiten: de engine was nog bezig")
                return
            }
        }
        req.timeoutInterval = timeout
        let done = DispatchSemaphore(value: 0)
        var ok = false
        var body = Data()
        let start = Date()
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            ok = (resp as? HTTPURLResponse)?.statusCode == 200
            body = data ?? Data()
            done.signal()
        }.resume()
        let answered = done.wait(timeout: .now() + timeout) == .success
        note?(answered ? Self.describe("save (afsluiten)", owner, ok: ok, data: body, seconds: Date().timeIntervalSince(start))
                       : "MacAIMagic: gesprek \(owner.uuidString.prefix(8)) save (afsluiten) duurde langer dan \(Int(timeout)) s")
        guard answered, ok else { return }
        unsaved = false
        log.append("save " + owner.uuidString)
    }

    // MARK: - files

    private func touch(_ name: String) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: folder.appendingPathComponent(name).path)
    }

    /// The most the saved states may take: 40 GB, and never more than a tenth of the free disk.
    var limit: UInt64 {
        let free = (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage.map { UInt64(max(0, $0)) } ?? 0
        return min(40_000_000_000, max(2_000_000_000, (free + used) / 10))
    }

    private var files: [(url: URL, size: UInt64, date: Date)] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        return urls.filter { $0.pathExtension == "bin" }.map { url in
            let v = try? url.resourceValues(forKeys: Set(keys))
            return (url, UInt64(v?.fileSize ?? 0), v?.contentModificationDate ?? .distantPast)
        }
    }

    var used: UInt64 { files.reduce(0) { $0 + $1.size } }

    /// Deletes the oldest states until they fit in `limit` (the newest always stays).
    func prune(limit custom: UInt64? = nil) {
        let cap = custom ?? limit
        let starts = files.filter { $0.url.lastPathComponent.contains("--start-") }.sorted { $0.date > $1.date }
        for (i, f) in starts.enumerated() where i >= Self.keptStarts || Date().timeIntervalSince(f.date) > Self.startAge {
            try? FileManager.default.removeItem(at: f.url)
        }
        var all = files.sorted { $0.date > $1.date }
        var total = all.reduce(0) { $0 + $1.size }
        while total > cap, all.count > 1, let oldest = all.popLast() {
            try? FileManager.default.removeItem(at: oldest.url)
            total -= oldest.size
        }
    }

    /// A conversation was deleted: its states go too.
    func forget(_ conversation: UUID) {
        for f in files where f.url.lastPathComponent.hasSuffix("--" + conversation.uuidString + ".bin") {
            try? FileManager.default.removeItem(at: f.url)
        }
        if current == conversation { current = nil; unsaved = false }
    }

    /// Everything saved, for Settings → Engine.
    func clear() {
        for f in files { try? FileManager.default.removeItem(at: f.url) }
        current = nil
        unsaved = false
    }

    /// A conversation was deleted: its states go, in every engine's folder.
    static func forgetAll(_ conversation: UUID) {
        all.removeAll { $0.keeper == nil }
        let keepers = all.compactMap(\.keeper)
        if keepers.isEmpty { SlotKeeper(folder: defaultFolder).forget(conversation) }
        for k in keepers { k.forget(conversation) }
    }

    /// Everything saved, from Settings.
    static func clearAll() {
        all.removeAll { $0.keeper == nil }
        let keepers = all.compactMap(\.keeper)
        if keepers.isEmpty { SlotKeeper(folder: defaultFolder).clear() }
        for k in keepers { k.clear() }
    }

    static var usedText: String {
        let k = all.compactMap(\.keeper).first { $0.folder == defaultFolder } ?? SlotKeeper(folder: defaultFolder)
        // the formatter says "Zero KB" in English, whatever the app's language
        return k.used == 0 ? "0 GB" : ByteCountFormatter.string(fromByteCount: Int64(k.used), countStyle: .file)
    }

    // MARK: - the engine at an address

    private struct Weak { weak var keeper: SlotKeeper?; init(_ k: SlotKeeper) { keeper = k } }
    private static var all: [Weak] = []

    /// A request outside the chat goes to `url`: the keeper of the engine there saves its conversation first.
    static func yield(to url: URL) async {
        all.removeAll { $0.keeper == nil }
        for k in all.compactMap(\.keeper) where k.baseURL.map({ Self.sameEngine($0, url) }) == true { await k.yield() }
    }

    nonisolated static func sameEngine(_ a: URL, _ b: URL) -> Bool { a.port == b.port && (a.host == b.host || [a.host, b.host].allSatisfy { ["127.0.0.1", "localhost", "0.0.0.0"].contains($0) }) }
}
