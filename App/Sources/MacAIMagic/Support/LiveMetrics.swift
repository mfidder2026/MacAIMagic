import AppKit
import IOKit

/// Samples the Mac twice a second for the live charts: GPU and CPU load, memory, SSD reads, and the model's
/// writing speed (fed by the chat stream).
@MainActor
final class LiveMetrics: ObservableObject {
    struct Sample: Identifiable {
        let t: Date
        let gpu: Double          // %
        let cpu: Double          // %
        let wiredGB: Double
        let usedGB: Double
        let ssdMBs: Double       // MB/s read
        let tokensPerSec: Double
        var id: Date { t }
    }

    static let window: TimeInterval = 90
    @Published private(set) var samples: [Sample] = []
    @Published private(set) var current: Sample?
    /// Tokens streamed since the last sample (the chat client adds to it), per engine port (0: not said).
    private var streamed: [Int: Int] = [:]
    /// The engines whose /slots answered at the last poll: their own count stands for what they wrote. Splash has none,
    /// so what the app streamed from it counts instead.
    private var counted: Set<Int> = []
    private var lastTokenRate = 0.0
    private var lastStreamDate = Date.distantPast

    /// The engine's own count of tokens written in the current answer (llama-server /slots), whoever asked for it.
    /// Per slot ("port/id"): the Studio writes several answers at once on one engine.
    private var lastDecoded: [String: Int] = [:]
    /// The engine is answering a request (from this app or from another client, such as the API).
    @Published private(set) var engineBusy = false
    private var engineRate: Double?
    private var polling = false

    private var timer: Timer?
    private var lastDiskRead: UInt64?
    private var lastCPU: (busy: UInt64, total: UInt64)?
    private var lastTick = Date()
    let totalMemoryGB = Double(ProcessInfo.processInfo.physicalMemory) / 1e9

    /// What slows the running model down from outside the app (another program on the GPU, the battery, a weak
    /// charger); nil when nothing does, or when the user closed this warning.
    @Published private(set) var slowdown: Slowdown?
    /// The model is loaded and answers (not while it loads: then its memory is still coming in).
    var modelRunning = false
    private var watch = SlowdownWatch()
    /// Other programs' GPU memory that was not resident when the engine began to start.
    private var apart: UInt64 = 0
    private var closedKind: Int?
    private var notified: Set<Int> = []

    func closeSlowdown() {
        closedKind = slowdown?.kind
        slowdown = nil
    }

    /// Twice a second while the engine runs, every 2 s when it does not (the charts redraw on every sample).
    var fast = false {
        didSet {
            guard fast != oldValue else { return }
            if fast { apart = Self.gpuApart() }
            schedule()
        }
    }

    /// Image tokens per second while an image is made (the image engine has no /slots); nil otherwise.
    /// The port of the second engine while it runs (documents, a description for an image); nil otherwise.
    var fastPort: Int? {
        didSet { if (fastPort == nil) != (oldValue == nil) { schedule() } }
    }

    /// The port of the Studio's second engine while it runs (the director, the design and the review); nil otherwise.
    var studioPort: Int? {
        didSet { if (studioPort == nil) != (oldValue == nil) { schedule() } }
    }

    var imageRate: Double? {
        didSet { if (imageRate == nil) != (oldValue == nil) { schedule() } }
    }
    var makingImage: Bool { imageRate != nil }

    /// No engine runs: no speed of its own, and not busy.
    func forgetEngines() {
        engineRate = nil
        lastDecoded = [:]
        counted = []
        if engineBusy { engineBusy = false }
    }

    /// Tests: what the engines said last.
    var engineRateForTests: Double? { engineRate }
    func setEngineRateForTests(_ rate: Double) { engineRate = rate; lastDecoded = ["8080/0": 100] }

    /// The top of a speed scale: `base` for text, a round number above the speeds of the last minute and a half otherwise.
    func scale(base: Double) -> Double {
        let top = max(samples.map(\.tokensPerSec).max() ?? 0, current?.tokensPerSec ?? 0)
        guard top > base * 0.95 else { return base }
        return [100.0, 250, 500, 1000, 2500, 5000].first { top <= $0 * 0.95 } ?? 10000
    }

    init() { schedule() }

    private func schedule() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: fast || fastPort != nil || studioPort != nil || imageRate != nil ? 0.5 : 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample() }
        }
    }

    func addTokens(_ n: Int, port: Int? = nil) {
        streamed[port ?? 0, default: 0] += n
        lastStreamDate = Date()
    }

    /// Tokens per second: the engines' own counts, and what the app streamed from an engine without one (Splash). Tokens
    /// of no named engine (port 0) count only when no engine counts.
    nonisolated static func rate(engine: Double?, streamed: [Int: Int], counted: Set<Int>, dt: Double) -> Double {
        guard let engine else { return Double(streamed.values.reduce(0, +)) / dt }
        return engine + Double(streamed.filter { $0.key != 0 && !counted.contains($0.key) }.values.reduce(0, +)) / dt
    }

    /// n_decoded of every slot that writes, as "port/id": the Studio's agents write at once, each in a slot of its own.
    nonisolated static func decoding(_ slots: [[String: Any]], port: Int) -> [String: Int] {
        var out: [String: Int] = [:]
        for (i, slot) in slots.enumerated() where (slot["is_processing"] as? Bool) == true {
            out["\(port)/\(slot["id"] as? Int ?? i)"] = ((slot["next_token"] as? [[String: Any]])?.first?["n_decoded"] as? Int) ?? 0
        }
        return out
    }

    private func sample() {
        let now = Date()
        let dt = max(now.timeIntervalSince(lastTick), 0.1)
        lastTick = now

        let disk = Self.diskBytesRead()
        let ssd = lastDiskRead.map { disk >= $0 ? Double(disk - $0) / dt / 1e6 : 0 } ?? 0
        lastDiskRead = disk

        let cpuNow = Self.cpuTicks()
        var cpu = 0.0
        if let last = lastCPU, cpuNow.total > last.total, cpuNow.busy >= last.busy {
            cpu = Double(cpuNow.busy - last.busy) / Double(cpuNow.total - last.total) * 100
        }
        lastCPU = cpuNow

        // smooth the token rate a little; drop to zero shortly after the stream stops
        // the engine's own count when it answers (any client: this app, the API, tools), else the tokens this app streamed
        // an engine that stopped says nothing any more: its last speed must not stay on the gauge
        if fast || fastPort != nil || studioPort != nil { pollEngine(dt: dt) } else { forgetEngines() }
        let inst = imageRate ?? Self.rate(engine: engineRate, streamed: streamed, counted: counted, dt: dt)
        streamed = [:]
        let idle = imageRate.map { $0 == 0 } ?? (inst == 0 && now.timeIntervalSince(lastStreamDate) > 1.5)
        lastTokenRate = idle ? 0 : (lastTokenRate * 0.6 + inst * 0.4)

        let mem = Self.memory()
        let gpu = Self.gpuStats()
        watchSlowdown(now: now, allocated: gpu.allocated, inUse: gpu.inUse)
        let s = Sample(t: now, gpu: gpu.utilization, cpu: cpu, wiredGB: mem.wired, usedGB: mem.used,
                       ssdMBs: ssd, tokensPerSec: lastTokenRate)
        current = s
        samples.append(s)
        let cutoff = now.addingTimeInterval(-Self.window)
        if let first = samples.firstIndex(where: { $0.t >= cutoff }), first > 0 { samples.removeFirst(first) }
    }

    private func watchSlowdown(now: Date, allocated: UInt64, inUse: UInt64) {
        guard modelRunning else {
            if watch.active { watch = SlowdownWatch(); notified = []; closedKind = nil }
            if slowdown != nil { slowdown = nil }
            return
        }
        if !watch.active { watch = SlowdownWatch(apart: apart) }
        let before = watch.slowdown?.kind
        // the speed of this model alone: not of an image, nor of the second engine or the Studio's
        let own = imageRate == nil && fastPort == nil && studioPort == nil
        // Splash has no /slots: what it streams says it works
        watch.update(now: now, busy: engineBusy || lastTokenRate > 0, rate: own ? lastTokenRate : 0, allocated: allocated, inUse: inUse,
                     power: watch.wantsPower(at: now) ? PowerReading.read() : nil,
                     clients: watch.wantsClients(at: now, allocated: allocated, inUse: inUse) ? SlowdownWatch.gpuClients() : nil)
        let found = watch.slowdown
        if let found, found.kind != before {
            AppLog.info("Model", found.text)
            // once per kind while the model runs, and only when the app is not in front (else the chat shows it)
            if !notified.contains(found.kind), NSApp?.isActive != true {
                notified.insert(found.kind)
                Notifier.shared.post(title: L("Het model wordt vertraagd"), body: found.text, conversation: nil, id: "slowdown-\(found.kind)")
            }
        }
        if let closed = closedKind, found?.kind != closed { closedKind = nil }
        let shown = found?.kind == closedKind ? nil : found
        if shown != slowdown { slowdown = shown }
    }

    /// Reads n_decoded of the busy slot of every engine that runs: the app's own, and the second one (documents, a description
    /// for an image); the difference with the last sample is the writing speed. Only the app's own says whether it is busy.
    private func pollEngine(dt: Double) {
        guard !polling else { return }
        let st = Settings.shared
        var ports: [(host: String, port: Int)] = []
        if fast { ports.append((st.host == "0.0.0.0" ? "127.0.0.1" : st.host, st.port)) }
        if let fastPort { ports.append(("127.0.0.1", fastPort)) }
        if let studioPort { ports.append(("127.0.0.1", studioPort)) }
        guard !ports.isEmpty else { engineRate = nil; return }
        polling = true
        let mainPort = st.port, key = st.apiKey
        Task { [weak self] in
            var answered = false, mainBusy = false
            var answeredPorts: Set<Int> = []
            var decodedNow: [String: Int] = [:]
            for (host, port) in ports {
                var req = URLRequest(url: EngineController.url(host: host, port: port).appendingPathComponent("slots"))
                req.timeoutInterval = 1
                if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
                guard let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
                      let slots = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { continue }
                answered = true
                answeredPorts.insert(port)
                let writing = Self.decoding(slots, port: port)
                if port == mainPort { mainBusy = slots.contains { ($0["is_processing"] as? Bool) == true } }
                decodedNow.merge(writing) { a, _ in a }
            }
            await MainActor.run {
                guard let self else { return }
                defer { self.polling = false }
                if self.engineBusy != mainBusy { self.engineBusy = mainBusy }
                self.counted = answeredPorts
                guard answered else { self.engineRate = nil; self.lastDecoded = [:]; return }
                var total = 0
                for (slot, decoded) in decodedNow {
                    // a new answer starts again from 0
                    if let last = self.lastDecoded[slot] { total += decoded >= last ? decoded - last : decoded }
                }
                self.engineRate = Double(total) / dt
                self.lastDecoded = decodedNow
            }
        }
    }

    // MARK: - counters

    /// "Device Utilization %" of the GPU, from the IOAccelerator's performance statistics.
    static func gpuUtilization() -> Double { gpuStats().utilization }

    /// The GPU's load, and its memory: allocated by all programs, and resident ("in use"). Less resident than allocated
    /// means macOS took part of it out of GPU memory (`SlowdownWatch`).
    static func gpuStats() -> (utilization: Double, allocated: UInt64, inUse: UInt64) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return (0, 0, 0) }
        defer { IOObjectRelease(iterator) }
        var result = (utilization: 0.0, allocated: UInt64(0), inUse: UInt64(0))
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] else { continue }
            if let util = stats["Device Utilization %"] as? NSNumber { result.utilization = max(result.utilization, util.doubleValue) }
            result.allocated += (stats["Alloc system memory"] as? NSNumber)?.uint64Value ?? 0
            result.inUse += (stats["In use system memory"] as? NSNumber)?.uint64Value ?? 0
        }
        return result
    }

    private static func gpuApart() -> UInt64 {
        let gpu = gpuStats()
        return SlowdownWatch.gap(allocated: gpu.allocated, inUse: gpu.inUse)
    }

    /// Bytes read since boot, summed over all block storage drivers (the internal SSD).
    static func diskBytesRead() -> UInt64 {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else { return 0 }
        defer { IOObjectRelease(iterator) }
        var total: UInt64 = 0
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            if let stats = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any],
               let bytes = stats["Bytes (Read)"] as? NSNumber {
                total += bytes.uint64Value
            }
        }
        return total
    }

    /// The counters are unsigned: past 2^31 (a core idle for 248 days) they look negative here, and that stopped the app.
    nonisolated static func ticks(_ raw: integer_t) -> UInt64 { UInt64(UInt32(bitPattern: raw)) }

    static func cpuTicks() -> (busy: UInt64, total: UInt64) {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return (0, 0) }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.size)) }
        var busy: UInt64 = 0, total: UInt64 = 0
        for cpu in 0..<Int(count) {
            let base = cpu * Int(CPU_STATE_MAX)
            let user = ticks(info[base + Int(CPU_STATE_USER)]), sys = ticks(info[base + Int(CPU_STATE_SYSTEM)])
            let nice = ticks(info[base + Int(CPU_STATE_NICE)]), idle = ticks(info[base + Int(CPU_STATE_IDLE)])
            busy += user + sys + nice
            total += user + sys + nice + idle
        }
        return (busy, total)
    }

    static func memory() -> (wired: Double, used: Double) {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard kr == KERN_SUCCESS else { return (0, 0) }
        let page = Double(vm_kernel_page_size)
        let wired = Double(stats.wire_count) * page / 1e9
        let used = (Double(stats.wire_count) + Double(stats.active_count) + Double(stats.compressor_page_count)) * page / 1e9
        return (wired, used)
    }
}
