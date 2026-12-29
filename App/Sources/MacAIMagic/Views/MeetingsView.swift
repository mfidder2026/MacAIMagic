import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The red dot of a recording: in the sidebar, on the page and in the menu bar.
struct RecordingMark: View {
    var paused = false
    var body: some View {
        Circle().fill(paused ? Theme.amber : .red).frame(width: 8, height: 8)
            .help(paused ? L("Opname gepauzeerd") : L("Er loopt een opname"))
            .accessibilityLabel(paused ? L("Opname gepauzeerd") : L("Er loopt een opname"))
    }

    /// The menu bar draws symbols in its own colour; a picture of its own keeps the red.
    @MainActor static let menuBar: Image = {
        let picture = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { r in
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 3, dy: 3)).fill()
            return true
        }
        picture.isTemplate = false
        picture.accessibilityDescription = L("Er loopt een opname")
        return Image(nsImage: picture)
    }()
}

/// The page Opnames: record a conversation, and find it back.
struct MeetingsView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: MeetingStore
    @EnvironmentObject var recorder: MeetingRecorder
    @EnvironmentObject var work: MeetingWork
    @ObservedObject private var settings = Settings.shared
    @State private var offer: CallWatch.Offer?
    @State private var open: Meeting.ID?
    @State private var typed = ""
    @State private var found: [Meeting.ID: [MeetingStore.Find]] = [:]
    /// Where in the opened recording the search led.
    @State private var goTo: Int?
    @State private var deleting: Meeting?
    @State private var bringingIn = false
    @State private var problem: String?
    @State private var showSettings = false
    @State private var unencrypted = false

    var body: some View {
        Group {
            if let id = open, let m = store[id] {
                MeetingPage(meeting: m, store: store, goTo: goTo, back: { open = nil; goTo = nil }, delete: { deleting = m }).id(id)
            } else {
                library
            }
        }
        .confirmationDialog(L("Deze opname verwijderen?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { m in
            Button(L("Verwijderen"), role: .destructive) {
                do {
                    work.cancel(m.id)
                    try store.delete(m.id)
                    if open == m.id { open = nil }
                } catch { problem = error.localizedDescription }
                deleting = nil
            }
            Button(L("Annuleer"), role: .cancel) { deleting = nil }
        } message: { m in
            Text(L("'\(m.title)' verdwijnt helemaal: het geluid, de tekst en het verslag. Dit kun je niet ongedaan maken."))
        }
        .onReceive(app.callOffers.$offer) { offer = $0 }
        .task {
            guard !settings.meetingsFileVaultSeen else { return }
            unencrypted = await Self.withoutFileVault()
        }
    }

    private var library: some View {
        Page {
            header
            if let why = problem ?? recorder.problem {
                note(why, icon: "exclamationmark.triangle.fill", color: Theme.pink) { problem = nil; recorder.problem = nil }
            }
            if unencrypted {
                note(L("FileVault staat uit op deze Mac. Wie de schijf in handen krijgt, kan je opnames dan lezen. Zet het aan in Systeeminstellingen → Privacy en beveiliging."),
                     icon: "lock.open.fill", color: Theme.amber) { unencrypted = false; settings.meetingsFileVaultSeen = true }
            }
            if let offer { CallOfferCard(offer: offer) { a in Task { await app.callOffers.answer(a) } } }
            if recorder.isActive { RecordingCard(recorder: recorder, meter: recorder.meter) { stopped in open = stopped } }
            ForEach(store.interrupted) { m in interrupted(m) }
            list
        }
        .dropDestination(for: URL.self) { urls, _ in bringIn(urls); return !urls.isEmpty }
    }

    private var header: some View {
        PageHeader(L("Opnames"), icon: "waveform.badge.mic", subtitle: L("Neem een gesprek op en vind het terug. Alles blijft op deze Mac.")) {
            Button { showSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                .buttonStyle(.borderless).help(L("Instellingen van Opnames"))
                .popover(isPresented: $showSettings) { MeetingSettings().environmentObject(store).environmentObject(app) }
            Button { choose() } label: { Label(L("Importeer…"), systemImage: "square.and.arrow.down") }
                .disabled(bringingIn).help(L("Een opname uit een bestand: m4a, mp3 of wav"))
            Menu {
                Button { Task { await recorder.start() } } label: { Label(L("In de ruimte"), systemImage: "person.2.wave.2") }
                if CallOffers.possible {
                    Button { Task { await recorder.start(online: true) } } label: { Label(L("Online gesprek"), systemImage: "video") }
                } else {
                    Button {} label: { Label(L("Online gesprek (vanaf macOS 14.4)"), systemImage: "video") }.disabled(true)
                }
            } label: { Label(L("Nieuwe opname"), systemImage: "record.circle") }
                .menuStyle(.button).buttonStyle(.borderedProminent).tint(.red).fixedSize()
                .help(L("In de ruimte: je microfoon. Online gesprek: je microfoon en het geluid van Teams, Zoom of een andere app."))
                .disabled(recorder.isActive)
        }
    }

    private func note(_ text: String, icon: String, color: Color, close: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.borderless).accessibilityLabel(L("Sluit"))
        }
        .padding(12)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }

    private func interrupted(_ m: Meeting) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.counterclockwise.circle.fill").font(.title2).foregroundStyle(Theme.amber)
            VStack(alignment: .leading, spacing: 2) {
                Text(m.title).font(.body.weight(.medium)).lineLimit(1)
                Text(L("Deze opname is niet afgesloten: de app stopte halverwege. Wat er was opgenomen, staat nog op de schijf."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(L("Verwijderen")) { deleting = m }
            Button(L("Herstel")) { Task { await store.recover(m.id) } }.buttonStyle(MainButton()).tint(Theme.amber)
        }
        .padding(14)
        .background(Theme.amber.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
    }

    private var list: some View {
        let done = store.meetings.filter { $0.stage != .recording }
        let titles = Set(MeetingStore.matching(typed, in: done).map(\.id))
        let shown = done.filter { titles.contains($0.id) || found[$0.id] != nil }
        return GlassCard(title: L("Alle opnames"), icon: "list.bullet", glow: Theme.violet) {
            if done.isEmpty {
                Text(L("Nog geen opnames. Druk op Nieuwe opname, of sleep een geluidsbestand hierheen.")).foregroundStyle(.secondary)
            } else {
                TextField(L("Zoek in titels, teksten en verslagen…"), text: $typed).textFieldStyle(.roundedBorder).frame(maxWidth: 360)
                    .task(id: typed) {
                        // not at every letter
                        try? await Task.sleep(for: .milliseconds(200))
                        guard !Task.isCancelled else { return }
                        let hits = await store.find(typed)
                        if !Task.isCancelled { found = hits }
                    }
                if shown.isEmpty { Text(L("Niets gevonden. Probeer een ander woord.")).foregroundStyle(.secondary) }
                LazyVStack(spacing: 2) { ForEach(shown) { m in
                    row(m)
                    ForEach(found[m.id] ?? [], id: \.self) { f in hit(f, m) }
                } }
            }
            if bringingIn { HStack { ProgressView().controlSize(.small); Text(L("Het bestand wordt overgenomen…")).foregroundStyle(.secondary) } }
        }
    }

    private func hit(_ f: MeetingStore.Find, _ m: Meeting) -> some View {
        Button { goTo = f.segment; open = m.id } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: f.segment == nil ? "doc.text" : "text.quote").foregroundStyle(.secondary)
                Self.marked(f.snippet).font(.callout).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.leading, 40).padding(.vertical, 3).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// The words found stand out.
    static func marked(_ s: String) -> Text {
        var o = Text("")
        for (i, part) in s.replacingOccurrences(of: "\u{3}", with: "\u{2}").components(separatedBy: "\u{2}").enumerated() {
            o = o + (i % 2 == 1 ? Text(part).bold().foregroundColor(Theme.accent) : Text(part))
        }
        return o
    }

    private func row(_ m: Meeting) -> some View {
        Button { goTo = nil; open = m.id } label: {
            HStack(spacing: 12) {
                Image(systemName: m.imported == true ? "square.and.arrow.down" : m.online == true ? "video" : "waveform").foregroundStyle(Theme.accent).frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.title).lineLimit(1)
                    Text(m.date.formatted(date: .long, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if work.isBusy(m.id) { ProgressView().controlSize(.small) }
                Text(work.isBusy(m.id) ? work.words(m.id) : MeetingLook.state(m)).font(.caption).foregroundStyle(.secondary)
                Text(MeetingPlayer.clock(m.duration)).font(.callout.monospacedDigit()).foregroundStyle(.secondary).frame(width: 64, alignment: .trailing)
            }
            .padding(.vertical, 8).padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { Button(L("Verwijderen"), role: .destructive) { deleting = m } }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.audio]
        panel.prompt = L("Importeer")
        if panel.runModal() == .OK { bringIn(panel.urls) }
    }

    private func bringIn(_ urls: [URL]) {
        guard !urls.isEmpty, !bringingIn else { return }
        bringingIn = true
        problem = nil
        Task {
            for u in urls {
                do { try await store.bringIn(u) } catch { problem = "\(u.lastPathComponent): \(error.localizedDescription)" }
            }
            bringingIn = false
        }
    }

    /// Whether the disk is not encrypted; false when macOS does not say.
    nonisolated static func withoutFileVault() async -> Bool {
        await Task.detached {
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/fdesetup")
            p.arguments = ["status"]
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return false }
            let said = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            return said.contains("FileVault is Off")
        }.value
    }
}

enum MeetingLook {
    /// How far a recording is, in a few words.
    static func state(_ m: Meeting) -> String {
        switch m.stage {
        case .recording: return L("Niet afgesloten")
        case .recorded: return L("Opgenomen")
        case .transcribed: return L("Tekst klaar")
        case .reported: return L("Verslag klaar")
        }
    }
}

struct MeetingSettings: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: MeetingStore
    @ObservedObject private var settings = Settings.shared

    private var never: String {
        settings.meetingsNever.split(separator: "\n").map { id in CallApp.all.first { $0.id == id }?.name ?? String(id) }.joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DetailToggle(L("Opnames in de reservekopie van Time Machine"),
                         detail: L("Uit: er is geen kopie van je opnames als de schijf stukgaat. Aan: Time Machine kan ze ook op een schijf in het netwerk zetten."),
                         isOn: Binding(get: { settings.meetingsInBackup }, set: { settings.meetingsInBackup = $0; store.applyBackup() }))
            DetailToggle(L("Na het stoppen meteen verwerken"),
                         detail: L("Maakt na elke opname vanzelf het transcript en het verslag. Daarvoor start de app het gekozen taalmodel."),
                         isOn: Binding(get: { settings.meetingsAuto }, set: { settings.meetingsAuto = $0 }))
            DetailToggle(L("Vraag bij een online gesprek of ik wil opnemen"),
                         detail: L("Zodra Teams, Zoom, Webex, FaceTime of een browser de microfoon gebruikt, krijg je een stille melding. Opnemen begint nooit vanzelf. De app leest geen venstertitels en blijft in de menubalk staan."),
                         isOn: Binding(get: { settings.meetingsOffer }, set: { on in
                             settings.meetingsOffer = on
                             if on { Notifier.shared.permit() }
                             app.callOffers.apply()
                         }))
                .disabled(!CallOffers.possible)
            if !settings.meetingsNever.isEmpty {
                HStack {
                    Text(L("Nooit voor: \(never)")).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("Wis")) { settings.meetingsNever = "" }.controlSize(.small)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Picker(L("Geluid bewaren"), selection: Binding(get: { settings.meetingsKeepSound }, set: keep)) {
                    Text(L("Altijd")).tag(-1)
                    ForEach(MeetingStore.soundDays, id: \.self) { Text($0 == 0 ? L("Tot de tekst klaar is") : L("\($0) dagen")).tag($0) }
                }
                .fixedSize()
                Text(L("Daarna wist de app het geluid; de tekst en het verslag blijven. Een opname zonder tekst houdt altijd haar geluid."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            SpeechModelsRow()
        }
        .padding(18)
        .frame(width: 380)
    }

    /// Sound that is too old already goes at once, so that is asked first.
    private func keep(_ days: Int) {
        let n = store.soundToDrop(days: days).count
        if n > 0, !Confirm.ask(L("Geluid nu wissen?"), L("Aantal opnames waarvan het geluid al ouder is: \(n). Dat geluid wordt meteen gewist en is niet terug te halen. De teksten en verslagen blijven."), yes: L("Wis het geluid")) {
            settings.objectWillChange.send()   // the menu shows what is still chosen
            return
        }
        settings.meetingsKeepSound = days
        store.dropOldSound(days: days, except: app.meetingWork.isBusy)
    }
}

/// The same question as the notification, on the page.
struct CallOfferCard: View {
    let offer: CallWatch.Offer
    var answer: (CallOffers.Answer) -> Void

    var body: some View {
        HStack(spacing: 12) {
            switch offer {
            case .start(let a):
                Image(systemName: "video.fill").font(.title2).foregroundStyle(Theme.accent)
                words(L("\(a.name) gebruikt de microfoon"), L("Dit gesprek opnemen? Vertel het dan aan iedereen."))
                Spacer(minLength: 8)
                Button(L("Nooit voor deze app")) { answer(.never) }.buttonStyle(.borderless)
                Button(L("Niet nu")) { answer(.no) }
                Button(L("Opnemen")) { answer(.yes) }.buttonStyle(MainButton()).tint(.red)
            case .stop(let a):
                Image(systemName: "phone.down.fill").font(.title2).foregroundStyle(Theme.amber)
                words(L("Is het gesprek in \(a.name) voorbij?"), L("De opname loopt nog."))
                Spacer(minLength: 8)
                Button(L("Ga door")) { answer(.no) }
                Button(L("Stop de opname")) { answer(.yes) }.buttonStyle(MainButton()).tint(.red)
            }
        }
        .padding(14)
        .background(Theme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
    }

    private func words(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.body.weight(.medium))
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The recording being made: the time, the sound coming in, and the buttons.
struct RecordingCard: View {
    @ObservedObject var recorder: MeetingRecorder
    @ObservedObject var meter: MeetingMeter
    var stopped: (Meeting.ID) -> Void
    @State private var title = ""

    private var paused: Bool { recorder.state == .paused }
    private var online: Bool { recorder.meeting?.online == true }

    /// Where the user allows the sound of other apps.
    static let permission = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!

    /// Whose sound the second track is, to change on the way.
    private var othersMenu: some View {
        Menu {
            Button(L("Alle apps")) { recorder.take(nil) }
            Divider()
            ForEach(CallApp.open) { a in Button(a.name) { recorder.take(a) } }
        } label: { Label(L("Geluid van \(recorder.othersFrom)"), systemImage: "speaker.wave.2") }
            .menuStyle(.borderlessButton).fixedSize().help(L("Kies van welke app het geluid wordt opgenomen"))
    }

    @ViewBuilder private var trouble: some View {
        switch recorder.trouble {
        case .failed(let why):
            Label(L("Het geluid van de anderen wordt niet opgenomen, je microfoon wel. \(why)"), systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
        case .silent(let from):
            HStack(alignment: .top) {
                Label(L("Er komt nog geen geluid van \(from) binnen. Hoor je de anderen wel? Zet MacAIMagic dan aan in Systeeminstellingen → Privacy en beveiliging → Opname van scherm en systeemaudio."),
                      systemImage: "speaker.slash.fill").foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(L("Open instellingen")) { NSWorkspace.shared.open(Self.permission) }
            }
        case .asking:
            Label(L("macOS vraagt of MacAIMagic het geluid van andere apps mag opnemen. Tot je daar antwoord geeft, staat alleen je microfoon in de opname."),
                  systemImage: "questionmark.circle.fill").foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
        case nil: EmptyView()
        }
    }

    var body: some View {
        GlassCard(glow: paused ? Theme.amber : .red) {
            HStack(spacing: 14) {
                RecordingMark(paused: paused)
                Text(MeetingPlayer.clock(meter.seconds)).font(.system(size: 44, weight: .bold, design: .rounded)).monospacedDigit()
                if online {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) { Image(systemName: "mic").frame(width: 18); LevelBars(level: meter.level).frame(height: 14) }
                        HStack(spacing: 8) { Image(systemName: "speaker.wave.2").frame(width: 18); LevelBars(level: meter.others).frame(height: 14) }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                } else { LevelBars(level: meter.level).frame(height: 34) }
                Spacer(minLength: 8)
                Button { recorder.mark() } label: { Label(L("Markeer"), systemImage: "bookmark") }
                    .help(L("Onthoudt dit moment, zodat je het terugvindt"))
                Button { paused ? recorder.resume() : recorder.pause() } label: {
                    Label(paused ? L("Ga verder") : L("Pauze"), systemImage: paused ? "play.fill" : "pause.fill")
                }
                Button { if let m = recorder.stop() { stopped(m.id) } } label: { Label(L("Stop"), systemImage: "stop.fill") }
                    .buttonStyle(MainButton()).tint(.red)
            }
            TextField(L("Titel van het gesprek"), text: $title).textFieldStyle(.roundedBorder)
                .onChange(of: title) { _, new in if new != recorder.meeting?.title { recorder.rename(new) } }
            HStack(spacing: 16) {
                Label(recorder.microphone, systemImage: "mic")
                if online { othersMenu }
                if let n = recorder.meeting?.marks.count, n > 0 { Label(L("\(n) gemarkeerd"), systemImage: "bookmark.fill") }
                if let n = recorder.meeting?.gaps.count, n > 0 { Label(L("\(n) keer onderbroken"), systemImage: "waveform.slash") }
            }
            .font(.caption).foregroundStyle(.secondary)
            if let warning = recorder.warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.amber)
            }
            trouble
            if online {
                Label(L("Met een koptelefoon hoort je microfoon de anderen niet; dan klopt beter wie wat zei."), systemImage: "headphones")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle(isOn: Binding(get: { recorder.meeting?.informed == true }, set: { recorder.setInformed($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Alle deelnemers weten dat ik opneem"))
                    Text(online ? L("Zij zien in Teams of Zoom niet dat je opneemt: zeg het zelf, ook tegen wie later binnenkomt. Bij sommige bedrijven mag het niet.")
                         : L("Vertel het voordat je begint. Bij sommige bedrijven mag opnemen niet.")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .onAppear { title = recorder.meeting?.title ?? "" }
    }
}

/// The sound that comes in, as a row of bars that fills up.
struct LevelBars: View {
    var level: Float
    private let count = 24
    var body: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(0..<count, id: \.self) { i in
                let on = Float(i) / Float(count) < level
                RoundedRectangle(cornerRadius: 2)
                    .fill(on ? (i > count * 9 / 10 ? Theme.pink : i > count * 7 / 10 ? Theme.amber : Theme.mint) : Color.white.opacity(0.10))
                    .frame(width: 5)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(L("Geluidsniveau"))
        .accessibilityValue("\(Int(level * 100))%")
    }
}

/// The sound as a drawing; a click or drag goes there.
struct WaveformView: View {
    var peaks: [Float]
    var progress: Double
    var marks: [Double] = []
    var seek: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                let n = max(peaks.count, 1), step = size.width / CGFloat(n)
                for (i, p) in peaks.enumerated() {
                    let h = max(2, CGFloat(p) * size.height)
                    let r = CGRect(x: CGFloat(i) * step, y: (size.height - h) / 2, width: max(step * 0.6, 1), height: h)
                    let played = Double(i) / Double(n) < progress
                    ctx.fill(Path(roundedRect: r, cornerRadius: 1), with: .color(played ? Theme.accent : .white.opacity(0.28)))
                }
                for m in marks {
                    let x = size.width * m
                    ctx.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(Theme.amber))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onEnded { v in seek(min(max(v.location.x / max(geo.size.width, 1), 0), 1)) })
        }
        .accessibilityHidden(true)
    }
}

/// The player at the top of a recording.
struct PlayerBar: View {
    @ObservedObject var player: MeetingPlayer
    let meeting: Meeting

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Button { player.skip(-15) } label: { Image(systemName: "gobackward.15").font(.title2) }.help(L("15 seconden terug"))
                Button { player.toggle() } label: { Image(systemName: player.playing ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 38)) }
                    .help(player.playing ? L("Pauze") : L("Speel af"))
                Button { player.skip(15) } label: { Image(systemName: "goforward.15").font(.title2) }.help(L("15 seconden vooruit"))
                Text(MeetingPlayer.clock(player.time)).monospacedDigit().frame(width: 60, alignment: .trailing)
                WaveformView(peaks: meeting.peaks ?? [], progress: player.duration > 0 ? player.time / player.duration : 0,
                             marks: meeting.duration > 0 ? meeting.marks.map { $0 / meeting.duration } : []) { player.seek($0 * player.duration) }
                    .frame(height: 44)
                Text(MeetingPlayer.clock(player.duration > 0 ? player.duration : meeting.duration)).monospacedDigit().frame(width: 60, alignment: .leading)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            if let why = player.problem { Text(L("Het geluid kan niet worden afgespeeld: \(why)")).font(.caption).foregroundStyle(Theme.pink) }
        }
    }
}
