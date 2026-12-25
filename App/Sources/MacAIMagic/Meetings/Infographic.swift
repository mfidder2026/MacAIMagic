import SwiftUI

/// What the picture of a report shows. It is made from the report itself, so what the user corrected is in it, and names,
/// dates and actions are the report's own words. No model draws or writes it.
struct Infographic: Equatable {
    enum Tone: CaseIterable, Equatable { case blue, mint, peach, lilac, rose, sand }
    enum Block: Equatable {
        case text(String)
        case bullets([Bullet])
        case quote(String, by: String?)
        case action(Task)
    }
    struct Bullet: Equatable { var lead = ""; var text: String }
    struct Tile: Equatable { var value: String; var label: String }
    struct Task: Equatable { var text: String; var who: String?; var due: String?; var day: Date?; var done: Bool }
    struct Card: Equatable {
        var title: String
        var icon: MeetingIcon
        var tone: Tone
        var status: String? = nil
        var blocks: [Block]

        /// Roughly how high it gets with this many letters on a line, to divide the cards over the two columns.
        func height(_ letters: Int) -> Int {
            func lines(_ s: String) -> Int { s.count / letters + 1 }
            return 150 + (lines(title) - 1) * 42 + blocks.map { b in
                switch b {
                case .text(let s): return 20 + lines(s) * 27
                case .bullets(let all): return 20 + all.map { lines($0.lead + $0.text) * 36 + 14 }.reduce(0, +)
                case .quote(let s, _): return 50 + lines(s) * 37
                case .action(let t): return 20 + (t.who == nil && t.due == nil ? 0 : 33) + (t.text.count / (letters - (t.day == nil ? 5 : 13)) + 1) * 36
                }
            }.reduce(0, +)
        }
    }

    var badge: String
    var title: String
    var subtitle: String
    var outcome: String
    var tiles: [Tile]
    /// The wide column and the narrow one.
    var left: [Card]
    var right: [Card]
    /// The titles of the chapters there was no room for.
    var also: [String]
    var language: String

    static let mostCards = 7, mostPoints = 3, mostActions = 8

    @MainActor init(_ r: MeetingReport, meeting m: Meeting, transcript t: MeetingTranscript?) {
        badge = r.kind.name
        title = m.title
        language = t?.language ?? AppLanguage.current.rawValue
        subtitle = [m.date.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: Voice.locale)),
                    m.duration >= 60 ? L("\(Int(m.duration / 60)) minuten") : nil,
                    t.map { $0.speakers.map { s in t!.name(s.id) }.joined(separator: ", ") }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  ")
        outcome = r.outcome
        tiles = r.facts.prefix(4).map { Tile(value: $0.value, label: $0.label) }

        // what the app could not find back in the conversation stays out of a picture that gets passed on
        func bullets(_ all: [MeetingReport.Point], _ most: Int) -> [Block] {
            let good = all.filter { !$0.isUnfounded }
            guard !good.isEmpty else { return [] }
            var out: [Block] = [.bullets(good.prefix(most).map { Bullet(lead: $0.lead, text: Self.short($0.text)) })]
            if good.count > most { out.append(.text(L("En nog \(good.count - most) in het verslag"))) }
            return out
        }
        var side: [Card] = []
        let decided = bullets(r.decisions, 5)
        if !decided.isEmpty { side.append(Card(title: L("Besluiten"), icon: .check, tone: .mint, blocks: decided)) }
        let todo = r.actions.filter { !$0.isUnfounded }
        if !todo.isEmpty {
            var blocks: [Block] = todo.prefix(Self.mostActions).map { .action(Task(text: $0.text, who: r.owner($0, in: t) ?? L("Nog niemand"), due: $0.due, day: $0.day, done: $0.done)) }
            if todo.count > Self.mostActions { blocks.append(.text(L("En nog \(todo.count - Self.mostActions) in het verslag"))) }
            let done = todo.filter(\.done).count
            side.append(Card(title: L("Acties"), icon: .list, tone: .peach, status: done > 0 ? L("\(done) van \(todo.count) klaar") : nil, blocks: blocks))
        }
        let open = bullets(r.openQuestions, 4)
        if !open.isEmpty { side.append(Card(title: L("Open vragen"), icon: .question, tone: .sand, blocks: open)) }

        // the chapters with most to say, in the order of the conversation
        let room = Self.mostCards - side.count
        let full = r.chapters.enumerated().filter { $0.element.points.contains { !$0.isUnfounded } }
        let chosen = full.sorted { a, b in
            let x = a.element.points.filter { !$0.isUnfounded }.count, y = b.element.points.filter { !$0.isUnfounded }.count
            return x == y ? a.offset < b.offset : x > y
        }.prefix(room).sorted { $0.offset < $1.offset }.map(\.element)
        also = full.map(\.element).filter { c in !chosen.contains { $0.id == c.id } }.map(\.title)
        let tones: [Tone] = [.blue, .lilac, .rose]
        var main = chosen.enumerated().map { i, c in Card(title: c.title, icon: c.icon ?? .dot, tone: tones[i % tones.count], blocks: bullets(c.points, Self.mostPoints)) }
        // with the chapter it belongs to: the one that points at it, or else the one that had begun. Not in the picture, then
        // the quote is not either (a trial put words about the date under the tent)
        if let q = r.quote, let home = r.chapters.first(where: { $0.points.contains { $0.sources.contains(q.source) } })
            ?? r.chapters.last(where: { $0.start <= (t?[q.source]?.start ?? 0) + 0.01 }), let i = chosen.firstIndex(where: { $0.id == home.id }) {
            main[i].blocks.append(.quote(q.text, by: t.flatMap { t in t[q.source].map { t.name($0.speaker) } }))
        }
        // the chapters first, then what follows from them; cut where the two columns come out most alike
        let all = main + side
        func height(_ c: ArraySlice<Card>, _ letters: Int) -> Int { c.map { $0.height(letters) + 28 }.reduce(0, +) }
        let cut = (1..<max(all.count, 2)).min { abs(height(all.prefix($0), 58) - height(all.dropFirst($0), 46)) < abs(height(all.prefix($1), 58) - height(all.dropFirst($1), 46)) } ?? 1
        left = Array(all.prefix(cut))
        right = Array(all.dropFirst(cut))
    }

    var cards: [Card] { left + right }

    /// A point of more than 140 characters: its first sentences. One long sentence stays whole; nothing is cut in the middle.
    static func short(_ s: String) -> String {
        guard s.count > 140 else { return s }
        var out = ""
        s.enumerateSubstrings(in: s.startIndex..., options: .bySentences) { part, _, _, stop in
            let part = part ?? ""
            if !out.isEmpty, out.count + part.count > 140 { stop = true } else { out += part }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Long words get places where they may break: a Dutch word of forty letters does not fit a column.
    static func breakable(_ s: String, _ language: String) -> String {
        let locale = Locale(identifier: language) as CFLocale, known = CFStringIsHyphenationAvailableForLocale(locale)
        return s.components(separatedBy: " ").map { word in
            guard word.count > 16, !word.contains("/"), !word.contains("@") else { return word }
            let ns = NSMutableString(string: word)
            var at = ns.length
            while at > 3 {
                let i = known ? CFStringGetHyphenationLocationBeforeIndex(ns, at, CFRange(location: 0, length: ns.length), 0, locale, nil) : at - 8
                guard i != kCFNotFound, i > 2 else { break }
                if ns.length - i > 2 { ns.insert("\u{AD}", at: i) }
                at = i
            }
            return ns as String
        }.joined(separator: " ")
    }
}

/// The picture's own icons, drawn here: Apple's symbols are for the screens of apps, not for pictures people pass on.
enum MeetingIcon: String, Codable, CaseIterable, Sendable {
    case calendar, money, people, building, transport, tools, chart, idea, chat, warning, document, goal, check, list, question, dot

    /// On a field of 24 by 24, for a line with round ends.
    var path: Path {
        var p = Path()
        func line(_ xy: CGFloat...) {
            p.move(to: CGPoint(x: xy[0], y: xy[1]))
            for i in stride(from: 2, to: xy.count, by: 2) { p.addLine(to: CGPoint(x: xy[i], y: xy[i + 1])) }
        }
        func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) { p.addEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)) }
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat = 2) { p.addRoundedRect(in: CGRect(x: x, y: y, width: w, height: h), cornerSize: CGSize(width: r, height: r)) }
        func arc(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ from: Double, _ to: Double) {
            p.move(to: CGPoint(x: x + r * cos(from * .pi / 180), y: y + r * sin(from * .pi / 180)))
            p.addArc(center: CGPoint(x: x, y: y), radius: r, startAngle: .degrees(from), endAngle: .degrees(to), clockwise: false)
        }
        switch self {
        case .calendar: box(3, 5, 18, 16, 3); line(3, 10, 21, 10); line(8, 3, 8, 7); line(16, 3, 16, 7); line(8, 14.5, 10, 14.5); line(14, 14.5, 16, 14.5)
        case .money: circle(12, 12, 9); arc(13.5, 12, 4, 50, 310); line(7.5, 10.8, 13, 10.8); line(7.5, 13.2, 13, 13.2)
        case .people: circle(9, 8, 3.5); arc(9, 20, 6, 180, 360); arc(16.5, 8, 3, 250, 470); arc(16, 20, 5.5, 290, 360)
        case .building: box(4, 3, 11, 18, 1.5); line(15, 10, 20, 10, 20, 21, 15, 21); line(8, 7.5, 11, 7.5); line(8, 11.5, 11, 11.5); line(9.5, 21, 9.5, 16.5)
        case .transport: line(2, 17, 2, 6, 14, 6, 14, 17); line(14, 10, 18.5, 10, 22, 13.5, 22, 17); circle(7, 18, 2); circle(18, 18, 2); line(9.5, 17.5, 15.5, 17.5)
        case .tools: circle(12, 12, 3.2); circle(12, 12, 7)
            for i in 0..<8 { let a = Double(i) * .pi / 4; line(12 + 7 * cos(a), 12 + 7 * sin(a), 12 + 9.5 * cos(a), 12 + 9.5 * sin(a)) }
        case .chart: line(3, 3, 3, 21, 21, 21); line(8, 17, 8, 13); line(13, 17, 13, 8); line(18, 17, 18, 5)
        case .idea: arc(12, 9.5, 6.2, 125, 415); line(8.4, 14.6, 9.3, 17.5, 14.7, 17.5, 15.6, 14.6); line(10, 21, 14, 21)
        case .chat: box(3, 4, 18, 13, 4); line(8, 17, 8, 21, 12.5, 17); line(8, 9, 16, 9); line(8, 12.5, 13, 12.5)
        case .warning: line(12, 3.5, 22, 20.5, 2, 20.5, 12, 3.5); line(12, 10, 12, 14.5); line(12, 17.4, 12, 17.5)
        case .document: line(14, 3, 5, 3, 5, 21, 19, 21, 19, 8, 14, 3, 14, 8, 19, 8); line(9, 13, 15, 13); line(9, 17, 13, 17)
        case .goal: circle(12, 12, 9); circle(12, 12, 5); circle(12, 12, 1)
        case .check: circle(12, 12, 9); line(8, 12.3, 11, 15.3, 16.3, 9)
        case .list: line(3, 6, 4.5, 7.5, 7, 4.5); line(3, 13, 4.5, 14.5, 7, 11.5); line(11, 6, 21, 6); line(11, 13, 21, 13); line(11, 20, 21, 20); line(3.5, 20, 6, 20)
        case .question: circle(12, 12, 9); arc(12, 9.8, 2.7, 180, 400); line(14, 11.6, 12, 13, 12, 14.2); line(12, 17, 12, 17.1)
        case .dot: circle(12, 12, 8); circle(12, 12, 2.5)
        }
        return p
    }
}
