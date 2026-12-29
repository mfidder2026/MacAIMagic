// The list of apps and the rules for when to offer follow Kleoth (https://github.com/ofcRS/kleoth), Apache License 2.0:
// MeetingAppCatalog.swift and MeetingDetector.swift. Changed for MacAIMagic: a shorter list, simpler rules, no window titles,
// no private functions. See THIRD_PARTY_NOTICES.md.
import AppKit

/// An app people hold online conversations in.
struct CallApp: Hashable, Identifiable, Sendable {
    enum Kind: Int, Sendable { case call, browser, chat }
    let id: String
    let name: String
    let kind: Kind
    /// Processes of macOS that do its sound, outside its own .app.
    var helpers: [String] = []

    /// In the order that counts when more than one listens.
    static let all: [CallApp] = [
        .init(id: "com.microsoft.teams2", name: "Teams", kind: .call), .init(id: "com.microsoft.teams", name: "Teams", kind: .call),
        .init(id: "us.zoom.xos", name: "Zoom", kind: .call), .init(id: "Cisco-Systems.Spark", name: "Webex", kind: .call),
        .init(id: "com.apple.FaceTime", name: "FaceTime", kind: .call, helpers: ["com.apple.avconferenced"]),
        .init(id: "com.google.Chrome", name: "Chrome", kind: .browser),
        .init(id: "com.apple.Safari", name: "Safari", kind: .browser, helpers: ["com.apple.WebKit.GPU"]),
        .init(id: "com.microsoft.edgemac", name: "Edge", kind: .browser), .init(id: "org.mozilla.firefox", name: "Firefox", kind: .browser),
        .init(id: "company.thebrowser.Browser", name: "Arc", kind: .browser), .init(id: "com.brave.Browser", name: "Brave", kind: .browser),
        .init(id: "com.vivaldi.Vivaldi", name: "Vivaldi", kind: .browser), .init(id: "com.operasoftware.Opera", name: "Opera", kind: .browser),
        .init(id: "com.tinyspeck.slackmacgap", name: "Slack", kind: .chat), .init(id: "com.hnc.Discord", name: "Discord", kind: .chat),
        .init(id: "net.whatsapp.WhatsApp", name: "WhatsApp", kind: .chat), .init(id: "org.whispersystems.signal-desktop", name: "Signal", kind: .chat),
    ]

    /// Whether this process is the app, or a part of it.
    func owns(_ p: SoundProcess, bundleOf: (String) -> String? = CallApp.bundle) -> Bool {
        p.bundle == id || helpers.contains(p.bundle) || p.app.flatMap(bundleOf) == id
    }

    /// What uses the microphone now, the likeliest first. `running`: whether an app is open, for the helpers of macOS that
    /// more than one app uses.
    static func listening(_ all: [SoundProcess], running: (String) -> Bool = CallApp.isRunning, bundleOf: (String) -> String? = CallApp.bundle) -> [CallApp] {
        let now = all.filter(\.listens)
        return Self.all.filter { a in now.contains { a.owns($0, bundleOf: bundleOf) && (!a.helpers.contains($0.bundle) || running(a.id)) } }
    }

    /// The ones that are open, to choose from.
    static var open: [CallApp] { all.filter { isRunning($0.id) } }

    static func isRunning(_ id: String) -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [String: String] = [:]
    static func bundle(_ app: String) -> String? {
        lock.withLock {
            if let id = known[app] { return id }
            let id = Bundle(path: app)?.bundleIdentifier
            if let id { known[app] = id }
            return id
        }
    }
}

/// When to offer to record, and when to say that the call seems over. Only rules: the time comes from outside.
struct CallWatch {
    enum Offer: Equatable { case start(CallApp), stop(CallApp) }
    private struct Held { let app: CallApp; let since: Date; var gone: Date?; var settled = false }

    /// How long an app listens before it counts as a call; a browser may only look for a voice command.
    static func patience(_ k: CallApp.Kind) -> TimeInterval { k == .call ? 5 : 12 }
    /// A shorter gap (another headset) is the same call.
    static let gap: TimeInterval = 8
    static let over: TimeInterval = 20

    private(set) var offer: Offer?
    private var held: [String: Held] = [:]
    /// The call being recorded, and whether was said that it is over.
    private var recorded: CallApp?
    private var saidOver = false

    /// `recording`: an online recording runs; `room`: one of the room. Neither gets an offer to start.
    mutating func see(_ apps: [CallApp], at now: Date, recording: Bool = false, room: Bool = false, never: Set<String> = []) {
        for a in apps { if held[a.id] == nil { held[a.id] = Held(app: a, since: now) } else { held[a.id]?.gone = nil } }
        for (id, h) in held where !apps.contains(where: { $0.id == id }) {
            if h.gone == nil { held[id]?.gone = now }
            let wait = recording && recorded?.id == id ? Self.over : Self.gap
            if let gone = held[id]?.gone, now.timeIntervalSince(gone) >= wait, !(recording && recorded?.id == id) { held[id] = nil }
        }
        if recording || room {
            // what goes on during a recording is recorded: no question about it afterwards
            for id in held.keys { held[id]?.settled = true }
            if case .start = offer { offer = nil }
        }
        guard recording else {
            recorded = nil
            saidOver = false
            if case .stop = offer { offer = nil }
            if case .start(let a) = offer, held[a.id] == nil || never.contains(a.id) { offer = nil }
            guard !room, offer == nil else { return }
            let due = held.values.filter { h in
                h.gone == nil && !h.settled && h.app.kind != .chat && !never.contains(h.app.id) && now.timeIntervalSince(h.since) >= Self.patience(h.app.kind)
            }
            if let first = CallApp.all.first(where: { a in due.contains { $0.app.id == a.id } }) {
                held[first.id]?.settled = true
                offer = .start(first)
            }
            return
        }
        // the call that is recorded: the first that listens, and the next when people move to another app
        if let first = apps.first, recorded == nil || !apps.contains(where: { $0.id == recorded?.id }) { recorded = first }
        guard let recorded, let h = held[recorded.id] else { return }
        if let gone = h.gone {
            if !saidOver, now.timeIntervalSince(gone) >= Self.over { saidOver = true; offer = .stop(recorded) }
        } else {
            saidOver = false
            if case .stop = offer { offer = nil }
        }
    }

    /// The user chose; the same call is not asked about again.
    mutating func answered() { offer = nil }
}

/// Looks which app listens, when the user asked for that, and offers to record. It never starts by itself; no window title
/// is read, and the log gets the name of the app and nothing else.
@MainActor
final class CallOffers: ObservableObject {
    @Published private(set) var offer: CallWatch.Offer?
    private var watch = CallWatch()
    private weak var recorder: MeetingRecorder?
    private var clock: Timer?
    static let note = "call-offer"
    /// Which apps listen; the tests give their own.
    var listening: () -> [CallApp] = { CallApp.listening(SoundProcess.all()) }

    init(recorder: MeetingRecorder) { self.recorder = recorder }

    static var possible: Bool { if #available(macOS 14.4, *) { return true } else { return false } }

    /// The switch in the settings.
    func apply() {
        clock?.invalidate()
        clock = nil
        guard Settings.shared.meetingsOffer, Self.possible else {
            watch = CallWatch()
            show()
            return
        }
        let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        clock = t
    }

    func look(now: Date = Date()) {
        let on = recorder?.isActive == true, online = on && recorder?.meeting?.online == true
        watch.see(listening(), at: now, recording: online, room: on && !online, never: Set(Settings.shared.meetingsNever.split(separator: "\n").map(String.init)))
        show()
    }

    private func show() {
        guard offer != watch.offer else { return }
        offer = watch.offer
        switch offer {
        case nil: Notifier.shared.withdraw(Self.note)
        case .start(let a):
            AppLog.info("gesprekken", "\(a.name) uses the microphone: recording offered")
            Notifier.shared.ask(.start, title: L("\(a.name) gebruikt de microfoon"), body: L("Dit gesprek opnemen? Vertel het dan aan iedereen."), id: Self.note)
        case .stop(let a):
            AppLog.info("gesprekken", "\(a.name) let go of the microphone: stopping offered")
            Notifier.shared.ask(.stop, title: L("Is het gesprek in \(a.name) voorbij?"), body: L("De opname loopt nog."), id: Self.note)
        }
    }

    enum Answer: String { case yes, no, never }

    func answer(_ a: Answer) async {
        let was = offer
        watch.answered()
        show()
        switch (was, a) {
        case (.start(let app), .yes): await recorder?.start(online: true, app: app)
        case (.start(let app), .never):
            if !Settings.shared.meetingsNever.split(separator: "\n").contains(Substring(app.id)) { Settings.shared.meetingsNever += app.id + "\n" }
        case (.stop, .yes): recorder?.stop()
        default: break
        }
    }
}
