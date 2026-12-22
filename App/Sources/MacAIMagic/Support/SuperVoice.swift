import AVFoundation
import CoreML
import Foundation

/// Supertonic 3: a natural voice for Dutch and 30 other languages that runs on this Mac. A download of its own; the user
/// agrees to the model's licence first (BigScience Open RAIL-M, licenses/Supertonic-3.txt: free to use and to pass on,
/// with restrictions on use that whoever uses it has to keep).
///
/// The pipeline (text → ids, four Core ML models, the denoising loop) is a shortened port of the Supertonic3 folder of
/// github.com/FluidInference/FluidAudio (Apache-2.0), which follows Supertone's own example (MIT). Changed here: only the
/// models for the Neural Engine, so the GPU stays free for the language model; its own way of cutting text into pieces;
/// characters the model does not know are left out.
@MainActor
final class SuperVoice: ObservableObject {
    /// Not offered for now: the owner wants to wait with it (2026-12-22). True brings the row in Settings, Agent back;
    /// the help (22-agent.md) then needs its line again, see commit 36caba2.
    nonisolated static let offered = false
    static let shared = SuperVoice(download: offered ? ModelCatalog.shared.voices.first : nil)

    enum State: Equatable { case unavailable, notInstalled, installing(Double), installed, failed(String) }
    @Published private(set) var state: State = .notInstalled

    nonisolated static let prefix = "supertonic:"
    nonisolated static let styles = ["F1", "F2", "F3", "F4", "F5", "M1", "M2", "M3", "M4", "M5"]

    /// "F1" of the setting "supertonic:F1".
    nonisolated static func style(of voiceID: String) -> String? {
        guard voiceID.hasPrefix(prefix) else { return nil }
        let s = String(voiceID.dropFirst(prefix.count))
        return styles.contains(s) ? s : nil
    }

    nonisolated static func title(_ style: String) -> String {
        let n = String(style.dropFirst())
        return "Supertonic " + (style.hasPrefix("F") ? L("vrouw \(n)") : L("man \(n)"))
    }

    let download: VoiceDownload?
    let folder: URL
    /// The files the folder was filled with: another catalog, another download.
    private var fingerprint: String { (download?.files ?? []).map(\.sha256).joined(separator: "\n") }
    private var ready: URL { folder.appendingPathComponent("klaar") }

    init(download: VoiceDownload?,
         folder: URL = Paths.appSupport.appendingPathComponent("Voices/supertonic-3", isDirectory: true)) {
        self.download = download
        self.folder = folder
        refresh()
    }

    func refresh() {
        if case .installing = state { return }
        if download == nil || SystemInfo.generation(of: SystemInfo.current().chip) == nil { state = .unavailable }
        else { state = (try? String(contentsOf: ready, encoding: .utf8)) == fingerprint ? .installed : .notInstalled }
    }

    /// The licence as the maker wrote it: inside the app, or in licenses/ when run from source.
    static var licence: String? {
        var places = Paths.sourceFolders("licenses/Supertonic-3.txt")
        if let res = Bundle.main.resourceURL { places.insert(res.appendingPathComponent("Supertonic-3.txt"), at: 0) }
        return places.lazy.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.first
    }

    /// Only after the user agreed to the licence. Every file is checked; the folder counts when all of them are there.
    func install() async {
        guard let download, let licence = Self.licence else { return }
        if case .installing = state { return }
        state = .installing(0)
        let fm = FileManager.default
        let tmp = folder.deletingLastPathComponent().appendingPathComponent(".supertonic-download", isDirectory: true)
        do {
            try? fm.removeItem(at: tmp)
            try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
            var done: UInt64 = 0
            for f in download.files {
                guard let url = URL(string: f.url), !f.local.contains("..") else { throw Failure(f.local) }
                let (got, response) = try await URLSession.shared.download(from: url)
                defer { try? fm.removeItem(at: got) }
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure(L("De server gaf \(f.local) niet.")) }
                guard try await Task.detached(operation: { try SplashRuntime.sha256(of: got) }).value == f.sha256 else {
                    throw Failure(L("De download klopt niet (een andere checksum); er is niets geïnstalleerd."))
                }
                let to = tmp.appendingPathComponent(f.local)
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: got, to: to)
                done += f.size
                state = .installing(Double(done) / Double(max(1, download.size)))
            }
            try licence.write(to: tmp.appendingPathComponent("LICENSE.txt"), atomically: true, encoding: .utf8)
            try fingerprint.write(to: tmp.appendingPathComponent("klaar"), atomically: true, encoding: .utf8)
            try? fm.removeItem(at: folder)
            try fm.moveItem(at: tmp, to: folder)
            state = .installed
        } catch {
            try? fm.removeItem(at: tmp)
            state = .failed((error as? Failure)?.text ?? error.localizedDescription)
        }
    }

    func remove() {
        stop()
        synth = nil
        try? FileManager.default.removeItem(at: folder)
        state = .notInstalled
    }

    struct Failure: Error { let text: String; init(_ t: String) { text = t } }

    // MARK: - speaking

    private var synth: SuperSynth?
    private var job: Task<Void, Never>?
    private var audio: (engine: AVAudioEngine, node: AVAudioPlayerNode)?
    private var unload: Task<Void, Never>?

    /// Speaks piece by piece: the first is heard while the next ones are made. `done` comes once, with the reason when
    /// it failed; not after `stop`.
    func speak(_ text: String, language: String, style: String, done: @escaping (String?) -> Void) {
        stop()
        unload?.cancel()
        let synth = self.synth ?? SuperSynth(folder: folder)
        self.synth = synth
        job = Task {
            do {
                let pieces = SuperText.pieces(text, language: language)
                let format = AVAudioFormat(standardFormatWithSampleRate: SuperSynth.rate, channels: 1)!
                let engine = AVAudioEngine(), node = AVAudioPlayerNode()
                engine.attach(node)
                engine.connect(node, to: engine.mainMixerNode, format: format)
                for (n, piece) in pieces.enumerated() {
                    let samples = try await synth.speak(piece, language: language, style: style)
                    try Task.checkCancellation()
                    guard let buffer = Self.buffer(samples, format) else { continue }
                    if n == 0 || audio == nil {
                        try engine.start()
                        audio = (engine, node)
                        node.play()
                    }
                    if n < pieces.count - 1 { node.scheduleBuffer(buffer) {} }
                    else { _ = await node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) }
                }
                try Task.checkCancellation()
                finish()
                done(nil)
            } catch {
                guard !Task.isCancelled else { return }
                finish()
                done((error as? Failure)?.text ?? error.localizedDescription)
            }
        }
    }

    func stop() {
        guard job != nil else { return }
        job?.cancel()
        finish()
    }

    private func finish() {
        job = nil
        audio?.node.stop()
        audio?.engine.stop()
        audio = nil
        // a minute later the models leave the memory
        unload?.cancel()
        unload = Task {
            try? await Task.sleep(for: .seconds(60))
            if !Task.isCancelled { synth = nil }
        }
    }

    private static func buffer(_ samples: [Float], _ format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty, let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return nil }
        b.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        return b
    }
}

/// The text side: pieces that fit the model's window, and its ids. Nothing here needs the model.
enum SuperText {
    /// The text models take 128 characters (Unicode scalars after decomposition, with the language tags).
    static let window = 128
    static let longest = 110

    /// Abbreviations that do not end a sentence.
    private static let short = Set(["bijv.", "bv.", "d.w.z.", "o.a.", "nr.", "dhr.", "mevr.", "dr.", "drs.", "ir.", "ing.", "prof.", "ca.", "resp.", "m.b.t.", "i.p.v.", "t.o.v.", "z.b.", "d.h.", "mr.", "mrs.", "ms.", "st.", "vs.", "e.g.", "i.e.", "p.ex.", "mme."])

    /// Sentences together up to `longest` characters; a longer one is cut at a comma, else between words.
    static func pieces(_ text: String, language: String) -> [String] {
        var out: [String] = [], now = ""
        func flush() { if !now.isEmpty { out.append(now) }; now = "" }
        func fits(_ s: String) -> Bool { s.count <= longest && prepared(s, language: language).unicodeScalars.count <= window }
        func add(_ part: String, or cut: (String) -> [String], then next: ((String) -> Void)?) {
            let joined = now.isEmpty ? part : now + " " + part
            if fits(joined) { now = joined; return }
            flush()
            if fits(part) { now = part; return }
            for p in cut(part) { next?(p) }
        }
        func word(_ w: String) {
            add(w, or: { w in stride(from: 0, to: w.count, by: 40).map { String(w.dropFirst($0).prefix(40)) } }, then: { out.append($0) })
        }
        func clause(_ c: String) { add(c, or: { $0.split(separator: " ").map(String.init) }, then: word) }
        for line in text.components(separatedBy: .newlines) {
            for s in sentences(line) { add(s, or: clauses, then: clause) }
        }
        flush()
        return out.filter { $0.contains { $0.isLetter || $0.isNumber } }
    }

    /// A line without an end (a heading, an item of a list) gets a full stop, so the voice rests there.
    static func sentences(_ line: String) -> [String] {
        var out: [String] = [], now: [Substring] = []
        for w in line.split(whereSeparator: \.isWhitespace) {
            now.append(w)
            guard let last = w.last(where: { !"\"')”’".contains($0) }), ".!?…".contains(last), !short.contains(w.lowercased()) else { continue }
            out.append(now.joined(separator: " "))
            now = []
        }
        if !now.isEmpty {
            let rest = now.joined(separator: " ")
            out.append(rest.last!.isLetter || rest.last!.isNumber ? rest + "." : rest)
        }
        return out
    }

    /// After a comma, semicolon or colon followed by a space: 12,50 and 12:30 stay whole.
    private static func clauses(_ s: String) -> [String] {
        var out: [String] = [], now: [Substring] = []
        for w in s.split(separator: " ") {
            now.append(w)
            if let l = w.last, ",;:".contains(l) { out.append(now.joined(separator: " ")); now = [] }
        }
        if !now.isEmpty { out.append(now.joined(separator: " ")) }
        return out
    }

    private static let replaced: [Character: String] = [
        "–": "-", "‑": "-", "—": "-", "_": " ", "“": "\"", "”": "\"", "„": "\"", "‘": "'", "’": "'", "´": "'", "`": "'",
        "[": " ", "]": " ", "|": " ", "/": " ", "#": " ", "→": " ", "←": " ", "\\": " ", "♥": "", "☆": "", "♡": "", "©": "", "@": " at ",
    ]

    /// The text as the model was trained on it: decomposed, plain quotes and dashes, between its language tags.
    static func prepared(_ text: String, language: String) -> String {
        var s = ""
        for c in text { s += replaced[c] ?? String(c) }
        s = String(String.UnicodeScalarView(s.decomposedStringWithCompatibilityMapping.unicodeScalars.filter {
            !($0.properties.isEmojiPresentation || (0x2600...0x27BF).contains($0.value) || $0.value == 0xFE0F || $0.value == 0x200D)
        }))
        s = s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        for p in [",", ".", "!", "?", ";", ":"] { s = s.replacingOccurrences(of: " " + p, with: p) }
        if let l = s.last, !".!?;:,'\")]}…»".contains(l) { s += "." }
        return "<\(language)>\(s)</\(language)>"
    }

    /// Ids and mask, filled up to the window. The table gives the id of a character by its number; one the model does
    /// not know has -1 and is left out.
    static func ids(_ prepared: String, table: [Int32]) -> (ids: [Int32], mask: [Float]) {
        let known = prepared.unicodeScalars.compactMap { s -> Int32? in
            let v = Int(s.value)
            return v < table.count && table[v] >= 0 ? table[v] : nil
        }.prefix(window)
        let rest = window - known.count
        return (known + [Int32](repeating: 0, count: rest), [Float](repeating: 1, count: known.count) + [Float](repeating: 0, count: rest))
    }
}

/// The four models: text → embedding and length, noise → sound in 8 steps, sound → samples.
actor SuperSynth {
    static let rate = 44_100.0
    /// Sound per slot of the latent: 512 samples × 6 (tts.json).
    private static let slot = 3072
    private static let channels = 144
    private static let steps = 8
    private static let speed: Float = 1.05

    private let folder: URL
    private var models: [String: MLModel] = [:]
    private var table: [Int32] = []
    private var voices: [String: (ttl: MLMultiArray, dp: MLMultiArray)] = [:]

    init(folder: URL) { self.folder = folder }

    private func model(_ name: String) throws -> MLModel {
        if let m = models[name] { return m }
        let c = MLModelConfiguration()
        c.computeUnits = .cpuAndNeuralEngine
        let m = try MLModel(contentsOf: folder.appendingPathComponent(name + ".mlmodelc"), configuration: c)
        models[name] = m
        return m
    }

    private struct StyleFile: Decodable {
        struct Part: Decodable { let data: [[[Float]]] }
        let style_ttl: Part, style_dp: Part
    }

    private func voice(_ name: String) throws -> (ttl: MLMultiArray, dp: MLMultiArray) {
        if let v = voices[name] { return v }
        let f = try JSONDecoder().decode(StyleFile.self, from: Data(contentsOf: folder.appendingPathComponent("voice_styles/\(name).json")))
        let v = (try array(f.style_ttl.data.flatMap { $0.flatMap { $0 } }, [1, 50, 256]), try array(f.style_dp.data.flatMap { $0.flatMap { $0 } }, [1, 8, 16]))
        voices[name] = v
        return v
    }

    private func array<T>(_ values: [T], _ shape: [Int], _ type: MLMultiArrayDataType = .float32) throws -> MLMultiArray {
        guard values.count == shape.reduce(1, *) else { throw SuperVoice.Failure("shape \(shape), \(values.count) values") }
        let a = try MLMultiArray(shape: shape.map(NSNumber.init), dataType: type)
        values.withUnsafeBufferPointer { a.dataPointer.assumingMemoryBound(to: T.self).update(from: $0.baseAddress!, count: values.count) }
        return a
    }

    private func run(_ name: String, _ inputs: [String: MLMultiArray], _ output: String) throws -> MLMultiArray {
        let out = try model(name).prediction(from: MLDictionaryFeatureProvider(dictionary: inputs))
        guard let a = out.featureValue(for: output)?.multiArrayValue else { throw SuperVoice.Failure("\(name): no \(output)") }
        return a
    }

    /// In row order whatever the strides (the Neural Engine may pad its rows) and the type.
    private func floats(_ a: MLMultiArray) -> [Float] { MLShapedArray<Float>(converting: a).scalars }

    /// The samples of one piece (at most `SuperText.longest` characters), 44.1 kHz mono.
    func speak(_ text: String, language: String, style: String) throws -> [Float] {
        if table.isEmpty { table = try JSONDecoder().decode([Int32].self, from: Data(contentsOf: folder.appendingPathComponent("unicode_indexer.json"))) }
        let v = try voice(style)
        let t = SuperText.ids(SuperText.prepared(text, language: language), table: table)
        let ids = try array(t.ids, [1, SuperText.window], .int32), mask = try array(t.mask, [1, 1, SuperText.window])

        let predicted = floats(try run("DurationPredictor_v2", ["text_ids": ids, "text_mask": mask, "style_dp": v.dp], "duration")).first ?? 0
        guard predicted.isFinite else { throw SuperVoice.Failure("DurationPredictor_v2: \(predicted)") }
        let embedding = try run("TextEncoder_v2", ["text_ids": ids, "text_mask": mask, "style_ttl": v.ttl], "text_emb")

        // the models for the Neural Engine have a fixed length: the smaller one that holds it
        let samples = Int(max(0.05, predicted / Self.speed) * Float(Self.rate))
        let slots = min(256, max(4, (samples + Self.slot - 1) / Self.slot))
        let length = slots <= 128 ? 128 : 256
        var noise = [Float](repeating: 0, count: Self.channels * length)
        for c in 0..<Self.channels {
            for s in 0..<slots {
                noise[c * length + s] = sqrt(-2 * log(max(Float.random(in: 0..<1), 1e-4))) * cos(2 * .pi * Float.random(in: 0..<1))
            }
        }
        var latent = try array(noise, [1, Self.channels, length])
        let filled = try array((0..<length).map { $0 < slots ? Float(1) : 0 }, [1, 1, length])
        let total = try array([Float(Self.steps)], [1])
        for step in 0..<Self.steps {
            try Task.checkCancellation()
            latent = try run("VectorEstimator_v2_L\(length)_int6",
                             ["noisy_latent": latent, "text_emb": embedding, "style_ttl": v.ttl, "latent_mask": filled, "text_mask": mask,
                              "current_step": array([Float(step)], [1]), "total_step": total], "denoised_latent")
        }
        let all = floats(latent)
        let used = (0..<Self.channels).flatMap { all[($0 * length)..<($0 * length + slots)] }
        return Array(floats(try run("Vocoder", ["latent": array(used, [1, Self.channels, slots])], "wav")).prefix(samples))
    }
}
