import AVFoundation

/// Plays one recording; the page follows `time`.
@MainActor
final class MeetingPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var playing = false
    @Published private(set) var time: Double = 0
    @Published private(set) var problem: String?
    private(set) var duration: Double = 0
    private var player: AVAudioPlayer?
    private var url: URL?
    private var clock: Timer?

    func open(_ url: URL?) {
        guard url != self.url else { return }
        let at = time
        close()
        self.url = url
        guard let url else { return }
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.delegate = self
            p.prepareToPlay()
            player = p
            duration = p.duration
            // the same recording in another file (the kept copy): it stays where it was
            if at > 0, at < p.duration { seek(at) }
        } catch {
            problem = error.localizedDescription
        }
    }

    func close() {
        clock?.invalidate()
        clock = nil
        player?.stop()
        player = nil
        url = nil
        playing = false
        problem = nil
        time = 0
        duration = 0
    }

    func toggle() { playing ? pause() : play() }

    func play(from at: Double? = nil) {
        guard let player else { return }
        if let at { seek(at) }
        playing = player.play()
        clock?.invalidate()
        clock = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let self, let p = self.player { self.time = p.currentTime } }
        }
    }

    func pause() {
        player?.pause()
        playing = false
        clock?.invalidate()
        clock = nil
    }

    func seek(_ at: Double) {
        guard let player else { return }
        player.currentTime = min(max(at, 0), player.duration)
        time = player.currentTime
    }

    func skip(_ seconds: Double) { seek(time + seconds) }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.pause(); self.time = 0 }
    }

    /// 1:02:03, or 2:03 under an hour.
    nonisolated static func clock(_ seconds: Double) -> String {
        let s = Int(max(seconds, 0))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
