import AppKit
import Darwin
import IOKit
import IOKit.ps

/// What slows the model down from outside the app (docs/RESEARCH.md sections 45-47): another program pushed it out of
/// GPU memory (20 to 0.14 tokens/s on the M4 Max, while a game ran), a charger that supplies less than the Mac uses (a
/// 60 W charger ran the battery from 90 to 28% in three hours under 1214), or the battery itself. Near an empty battery,
/// 1214 wrote 1.5 tokens/s instead of 22.
enum Slowdown: Equatable {
    /// GB that macOS took out of GPU memory; the programs that began to use the GPU since the model was all in it
    case pushedOut(out: Int, by: [String])
    case weakCharger(watts: Int?, percent: Int)
    case onBattery(percent: Int)

    /// The same warning with other numbers: closing it hides it until another one comes.
    var kind: Int {
        switch self {
        case .pushedOut: return 0
        case .weakCharger: return 1
        case .onBattery: return 2
        }
    }

    var symbol: String {
        switch self {
        case .pushedOut: return "memorychip"
        case .weakCharger: return "powerplug"
        case .onBattery: return "battery.25"
        }
    }

    var text: String {
        switch self {
        case .pushedOut(let out, let by) where !by.isEmpty:
            let names = by.joined(separator: ", ")
            return L("Een ander programma gebruikt de GPU (\(names)): macOS heeft ongeveer \(out) GB van het model uit het GPU-geheugen gehaald, en het schrijft daardoor veel trager. Sluit dat programma, dan gaat het model weer op volle snelheid.")
        case .pushedOut(let out, _):
            return L("Een ander programma gebruikt de GPU: macOS heeft ongeveer \(out) GB van het model uit het GPU-geheugen gehaald, en het schrijft daardoor veel trager. Sluit programma's die de GPU gebruiken, zoals spellen, dan gaat het model weer op volle snelheid.")
        case .weakCharger(let watts?, let percent):
            return L("De lader (\(watts) W) levert minder dan de Mac met het model gebruikt: de accu loopt toch leeg (\(percent)%). Als hij bijna leeg is, kan macOS het model sterk vertragen. Gebruik een sterkere lader, zoals die bij je Mac hoorde.")
        case .weakCharger(nil, let percent):
            return L("De lader levert minder dan de Mac met het model gebruikt: de accu loopt toch leeg (\(percent)%). Als hij bijna leeg is, kan macOS het model sterk vertragen. Gebruik een sterkere lader, zoals die bij je Mac hoorde.")
        case .onBattery(let percent):
            return L("Je Mac werkt op de accu (\(percent)%). Het model gebruikt veel stroom, en als de accu bijna leeg is, kan macOS het model sterk vertragen. Sluit voor een lange taak de lader aan.")
        }
    }
}

/// The battery and the charger, as macOS reports them. Nil on a Mac without a battery.
struct PowerReading: Equatable {
    var onCharger: Bool
    var percent: Int
    /// Into the battery; negative while it runs down.
    var milliamps: Int
    /// What the charger can supply, when macOS knows it.
    var watts: Int?

    static func read() -> PowerReading? {
        let battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard battery != 0 else { return nil }
        defer { IOObjectRelease(battery) }
        func value(_ key: String) -> NSNumber? {
            IORegistryEntryCreateCFProperty(battery, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber
        }
        guard let capacity = value("CurrentCapacity")?.intValue else { return nil }
        // percent on Apple silicon (MaxCapacity 100); the 64-bit current keeps its sign
        let max = Swift.max(value("MaxCapacity")?.intValue ?? 100, 1)
        let watts = (IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any])?["Watts"] as? Int
        return PowerReading(onCharger: value("ExternalConnected")?.boolValue ?? false, percent: capacity * 100 / max,
                            milliamps: Int(value("InstantAmperage")?.int64Value ?? value("Amperage")?.int64Value ?? 0),
                            watts: watts.flatMap { $0 > 0 ? $0 : nil })
    }
}

/// Follows the GPU memory, the battery and the charger while a model runs, and says what slows it down.
struct SlowdownWatch {
    /// More GPU memory allocated than resident by this much, while the model works: macOS took part of it out. Normal:
    /// 0.7 GB with no model, 0.8-1.5 GB with 1214 loaded; 19 GB while it went in and out at the GPU limit, 71 GB beside
    /// a game. Only while it works: an idle model that was pushed out stays out until it is used, and is all back
    /// within a second then (measured: 25 GB out after a test program had stopped, 114.3 of 115 GB resident 0.9 s into
    /// the next answer, which wrote 23.7 tokens/s).
    /// Counted on top of `apart`: other programs keep GPU memory that is not resident too. With many of them open it was
    /// 6.6 GB before any model was loaded, and the model beside it wrote 90-130 tokens/s (docs/RESEARCH.md section 68).
    static let gapBytes: UInt64 = 4_000_000_000
    /// A model that has just started: its memory comes in over the first seconds.
    static let settle: TimeInterval = 30
    /// The gap must last this long before the warning, and be gone this long before it goes.
    static let hold: TimeInterval = 3
    static let release: TimeInterval = 10
    /// The charger is judged over this long: the Mac draws more while the model reads than while it writes.
    static let window: TimeInterval = 300

    /// What is allocated and not resident without the model being pushed out: read as the engine starts, and
    /// raised when the gap grew while the model still writes at its own speed.
    private(set) var apart: UInt64
    /// The fastest writing while nothing was pushed out.
    private var best = 0.0

    init(apart: UInt64 = 0) { self.apart = apart }

    /// Allocated and not resident; the two counters are not read at the same instant.
    static func gap(allocated: UInt64, inUse: UInt64) -> UInt64 { allocated > inUse ? allocated - inUse : 0 }

    private(set) var slowdown: Slowdown?
    private var runningSince: Date?
    private var gapFirst: Date?
    private var gapLast: Date?
    private var gapOut = 0
    /// The programs on the GPU while the model was all in its memory.
    private var known: Set<Int32> = []
    private var by: [String] = []
    private var power: PowerReading?
    private var drain: [(t: Date, milliamps: Int)] = []
    private var lastScan = Date.distantPast
    private var lastPower = Date.distantPast
    private var scannedInGap = false

    var active: Bool { runningSince != nil }

    func wantsPower(at now: Date) -> Bool { now.timeIntervalSince(lastPower) >= 10 }

    /// Every 5 seconds, and at once when the model is pushed out: whoever began to use the GPU just then is named.
    func wantsClients(at now: Date, allocated: UInt64, inUse: UInt64) -> Bool {
        now.timeIntervalSince(lastScan) >= 5 || (Self.gap(allocated: allocated, inUse: inUse) > apart + Self.gapBytes && !scannedInGap)
    }

    /// One sample. `power` and `clients` are nil when not read this time; `clients` maps each process on the GPU to the
    /// name to show, nil for a part of macOS. `rate`: the tokens per second it writes; 0 while it reads, or when not known.
    mutating func update(now: Date, busy: Bool, rate: Double = 0, allocated: UInt64, inUse: UInt64, power reading: PowerReading?, clients: [Int32: String?]?) {
        if runningSince == nil { runningSince = now }
        if let reading {
            power = reading
            lastPower = now
            if reading.onCharger { drain.append((now, reading.milliamps)) } else { drain = [] }
            drain.removeAll { now.timeIntervalSince($0.t) > Self.window }
        }
        let settled = now.timeIntervalSince(runningSince ?? now) >= Self.settle
        let gap = Self.gap(allocated: allocated, inUse: inUse)
        let over = gap > apart + Self.gapBytes
        if !over { best = max(best, rate) }
        if settled && busy && over {
            if gapFirst == nil { gapFirst = now }
            gapLast = now
            gapOut = Int((Double(gap - apart) / 1e9).rounded())
            // pushed out, it writes a tenth of its speed or less: at half of it or more, this is other programs' memory.
            // Only after `hold`: the rate is smoothed, and falls a second later than the memory.
            if let first = gapFirst, now.timeIntervalSince(first) >= Self.hold, best > 0, rate >= best / 2 {
                apart = gap
                gapFirst = nil
                gapLast = nil
                by = []
                scannedInGap = false
            }
        } else if let last = gapLast, now.timeIntervalSince(last) >= Self.release {
            gapFirst = nil
            gapLast = nil
            by = []
            scannedInGap = false
        }
        if let clients {
            lastScan = now
            if gapFirst == nil {
                known.formUnion(clients.keys)
            } else {
                scannedInGap = true
                // with nothing seen before, everything would look new: name no one
                if !known.isEmpty {
                    // the newest first (process ids count up), each name once
                    var names: [String] = []
                    for (_, name) in clients.filter({ !known.contains($0.key) }).sorted(by: { $0.key > $1.key }) {
                        if let name, !names.contains(name) { names.append(name) }
                    }
                    by = Array(names.prefix(2))
                }
            }
        }
        if let first = gapFirst, now.timeIntervalSince(first) >= Self.hold {
            slowdown = .pushedOut(out: gapOut, by: by)
        } else if let p = power, p.onCharger, Self.draining(drain, now: now) {
            slowdown = .weakCharger(watts: p.watts, percent: p.percent)
        } else if let p = power, !p.onCharger {
            slowdown = .onBattery(percent: p.percent)
        } else {
            slowdown = nil
        }
    }

    /// On the charger, and yet the battery ran down over the last minutes (on average more than 100 mA out of it).
    static func draining(_ samples: [(t: Date, milliamps: Int)], now: Date) -> Bool {
        guard let first = samples.first, now.timeIntervalSince(first.t) >= window * 0.8 else { return false }
        return samples.map(\.milliamps).reduce(0, +) / samples.count < -100
    }

    /// "pid 32829, OutpostVelia" (the GPU's user clients in the I/O registry).
    static func creator(_ text: String) -> (pid: Int32, name: String)? {
        guard text.hasPrefix("pid "), let comma = text.firstIndex(of: ","),
              let pid = Int32(text[text.index(text.startIndex, offsetBy: 4)..<comma]) else { return nil }
        return (pid, text[text.index(after: comma)...].trimmingCharacters(in: .whitespaces))
    }

    /// A program of the user's, not a part of macOS (by where it runs from): the only ones worth naming.
    static func isOwnProgram(path: String) -> Bool {
        !path.isEmpty && !["/System/", "/usr/bin/", "/usr/sbin/", "/usr/libexec/", "/sbin/", "/bin/", "/Library/Apple/"].contains(where: path.hasPrefix)
    }

    /// Every process that uses the GPU, with its name when it is a program of the user's.
    static func gpuClients() -> [Int32: String?] {
        var out: [Int32: String?] = [:]
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return out }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var children: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(service, kIOServicePlane, &children) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(children) }
            while case let child = IOIteratorNext(children), child != 0 {
                defer { IOObjectRelease(child) }
                guard let text = IORegistryEntryCreateCFProperty(child, "IOUserClientCreator" as CFString, kCFAllocatorDefault, 0)?
                        .takeRetainedValue() as? String,
                      let (pid, name) = creator(text), out[pid] == nil else { continue }
                var buffer = [CChar](repeating: 0, count: 4096)
                let path = proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : ""
                // updateValue: a nil assigned with a subscript would remove the process instead of keeping it unnamed
                out.updateValue(isOwnProgram(path: path) ? (NSRunningApplication(processIdentifier: pid)?.localizedName ?? name) : nil, forKey: pid)
            }
        }
        return out
    }
}
