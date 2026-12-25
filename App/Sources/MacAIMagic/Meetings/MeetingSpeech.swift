import FluidAudio
import Foundation

/// A word with its place in the sound, in seconds.
struct HeardWord: Codable, Hashable, Sendable {
    var text: String
    var start: Double
    var end: Double
}

/// Somebody speaks from here to there. Who that is, the model does not know: a number.
struct SpeakerTurn: Codable, Hashable, Sendable {
    var speaker: String
    var start: Double
    var end: Double
}

/// What turns sound into words and turns; the tests give their own.
protocol MeetingEars: Sendable {
    func words(_ sound: URL, language: String, progress: @escaping @Sendable (Double) -> Void) async throws -> [HeardWord]
    /// `speakers`: how many people took part, when the user said so.
    func turns(_ sound: URL, speakers: Int?, progress: @escaping @Sendable (Double) -> Void) async throws -> [SpeakerTurn]
    /// Gives the memory back.
    func rest() async
}

/// The speech models on this Mac, downloaded once when the user asks for them. Every file is checked against its sha256;
/// what was already right stays when a download is broken off.
@MainActor
final class MeetingSpeech: ObservableObject {
    static let shared = MeetingSpeech()

    enum State: Equatable { case unavailable, notInstalled, installing(Double), installed, failed(String) }
    @Published private(set) var state: State = .notInstalled

    let downloads: [SpeechDownload]
    let folder: URL
    /// Gets one file; the tests give their own.
    var fetch: @Sendable (URL, @escaping @Sendable (Double) -> Void) async throws -> URL = MeetingSpeech.load
    private var job: Task<Void, Never>?
    private var fingerprint: String { downloads.flatMap(\.files).map(\.sha256).joined(separator: "\n") }
    private var ready: URL { folder.appendingPathComponent("klaar") }
    var size: UInt64 { downloads.reduce(0) { $0 + $1.size } }

    init(downloads: [SpeechDownload] = ModelCatalog.shared.speech,
         folder: URL = Paths.appSupport.appendingPathComponent("Speech", isDirectory: true)) {
        self.downloads = downloads
        self.folder = folder
        refresh()
    }

    func refresh() {
        if case .installing = state { return }
        if downloads.isEmpty || SystemInfo.generation(of: SystemInfo.current().chip) == nil { state = .unavailable }
        else { state = (try? String(contentsOf: ready, encoding: .utf8)) == fingerprint ? .installed : .notInstalled }
    }

    struct Failure: LocalizedError { let errorDescription: String? }

    func install() {
        if case .installing = state { return }
        guard !downloads.isEmpty else { return }
        state = .installing(0)
        job = Task { await run() }
    }

    func cancel() { job?.cancel() }

    private func run() async {
        let total = Double(max(size, 1)), files = downloads.flatMap(\.files), folder = folder, fetch = fetch
        do {
            var done = 0.0
            for f in files {
                guard let url = URL(string: f.url), !f.local.contains("..") else { throw Failure(errorDescription: f.local) }
                let to = folder.appendingPathComponent(f.local), before = done
                if await !Self.right(to, f) {
                    try Task.checkCancellation()
                    let got = try await fetch(url) { part in
                        Task { @MainActor [weak self] in self?.show((before + part * Double(f.size)) / total) }
                    }
                    guard await Self.right(got, f) else {
                        try? FileManager.default.removeItem(at: got)
                        throw Failure(errorDescription: L("De download klopt niet (een andere checksum); er is niets geïnstalleerd."))
                    }
                    let fm = FileManager.default
                    try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? fm.removeItem(at: to)
                    try fm.moveItem(at: got, to: to)
                }
                done += Double(f.size)
                show(done / total)
            }
            for d in downloads {
                guard let revision = d.revision else { continue }
                try revision.write(to: folder.appendingPathComponent(d.id + "/.fluidaudio-revision"), atomically: true, encoding: .utf8)
            }
            try fingerprint.write(to: ready, atomically: true, encoding: .utf8)
            state = .installed
            AppLog.info("gesprekken", "speech models installed")
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { state = .notInstalled }
            else { state = .failed(error.localizedDescription) }
        }
    }

    private func show(_ part: Double) {
        if case .installing(let now) = state, part > now { state = .installing(min(part, 1)) }
    }

    func remove() {
        cancel()
        try? FileManager.default.removeItem(at: folder)
        state = .notInstalled
    }

    private nonisolated static func right(_ url: URL, _ f: ModelFile) async -> Bool {
        await Task.detached {
            guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? UInt64, size == f.size else { return false }
            return (try? SplashRuntime.sha256(of: url)) == f.sha256
        }.value
    }

    /// The file to a place of its own, with how far it is.
    private nonisolated static func load(_ url: URL, _ progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let watcher = Watcher(progress)
        let (got, response) = try await URLSession.shared.download(from: url, delegate: watcher)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            try? FileManager.default.removeItem(at: got)
            throw Failure(errorDescription: L("De server gaf \(url.lastPathComponent) niet."))
        }
        return got
    }

    private final class Watcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let progress: @Sendable (Double) -> Void
        private var watch: NSKeyValueObservation?
        init(_ progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }
        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            watch = task.progress.observe(\.fractionCompleted) { [progress] p, _ in progress(p.fractionCompleted) }
        }
    }
}

/// Parakeet Ultra and the speaker model, both through FluidAudio on the Neural Engine. Nothing here goes on the network.
actor FluidEars: MeetingEars {
    private let folder: URL
    private var speech: AsrManager?
    private var speakers: OfflineDiarizerModels?

    init(folder: URL) {
        self.folder = folder
        ModelHub.offlineMode = true
    }

    /// The languages the page offers: those of the app.
    static let languages = ["nl", "en", "de", "fr"]

    func words(_ sound: URL, language: String, progress: @escaping @Sendable (Double) -> Void) async throws -> [HeardWord] {
        Self.sweep()
        defer { Self.sweep() }
        let asr: AsrManager
        if let speech { asr = speech } else {
            ModelHub.offlineMode = true
            asr = AsrManager()
            try await asr.loadModels(try await AsrModels.load(from: folder.appendingPathComponent("parakeet-ultra", isDirectory: true), version: .ultra))
            speech = asr
        }
        try Task.checkCancellation()
        let stream = await asr.transcriptionProgressStream
        let watch = Task { for try await p in stream { progress(p) } }
        defer { watch.cancel() }
        var state = TdtDecoderState.make(decoderLayers: AsrModelVersion.ultra.decoderLayers)
        do {
            let heard = try await asr.transcribe(sound, decoderState: &state, language: Language(rawValue: language))
            let timed = buildWordTimings(from: heard.tokenTimings ?? []).map { HeardWord(text: $0.word, start: $0.startTime, end: $0.endTime) }
            return Self.whole(heard.text, timed, length: MeetingAudio.duration(sound) ?? 0)
        } catch ASRError.invalidAudioData {
            // less than a moment of sound: nothing was said
            return []
        }
    }

    /// The words with their times, and those of the recognizer's text that got no time between their neighbours, so none is
    /// lost. Where the two only write something differently, the words with a time stay.
    nonisolated static func whole(_ text: String, _ timed: [HeardWord], length: Double) -> [HeardWord] {
        let said = text.split(whereSeparator: \.isWhitespace).map(String.init), have = timed.map(\.text)
        guard said != have, !said.isEmpty else { return timed }
        let change = said.difference(from: have)
        var gone = Set<Int>(), new = Set<Int>()
        for c in change {
            switch c {
            case .remove(let i, _, _): gone.insert(i)
            case .insert(let i, _, _): new.insert(i)
            }
        }
        guard !new.isEmpty else { return timed }
        var out: [HeardWord] = [], i = 0, j = 0
        while i < have.count || j < said.count {
            var kept: [HeardWord] = [], extra: [String] = []
            while i < have.count, gone.contains(i) { kept.append(timed[i]); i += 1 }
            while j < said.count, new.contains(j) { extra.append(said[j]); j += 1 }
            if kept.isEmpty, !extra.isEmpty {
                let from = out.last?.end ?? 0, to = max(i < timed.count ? timed[i].start : max(length, from), from), one = (to - from) / Double(extra.count)
                for (n, w) in extra.enumerated() { out.append(HeardWord(text: w, start: from + Double(n) * one, end: from + Double(n + 1) * one)) }
            }
            out += kept
            if i < have.count, j < said.count { out.append(timed[i]); i += 1; j += 1 }
        }
        return out
    }

    func turns(_ sound: URL, speakers count: Int?, progress: @escaping @Sendable (Double) -> Void) async throws -> [SpeakerTurn] {
        Self.sweep()
        defer { Self.sweep() }
        let models: OfflineDiarizerModels
        if let speakers { models = speakers } else {
            ModelHub.offlineMode = true
            models = try await OfflineDiarizerModels.load(from: folder)
            speakers = models
        }
        try Task.checkCancellation()
        var config = OfflineDiarizerConfig(exclusiveSegments: true)
        if let count { config = config.withSpeakers(exactly: count) }
        let manager = OfflineDiarizerManager(config: config)
        manager.initialize(models: models)
        do {
            return try await manager.process(sound) { done, all in progress(Double(done) / Double(max(all, 1))) }.segments
                .map { SpeakerTurn(speaker: $0.speakerId, start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds)) }
                .sorted { $0.start < $1.start }
        } catch OfflineDiarizationError.noSpeechDetected {
            return []
        }
    }

    func rest() async {
        await speech?.cleanup()
        speech = nil
        speakers = nil
    }

    /// FluidAudio keeps the sound in a temporary file while it works; after a crash that would stay.
    static func sweep() {
        let fm = FileManager.default, dir = fm.temporaryDirectory
        for url in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where url.lastPathComponent.hasPrefix("fluidaudio-streaming-") {
            try? fm.removeItem(at: url)
        }
    }
}
