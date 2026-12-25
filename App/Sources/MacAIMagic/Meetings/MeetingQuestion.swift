import Foundation

/// A question about one conversation. The model gets that conversation and nothing else: no tools, no web, no other
/// recordings. Question and answer are not saved.
struct MeetingQuestion: Identifiable, Equatable, Sendable {
    let id = UUID()
    let question: String
    var answer = ""
    /// The paragraphs it rests on; none: the app could not find it back.
    var sources: [Int] = []

    /// The paragraphs that have most to do with the question, each with its neighbours, in order, up to `size` letters.
    static func passages(_ question: String, _ t: MeetingTranscript, size: Int) -> [MeetingTranscript.Segment] {
        func words(_ s: String) -> [String] {
            s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 2 }
        }
        let texts = t.segments.map { Set(words($0.text + " " + t.name($0.speaker))) }
        var weight: [String: Double] = [:]
        // a word that is said everywhere says little; "offertes" also finds "offerte"
        func has(_ text: Set<String>, _ w: String) -> Bool { text.contains(w) || (w.count > 5 && text.contains { $0.hasPrefix(w.dropLast(2)) }) }
        for w in Set(words(question)) {
            let n = texts.filter { has($0, w) }.count
            if n > 0 { weight[w] = log(1 + Double(texts.count) / Double(n)) }
        }
        let score = texts.map { text in weight.reduce(0) { has(text, $1.key) ? $0 + $1.value : $0 } }
        var chosen = Set<Int>(), used = 0
        for i in score.indices.filter({ score[$0] > 0 }).sorted(by: { (score[$0], $1) > (score[$1], $0) }) {
            for j in [i, i - 1, i + 1] where t.segments.indices.contains(j) && !chosen.contains(j) {
                let n = MeetingReporter.line(t.segments[j], t).count + 1
                if used + n <= size { chosen.insert(j); used += n }
            }
        }
        return chosen.sorted().map { t.segments[$0] }
    }

    /// Reads "[12, 14]" out of the answer; only paragraphs that exist count.
    mutating func read(_ text: String, _ t: MeetingTranscript) {
        let known = Set(t.segments.map(\.id)), pattern = "\\s*\\[[\\d,;\\s–-]+\\]"
        var found = Set<Int>(), rest = text[...]
        while let r = rest.range(of: pattern, options: .regularExpression) {
            found.formUnion(MeetingReport.sources(String(rest[r]), known))
            rest = rest[r.upperBound...]
        }
        sources = found.sorted()
        answer = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression).replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func ask(_ question: String, _ m: Meeting, _ t: MeetingTranscript, _ r: MeetingReport?, writer: MeetingWriter) async throws -> MeetingQuestion {
        let reporter = MeetingReporter(writer: writer), language = MeetingReporter.language(t.language)
        let whole = t.segments.map { MeetingReporter.line($0, t) }.joined(separator: "\n")
        var text = whole, about = "This is the whole conversation."
        if whole.count > reporter.room {
            let parts = passages(question, t, size: reporter.room * 3 / 4)
            text = parts.map { MeetingReporter.line($0, t) }.joined(separator: "\n")
            about = "The conversation is long: these are the passages that have most to do with the question. Say so when they do not hold the answer."
            if let r {
                let points = (r.chapters.flatMap(\.points) + r.decisions).filter { !$0.sources.isEmpty }
                let short = points.map { MeetingReporter.clean("\($0.lead) \($0.text)") + " \($0.sources)" }.joined(separator: "\n")
                text += "\n\nPoints from its report:\n" + String(short.prefix(reporter.room / 5))
            }
        }
        let system = """
            You answer a question about one recorded conversation. \(MeetingReporter.guardLine)
            Answer in \(language), briefly and factually, only from the conversation. End every sentence with the numbers in square brackets \
            of the paragraphs it comes from, like [12]. When it was not said, say that it is not in the conversation, without a number. Never guess.
            """
        let user = "\(about)\n\(MeetingReporter.open)\n\(text)\n\(MeetingReporter.close)\n\nThe question of the user: \(MeetingReporter.clean(String(question.prefix(1_000))))"
        var out = MeetingQuestion(question: question)
        out.read(try await writer.ask(system, user, 1_200, nil).text, t)
        if out.answer.isEmpty { throw MeetingReport.Unreadable(errorDescription: L("Het model gaf geen antwoord. Probeer het nog eens.")) }
        return out
    }
}
