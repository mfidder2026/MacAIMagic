import Foundation

/// The app's own log (app.log): what went wrong, with the time, so a failure can be traced afterwards.
/// The engines write their own logs (engine*.log, image.log); Help → Logboek shows them all.
enum AppLog {
    /// Past this size the oldest half is dropped.
    static let maxBytes = 1_000_000
    static var file: URL { Paths.appSupport.appendingPathComponent("app.log") }

    private static let queue = DispatchQueue(label: "MacAIMagic.AppLog")
    static let underTests = NSClassFromString("XCTestCase") != nil

    static func error(_ area: String, _ text: String) { write("FOUT", area, text) }
    static func info(_ area: String, _ text: String) { write("info", area, text) }

    static func write(_ level: String, _ area: String, _ text: String, to url: URL? = nil) {
        // the tests make engines fail on purpose: that is not the owner's log
        if url == nil && underTests { return }
        let target = url ?? file
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withInternetDateTime])
        let line = "\(stamp) [\(level)] \(area): \(text.replacingOccurrences(of: "\n", with: "\n    "))\n"
        queue.async { append(line, to: target) }
    }

    /// Waits until every line written so far is in the file (for tests, and before showing the log).
    static func flush() { queue.sync {} }

    private static func append(_ line: String, to url: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        defer { try? h.close() }
        let end = (try? h.seekToEnd()) ?? 0
        if end + UInt64(line.utf8.count) > UInt64(maxBytes), let all = try? Data(contentsOf: url) {
            // keep the newest half, from the start of a line
            var rest = all.suffix(maxBytes / 2)
            if let nl = rest.firstIndex(of: 0x0A) { rest = rest[(nl + 1)...] }
            try? h.truncate(atOffset: 0)
            try? h.write(contentsOf: Data(rest))
        }
        try? h.write(contentsOf: Data(line.utf8))
    }

    /// Every log of the app, the app's own first, then the newest.
    static func files(in folder: URL = Paths.appSupport) -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]))?
            .filter { $0.pathExtension == "log" } ?? []
        func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        return all.sorted { a, b in
            if (a.lastPathComponent == "app.log") != (b.lastPathComponent == "app.log") { return a.lastPathComponent == "app.log" }
            return date(a) > date(b)
        }
    }

    /// The end of a log, at most `bytes` long, starting on a whole line.
    static func tail(_ url: URL, bytes: Int = 300_000) -> String {
        guard let h = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        let start = size > UInt64(bytes) ? size - UInt64(bytes) : 0
        try? h.seek(toOffset: start)
        var data = (try? h.readToEnd()) ?? Data()
        if start > 0, let nl = data.firstIndex(of: 0x0A) { data = data[(nl + 1)...] }
        return String(decoding: data, as: UTF8.self)
    }
}
