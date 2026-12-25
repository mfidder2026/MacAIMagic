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

/// The Gesprekkenbibliotheek: record a conversation, and find it back.
struct MeetingsView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: MeetingStore
    @EnvironmentObject var recorder: MeetingRecorder
    @ObservedObject private var settings = Settings.shared
    @State private var open: Meeting.ID?
    @State private var typed = ""
    @State private var deleting: Meeting?
    @State private var bringingIn = false
    @State private var problem: String?
    @State private var showSettings = false
    @State private var unencrypted = false

    var body: some View {
        Group {
            if let id = open, let m = store[id] {
                MeetingPage(meeting: m, back: { open = nil }, delete: { deleting = m })
            } else {
                library
            }
        }
        .navigationTitle(L("Gesprekkenbibliotheek"))
        .confirmationDialog(L("Deze opname verwijderen?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { m in
            Button(L("Verwijderen"), role: .destructive) {
                do {
                    try store.delete(m.id)
                    if open == m.id { open = nil }
                } catch { problem = error.localizedDescription }
                deleting = nil
            }
            Button(L("Annuleer"), role: .cancel) { deleting = nil }
        } message: { m in
            Text(L("'\(m.title)' verdwijnt helemaal: het geluid, de tekst en het verslag. Dit kun je niet ongedaan maken."))
        }
        .task {
            guard !settings.meetingsFileVaultSeen else { return }
            unencrypted = await Self.withoutFileVault()
        }
    }

    private var library: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if let why = problem ?? recorder.problem {
                    note(why, icon: "exclamationmark.triangle.fill", color: Theme.pink) { problem = nil; recorder.problem = nil }
                }
                if unencrypted {
                    note(L("FileVault staat uit op deze Mac. Wie de schijf in handen krijgt, kan je opnames dan lezen. Zet het aan in Systeeminstellingen → Privacy en beveiliging."),
                         icon: "lock.open.fill", color: Theme.amber) { unencrypted = false; settings.meetingsFileVaultSeen = true }
                }
                if recorder.isActive { RecordingCard(recorder: recorder, meter: recorder.meter) { stopped in open = stopped } }
                ForEach(store.interrupted) { m in interrupted(m) }
                list
            }
            .padding(28)
            .frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .dropDestination(for: URL.self) { urls, _ in bringIn(urls); return !urls.isEmpty }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "waveform.badge.mic").font(.system(size: 26, weight: .bold)).foregroundStyle(Theme.brand)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Gesprekkenbibliotheek")).font(.system(size: 30, weight: .bold, design: .rounded))
                Text(L("Neem een gesprek op en vind het terug. Alles blijft op deze Mac.")).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            HelpButton(topic: "meetings")
            Button { showSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                .buttonStyle(.borderless).help(L("Instellingen van de Gesprekkenbibliotheek"))
                .popover(isPresented: $showSettings) { MeetingSettings().environmentObject(store) }
            Button { choose() } label: { Label(L("Importeer…"), systemImage: "square.and.arrow.down") }
                .disabled(bringingIn).help(L("Een opname uit een bestand: m4a, mp3 of wav"))
            Button { Task { await recorder.start() } } label: { Label(L("Nieuwe opname"), systemImage: "record.circle") }
                .buttonStyle(.borderedProminent).tint(.red)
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
            Button(L("Herstel")) { Task { await store.recover(m.id) } }.buttonStyle(.borderedProminent).tint(Theme.amber)
        }
        .padding(14)
        .background(Theme.amber.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
    }

    private var list: some View {
        let done = store.meetings.filter { $0.stage != .recording }
        let shown = MeetingStore.matching(typed, in: done)
        return GlassCard(title: L("Opnames"), icon: "list.bullet", glow: Theme.violet) {
            if done.isEmpty {
                Text(L("Nog geen opnames. Druk op Nieuwe opname, of sleep een geluidsbestand hierheen.")).foregroundStyle(.secondary)
            } else {
                TextField(L("Zoek op titel…"), text: $typed).textFieldStyle(.roundedBorder).frame(maxWidth: 320)
                if shown.isEmpty { Text(L("Niets gevonden. Probeer een ander woord.")).foregroundStyle(.secondary) }
                LazyVStack(spacing: 2) { ForEach(shown) { m in row(m) } }
            }
            if bringingIn { HStack { ProgressView().controlSize(.small); Text(L("Het bestand wordt overgenomen…")).foregroundStyle(.secondary) } }
        }
    }

    private func row(_ m: Meeting) -> some View {
        Button { open = m.id } label: {
            HStack(spacing: 12) {
                Image(systemName: m.imported == true ? "square.and.arrow.down" : "waveform").foregroundStyle(Theme.accent).frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.title).lineLimit(1)
                    Text(m.date.formatted(date: .long, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text(MeetingLook.state(m)).font(.caption).foregroundStyle(.secondary)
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
    @EnvironmentObject var store: MeetingStore
    @ObservedObject private var settings = Settings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DetailToggle(L("Opnames in de reservekopie van Time Machine"),
                         detail: L("Uit: er is geen kopie van je opnames als de schijf stukgaat. Aan: Time Machine kan ze ook op een schijf in het netwerk zetten."),
                         isOn: Binding(get: { settings.meetingsInBackup }, set: { settings.meetingsInBackup = $0; store.applyBackup() }))
        }
        .padding(18)
        .frame(width: 380)
    }
}

/// The recording being made: the time, the sound coming in, and the buttons.
struct RecordingCard: View {
    @ObservedObject var recorder: MeetingRecorder
    @ObservedObject var meter: MeetingMeter
    var stopped: (Meeting.ID) -> Void
    @State private var title = ""

    private var paused: Bool { recorder.state == .paused }

    var body: some View {
        GlassCard(glow: paused ? Theme.amber : .red) {
            HStack(spacing: 14) {
                RecordingMark(paused: paused)
                Text(MeetingPlayer.clock(meter.seconds)).font(.system(size: 44, weight: .bold, design: .rounded)).monospacedDigit()
                LevelBars(level: meter.level).frame(height: 34)
                Spacer(minLength: 8)
                Button { recorder.mark() } label: { Label(L("Markeer"), systemImage: "bookmark") }
                    .help(L("Onthoudt dit moment, zodat je het terugvindt"))
                Button { paused ? recorder.resume() : recorder.pause() } label: {
                    Label(paused ? L("Ga verder") : L("Pauze"), systemImage: paused ? "play.fill" : "pause.fill")
                }
                Button { if let m = recorder.stop() { stopped(m.id) } } label: { Label(L("Stop"), systemImage: "stop.fill") }
                    .buttonStyle(.borderedProminent).tint(.red)
            }
            TextField(L("Titel van het gesprek"), text: $title).textFieldStyle(.roundedBorder)
                .onChange(of: title) { _, new in if new != recorder.meeting?.title { recorder.rename(new) } }
            HStack(spacing: 16) {
                Label(recorder.microphone, systemImage: "mic")
                if let n = recorder.meeting?.marks.count, n > 0 { Label(L("\(n) gemarkeerd"), systemImage: "bookmark.fill") }
                if let n = recorder.meeting?.gaps.count, n > 0 { Label(L("\(n) keer onderbroken"), systemImage: "waveform.slash") }
            }
            .font(.caption).foregroundStyle(.secondary)
            if let warning = recorder.warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.amber)
            }
            Toggle(isOn: Binding(get: { recorder.meeting?.informed == true }, set: { recorder.setInformed($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Alle deelnemers weten dat ik opneem"))
                    Text(L("Vertel het voordat je begint. Bij sommige bedrijven mag opnemen niet.")).font(.caption).foregroundStyle(.secondary)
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
        VStack(spacing: 10) {
            WaveformView(peaks: meeting.peaks ?? [], progress: player.duration > 0 ? player.time / player.duration : 0,
                         marks: meeting.duration > 0 ? meeting.marks.map { $0 / meeting.duration } : []) { player.seek($0 * player.duration) }
                .frame(height: 54)
            HStack(spacing: 16) {
                Text(MeetingPlayer.clock(player.time)).monospacedDigit().frame(width: 64, alignment: .leading)
                Spacer()
                Button { player.skip(-15) } label: { Image(systemName: "gobackward.15").font(.title2) }.help(L("15 seconden terug"))
                Button { player.toggle() } label: { Image(systemName: player.playing ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 38)) }
                    .help(player.playing ? L("Pauze") : L("Speel af"))
                Button { player.skip(15) } label: { Image(systemName: "goforward.15").font(.title2) }.help(L("15 seconden vooruit"))
                Spacer()
                Text(MeetingPlayer.clock(player.duration > 0 ? player.duration : meeting.duration)).monospacedDigit().frame(width: 64, alignment: .trailing)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            if let why = player.problem { Text(L("Het geluid kan niet worden afgespeeld: \(why)")).font(.caption).foregroundStyle(Theme.pink) }
        }
    }
}

/// One recording.
struct MeetingPage: View {
    let meeting: Meeting
    var back: () -> Void
    var delete: () -> Void
    @EnvironmentObject var store: MeetingStore
    @StateObject private var player = MeetingPlayer()
    @State private var title = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Button(action: back) { Label(L("Alle opnames"), systemImage: "chevron.left") }.buttonStyle(.borderless)
                    Spacer()
                    Button(role: .destructive, action: delete) { Label(L("Verwijderen"), systemImage: "trash") }
                }
                VStack(alignment: .leading, spacing: 4) {
                    TextField(L("Titel"), text: $title).textFieldStyle(.plain).font(.system(size: 28, weight: .bold, design: .rounded))
                        .onSubmit { store.rename(meeting.id, to: title) }
                    Text(facts).foregroundStyle(.secondary)
                }
                GlassCard(title: L("Geluid"), icon: "waveform") {
                    PlayerBar(player: player, meeting: meeting)
                    ForEach(meeting.marks, id: \.self) { m in
                        Button { player.play(from: m) } label: { Label(L("Gemarkeerd op \(MeetingPlayer.clock(m))"), systemImage: "bookmark.fill") }.buttonStyle(.link)
                    }
                    ForEach(meeting.gaps, id: \.self) { g in
                        Label(L("Op \(MeetingPlayer.clock(g.at)) ontbreekt \(MeetingPlayer.clock(g.seconds)): de Mac sliep of de microfoon was weg."), systemImage: "waveform.slash")
                            .font(.caption).foregroundStyle(Theme.amber)
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .onAppear { title = meeting.title; player.open(store.audio(meeting.id)) }
        .onDisappear { store.rename(meeting.id, to: title); player.close() }
    }

    private var facts: String {
        var o = [meeting.date.formatted(date: .complete, time: .shortened), MeetingPlayer.clock(meeting.duration)]
        if let mic = meeting.microphone { o.append(mic) }
        if meeting.informed == true { o.append(L("deelnemers geïnformeerd")) }
        return o.joined(separator: " · ")
    }
}
