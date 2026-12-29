import AppKit
import AVFoundation

/// Where the sound comes from: the microphone, the other apps, or a test's own sound.
protocol MeetingInput: AnyObject {
    var name: String { get }
    /// `onSound` gets a piece and when it began, in seconds of the Mac's clock. `onLost`: the microphone changed or went
    /// away; the recorder starts it again.
    func start(onSound: @escaping (AVAudioPCMBuffer, Double?) -> Void, onLost: @escaping () -> Void) throws
    func stop()
    /// Every other second: is it still the right thing to listen to?
    func refresh()
    /// Something plays that should be heard.
    var playing: Bool { get }
    /// Starts without holding up the caller: macOS may ask the user first, and gives nothing back until they answer.
    /// `done` comes on the main thread, and not at all after a `stop`. False: use `start`, which is ready at once.
    func startAside(onSound: @escaping (AVAudioPCMBuffer, Double?) -> Void, onLost: @escaping () -> Void, done: @escaping @MainActor (Error?) -> Void) -> Bool
}

extension MeetingInput {
    func refresh() {}
    var playing: Bool { false }
    func startAside(onSound: @escaping (AVAudioPCMBuffer, Double?) -> Void, onLost: @escaping () -> Void, done: @escaping @MainActor (Error?) -> Void) -> Bool { false }
}

/// The Mac's chosen microphone, on an engine of its own (Voice has another). Made new at every start, so a headset that
/// came or went never leaves an engine with the old format.
final class MicrophoneInput: MeetingInput {
    private var engine: AVAudioEngine?
    private var watcher: NSObjectProtocol?
    var name: String { AVCaptureDevice.default(for: .audio)?.localizedName ?? L("Microfoon") }

    struct NoMicrophone: LocalizedError { var errorDescription: String? { L("Er is geen microfoon aangesloten.") } }

    func start(onSound: @escaping (AVAudioPCMBuffer, Double?) -> Void, onLost: @escaping () -> Void) throws {
        stop()
        // (an engine without any microphone gives a format without sound, and listening to that stops the app)
        guard AVCaptureDevice.default(for: .audio) != nil else { throw NoMicrophone() }
        let e = AVAudioEngine()
        let format = e.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw NoMicrophone() }
        e.inputNode.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, time in
            onSound(buffer, time.isHostTimeValid ? AVAudioTime.seconds(forHostTime: time.hostTime) : nil)
        }
        watcher = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: e, queue: .main) { _ in onLost() }
        e.prepare()
        do { try e.start() } catch { engine = e; stop(); throw error }
        engine = e
    }

    func stop() {
        if let watcher { NotificationCenter.default.removeObserver(watcher) }
        watcher = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }
}

/// What changes many times a second, apart from the rest: only the meter and the clock draw it.
@MainActor
final class MeetingMeter: ObservableObject {
    @Published var level: Float = 0
    /// The others, in an online conversation.
    @Published var others: Float = 0
    @Published var seconds: Double = 0
}

/// Records a conversation to disk (Nieuwe opname), until the user stops it: in the room with the microphone, or online with
/// a second track for the sound of the Mac. The microphone goes on whatever happens to the other track.
@MainActor
final class MeetingRecorder: ObservableObject {
    enum State: Equatable { case idle, starting, recording, paused }

    @Published private(set) var state: State = .idle
    @Published private(set) var meeting: Meeting?
    @Published private(set) var microphone = ""
    /// Why there is no recording, or why it stopped by itself.
    @Published var problem: String?
    /// Something to do about while it goes on: no sound, very quiet, little disk left.
    @Published private(set) var warning: String?
    /// Whose sound is the second track ("Teams", "alle apps"), and what is wrong with it.
    @Published private(set) var othersFrom = ""
    enum Trouble: Equatable { case failed(String), silent(String), asking }
    @Published private(set) var trouble: Trouble?
    let meter = MeetingMeter()
    /// A recording is ready. Not when the app quits.
    var finished: ((Meeting) -> Void)?

    private let store: MeetingStore
    private let makeInput: () -> MeetingInput
    private let makeOthers: (CallApp?) -> MeetingInput?
    /// Which apps use a microphone now.
    private let listening: () -> [CallApp]
    private let mayListen: () async -> Bool
    private let freeDisk: () -> Int64
    private var input: MeetingInput?
    private var writer: MeetingAudioWriter?
    private var others: MeetingInput?
    private var othersWriter: MeetingAudioWriter?
    private var time: MeetingClock?
    /// The app whose sound is taken; the user chose it, or it was found.
    @Published private(set) var app: CallApp?
    private var chosen = false
    private var othersTried = Date.distantPast
    /// macOS did not answer yet (it asks the user the first time): which app was asked for.
    private var asking: (app: CallApp?, since: Date)?
    /// Since when something plays while only zeros come in; and since when the second track does not run.
    private var zerosSince: Date?
    private var goneSince: Date?
    private var othersGaps: [Meeting.Gap] = []
    private var clock: Timer?
    private var ticks = 0
    private let givenClock: MeetingClock?
    private var quietSince: Date?
    private var lastRestart = Date.distantPast
    /// Since when the microphone should give sound.
    private var listeningSince = Date.distantPast
    private var awake: NSObjectProtocol?
    private var wake: NSObjectProtocol?

    /// The recorder at work, for Voice: speaking a question and recording do not go together.
    private(set) static weak var active: MeetingRecorder?

    static let leastDisk: Int64 = 2_000_000_000
    static let littleDisk: Int64 = 5_000_000_000

    init(store: MeetingStore, input: @escaping () -> MeetingInput = { MicrophoneInput() },
         others: @escaping (CallApp?) -> MeetingInput? = { if #available(macOS 14.4, *) { return MacSoundInput(app: $0) } else { return nil } },
         listening: @escaping () -> [CallApp] = { CallApp.listening(SoundProcess.all()) },
         clock: MeetingClock? = nil,
         mayListen: @escaping () async -> Bool = { await AVCaptureDevice.requestAccess(for: .audio) },
         freeDisk: (() -> Int64)? = nil) {
        self.store = store
        makeInput = input
        makeOthers = others
        self.listening = listening
        givenClock = clock
        self.mayListen = mayListen
        let root = store.root
        self.freeDisk = freeDisk ?? { MeetingRecorder.free(at: root) }
    }

    nonisolated static func free(at url: URL) -> Int64 {
        var u = url
        while !FileManager.default.fileExists(atPath: u.path), u.pathComponents.count > 1 { u.deleteLastPathComponent() }
        return (try? u.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity.map(Int64.init) ?? .max
    }

    var isActive: Bool { state != .idle }

    // MARK: start and stop

    /// `online`: also what the Mac plays, of `app` or of the app that uses the microphone now.
    func start(online: Bool = false, app: CallApp? = nil) async {
        guard state == .idle else { return }
        problem = nil
        warning = nil
        guard !Voice.shared.listening, !Voice.shared.starting else {
            problem = L("Je spreekt nu een vraag in. Stop dat eerst, dan kan de opname beginnen.")
            return
        }
        state = .starting
        Self.active = self
        guard await mayListen() else {
            return fail(L("De microfoon is niet toegestaan. Zet MacAIMagic aan in Systeeminstellingen → Privacy en beveiliging → Microfoon."))
        }
        guard freeDisk() > Self.leastDisk else {
            return fail(L("Er is minder dan 2 GB vrij op de schijf. Maak eerst ruimte."))
        }
        var m = Meeting(title: MeetingStore.title(Date()), stage: .recording)
        let source = makeInput()
        m.microphone = source.name
        if online { m.online = true }
        do {
            store.live = m.id
            try store.save(m)
            time = online ? givenClock ?? MeetingClock() : nil
            writer = try MeetingAudioWriter(store.file(m.id, MeetingStore.recordingName), clock: time)
            if online { othersWriter = try MeetingAudioWriter(store.file(m.id, MeetingStore.othersName), clock: time) }
            input = source
            meeting = m
            microphone = source.name
            time?.run(from: 0)
            try listen()
        } catch {
            input?.stop()
            store.live = nil
            try? store.delete(m.id)
            return fail(L("De microfoon start niet: \(error.localizedDescription)"))
        }
        state = .recording
        meter.seconds = 0
        if online {
            chosen = app != nil
            self.app = app ?? listening().first
            listenToOthers()
        }
        // the Mac does not fall asleep by itself while it records (closing the lid still stops the sound)
        awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Recording a conversation")
        wake = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.restart(); self?.listenToOthers() }
        }
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common)
        clock = t
        AppLog.info("gesprekken", "\(m.id) recording started")
    }

    private func fail(_ why: String) {
        problem = why
        state = .idle
        meeting = nil
        writer = nil
        input = nil
        othersWriter = nil
        time = nil
        Self.active = nil
    }

    private func listen() throws {
        guard let input, let writer else { return }
        listeningSince = Date()
        try input.start(onSound: { [weak writer] in writer?.append($0, host: $1) }, onLost: { [weak self] in
            Task { @MainActor in self?.restart() }
        })
    }

    // MARK: the others

    /// Starts the second track, or starts it again. When it fails the microphone goes on, and it is tried again.
    private func listenToOthers(now: Date = Date()) {
        // (while macOS asks there is nothing to stop or to start: what changed is seen when the answer comes)
        guard state == .recording, asking == nil, let writer = othersWriter else { return }
        others?.stop()
        othersTried = now
        let onSound: (AVAudioPCMBuffer, Double?) -> Void = { [weak writer] in writer?.append($0, host: $1) }
        let onLost: () -> Void = { [weak self] in Task { @MainActor in self?.listenToOthers() } }
        do {
            guard let input = makeOthers(app) else { throw MeetingSpeech.Failure(errorDescription: L("Dit kan vanaf macOS 14.4.")) }
            others = input
            asking = (app, now)
            let aside = input.startAside(onSound: onSound, onLost: onLost) { [weak self, weak input] problem in
                guard let self, let input, self.others === input, let asked = self.asking else { return }
                self.asking = nil
                if self.trouble == .asking { self.trouble = nil }
                self.othersTried = Date()
                if let problem { self.othersFailed(problem) } else { self.othersStarted(input) }
                // another app was chosen, or found, meanwhile
                if self.app != asked.app { self.listenToOthers() }
            }
            if aside {
                if goneSince == nil { goneSince = now }
                return
            }
            asking = nil
            try input.start(onSound: onSound, onLost: onLost)
            othersStarted(input, now: now)
        } catch {
            asking = nil
            othersFailed(error, now: now)
        }
    }

    private func othersStarted(_ input: MeetingInput, now: Date = Date()) {
        othersFrom = input.name
        if let from = goneSince, now.timeIntervalSince(from) > 1.5 {
            let long = now.timeIntervalSince(from)
            othersGaps.append(.init(at: max(seconds - long, 0), seconds: long, others: true))
        }
        goneSince = nil
        if case .failed = trouble { trouble = nil }
        if meeting?.app != app?.name { meeting?.app = app?.name; keep() }
    }

    private func othersFailed(_ error: Error, now: Date = Date()) {
        if case .failed = trouble {} else { AppLog.error("gesprekken", "the sound of the Mac does not start: \(error.localizedDescription)") }
        if goneSince == nil { goneSince = now }
        trouble = .failed(error.localizedDescription)
    }

    /// The second track stops, also while macOS still asks.
    private func leaveOthers() {
        asking = nil
        if trouble == .asking { trouble = nil }
        others?.stop()
    }

    /// The user says whose sound it is; nil: every app's.
    func take(_ app: CallApp?) {
        guard meeting?.online == true else { return }
        chosen = true
        self.app = app
        zerosSince = nil
        trouble = nil
        listenToOthers()
    }

    /// Every other second.
    private func watchOthers(_ now: Date) {
        guard let writer = othersWriter, state == .recording else { return }
        if let asking {
            if trouble != .asking, now.timeIntervalSince(asking.since) > 1 { trouble = .asking }
            return
        }
        if goneSince != nil {
            if now.timeIntervalSince(othersTried) > 5 { listenToOthers(now: now) }
            return
        }
        others?.refresh()
        // the call began after the recording, or moved to another app
        if !chosen {
            let apps = listening()
            if let first = apps.first, app == nil || !apps.contains(where: { $0.id == app?.id }) {
                app = first
                listenToOthers(now: now)
            }
        }
        if let name = others?.name, name != othersFrom { othersFrom = name }
        // zeros while something plays: macOS does not allow it (yet), or everybody is silent; once heard it is allowed
        guard !writer.heard, others?.playing == true else {
            zerosSince = nil
            if case .silent = trouble { trouble = nil }
            return
        }
        if zerosSince == nil { zerosSince = now }
        if let since = zerosSince, now.timeIntervalSince(since) > 15 {
            trouble = .silent(othersFrom)
            // allowed meanwhile: only a new start hears it
            if now.timeIntervalSince(othersTried) > 30 { listenToOthers(now: now) }
        }
    }

    /// How long the recording is: both tracks run on one clock.
    private var seconds: Double { max(writer?.seconds ?? 0, othersWriter?.seconds ?? 0) }

    /// Both tracks end at the same moment.
    private func even() {
        let end = seconds
        time?.stop()
        if let othersWriter { writer?.fill(to: end); othersWriter.fill(to: end) }
    }

    /// The microphone changed, or the Mac woke up: go on with what there is now. The writer notes the time without sound.
    func restart() {
        guard state == .recording, let input else { return }
        lastRestart = Date()
        input.stop()
        do {
            try listen()
            microphone = input.name
            AppLog.info("gesprekken", "the microphone started again")
        } catch {
            warning = L("De microfoon is weg. De opname gaat verder zodra er weer een is.")
        }
    }

    func pause() {
        guard state == .recording else { return }
        input?.stop()
        leaveOthers()
        writer?.pause()
        othersWriter?.pause()
        even()
        meter.level = 0
        meter.others = 0
        warning = nil
        state = .paused
        keep()
    }

    func resume() {
        guard state == .paused else { return }
        state = .recording
        time?.run(from: seconds)
        restart()
        listenToOthers()
    }

    /// Remembers this moment.
    func mark() {
        guard isActive, writer != nil, meeting != nil else { return }
        meeting?.marks.append(seconds)
        keep()
    }

    func rename(_ title: String) {
        guard meeting != nil else { return }
        meeting?.title = title
        keep()
    }

    func setInformed(_ on: Bool) {
        meeting?.informed = on
        keep()
    }

    /// Marks and gaps are on disk at once: they survive a crash as the sound does.
    private func keep() {
        guard let writer, var m = meeting else { return }
        m.gaps = writer.gaps + othersGaps
        m.duration = seconds
        meeting = m
        if m.title.trimmingCharacters(in: .whitespaces).isEmpty { m.title = MeetingStore.title(m.date) }
        try? store.save(m)
    }

    /// Ends the recording; it is in the library when this returns.
    @discardableResult
    func stop() -> Meeting? {
        guard isActive, let writer, var m = meeting else { return nil }
        clock?.invalidate()
        clock = nil
        input?.stop()
        leaveOthers()
        writer.pause()
        othersWriter?.pause()
        even()
        m.duration = writer.finish(store.file(m.id, MeetingStore.recordingName))
        m.gaps = (writer.gaps + othersGaps).sorted { $0.at < $1.at }
        m.peaks = writer.peaks
        if let second = othersWriter {
            let url = store.file(m.id, MeetingStore.othersName)
            second.finish(url)
            // only zeros: there is nothing in it, and the microphone is then all there is
            if second.heard { m.peaks = MeetingAudio.both(writer.peaks, second.peaks) } else { try? FileManager.default.removeItem(at: url) }
        }
        m.stage = .recorded
        if m.title.trimmingCharacters(in: .whitespaces).isEmpty { m.title = MeetingStore.title(m.date) }
        do { try store.save(m) } catch {
            // the sound is on disk: the next start offers to recover it
            problem = L("De opname staat op de schijf, maar kon niet worden bijgeschreven: \(error.localizedDescription)")
        }
        store.live = nil
        if let awake { ProcessInfo.processInfo.endActivity(awake) }
        if let wake { NSWorkspace.shared.notificationCenter.removeObserver(wake) }
        awake = nil
        wake = nil
        self.writer = nil
        input = nil
        others = nil
        othersWriter = nil
        time = nil
        app = nil
        chosen = false
        zerosSince = nil
        goneSince = nil
        othersGaps = []
        othersFrom = ""
        trouble = nil
        meeting = nil
        warning = nil
        meter.level = 0
        meter.others = 0
        state = .idle
        Self.active = nil
        AppLog.info("gesprekken", "\(m.id) recording stopped, \(Int(m.duration)) s, \(m.gaps.count) gaps")
        finished?(m)
        return m
    }

    // MARK: watching over it

    /// Ten times a second for the meter; every ten seconds the disk. (Tests call it themselves.)
    func tick(now: Date = Date()) {
        guard let writer else { return }
        let far = seconds
        if meter.seconds != far { meter.seconds = far }
        meter.level = state == .recording ? writer.level : 0
        if let othersWriter { meter.others = state == .recording ? othersWriter.level : 0 }
        ticks += 1
        if let why = writer.failure ?? othersWriter?.failure {
            stop()
            problem = L("De opname is gestopt: schrijven op de schijf lukt niet (\(why.localizedDescription)). Wat er al was, is bewaard.")
            return
        }
        if ticks % 100 == 1, freeDisk() < Self.leastDisk {
            stop()
            problem = L("De opname is gestopt: er is minder dan 2 GB vrij op de schijf. Wat er al was, is bewaard.")
            return
        }
        guard state == .recording else { return }
        if ticks % 20 == 1 { watchOthers(now) }
        // no sound for three seconds: the microphone went without a word
        if now.timeIntervalSince(max(writer.lastSound ?? .distantPast, listeningSince)) > 3 {
            if now.timeIntervalSince(lastRestart) > 3 { restart() }
            warning = L("Er komt geen geluid binnen. De opname gaat verder zodra de microfoon het weer doet.")
            return
        }
        if writer.level > 0.25 { quietSince = nil } else if quietSince == nil { quietSince = now }
        let little = ticks % 100 == 1 ? freeDisk() < Self.littleDisk : warning == Self.diskWarning
        let says: String? = little ? Self.diskWarning
            // (online it is normal to listen for minutes)
            : othersWriter != nil ? nil : quietSince.map { now.timeIntervalSince($0) > 20 } == true ? L("Het is erg stil. Staat de microfoon dichtbij genoeg?") : nil
        if warning != says { warning = says }
    }

    private static var diskWarning: String { L("De schijf raakt vol. Bij minder dan 2 GB stopt de opname vanzelf.") }
}
