import Foundation
import Accelerate
import AVFoundation

/// The sound files of the recordings. A recording is a CAF whose sound chunk has no length yet ("up to the end of the
/// file", which the format allows for the last chunk): cut off at any moment, by a crash or a power cut, it can be read.
enum MeetingAudio {
    static let rate = 48_000.0
    static let bytesPerFrame = 2
    /// Up to and including the edit count of the sound chunk.
    static let headerBytes = 8 + 12 + 32 + 12 + 4

    private static func big<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.bigEndian) { Data($0) } }

    /// 16-bit, one channel, 48 kHz, little-endian.
    static func header(soundBytes: Int64? = nil) -> Data {
        var d = Data("caff".utf8) + big(UInt16(1)) + big(UInt16(0))
        d += Data("desc".utf8) + big(Int64(32)) + big(rate.bitPattern) + Data("lpcm".utf8)
        d += big(UInt32(2))                         // little-endian integers
        d += big(UInt32(bytesPerFrame)) + big(UInt32(1)) + big(UInt32(1)) + big(UInt32(16))
        d += Data("data".utf8) + big(soundBytes.map { $0 + 4 } ?? -1) + big(UInt32(0))
        return d
    }

    /// Gives a recording its length, now that it is known. A half sample at the end (a crash) goes.
    @discardableResult
    static func close(_ url: URL) -> Bool {
        guard url.pathExtension == "caf", let h = try? FileHandle(forUpdating: url) else { return false }
        defer { try? h.close() }
        guard let start = try? h.read(upToCount: headerBytes), start == header(), let end = try? h.seekToEnd() else { return false }
        let sound = (Int64(end) - Int64(headerBytes)) / Int64(bytesPerFrame) * Int64(bytesPerFrame)
        do {
            try h.truncate(atOffset: UInt64(headerBytes) + UInt64(max(sound, 0)))
            try h.seek(toOffset: 0)
            try h.write(contentsOf: header(soundBytes: max(sound, 0)))
            return true
        } catch { return false }
    }

    static func duration(_ url: URL) -> Double? {
        guard let f = try? AVAudioFile(forReading: url), f.processingFormat.sampleRate > 0 else { return nil }
        return Double(f.length) / f.processingFormat.sampleRate
    }

    struct Broken: LocalizedError { let errorDescription: String? }

    /// Whether a file holds nothing but zeros: macOS gives those when an app may not hear the other apps.
    static func silent(_ url: URL) -> Bool {
        guard let f = try? AVAudioFile(forReading: url), let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 262_144) else { return true }
        while f.framePosition < f.length, (try? f.read(into: b)) != nil, b.frameLength > 0 {
            var most: Float = 0
            if let s = b.floatChannelData?[0] { vDSP_maxmgv(s, 1, &most, vDSP_Length(b.frameLength)) }
            if most > 0 { return false }
        }
        return true
    }

    /// AAC at 64 kbit/s, one channel; `with`: a second track that sounds at the same time. Throws when the result is not as
    /// long as what went in.
    static func compress(_ from: URL, with second: URL? = nil, to: URL) throws {
        let input = try AVAudioFile(forReading: from), format = input.processingFormat
        let other = try second.map { try AVAudioFile(forReading: $0) }
        if let other, other.processingFormat != format { throw Broken(errorDescription: "the tracks differ") }
        let extra = other.flatMap { AVAudioPCMBuffer(pcmFormat: $0.processingFormat, frameCapacity: 65_536) }
        try? FileManager.default.removeItem(at: to)
        do {
            let output = try AVAudioFile(forWriting: to, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000,
            ], commonFormat: .pcmFormatFloat32, interleaved: false)
            guard format.channelCount == 1, let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65_536) else {
                throw Broken(errorDescription: "not one channel")
            }
            while input.framePosition < input.length {
                try input.read(into: b)
                guard b.frameLength > 0 else { break }
                if let other, let extra, other.framePosition < other.length, let s = b.floatChannelData?[0], let o = extra.floatChannelData?[0] {
                    try other.read(into: extra, frameCount: b.frameLength)
                    vDSP_vadd(s, 1, o, 1, s, 1, vDSP_Length(min(b.frameLength, extra.frameLength)))
                    vDSP_vclip(s, 1, [-1], [1], s, 1, vDSP_Length(b.frameLength))
                }
                try output.write(from: b)
            }
        }
        // the file is closed now, so what is read back is what is on disk
        guard let was = duration(from), let now = duration(to), abs(was - now) < 0.2 else { throw Broken(errorDescription: "the length differs") }
    }

    /// How loud a stretch of sound is, 0 (−60 dB or less) to 1.
    static func level(rms: Float) -> Float { min(max((20 * log10(max(rms, 1e-6)) + 60) / 60, 0), 1) }

    /// The loudness in `count` steps, for the drawing.
    static func peaks(_ url: URL, count: Int = 240) -> [Float] {
        guard let f = try? AVAudioFile(forReading: url), f.length > 0 else { return [] }
        let step = max(AVAudioFrameCount(f.length / Int64(count)), 1)
        // a small part of each step is enough to draw it: an hour is read in a moment
        let part = min(step, 4_800)
        guard let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: part) else { return [] }
        var out: [Float] = []
        for i in 0..<count {
            let at = Int64(i) * Int64(step)
            guard at < f.length else { break }
            f.framePosition = at
            guard (try? f.read(into: b, frameCount: part)) != nil, let s = b.floatChannelData?[0], b.frameLength > 0 else { break }
            var sum: Float = 0
            for k in 0..<Int(b.frameLength) { sum += s[k] * s[k] }
            out.append(level(rms: (sum / Float(b.frameLength)).squareRoot()))
        }
        return out
    }

    /// How loud every half second is, 0 to 1.
    static func levels(_ url: URL, every: Double = 0.5) -> [Float] {
        guard let f = try? AVAudioFile(forReading: url), f.length > 0 else { return [] }
        let step = AVAudioFrameCount(f.processingFormat.sampleRate * every)
        guard let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: step) else { return [] }
        var out: [Float] = []
        while f.framePosition < f.length, (try? f.read(into: b, frameCount: step)) != nil, let s = b.floatChannelData?[0], b.frameLength > 0 {
            var rms: Float = 0
            vDSP_rmsqv(s, 1, &rms, vDSP_Length(b.frameLength))
            out.append(level(rms: rms))
        }
        return out
    }

    /// Where there was clearly sound but no words for a while. Silence and a soft hum are no mistake: it has to be about as
    /// loud as the talking (at most 12 dB softer), for at least five seconds, and for half of the time.
    static func unheard(_ levels: [Float], words: [HeardWord], every: Double = 0.5, least: Double = 5) -> [MeetingTranscript.Unheard] {
        func at(_ t: Double) -> Int { min(max(Int(t / every), 0), levels.count) }
        var spoken = words.flatMap { levels[at($0.start)..<max(at($0.end), at($0.start))] }
        guard !levels.isEmpty, !words.isEmpty else { return [] }
        if spoken.isEmpty { spoken = words.compactMap { at($0.start) < levels.count ? levels[at($0.start)] : nil } }
        guard !spoken.isEmpty else { return [] }
        let loud = max(spoken.sorted()[spoken.count / 2] - 0.2, 0.25)
        var out: [MeetingTranscript.Unheard] = [], last = 0.0
        func look(_ from: Double, _ to: Double) {
            guard to - from >= least else { return }
            // the half seconds that are whole between the words
            let range = min(Int((from / every).rounded(.up)), levels.count)..<min(max(Int(to / every), Int((from / every).rounded(.up))), levels.count)
            let hits = range.filter { levels[$0] >= loud }
            guard let first = hits.first, let end = hits.last, Double(hits.count) * every >= least, hits.count * 2 >= end - first + 1 else { return }
            out.append(.init(start: Double(first) * every, end: Double(end + 1) * every))
        }
        for w in words { look(last, w.start); last = max(last, w.end) }
        look(last, Double(levels.count) * every)
        return out
    }

    /// Two tracks in one drawing: the loudest of the two.
    static func both(_ a: [Float], _ b: [Float]) -> [Float] {
        (0..<max(a.count, b.count)).map { max(a.indices.contains($0) ? a[$0] : 0, b.indices.contains($0) ? b[$0] : 0) }
    }

    /// As few numbers as fit the drawing, the loudest of each stretch.
    static func shrink(_ all: [Float], to count: Int = 240) -> [Float] {
        guard all.count > count else { return all }
        return (0..<count).map { i in all[(i * all.count / count)..<((i + 1) * all.count / count)].max() ?? 0 }
    }
}

/// Writes what the microphone gives to disk, away from the main thread, as it comes in: at most the last moment is lost
/// when the app stops. Any format the microphone has becomes one channel at 48 kHz, also when it changes on the way.
/// With a clock (an online recording) every piece goes to its own moment: missing sound becomes silence, and a device whose
/// clock runs a little differently is brought back a few samples at a time.
final class MeetingAudioWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "MacAIMagic.meeting-audio", qos: .userInitiated)
    private let lock = NSLock()
    private let handle: FileHandle
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: MeetingAudio.rate, channels: 1, interleaved: false)!
    private var converter: AVAudioConverter?
    private var frames: Int64 = 0
    private var lastSync: Int64 = 0
    private var last: Date?
    private var foundGaps: [Meeting.Gap] = []
    private var levels: [Float] = []
    private var levelNow: Float = 0
    private var trouble: Error?
    private var most: Float = 0
    private let clock: MeetingClock?

    init(_ url: URL, clock: MeetingClock? = nil) throws {
        self.clock = clock
        guard FileManager.default.createFile(atPath: url.path, contents: MeetingAudio.header(), attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
    }

    private func locked<T>(_ work: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return work() }

    var seconds: Double { locked { Double(frames) / MeetingAudio.rate } }
    var level: Float { locked { levelNow } }
    var gaps: [Meeting.Gap] { locked { foundGaps } }
    var peaks: [Float] { locked { MeetingAudio.shrink(levels) } }
    var failure: Error? { locked { trouble } }
    /// Something else than zeros came in.
    var heard: Bool { locked { most > 0 } }
    /// When the last sound came in; nil while paused.
    var lastSound: Date? { locked { last } }

    /// The next silence is wanted (a pause), so it is no gap.
    func pause() { queue.sync { locked { last = nil; levelNow = 0 } } }

    /// From the audio thread: the sound is copied at once (the buffer is used again), the rest happens on the queue.
    /// `host`: when it began, in seconds of the Mac's clock.
    func append(_ buffer: AVAudioPCMBuffer, host: Double? = nil, now: Date = Date()) {
        let n = buffer.frameLength, channels = Int(buffer.format.channelCount)
        guard n > 0, channels > 0, let from = buffer.floatChannelData,
              let one = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: buffer.format.sampleRate, channels: 1, interleaved: false),
              let mono = AVAudioPCMBuffer(pcmFormat: one, frameCapacity: n), let to = mono.floatChannelData?[0] else { return }
        let step = buffer.stride
        vDSP_vclr(to, 1, vDSP_Length(n))
        for c in 0..<channels { vDSP_vadd(from[c], step, to, 1, to, 1, vDSP_Length(n)) }
        var share = 1 / Float(channels)
        vDSP_vsmul(to, 1, &share, to, 1, vDSP_Length(n))
        mono.frameLength = n
        let moment = clock?.moment(host, seconds: Double(n) / buffer.format.sampleRate)
        queue.async { self.write(mono, moment: moment, now: now) }
    }

    /// Silence up to here, for the time a track had no sound. The file grows without a write: such a stretch takes no room.
    func fill(to seconds: Double) { queue.sync { self.silence(Int64((seconds * MeetingAudio.rate).rounded()) - self.frames) } }

    private func silence(_ count: Int64) {
        guard count > 0, failure == nil else { return }
        do {
            let end = UInt64(MeetingAudio.headerBytes) + UInt64(frames + count) * UInt64(MeetingAudio.bytesPerFrame)
            try handle.truncate(atOffset: end)
            try handle.seek(toOffset: end)
        } catch { return locked { trouble = error } }
        locked { frames += count; draw(0) }
    }

    /// Four a second is plenty for a drawing. (Locked.)
    private func draw(_ level: Float) {
        let place = Int(Double(frames) / MeetingAudio.rate * 4)
        if place < levels.count { levels[levels.count - 1] = max(levels.last ?? 0, level) }
        else { while levels.count <= place { levels.append(level) } }
    }

    private func write(_ mono: AVAudioPCMBuffer, moment: Double?, now: Date) {
        guard failure == nil, let ready = convert(mono), let s = ready.floatChannelData?[0], ready.frameLength > 0 else { return }
        let came = Int(ready.frameLength), length = Double(came) / MeetingAudio.rate
        // the time between two pieces of sound, less what this piece itself holds
        locked {
            if let last, now.timeIntervalSince(last) - length > 1.5 {
                foundGaps.append(.init(at: Double(frames) / MeetingAudio.rate, seconds: now.timeIntervalSince(last) - length))
            }
            last = now
        }
        var sound = Array(UnsafeBufferPointer(start: s, count: came))
        if let moment, let place = clock?.place(moment) {
            var behind = place * MeetingAudio.rate - Double(frames)
            if behind > MeetingClock.hole * MeetingAudio.rate { silence(Int64(behind)); behind = 0 }
            sound = MeetingClock.stretch(s, count: came, by: MeetingClock.correction(behind: behind, count: came))
        }
        let n = sound.count, size = vDSP_Length(n)
        var rms: Float = 0, loudest: Float = 0, full: Float = 32_767, out = [Int16](repeating: 0, count: n)
        vDSP_vclip(sound, 1, [-1], [1], &sound, 1, size)
        vDSP_rmsqv(sound, 1, &rms, size)
        vDSP_maxmgv(sound, 1, &loudest, size)
        vDSP_vsmul(sound, 1, &full, &sound, 1, size)
        vDSP_vfix16(sound, 1, &out, 1, size)          // (every Mac is little-endian, as the file is)
        do {
            try out.withUnsafeBytes { try handle.write(contentsOf: Data($0)) }
        } catch {
            locked { trouble = error }
            return
        }
        let level = MeetingAudio.level(rms: rms)
        let sync: Bool = locked {
            frames += Int64(n)
            levelNow = level
            most = max(most, loudest)
            draw(level)
            guard Double(frames - lastSync) > 10 * MeetingAudio.rate else { return false }
            lastSync = frames
            return true
        }
        // a power cut takes at most the last ten seconds
        if sync { try? handle.synchronize() }
    }

    private func convert(_ mono: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard mono.format.sampleRate != MeetingAudio.rate else { return mono }
        if converter?.inputFormat != mono.format { converter = AVAudioConverter(from: mono.format, to: format) }
        let room = AVAudioFrameCount(Double(mono.frameLength) * MeetingAudio.rate / mono.format.sampleRate) + 64
        guard let converter, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return nil }
        var fed = false, error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return mono
        }
        return error == nil ? out : nil
    }

    /// Everything that came in is on disk and the file has its length. Returns the length in seconds.
    @discardableResult
    func finish(_ url: URL) -> Double {
        queue.sync { try? handle.synchronize(); try? handle.close() }
        MeetingAudio.close(url)
        return seconds
    }
}
