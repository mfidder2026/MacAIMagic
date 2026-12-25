import Foundation

/// Searching what was said and written.
extension MeetingStore {
    /// A place in a recording that holds the words typed.
    struct Find: Hashable, Sendable {
        /// The paragraph; nil: it is in the report.
        var segment: Int?
        /// The words found stand between \u{2} and \u{3}.
        var snippet: String
    }

    /// The index wants an id per text: the number of the paragraph is in it.
    nonisolated static func place(_ segment: Int?) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-%04d-0000-%012d", segment == nil ? 2 : 1, segment ?? 0))!
    }
    nonisolated static func segment(_ place: UUID) -> Int? {
        let p = place.uuidString.split(separator: "-")
        return p[2] == "0001" ? Int(p[4]) : nil
    }

    /// Only what changed since the last search is read from the disk.
    private func sources() -> [ConversationSearch.Source] {
        meetings.filter { $0.stage != .recording }.map { m in
            let words = file(m.id, Self.transcriptName), report = file(m.id, Self.reportName)
            func stamp(_ u: URL) -> String { ((try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date).map { "\($0.timeIntervalSince1970)" } ?? "-" }
            return .init(id: m.id, title: m.title, stamp: "\(m.title)|\(stamp(words))|\(stamp(report))") {
                var o: [(message: UUID, mine: Bool, text: String)] = []
                if let t = (try? Data(contentsOf: words)).flatMap({ try? MeetingStore.decoder.decode(MeetingTranscript.self, from: $0) }) {
                    o += t.segments.map { (MeetingStore.place($0.id), false, t.name($0.speaker) + ": " + $0.text) }
                }
                if let r = (try? Data(contentsOf: report)).flatMap({ try? MeetingStore.decoder.decode(MeetingReport.self, from: $0) }) {
                    let points = r.chapters.flatMap { c in [c.title] + c.points.map { $0.lead + " " + $0.text } } + (r.decisions + r.openQuestions).map { $0.lead + " " + $0.text }
                    let texts = [r.outcome, r.intro] + points + r.actions.map { [$0.text, $0.owner, $0.due].compactMap { $0 }.joined(separator: " ") }
                    o += texts.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map { (MeetingStore.place(nil), false, $0) }
                }
                return o
            }
        }
    }

    /// Where the words stand, per recording: the best places first, a few of each.
    func find(_ typed: String) async -> [Meeting.ID: [Find]] {
        guard ConversationSearch.query(typed) != nil, !meetings.isEmpty else { return [:] }
        do {
            try await search.update(sources())
            applyBackup()
            var out: [Meeting.ID: [Find]] = [:]
            for h in try await search.find(typed, limit: 400) where h.message != h.conversation && (out[h.conversation]?.count ?? 0) < 3 {
                out[h.conversation, default: []].append(Find(segment: Self.segment(h.message), snippet: h.snippet))
            }
            return out
        } catch {
            AppLog.error("gesprekken", "searching failed")
            return [:]
        }
    }
}
