import Accelerate
import AVFoundation

/// The one clock of the two tracks of an online recording: a moment of the Mac's own clock (host time) has one place in
/// the recording, the same for both tracks. It stands still in a pause.
final class MeetingClock: @unchecked Sendable {
    private let lock = NSLock()
    private var base = 0.0
    private var anchor: Double?
    /// The Mac's clock in seconds; the tests have their own. It stands still while the Mac sleeps.
    let now: @Sendable () -> Double

    init(now: @escaping @Sendable () -> Double = { AVAudioTime.seconds(forHostTime: mach_absolute_time()) }) { self.now = now }

    /// From this moment on the recording goes on at `seconds`.
    func run(from seconds: Double) { lock.withLock { base = seconds; anchor = now() } }
    func stop() { lock.withLock { anchor = nil } }

    /// Where in the recording a moment is; nil while it stands still.
    func place(_ host: Double) -> Double? { lock.withLock { anchor.map { max(base + host - $0, 0) } } }

    /// When sound of this length began. A stamp that cannot be right (a driver without a clock) is read as "it just came".
    func moment(_ stamp: Double?, seconds: Double) -> Double {
        let now = now()
        guard let stamp, stamp > now - 10, stamp < now + 1 else { return now - seconds }
        return stamp
    }

    // MARK: keeping a track on the clock

    /// Later than this is missing sound, and becomes silence. Less is the unrest of time stamps, or a device whose clock runs
    /// a little faster or slower than the Mac's.
    static let hole = 0.08
    static let unrest = 0.005

    /// How many samples a piece of `count` should become longer (or shorter), when the track is `behind` so many samples:
    /// at most one in two hundred, which nobody hears.
    static func correction(behind: Double, count: Int, rate: Double = MeetingAudio.rate) -> Int {
        guard abs(behind) > unrest * rate else { return 0 }
        let most = Double(count / 200)
        return Int(min(max(behind, -most), most))
    }

    /// The same sound in a few samples more or less.
    static func stretch(_ sound: UnsafePointer<Float>, count: Int, by extra: Int) -> [Float] {
        let n = count + extra
        guard extra != 0, count > 1, n > 1 else { return Array(UnsafeBufferPointer(start: sound, count: count)) }
        // (the interpolation reads one sample past the place, so the last place stays just before the last sample)
        var from: Float = 0, step = (Float(count - 1) - 0.001) / Float(n - 1)
        var places = [Float](repeating: 0, count: n), out = places
        vDSP_vramp(&from, &step, &places, 1, vDSP_Length(n))
        vDSP_vclip(places, 1, [0], [Float(count - 1) - 0.001], &places, 1, vDSP_Length(n))
        vDSP_vlint(sound, places, 1, &out, 1, vDSP_Length(n), vDSP_Length(count))
        return out
    }
}
