import Foundation

/// What a conversation came to: written by the model, checked by the app, corrected by the user. Every point names the
/// paragraphs it comes from; one without a source the app could find says so.
struct MeetingReport: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case meeting, client, interview, talk
        var name: String {
            switch self {
            case .meeting: return L("Vergadering")
            case .client: return L("Klantgesprek")
            case .interview: return L("Interview")
            case .talk: return L("Vrij gesprek")
            }
        }
    }
    struct Point: Codable, Identifiable, Hashable, Sendable {
        var id = UUID()
        /// One to four words that stand in bold before the text.
        var lead = ""
        var text: String
        /// The numbers of the paragraphs in the transcript.
        var sources: [Int] = []
        /// The user wrote or changed it: it stays when the report is made again.
        var edited = false
        /// Neither the transcript nor the user vouches for it.
        var isUnfounded: Bool { sources.isEmpty && !edited }
    }
    struct Chapter: Codable, Identifiable, Hashable, Sendable {
        var id = UUID()
        var title: String
        var start: Double = 0
        var points: [Point] = []
        var edited = false
        /// The picture's icon, by the model from a fixed list.
        var icon: MeetingIcon? = nil
    }
    /// A number that matters, for the picture: "€ 40.000", "budget voor de stellingen".
    struct Fact: Codable, Hashable, Sendable {
        var value: String
        var label: String
        var sources: [Int]
    }
    /// Something said, word for word.
    struct Quote: Codable, Hashable, Sendable {
        var text: String
        /// The paragraph it stands in.
        var source: Int
    }
    struct Action: Codable, Identifiable, Hashable, Sendable {
        var id = UUID()
        var text: String
        /// Who does it: "S1" when that is one of the speakers, so a new name shows here too, else the name as it was said.
        var owner: String? = nil
        /// When, in the words that were said, and the day that is.
        var due: String? = nil
        var day: Date? = nil
        var done = false
        var sources: [Int] = []
        var edited = false
        var isUnfounded: Bool { sources.isEmpty && !edited }
    }

    var title = ""
    var kind = Kind.meeting
    /// What came out of it, in one sentence.
    var outcome = ""
    var intro = ""
    var chapters: [Chapter] = []
    var decisions: [Point] = []
    var actions: [Action] = []
    var openQuestions: [Point] = []
    var facts: [Fact] = []
    var quote: Quote? = nil
    /// Which of title, outcome and intro the user wrote.
    var editedTexts: Set<String> = []
    /// What the user threw away, as its place and its sources ("decision 2,3"): it does not come back.
    var removed: Set<String> = []
    private static func key(_ place: String, _ sources: [Int]) -> String { place + " " + Set(sources).sorted().map(String.init).joined(separator: ",") }
    /// The text this was made from. Another number there now: the text changed since.
    var transcript = 0
    /// Goes up with every change; the picture remembers which one it was drawn from.
    var revision = 1

    init() {}

    var isEmpty: Bool { chapters.isEmpty && decisions.isEmpty && actions.isEmpty && intro.isEmpty && outcome.isEmpty }

    func owner(_ a: Action, in t: MeetingTranscript?) -> String? {
        guard let o = a.owner, !o.isEmpty else { return nil }
        return t?.speakers.contains { $0.id == o } == true ? t?.name(o) : o
    }

    /// The actions per person, in the order they first appear; what nobody took on comes last.
    func actionsPerPerson(_ t: MeetingTranscript?) -> [(name: String?, actions: [Action])] {
        var out: [(name: String?, actions: [Action])] = []
        for a in actions {
            let name = owner(a, in: t)
            if let i = out.firstIndex(where: { $0.name == name }) { out[i].actions.append(a) } else { out.append((name, [a])) }
        }
        return out.filter { $0.name != nil } + out.filter { $0.name == nil }
    }

    // MARK: from the model's answer

    struct Unreadable: LocalizedError { let errorDescription: String? }

    /// The first JSON object in a text: without the fence or the words around it, and closed when it was cut off.
    static func object(in text: String) -> [String: Any]? {
        guard let from = text.firstIndex(of: "{") else { return nil }
        let body = Array(text[from...])
        var open: [Character] = [], inText = false, escaped = false, end: Int?
        /// Where the object can be closed after the last whole value.
        var safe: (at: Int, open: [Character])?
        for (i, c) in body.enumerated() {
            if inText {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inText = false }
                continue
            }
            switch c {
            case "\"": inText = true
            case "{", "[": open.append(c == "{" ? "}" : "]")
            case "}", "]":
                guard open.last == c else { return nil }
                open.removeLast()
                if open.isEmpty { end = i }
                safe = (i + 1, open)
            default: break
            }
            if end != nil { break }
        }
        func read(_ s: String) -> [String: Any]? {
            // a comma before a closing bracket is a common slip
            let tidy = s.replacingOccurrences(of: ",(\\s*[}\\]])", with: "$1", options: .regularExpression)
            return (try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any])
                ?? (try? JSONSerialization.jsonObject(with: Data(tidy.utf8)) as? [String: Any])
        }
        if let end { return read(String(body[...end])) }
        guard let safe else { return nil }
        return read(String(body[..<safe.at]) + String(safe.open.reversed()))
    }

    private static func text(_ v: Any?, _ most: Int = 1_200) -> String {
        guard let s = v as? String else { return "" }
        let t = s.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        // "null", "onbekend" and a dash mean that nothing was said
        return ["null", "none", "-", "n/a", "onbekend", "unknown", "unbekannt", "inconnu"].contains(t.lowercased()) ? "" : String(t.prefix(most))
    }

    /// Numbers however the model writes them: 12, "12", "[12]", "12, 14". Only those of paragraphs that exist.
    static func sources(_ v: Any?, _ known: Set<Int>) -> [Int] {
        var found: [Int] = []
        for x in (v as? [Any]) ?? (v.map { [$0] } ?? []) {
            if let s = x as? String { found += s.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap(Int.init) }
            else if let n = x as? NSNumber { found.append(n.intValue) }
        }
        var seen = Set<Int>()
        return found.filter { known.contains($0) && seen.insert($0).inserted }.sorted()
    }

    /// Reads what the model wrote and keeps only what the conversation bears out: sources that exist, an owner who takes
    /// part or is named, a day that was said.
    init(json: [String: Any], transcript t: MeetingTranscript, recorded: Date, kind chosen: Kind? = nil) throws {
        let known = Set(t.segments.map(\.id))
        func list(_ k: String) -> [Any] { json[k] as? [Any] ?? [] }
        func point(_ v: Any) -> Point? {
            if let s = v as? String { let x = Self.text(s); return x.isEmpty ? nil : Point(text: x) }
            guard let d = v as? [String: Any] else { return nil }
            let body = Self.text(d["text"]), lead = Self.text(d["lead"], 60)
            guard !(body + lead).isEmpty else { return nil }
            // "Budget: het budget is …" beside the lead "Budget" says it twice
            var rest = body.isEmpty ? lead : body
            if !lead.isEmpty, !body.isEmpty, rest.lowercased().hasPrefix(lead.lowercased() + ":") {
                rest = rest.dropFirst(lead.count + 1).trimmingCharacters(in: .whitespaces)
            }
            return Point(lead: body.isEmpty ? "" : lead.trimmingCharacters(in: CharacterSet(charactersIn: ": .")), text: rest, sources: Self.sources(d["sources"], known))
        }
        title = Self.text(json["title"], 120)
        kind = chosen ?? Kind(rawValue: Self.text(json["kind"]).lowercased()) ?? .meeting
        outcome = Self.text(json["outcome"], 400)
        intro = Self.text(json["intro"], 3_000)
        chapters = list("chapters").compactMap { v in
            guard let d = v as? [String: Any] else { return nil }
            let points = (d["points"] as? [Any] ?? []).compactMap(point), name = Self.text(d["title"], 120)
            guard !points.isEmpty else { return nil }
            // where it starts is where its first source is: the model does not tell the time
            let first = points.flatMap(\.sources).min().flatMap { t[$0]?.start } ?? 0
            return Chapter(title: name.isEmpty ? L("Zonder titel") : name, start: first, points: points, icon: MeetingIcon(rawValue: Self.text(d["icon"]).lowercased()))
        }
        // in the order of the conversation
        chapters = chapters.enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
        decisions = list("decisions").compactMap(point)
        openQuestions = (list("openQuestions") + list("open_questions")).compactMap(point)
        actions = list("actions").compactMap { v in
            guard let p = point(v) else { return nil }
            let d = v as? [String: Any] ?? [:]
            // an action is a line in a list, and its day comes right after it: no full stop
            var a = Action(text: p.text.hasSuffix(".") && !p.text.hasSuffix("..") ? String(p.text.dropLast()) : p.text, sources: p.sources)
            a.owner = Self.owner(Self.text(d["owner"], 80), a.sources, t)
            a.due = Self.due(Self.text(d["due"], 80), a.sources, t)
            a.day = a.due.flatMap { MeetingDates.day($0, from: recorded) }
            return a
        }
        facts = list("facts").compactMap { v in
            guard let d = v as? [String: Any] else { return nil }
            let value = Self.text((d["value"] as? NSNumber)?.stringValue ?? d["value"], 24), label = Self.text(d["label"], 80), src = Self.sources(d["sources"], known)
            return !label.isEmpty && Self.said(value, src, t) ? Fact(value: value, label: label, sources: src) : nil
        }
        quote = Self.quote(Self.text(json["quote"], 240), t)
        transcript = t.revision
        if isEmpty { throw Unreadable(errorDescription: L("Het model gaf geen bruikbaar verslag. Probeer het nog eens, of kies een groter model.")) }
    }

    private static func fold(_ s: String) -> String {
        " " + s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ") + " "
    }

    /// A speaker, or a name that was said somewhere in the conversation. Anything else the model made up.
    static func owner(_ said: String, _ sources: [Int], _ t: MeetingTranscript) -> String? {
        let name = fold(said)
        guard name.count > 2 else { return nil }
        if let s = t.speakers.first(where: { fold(t.name($0.id)) == name || fold($0.id) == name }) { return s.id }
        return t.segments.contains { fold($0.text).contains(name) } ? said : nil
    }

    /// The words must stand in the paragraphs the action comes from, or right beside them.
    static func due(_ said: String, _ sources: [Int], _ t: MeetingTranscript) -> String? {
        let words = fold(said)
        guard words.count > 2 else { return nil }
        let near = Set(sources.flatMap { [$0 - 1, $0, $0 + 1] })
        return t.segments.contains { near.contains($0.id) && fold($0.text).contains(words) } ? said : nil
    }

    /// Every number in the value stands in its paragraphs ("€ 40.000" in "40.000 euro"); without a number, the words do.
    static func said(_ value: String, _ sources: [Int], _ t: MeetingTranscript) -> Bool {
        func numbers(_ s: String) -> [String] {
            s.replacingOccurrences(of: "(?<=\\d)[.,](?=\\d)", with: "", options: .regularExpression)
                .components(separatedBy: CharacterSet.decimalDigits.inverted).filter { !$0.isEmpty }
        }
        let texts = sources.compactMap { t[$0]?.text }, wanted = numbers(value)
        guard !texts.isEmpty, !fold(value).trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        if wanted.isEmpty { return texts.contains { fold($0).contains(fold(value)) } }
        let there = Set(texts.flatMap(numbers))
        return wanted.allSatisfy(there.contains)
    }

    /// Only word for word, at least four words, and no question: that says little on its own.
    static func quote(_ said: String, _ t: MeetingTranscript) -> Quote? {
        let text = said.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”„‘’«» ")), words = fold(text)
        guard words.split(separator: " ").count >= 4, !text.hasSuffix("?"), let s = t.segments.first(where: { fold($0.text).contains(words) }) else { return nil }
        return Quote(text: text, source: s.id)
    }

    // MARK: changes by the user

    /// This newly made report with what the user changed in the one before.
    func keeping(_ old: MeetingReport) -> MeetingReport {
        var new = self
        new.revision = old.revision + 1
        new.editedTexts = old.editedTexts
        new.removed = old.removed
        if old.editedTexts.contains("title") { new.title = old.title }
        if old.editedTexts.contains("outcome") { new.outcome = old.outcome }
        if old.editedTexts.contains("intro") { new.intro = old.intro }
        /// The same subject: the most sources in common.
        func match(_ s: [Int], _ others: [[Int]]) -> Int? {
            let shared = others.enumerated().map { ($0.offset, Set($0.element).intersection(s).count) }.filter { $0.1 > 0 }
            return shared.max { ($0.1, -$0.0) < ($1.1, -$1.0) }?.0
        }
        func merge(_ place: String, _ now: [Point], _ before: [Point]) -> [Point] {
            var out = now.filter { $0.sources.isEmpty || !old.removed.contains(Self.key(place, $0.sources)) }, taken = Set<UUID>()
            for p in before where p.edited {
                if let i = match(p.sources, out.map { taken.contains($0.id) ? [] : $0.sources }) { out[i] = p } else { out.append(p) }
                taken.insert(p.id)
            }
            return out
        }
        new.decisions = merge("decision", new.decisions, old.decisions)
        new.openQuestions = merge("question", new.openQuestions, old.openQuestions)
        for i in new.chapters.indices { new.chapters[i].points = merge("point", new.chapters[i].points, []) }
        for c in old.chapters where c.edited || c.points.contains(where: \.edited) {
            let mine = c.points.flatMap(\.sources)
            if let i = match(mine, new.chapters.map { $0.points.flatMap(\.sources) }) {
                new.chapters[i].points = merge("point", new.chapters[i].points, c.points)
                if c.edited { new.chapters[i].title = c.title; new.chapters[i].edited = true }
            } else {
                new.chapters.append(Chapter(title: c.title, start: c.start, points: c.points.filter(\.edited), edited: c.edited))
            }
        }
        new.chapters.removeAll { $0.points.isEmpty }
        new.actions.removeAll { !$0.sources.isEmpty && old.removed.contains(Self.key("action", $0.sources)) }
        var taken = Set<UUID>()
        for a in old.actions where a.edited || a.done {
            if let i = match(a.sources, new.actions.map { taken.contains($0.id) ? [] : $0.sources }) {
                if a.edited { new.actions[i] = a } else { new.actions[i].done = true; new.actions[i].id = a.id }
            } else { new.actions.append(a) }
            taken.insert(a.id)
        }
        return new
    }

    /// Takes a point, action or chapter out, and remembers it so that it does not come back.
    mutating func remove(_ id: UUID) {
        func gone(_ place: String, _ sources: [Int]) { if !sources.isEmpty { removed.insert(Self.key(place, sources)) } }
        for p in decisions where p.id == id { gone("decision", p.sources) }
        for p in openQuestions where p.id == id { gone("question", p.sources) }
        for a in actions where a.id == id { gone("action", a.sources) }
        for c in chapters { for p in c.points where p.id == id || c.id == id { gone("point", p.sources) } }
        decisions.removeAll { $0.id == id }
        openQuestions.removeAll { $0.id == id }
        actions.removeAll { $0.id == id }
        chapters.removeAll { $0.id == id }
        for i in chapters.indices { chapters[i].points.removeAll { $0.id == id } }
        chapters.removeAll { $0.points.isEmpty }
    }

    mutating func edit(point id: UUID, _ text: String) {
        func change(_ p: inout Point) {
            guard p.id == id, p.text != text else { return }
            p.text = text
            p.edited = true
        }
        for i in decisions.indices { change(&decisions[i]) }
        for i in openQuestions.indices { change(&openQuestions[i]) }
        for c in chapters.indices { for i in chapters[c].points.indices { change(&chapters[c].points[i]) } }
    }

    mutating func edit(action id: UUID, _ how: (inout Action) -> Void) {
        guard let i = actions.firstIndex(where: { $0.id == id }) else { return }
        how(&actions[i])
    }

    /// A speaker has a name now: "Spreker 2" in the texts becomes that name.
    mutating func rename(_ old: String, to new: String) {
        // "Ik" (nobody typed a name yet) is also just a word: only what names somebody changes, not the sentences
        guard old != new, old != L("Ik"), let p = MeetingTranscript.pattern(old) else { return }
        func fix(_ s: inout String) {
            s = p.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: NSRegularExpression.escapedTemplate(for: new))
        }
        fix(&title); fix(&outcome); fix(&intro)
        for i in decisions.indices { fix(&decisions[i].lead); fix(&decisions[i].text) }
        for i in openQuestions.indices { fix(&openQuestions[i].lead); fix(&openQuestions[i].text) }
        for i in actions.indices { fix(&actions[i].text) }
        for i in facts.indices { fix(&facts[i].label) }
        for c in chapters.indices {
            fix(&chapters[c].title)
            for i in chapters[c].points.indices { fix(&chapters[c].points[i].lead); fix(&chapters[c].points[i].text) }
        }
    }
}
