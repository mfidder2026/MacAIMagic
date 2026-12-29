import Foundation
import AVFoundation

/// One recorded conversation of the page Opnames. Never a `Conversation`: Telegram, the phone and the shared
/// chat reach those, and a recording must not be there.
struct Meeting: Codable, Identifiable, Hashable, Sendable {
    /// Sound that is missing: the Mac slept, or the microphone was gone.
    struct Gap: Codable, Hashable, Sendable {
        /// Where in the recording, in seconds, and how long nothing was heard.
        var at: Double
        var seconds: Double
        /// Of an online recording: the sound of the others was gone, not the microphone.
        var others: Bool? = nil

        var words: String {
            others == true ? L("Op \(MeetingPlayer.clock(at)) ontbreekt \(MeetingPlayer.clock(seconds)) van de anderen: hun geluid kwam niet binnen.")
                : L("Op \(MeetingPlayer.clock(at)) ontbreekt \(MeetingPlayer.clock(seconds)): de Mac sliep of de microfoon was weg.")
        }
    }
    enum Stage: String, Codable, Sendable { case recording, recorded, transcribed, reported }

    var id = UUID()
    var title: String
    var date = Date()
    var duration: Double = 0
    var stage: Stage = .recorded
    /// Moments the user marked while recording, in seconds.
    var marks: [Double] = []
    var gaps: [Gap] = []
    var microphone: String? = nil
    /// The sound came from a file, not from the microphone.
    var imported: Bool? = nil
    /// An online conversation: the sound of the others is a second track (others.caf). `app`: whose sound; nil: every app's.
    var online: Bool? = nil
    var app: String? = nil
    /// More people sit at the microphone: they are told apart too, and nobody is "Ik".
    var crowd: Bool? = nil
    /// The user said that everybody knows of the recording.
    var informed: Bool? = nil
    /// The loudness over the whole recording (0…1), for the drawing of the sound.
    var peaks: [Float]? = nil
    /// What is spoken, and by how many people, when the user said so. (Online: how many others.)
    var language: String? = nil
    var people: Int? = nil
    /// Names and terms the report may need, as the user typed them.
    var terms: String? = nil
    /// What sort of conversation it was, when the user chose; else the model says.
    var kind: MeetingReport.Kind? = nil
    /// The sound was deleted after the time the user chose; the text is still there.
    var soundGone: Date? = nil
    /// Why the last step did not work.
    var problem: String? = nil
}

extension Paths {
    /// The recordings, a folder each (Opnames).
    static var meetings: URL { appSupport.appendingPathComponent("Meetings", isDirectory: true) }
    /// The index for searching them; it can be made again from the folders.
    static var meetingsIndex: URL { appSupport.appendingPathComponent("meetings.search.sqlite") }

    /// Whether this lies in the recordings, which no tool of the model may read or write.
    static func isMeeting(_ url: URL) -> Bool {
        // in the test version the installed app's data is as closed as the recordings
        if TestBuild.isActive, TestBuild.isInstalledData(url.path) { return true }
        let own = CommandSandbox.real(appSupport.path).lowercased(), path = CommandSandbox.real(url.path).lowercased()
        return path == own + "/meetings" || path.hasPrefix(own + "/meetings/") || path.hasPrefix(own + "/meetings.search.sqlite")
    }
}

/// The recordings on disk: a folder each, with meeting.json and the sound. The files are the truth. Only the user can
/// open them (0700 and 0600), and Time Machine leaves them out unless the user wants them in.
@MainActor
final class MeetingStore: ObservableObject {
    @Published private(set) var meetings: [Meeting] = []
    let root: URL
    let index: URL
    /// Finds words in texts and reports; an index of its own, apart from the chats.
    let search: ConversationSearch
    /// The recording being made now; its folder is not a leftover of a crash.
    var live: Meeting.ID?

    init(root: URL? = nil) {
        if let root {
            self.root = root
        } else if AppLog.underTests {
            // the tests never see the user's recordings
            self.root = FileManager.default.temporaryDirectory.appendingPathComponent("macaimagic-test-meetings-\(UUID().uuidString)/Meetings", isDirectory: true)
        } else {
            self.root = Paths.meetings
        }
        index = self.root.deletingLastPathComponent().appendingPathComponent("meetings.search.sqlite")
        search = ConversationSearch(file: index)
        load()
        if FileManager.default.fileExists(atPath: self.root.path) { applyBackup() }
    }

    // MARK: files

    func folder(_ id: Meeting.ID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    func file(_ id: Meeting.ID, _ name: String) -> URL { folder(id).appendingPathComponent(name) }

    static let recordingName = "recording.caf", othersName = "others.caf"

    /// The sound of the others in an online conversation, when there is any.
    func others(_ id: Meeting.ID) -> URL? {
        [Self.othersName, "others.m4a"].map { file(id, $0) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The sound: the recording as it was made, or what was kept or brought in (audio.m4a, audio.mp3 …).
    func audio(_ id: Meeting.ID) -> URL? {
        let own = file(id, Self.recordingName)
        if FileManager.default.fileExists(atPath: own.path) { return own }
        return (try? FileManager.default.contentsOfDirectory(at: folder(id), includingPropertiesForKeys: nil))?
            .first { $0.deletingPathExtension().lastPathComponent == "audio" }
    }

    /// Writes a file that only the user can open, whole or not at all.
    nonisolated static func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    nonisolated static func makeFolder(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    nonisolated static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .prettyPrinted]
        return e
    }()
    nonisolated static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private func load() {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        meetings = folders.compactMap { dir -> Meeting? in
            guard let id = UUID(uuidString: dir.lastPathComponent) else { return nil }
            let file = dir.appendingPathComponent("meeting.json")
            if let data = try? Data(contentsOf: file), var m = try? Self.decoder.decode(Meeting.self, from: data) {
                m.id = id
                return m
            }
            // the sound is there and its page cannot be read: the sound is what counts, and the page is kept aside
            guard audio(id) != nil else { return nil }
            try? FileManager.default.moveItem(at: file, to: dir.appendingPathComponent("meeting.bad.json"))
            let made = (try? dir.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? Date()
            return Meeting(id: id, title: Self.title(made), date: made, stage: .recording)
        }.sorted { $0.date > $1.date }
    }

    static func title(_ date: Date) -> String {
        L("Gesprek van \(date.formatted(Date.FormatStyle(date: .long, time: .shortened, locale: Voice.locale)))")
    }

    // MARK: the text

    static let wordsName = "words.json", transcriptName = "transcript.json", notesName = "notes.json", reportName = "report.json"

    func read<T: Decodable>(_ type: T.Type, _ id: Meeting.ID, _ name: String) -> T? {
        (try? Data(contentsOf: file(id, name))).flatMap { try? Self.decoder.decode(type, from: $0) }
    }

    /// Not when the meeting was deleted meanwhile: its folder would come back.
    func write<T: Encodable>(_ value: T, _ id: Meeting.ID, _ name: String) throws {
        guard self[id] != nil else { throw CancellationError() }
        try Self.write(Self.encoder.encode(value), to: file(id, name))
    }

    func transcript(_ id: Meeting.ID) -> MeetingTranscript? { read(MeetingTranscript.self, id, Self.transcriptName) }

    func report(_ id: Meeting.ID) -> MeetingReport? { read(MeetingReport.self, id, Self.reportName) }

    /// The recording becomes a small file (about 29 MB an hour, a twelfth) and the large one goes, once the small one is
    /// whole. Only after the text is made: that hears the original.
    func keepSmall(_ id: Meeting.ID) async {
        for (large, small) in [(Self.recordingName, "audio"), (Self.othersName, "others")] {
            let from = file(id, large), part = file(id, small + ".part.m4a"), to = file(id, small + ".m4a")
            guard self[id] != nil, id != live else { return }
            guard FileManager.default.fileExists(atPath: from.path) else { continue }
            let done = await Task.detached { () -> String? in
                do {
                    try MeetingAudio.compress(from, to: part)
                    try? FileManager.default.removeItem(at: to)
                    try FileManager.default.moveItem(at: part, to: to)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: to.path)
                    try FileManager.default.removeItem(at: from)
                    return nil
                } catch {
                    try? FileManager.default.removeItem(at: part)
                    return error.localizedDescription
                }
            }.value
            if let done { AppLog.error("gesprekken", "\(id): the small sound file was not made, the recording stays: \(done)") }
            else { objectWillChange.send() }
        }
    }

    // MARK: changes

    subscript(_ id: Meeting.ID) -> Meeting? { meetings.first { $0.id == id } }

    /// Saves it on disk first; what cannot be saved is not shown as if it were.
    func save(_ m: Meeting) throws {
        if !FileManager.default.fileExists(atPath: root.path) {
            try Self.makeFolder(root)
            applyBackup()
        }
        try Self.makeFolder(folder(m.id))
        try Self.write(Self.encoder.encode(m), to: file(m.id, "meeting.json"))
        if let i = meetings.firstIndex(where: { $0.id == m.id }) { meetings[i] = m } else { meetings.append(m) }
        meetings.sort { $0.date > $1.date }
    }

    func update(_ id: Meeting.ID, _ change: (inout Meeting) -> Void) {
        guard var m = self[id] else { return }
        change(&m)
        do { try save(m) } catch { AppLog.error("gesprekken", "saving \(id) failed: \(error.localizedDescription)") }
    }

    func rename(_ id: Meeting.ID, to title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t != self[id]?.title else { return }
        update(id) { $0.title = t }
    }

    /// Everything of it goes: sound, text, report, picture and its place in the index.
    func delete(_ id: Meeting.ID) throws {
        guard id != live else { return }
        if FileManager.default.fileExists(atPath: folder(id).path) { try FileManager.default.removeItem(at: folder(id)) }
        meetings.removeAll { $0.id == id }
        Task { await search.remove(id) }
        AppLog.info("gesprekken", "\(id) deleted")
    }

    /// Titles that hold every word typed.
    static func matching(_ typed: String, in all: [Meeting]) -> [Meeting] {
        let fold: (String) -> String = { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        let words = fold(typed).split(whereSeparator: \.isWhitespace)
        return words.isEmpty ? all : all.filter { m in let t = fold(m.title); return words.allSatisfy { t.contains($0) } }
    }

    // MARK: recovery

    /// Recordings that were never closed: the app or the Mac stopped in the middle.
    var interrupted: [Meeting] { meetings.filter { $0.stage == .recording && $0.id != live } }

    /// What was recorded up to the stop becomes a normal recording.
    func recover(_ id: Meeting.ID) async {
        guard let url = audio(id), id != live else { return }
        let second = others(id)
        let found = await Task.detached { () -> (Double, [Float]) in
            MeetingAudio.close(url)
            var seconds = MeetingAudio.duration(url) ?? 0, peaks = MeetingAudio.peaks(url)
            if let second {
                MeetingAudio.close(second)
                if MeetingAudio.silent(second) { try? FileManager.default.removeItem(at: second) } else {
                    seconds = max(seconds, MeetingAudio.duration(second) ?? 0)
                    peaks = MeetingAudio.both(peaks, MeetingAudio.peaks(second))
                }
            }
            return (seconds, peaks)
        }.value
        update(id) {
            $0.stage = .recorded
            $0.duration = found.0
            $0.peaks = found.1
        }
        AppLog.info("gesprekken", "\(id) recovered, \(Int(found.0)) s")
    }

    // MARK: bringing a file in

    static let importable: Set<String> = ["m4a", "mp3", "wav", "aiff", "aif", "caf", "flac", "aac"]

    struct ImportError: LocalizedError { let errorDescription: String? }

    @discardableResult
    func bringIn(_ source: URL) async throws -> Meeting {
        let kind = source.pathExtension.lowercased()
        guard Self.importable.contains(kind) else { throw ImportError(errorDescription: L("Dit soort bestand kan niet: kies m4a, mp3 of wav.")) }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let made = (try? source.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? Date()
        var m = Meeting(title: source.deletingPathExtension().lastPathComponent, date: made, imported: true)
        let target = file(m.id, "audio." + kind), dir = folder(m.id), top = root
        do {
            let found = try await Task.detached { () throws -> (Double, [Float]) in
                try Self.makeFolder(top)
                try Self.makeFolder(dir)
                try FileManager.default.copyItem(at: source, to: target)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
                guard let seconds = MeetingAudio.duration(target), seconds > 0 else {
                    throw ImportError(errorDescription: L("Dit bestand heeft geen geluid dat de Mac kan lezen."))
                }
                return (seconds, MeetingAudio.peaks(target))
            }.value
            m.duration = found.0
            m.peaks = found.1
            try save(m)
            applyBackup()
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
        AppLog.info("gesprekken", "\(m.id) brought in, \(Int(m.duration)) s")
        return m
    }

    // MARK: Time Machine

    /// Time Machine may write to a disk on the network: the recordings stay out of it unless the user wants them in.
    func applyBackup() {
        for url in [root, index] where FileManager.default.fileExists(atPath: url.path) {
            var u = url, v = URLResourceValues()
            v.isExcludedFromBackup = !Settings.shared.meetingsInBackup
            try? u.setResourceValues(v)
        }
    }
}
