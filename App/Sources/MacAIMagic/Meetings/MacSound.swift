// Parts of this file are adapted from Kleoth (https://github.com/ofcRS/kleoth), Apache License 2.0:
// SystemAudioTap.swift (the process tap, the private aggregate device around it and the order of taking them down) and
// MicActivityMonitor.swift (reading Core Audio's list of processes). Changed for MacAIMagic: one channel, a tap on one app
// that follows its processes, no file writing, no listeners, no private functions, shorter. See THIRD_PARTY_NOTICES.md.
import AppKit
import AVFoundation
import CoreAudio
import Darwin

/// A program that uses sound, as Core Audio knows it. Reading this records nothing and asks for no permission.
struct SoundProcess: Hashable, Sendable {
    var object: AudioObjectID
    var pid: pid_t
    var bundle: String
    /// The outermost .app it belongs to: a helper of Teams lies inside Microsoft Teams.app.
    var app: String?
    /// It listens to a microphone, or plays sound.
    var listens = false
    var plays = false

    static func all() -> [SoundProcess] {
        let me = ProcessInfo.processInfo.processIdentifier
        return CoreAudioRead.objects(kAudioHardwarePropertyProcessObjectList).compactMap { o in
            guard let raw = CoreAudioRead.number(o, kAudioProcessPropertyPID) else { return nil }
            let pid = pid_t(bitPattern: raw)
            guard pid > 0, pid != me else { return nil }
            return SoundProcess(object: o, pid: pid, bundle: CoreAudioRead.text(o, kAudioProcessPropertyBundleID) ?? "", app: path(pid).flatMap(outermostApp),
                                listens: CoreAudioRead.number(o, kAudioProcessPropertyIsRunningInput) == 1,
                                plays: CoreAudioRead.number(o, kAudioProcessPropertyIsRunningOutput) == 1)
        }
    }

    /// This app's own, to leave out.
    static func own() -> [AudioObjectID] {
        let me = UInt32(bitPattern: ProcessInfo.processInfo.processIdentifier)
        return CoreAudioRead.objects(kAudioHardwarePropertyProcessObjectList).filter { CoreAudioRead.number($0, kAudioProcessPropertyPID) == me }
    }

    private static func path(_ pid: pid_t) -> String? {
        var room = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &room, UInt32(room.count))
        return n > 0 ? String(decoding: room.prefix(Int(n)), as: UTF8.self) : nil
    }

    static func outermostApp(_ path: String) -> String? {
        let parts = path.components(separatedBy: "/")
        guard let i = parts.firstIndex(where: { $0.hasSuffix(".app") && $0.count > 4 }) else { return nil }
        return parts[...i].joined(separator: "/")
    }
}

private enum CoreAudioRead {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ s: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        .init(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
    static func objects(_ s: AudioObjectPropertySelector) -> [AudioObjectID] {
        var a = address(s), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var out = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &out) == noErr else { return [] }
        return Array(out.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }
    static func number(_ o: AudioObjectID, _ s: AudioObjectPropertySelector) -> UInt32? {
        var a = address(s), v: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(o, &a, 0, nil, &size, &v) == noErr ? v : nil
    }
    static func text(_ o: AudioObjectID, _ s: AudioObjectPropertySelector) -> String? {
        var a = address(s), v: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(o, &a, 0, nil, &size, &v) == noErr, let v else { return nil }
        return v.takeRetainedValue() as String
    }
    static func format(_ tap: AudioObjectID) -> AVAudioFormat? {
        var a = address(kAudioTapPropertyFormat), d = AudioStreamBasicDescription(), size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(tap, &a, 0, nil, &size, &d) == noErr, d.mSampleRate > 0, d.mChannelsPerFrame > 0 else { return nil }
        return AVAudioFormat(streamDescription: &d)
    }
}

/// The sound other apps play, of one app when it is known, else of all but MacAIMagic. It is heard as always: macOS hands
/// over a copy (a process tap). The first time macOS asks the user; until that is allowed there come only zeros, and there
/// is no public way to ask for the state.
@available(macOS 14.4, *)
final class MacSoundInput: MeetingInput {
    struct Failure: LocalizedError {
        let step: String, status: OSStatus
        var errorDescription: String? { L("macOS gaf het geluid van andere apps niet (\(step), fout \(status)).") }
    }

    private let app: CallApp?
    private let queue = DispatchQueue(label: "MacAIMagic.mac-sound", qos: .userInteractive)
    private var tap = AudioObjectID(kAudioObjectUnknown), device = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?
    private var description: CATapDescription?
    private var output: UInt32?
    private var onLost: (() -> Void)?
    private(set) var playing = false
    /// The chosen app has no sound yet, so everything is taken meanwhile.
    private var everything = false
    /// Core Audio holds up whoever makes the tap until the user has answered macOS's question (seen with a trial app: the
    /// call did not return while the question stood there). So that happens here, and never on the main thread.
    private let work = DispatchQueue(label: "MacAIMagic.mac-sound.start", qos: .userInitiated)
    private let lock = NSLock()
    private var waiting = false, dropped = false

    init(app: CallApp?) { self.app = app }
    deinit { takeDown() }

    func startAside(onSound: @escaping (AVAudioPCMBuffer, Double?) -> Void, onLost: @escaping () -> Void, done: @escaping @MainActor (Error?) -> Void) -> Bool {
        lock.withLock { waiting = true; dropped = false }
        work.async { [self] in
            var problem: Error?
            // sound that comes after a stop is not handed over
            do { try start(onSound: { [weak self] in if self?.isDropped == false { onSound($0, $1) } }, onLost: onLost) } catch { problem = error }
            let gone = lock.withLock { waiting = false; return dropped }
            if gone { return takeDown() }
            let found = problem
            DispatchQueue.main.async { if !self.isDropped { MainActor.assumeIsolated { done(found) } } }
        }
        return true
    }

    private var isDropped: Bool { lock.withLock { dropped } }

    var name: String { app.map(\.name).flatMap { everything ? nil : $0 } ?? L("alle apps") }

    /// Which processes to take, or to leave out.
    private func targets() -> (objects: [AudioObjectID], all: Bool) {
        let list = SoundProcess.all()
        if let app {
            let its = list.filter { app.owns($0) }
            if !its.isEmpty {
                playing = its.contains(where: \.plays)
                return (its.map(\.object).sorted(), false)
            }
        }
        playing = list.contains(where: \.plays)
        return (SoundProcess.own().sorted(), true)
    }

    func start(onSound: @escaping (AVAudioPCMBuffer, Double?) -> Void, onLost: @escaping () -> Void) throws {
        takeDown()
        self.onLost = onLost
        let t = targets(), d = t.all ? CATapDescription(monoGlobalTapButExcludeProcesses: t.objects) : CATapDescription(monoMixdownOfProcesses: t.objects)
        everything = t.all
        d.isPrivate = true
        d.muteBehavior = .unmuted
        d.name = "MacAIMagic"
        description = d
        output = CoreAudioRead.number(CoreAudioRead.system, kAudioHardwarePropertyDefaultOutputDevice)
        do {
            var status = AudioHardwareCreateProcessTap(d, &tap)
            guard status == noErr, tap != kAudioObjectUnknown else { throw Failure(step: "tap", status: status) }
            // what macOS really gives: never assumed
            guard let format = CoreAudioRead.format(tap), format.commonFormat == .pcmFormatFloat32 else { throw Failure(step: "format", status: 0) }
            status = AudioHardwareCreateAggregateDevice([
                kAudioAggregateDeviceNameKey: "MacAIMagic", kAudioAggregateDeviceUIDKey: "app.fremen.macaimagic.tap.\(UUID().uuidString)",
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: d.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
            ] as [String: Any] as CFDictionary, &device)
            guard status == noErr, device != kAudioObjectUnknown else { throw Failure(step: "device", status: status) }
            status = AudioDeviceCreateIOProcIDWithBlock(&proc, device, queue) { _, sound, time, _, _ in
                guard let b = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: sound), b.frameLength > 0 else { return }
                let t = time.pointee
                onSound(b, t.mFlags.contains(.hostTimeValid) ? AVAudioTime.seconds(forHostTime: t.mHostTime) : nil)
            }
            guard status == noErr, let proc else { throw Failure(step: "proc", status: status) }
            status = AudioDeviceStart(device, proc)
            guard status == noErr else { throw Failure(step: "start", status: status) }
        } catch { takeDown(); throw error }
    }

    /// Every other second: another output device, or a helper of the app that came or went.
    func refresh() {
        guard tap != kAudioObjectUnknown, let description else { return }
        let t = targets(), now = CoreAudioRead.number(CoreAudioRead.system, kAudioHardwarePropertyDefaultOutputDevice)
        if now != output || t.all != everything { onLost?(); return }
        guard t.objects != description.processes.sorted() else { return }
        description.processes = t.objects
        var a = CoreAudioRead.address(kAudioTapPropertyDescription), d: CATapDescription = description
        let status = withUnsafeMutablePointer(to: &d) { AudioObjectSetPropertyData(tap, &a, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), $0) }
        if status != noErr { onLost?() }
    }

    /// Never waits for the user: while macOS still asks, the start itself cleans up when the answer comes.
    func stop() {
        let still = lock.withLock { dropped = true; return waiting }
        if !still { takeDown() }
    }

    /// In this order: no sound any more, then the device, then the tap.
    private func takeDown() {
        if let proc {
            AudioDeviceStop(device, proc)
            AudioDeviceDestroyIOProcID(device, proc)
            // a piece on its way is handed over first
            queue.sync {}
        }
        proc = nil
        if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device) }
        device = AudioObjectID(kAudioObjectUnknown)
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        tap = AudioObjectID(kAudioObjectUnknown)
        description = nil
    }
}
