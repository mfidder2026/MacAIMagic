import Foundation

/// What was said, in paragraphs with a speaker and a time. The user's corrections stay beside what the model heard.
struct MeetingTranscript: Codable, Equatable, Sendable {
    struct Speaker: Codable, Identifiable, Hashable, Sendable {
        /// "S1": what the segments, the report and the search refer to; it does not change with the name.
        var id: String
        var name: String? = nil
    }
    struct Segment: Codable, Identifiable, Hashable, Sendable {
        /// A number that stays with this paragraph: the report points to it.
        var id: Int
        var speaker: String
        var start: Double
        var end: Double
        var text: String
        /// What the model heard, once the user changed the text.
        var heard: String? = nil
    }

    /// Sound without words between these times: clearly something was heard, but not what.
    struct Unheard: Codable, Hashable, Sendable { var start: Double; var end: Double }
    /// The conversation from start to end, with what is missing in its place.
    enum Item: Identifiable, Equatable {
        case said(Segment), unheard(Unheard), missing(Meeting.Gap)
        var id: String {
            switch self {
            case .said(let s): return "\(s.id)"
            case .unheard(let u): return "u\(u.start)"
            case .missing(let g): return "g\(g.at)"
            }
        }
        var start: Double {
            switch self {
            case .said(let s): return s.start
            case .unheard(let u): return u.start
            case .missing(let g): return g.at
            }
        }
        /// What stands there instead of words.
        var note: String? {
            switch self {
            case .said: return nil
            case .unheard(let u): return L("Niet verstaan, \(MeetingPlayer.clock(u.start)) tot \(MeetingPlayer.clock(u.end))")
            case .missing(let g): return g.words
            }
        }
    }

    /// Every paragraph once and in its order; what is missing goes before the first paragraph that begins after it.
    func items(_ gaps: [Meeting.Gap] = []) -> [Item] {
        var notes: [Item] = ((unheard ?? []).map(Item.unheard) + gaps.map(Item.missing)).sorted { $0.start < $1.start }
        var out: [Item] = []
        for s in segments {
            while let n = notes.first, n.start < s.start { out.append(n); notes.removeFirst() }
            out.append(.said(s))
        }
        return out + notes
    }

    var language = "nl"
    var unheard: [Unheard]? = nil
    var speakers: [Speaker] = []
    var segments: [Segment] = []
    /// Goes up with every change: a report or picture made from an earlier one is out of date.
    var revision = 1

    // MARK: making it

    /// A pause that begins a new paragraph, and how long a paragraph runs before the next end of a sentence closes it.
    static let pause = 1.5
    static let long = 60.0

    /// The speaker of words for whom no voice was found.
    static let nobody = "S0"
    /// So far from everybody's turns a word belongs to nobody known.
    static let far = 3.0

    /// Who says a word: whoever talks at its middle, else the nearest.
    static func speaker(at x: Double, in turns: [SpeakerTurn]) -> String? {
        func away(_ t: SpeakerTurn) -> Double { max(t.start - x, x - t.end, 0) }
        return turns.min { away($0) < away($1) }?.speaker
    }

    static func endsSentence(_ word: String) -> Bool {
        guard let last = word.last(where: { !"\"'”’)»".contains($0) }) else { return false }
        return ".?!…".contains(last)
    }

    /// The user, on the microphone of an online conversation.
    static let me = "ME"

    /// One track in paragraphs. `who`: a name for whoever says a word. `others`: moments somebody on the other track begins;
    /// a paragraph ends at the first end of a sentence after one, so what is said between stands between.
    private static func paragraphs(_ words: [HeardWord], others: [Double] = [], who: (Double) -> String) -> [Segment] {
        var out: [Segment] = [], last: HeardWord?, next = 0
        for w in words where !w.text.trimmingCharacters(in: .whitespaces).isEmpty {
            let speaker = who((w.start + w.end) / 2), text = w.text.trimmingCharacters(in: .whitespaces)
            if let i = out.indices.last, let before = last, out[i].speaker == speaker, w.start - before.end <= pause,
               !(endsSentence(before.text) && (before.end - out[i].start >= long || next < others.count && others[next] <= w.start)) {
                out[i].text += " " + text
                out[i].end = max(w.end, out[i].end)
            } else {
                out.append(Segment(id: out.count + 1, speaker: speaker, start: w.start, end: max(w.end, w.start), text: text))
                while next < others.count, others[next] <= w.start { next += 1 }
            }
            last = w
        }
        return out
    }

    /// Whoever talks then; "" when nobody was found near. `alone`: there is one speaker, so nobody had to be told apart.
    private static func voice(_ turns: [SpeakerTurn], alone: Bool) -> (Double) -> String {
        { x in
            guard !turns.isEmpty else { return alone ? "1" : "" }
            guard turns.contains(where: { x > $0.start - far && x < $0.end + far }) else { return "" }
            return "v" + (speaker(at: x, in: turns) ?? "")
        }
    }

    /// Numbered in the order they first speak.
    private mutating func number(_ all: [Segment]) {
        var names = ["": Self.nobody, Self.me: Self.me], count = 0
        segments = all
        for i in all.indices {
            if names[all[i].speaker] == nil { count += 1; names[all[i].speaker] = "S\(count)" }
            let id = names[all[i].speaker]!
            segments[i].id = i + 1
            segments[i].speaker = id
            if !speakers.contains(where: { $0.id == id }) { speakers.append(Speaker(id: id)) }
        }
    }

    init(words: [HeardWord] = [], turns: [SpeakerTurn] = [], language: String = "nl", alone: Bool = true) {
        self.language = language
        number(Self.paragraphs(words, who: Self.voice(turns, alone: alone)))
    }

    /// Two tracks: `mine` of the microphone (without echo) and `theirs`. `near`: who talks at the microphone, when that is
    /// more than the user; `alone`: there is one other.
    init(mine: [HeardWord], near: [SpeakerTurn]? = nil, theirs: [HeardWord], turns: [SpeakerTurn], language: String, alone: Bool) {
        self.language = language
        let here: (Double) -> String = near.map { let v = Self.voice($0, alone: false); return { x in v(x).isEmpty ? "" : "n" + v(x) } } ?? { _ in Self.me }
        let there = Self.voice(turns, alone: alone)
        let a = Self.paragraphs(mine, others: Self.paragraphs(theirs, who: there).map(\.start), who: here)
        let b = Self.paragraphs(theirs, others: Self.paragraphs(mine, who: here).map(\.start), who: there)
        var all: [(own: Bool, Segment)] = []
        for (own, s) in (a.map { (true, $0) } + b.map { (false, $0) }).sorted(by: { $0.1.start < $1.1.start }) {
            // cut for a word that went to another place after all
            if let last = all.last, last.own == own, last.1.speaker == s.speaker, s.start - last.1.end <= Self.pause, last.1.end - last.1.start < Self.long {
                all[all.count - 1].1.text += " " + s.text
                all[all.count - 1].1.end = max(last.1.end, s.end)
            } else { all.append((own, s)) }
        }
        number(all.map(\.1))
    }

    // MARK: reading it

    func name(_ speaker: String) -> String {
        if let n = speakers.first(where: { $0.id == speaker })?.name, !n.isEmpty { return n }
        if speaker == Self.me { return L("Ik") }
        return speaker == Self.nobody ? L("Onbekende spreker") : L("Spreker \(speaker.dropFirst())")
    }

    subscript(_ id: Int) -> Segment? { segments.first { $0.id == id } }

    /// The paragraph that sounds at this moment: the last that has begun.
    func segment(at time: Double) -> Segment? { segments.last { $0.start <= time + 0.05 } }

    /// How long each speaker talks.
    var talking: [(speaker: Speaker, seconds: Double)] {
        speakers.map { s in (s, segments.filter { $0.speaker == s.id }.reduce(0) { $0 + $1.end - $1.start }) }
    }

    var plain: String { segments.map { "\(name($0.speaker)): \($0.text)" }.joined(separator: "\n\n") }

    // MARK: correcting it

    mutating func rename(_ speaker: String, to name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let i = speakers.firstIndex(where: { $0.id == speaker }), speakers[i].name ?? "" != n else { return }
        speakers[i].name = n.isEmpty ? nil : n
        revision += 1
    }

    /// Everything of `one` was said by `other` after all.
    mutating func merge(_ one: String, into other: String) {
        guard one != other, speakers.contains(where: { $0.id == other }), speakers.contains(where: { $0.id == one }) else { return }
        for i in segments.indices where segments[i].speaker == one { segments[i].speaker = other }
        speakers.removeAll { $0.id == one }
        revision += 1
    }

    mutating func assign(_ segment: Int, to speaker: String) {
        guard let i = segments.firstIndex(where: { $0.id == segment }), segments[i].speaker != speaker,
              speakers.contains(where: { $0.id == speaker }) else { return }
        segments[i].speaker = speaker
        revision += 1
    }

    /// A speaker the model did not tell apart.
    mutating func newSpeaker() -> String {
        let n = (speakers.compactMap { Int($0.id.dropFirst()) }.max() ?? 0) + 1
        speakers.append(Speaker(id: "S\(n)"))
        return "S\(n)"
    }

    mutating func correct(_ segment: Int, _ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let i = segments.firstIndex(where: { $0.id == segment }), segments[i].text != t else { return }
        let first = segments[i].heard ?? segments[i].text
        segments[i].text = t
        segments[i].heard = first == t ? nil : first
        revision += 1
    }

    mutating func restore(_ segment: Int) {
        guard let heard = segments.first(where: { $0.id == segment })?.heard else { return }
        correct(segment, heard)
    }

    /// Whole words, whatever their capitals: "Jansen" does not touch "Jansens".
    static func pattern(_ find: String) -> NSRegularExpression? {
        let f = find.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !f.isEmpty else { return nil }
        return try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: f) + "(?![\\p{L}\\p{N}])", options: .caseInsensitive)
    }

    func count(_ find: String) -> Int {
        guard let p = Self.pattern(find) else { return 0 }
        return segments.reduce(0) { $0 + p.numberOfMatches(in: $1.text, range: NSRange($1.text.startIndex..., in: $1.text)) }
    }

    @discardableResult
    mutating func replace(_ find: String, with new: String) -> Int {
        guard let p = Self.pattern(find) else { return 0 }
        let n = count(find), before = revision
        for s in segments {
            correct(s.id, p.stringByReplacingMatches(in: s.text, range: NSRange(s.text.startIndex..., in: s.text),
                                                     withTemplate: NSRegularExpression.escapedTemplate(for: new)))
        }
        if revision > before { revision = before + 1 }
        return n
    }
}
