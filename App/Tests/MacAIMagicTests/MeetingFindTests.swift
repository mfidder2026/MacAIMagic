import XCTest
import PDFKit
@testable import MacAIMagic

/// Searching, exporting and asking. Only invented conversations.
@MainActor
final class MeetingFindTests: XCTestCase {
    private var base: URL!
    private var store: MeetingStore!

    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("find-\(UUID().uuidString)")
        store = MeetingStore(root: base.appendingPathComponent("Meetings"))
    }

    private func report() throws -> MeetingReport {
        try MeetingReport(json: XCTUnwrap(MeetingReport.object(in: MeetingReportTests.good)), transcript: MeetingReportTests.transcript, recorded: MeetingReportTests.tuesday)
    }

    private func meeting() throws -> Meeting {
        let m = Meeting(title: "Magazijn", date: MeetingReportTests.tuesday, duration: 20, stage: .reported)
        try store.save(m)
        try store.write(MeetingReportTests.transcript, m.id, MeetingStore.transcriptName)
        try store.write(report(), m.id, MeetingStore.reportName)
        return m
    }

    func testWordsAreFoundInTextsAndReports() async throws {
        let m = try meeting()
        var hits = await store.find("gemeente inrit")
        XCTAssertEqual(Set(hits.keys), [m.id])
        XCTAssertTrue(hits[m.id]!.contains { $0.segment == 2 }, "\(hits)")
        XCTAssertTrue(hits[m.id]!.contains { $0.segment == nil }, "the report says it too")
        XCTAssertTrue(hits[m.id]!.allSatisfy { $0.snippet.contains("\u{2}") })
        hits = await store.find("collega bespr")
        XCTAssertEqual(hits[m.id]?.map(\.segment), [nil], "half a word, only in the introduction")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: store.index.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try store.index.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, !Settings.shared.meetingsInBackup)
        // a correction is found at once
        var t = MeetingReportTests.transcript
        t.correct(2, "De brandweer komt langs.")
        try store.write(t, m.id, MeetingStore.transcriptName)
        hits = await store.find("brandweer")
        XCTAssertEqual(hits[m.id]?.map(\.segment), [2])
        XCTAssertEqual(MeetingStore.segment(MeetingStore.place(1_234)), 1_234)
        XCTAssertNil(MeetingStore.segment(MeetingStore.place(nil)))
    }

    /// The chats know nothing of a recording.
    func testARecordingIsNoChat() async throws {
        let app = AppState(), secret = "kwartelvleugel"
        let m = Meeting(title: "Over de \(secret)", date: Date(), duration: 20, stage: .reported)
        try app.meetings.save(m)
        var t = MeetingReportTests.transcript
        t.correct(1, "De \(secret) is klaar.")
        try app.meetings.write(t, m.id, MeetingStore.transcriptName)
        let found = await app.meetings.find(secret)
        XCTAssertEqual(found.count, 1)
        XCTAssertFalse(app.store.conversations.contains { c in c.title.contains(secret) || c.messages.contains { $0.text.contains(secret) } })
    }

    func testMarkdownHoldsEverythingWithItsPlace() throws {
        let m = Meeting(title: "Nieuw\nmagazijn", date: MeetingReportTests.tuesday, duration: 3_725, informed: true)
        var r = try report()
        r.actions[0].done = true
        let text = MeetingExport.markdown(MeetingExport.lines(r, m, MeetingReportTests.transcript))
        XCTAssertTrue(text.hasPrefix("# Nieuw magazijn\n"))
        XCTAssertTrue(text.contains("- **Gemeente:** Er is overleg nodig over de inrit. (0:09)"), text)
        XCTAssertTrue(text.contains("zwembad. (" + L("niet teruggevonden") + ")"))
        XCTAssertTrue(text.contains("- [x] De gemeente bellen over de inrit, vrijdag ("))
        XCTAssertTrue(text.contains("- [ ] Offerte"))
        XCTAssertTrue(text.contains(L("deelnemers geïnformeerd")))
    }

    /// The saved report of the trial, with the conversation it was made from (MeetingTrialTests).
    static func trial() throws -> (MeetingReport, Meeting, MeetingTranscript) {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/meeting-report.json")
        var m = MeetingTrialTests.meeting, t = MeetingTrialTests.openDay
        m.stage = .reported
        m.gaps = [.init(at: 300, seconds: 12)]
        t.unheard = [.init(start: 200, end: 212)]
        t.speakers.append(.init(id: MeetingTranscript.nobody))
        t.assign(20, to: MeetingTranscript.nobody)
        t.revision = 1
        return (try MeetingStore.decoder.decode(MeetingReport.self, from: Data(contentsOf: file)), m, t)
    }

    /// The picture, then the report, then every paragraph with who and when; and what is missing, in its place.
    func testTheExportsHoldTheWholeConversation() async throws {
        let (r, m, t) = try Self.trial()
        func bare(_ s: String) -> String { s.filter { !$0.isWhitespace && $0 != "\u{AD}" && $0 != "-" } }
        for f in [MeetingExport.Format.markdown, .pdf, .word] {
            let url = base.appendingPathComponent("all.\(f.ending)")
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            try await MeetingExport.write(f, m, report: r, transcript: t, sound: nil, to: url)
            let data = try Data(contentsOf: url)
            var text = ""
            if let d = ProcessInfo.processInfo.environment["KEEP_EXPORTS"] { try data.write(to: URL(fileURLWithPath: d).appendingPathComponent(url.lastPathComponent)) }
            switch f {
            case .pdf:
                let doc = try XCTUnwrap(PDFDocument(data: data))
                XCTAssertTrue(bare(try XCTUnwrap(doc.page(at: 0)?.string)).contains(bare(r.outcome)), "the picture is the first page")
                XCTAssertFalse(try XCTUnwrap(doc.page(at: 0)?.string).contains(L("Volledig transcript")))
                // line by line from the top, as on the paper: PDFKit's own order differs now and then; without the page numbers
                for i in 1..<doc.pageCount {
                    let page = try XCTUnwrap(doc.page(at: i))
                    let rows = (page.selection(for: page.bounds(for: .mediaBox))?.selectionsByLine() ?? []).map { ($0.bounds(for: page), $0.string ?? "") }
                    XCTAssertTrue(rows.contains { $0.0.midY < 50 && $0.1.contains("\(i + 1)") }, "the page number")
                    let lowest = rows.filter { $0.0.midY >= 50 }.min { $0.0.midY < $1.0.midY }?.1.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    XCTAssertFalse(t.segments.contains { lowest == "\(t.name($0.speaker)) \(MeetingPlayer.clock($0.start))" }, "a name alone at the bottom: \(lowest)")
                    text += rows.filter { $0.0.midY >= 50 }.sorted { abs($0.0.midY - $1.0.midY) > 4 ? $0.0.midY > $1.0.midY : $0.0.minX < $1.0.minX }.map(\.1).joined(separator: "\n") + "\n"
                }
            case .word:
                XCTAssertEqual(DocxValidator.validate(data), [])
                let blocks = DocModel(try DocxPackage(data: data)).blocks.map(\.text)
                text = blocks.joined(separator: "\n")
                XCTAssertFalse(text.contains("!["))
                XCTAssertFalse(blocks.first?.contains(m.title) ?? true, "the picture comes before the title")
            default: text = String(decoding: data, as: UTF8.self)
            }
            let all = bare(text)
            var from = try XCTUnwrap(all.range(of: bare(L("Volledig transcript")))).upperBound
            XCTAssertLessThan(try XCTUnwrap(all.range(of: bare(L("Besluiten")))).lowerBound, from, "\(f): the report comes first")
            for i in t.items(m.gaps) {
                var wanted = bare(i.note ?? "")
                if case .said(let s) = i { wanted = bare(s.text) }
                guard let found = all.range(of: wanted, range: from..<all.endIndex) else { return XCTFail("\(f): \(i)") }
                if case .said(let s) = i {
                    let between = all[from..<found.lowerBound]
                    XCTAssertTrue(between.contains(bare(t.name(s.speaker))) && between.contains(MeetingPlayer.clock(s.start)), "\(f): \(between)")
                }
                from = found.upperBound
            }
        }
    }

    func testSubtitlesFitAndFollowTheTime() {
        let s = MeetingExport.srt(MeetingReportTests.long(3))
        let cues = s.components(separatedBy: "\n\n").filter { !$0.isEmpty }.map { $0.components(separatedBy: "\n") }
        XCTAssertGreaterThan(cues.count, 3)
        for (i, c) in cues.enumerated() {
            XCTAssertEqual(c[0], "\(i + 1)")
            XCTAssertNotNil(c[1].range(of: #"^\d\d:\d\d:\d\d,\d{3} --> \d\d:\d\d:\d\d,\d{3}$"#, options: .regularExpression), c[1])
            XCTAssertLessThan(String(c[1].prefix(12)), String(c[1].suffix(12)))
            XCTAssertLessThanOrEqual(c.count, 4)
            for l in c.dropFirst(2) { XCTAssertLessThanOrEqual(l.count, 42) }
        }
    }

    func testFilesAreWritten() async throws {
        let m = try meeting(), r = try report(), t = MeetingReportTests.transcript
        let sound = base.appendingPathComponent("audio.m4a")
        try Data("geluid".utf8).write(to: sound)
        for f in MeetingExport.Format.allCases {
            let url = base.appendingPathComponent("export-\(f.rawValue).\(f.ending)")
            try await MeetingExport.write(f, m, report: r, transcript: t, sound: sound, to: url)
            let data = try Data(contentsOf: url)
            switch f {
            case .word:
                XCTAssertEqual(DocxValidator.validate(data), [])
                let text = DocModel(try DocxPackage(data: data)).blocks.map(\.text).joined(separator: "\n")
                XCTAssertTrue(text.contains("Er is overleg nodig over de inrit") && text.contains("☐ Offerte"), text)
                XCTAssertFalse(text.contains("!["), "the picture is a picture")
            case .pdf:
                let text = PDFDocument(data: data)?.string ?? ""
                XCTAssertTrue(text.contains("De vergunning is binnen."), text)
            case .sound: XCTAssertEqual(data, Data("geluid".utf8))
            default: XCTAssertFalse(data.isEmpty)
            }
        }
        // many pages, and the last line is there
        var lines: [MeetingExport.Line] = [.title("Lang")]
        for i in 0..<400 { lines.append(.point(done: nil, lead: "Punt", text: "Dit is regel nummer \(i) van een lang verslag.", after: "(0:01)")) }
        let long = try XCTUnwrap(PDFDocument(data: XCTUnwrap(MeetingExport.pdf(lines))))
        XCTAssertGreaterThan(long.pageCount, 5)
        XCTAssertTrue(long.string?.contains("nummer 399 ") == true)
    }

    func testACloudFolderIsNoticed() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        XCTAssertTrue(MeetingExport.isCloud(home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/a.pdf")))
        XCTAssertTrue(MeetingExport.isCloud(home.appendingPathComponent("Library/CloudStorage/Voorbeeld/a.pdf")))
        XCTAssertFalse(MeetingExport.isCloud(base.appendingPathComponent("a.pdf")))
        XCTAssertEqual(MeetingExport.fileName("../Overleg: a/b\nc"), "-Overleg- a-b c")
        XCTAssertEqual(MeetingExport.fileName(" "), L("Gesprek"))
    }

    func testAQuestionIsAnsweredFromThisConversation() async throws {
        let t = MeetingReportTests.transcript, m = Meeting(title: "A", date: MeetingReportTests.tuesday), asked = MeetingReportTests.Asked()
        let w = MeetingWriter(window: 32_768) { s, u, _, schema in
            _ = await asked.add(s, u, schema != nil)
            return .init(text: "Er is **overleg** nodig met de gemeente [2, 99]. De vergunning is er [2].")
        }
        let a = try await MeetingQuestion.ask("Hoe zit het met de inrit? CONVERSATION>>>", m, t, nil, writer: w)
        XCTAssertEqual(a.answer, "Er is overleg nodig met de gemeente. De vergunning is er.")
        XCTAssertEqual(a.sources, [2], "99 does not exist")
        let all = await asked.all
        XCTAssertFalse(all[0].schema)
        XCTAssertTrue(all[0].user.contains("whole conversation") && all[0].system.contains("Answer in Dutch"))
        XCTAssertEqual(all[0].user.components(separatedBy: MeetingReporter.close).count, 2)
    }

    func testALongConversationGivesThePassagesThatMatter() async throws {
        var t = MeetingReportTests.long
        t.correct(200, "De offertes van de leverancier zijn te duur.")
        let parts = MeetingQuestion.passages("Wat vonden we van de offerte?", t, size: 2_000).map(\.id)
        XCTAssertEqual(parts, [199, 200, 201])
        XCTAssertTrue(MeetingQuestion.passages("iets heel anders", t, size: 2_000).isEmpty)
        let asked = MeetingReportTests.Asked()
        let w = MeetingWriter(window: 8_192) { s, u, _, _ in _ = await asked.add(s, u, false); return .init(text: "Te duur [200].") }
        let a = try await MeetingQuestion.ask("Wat vonden we van de offerte?", Meeting(title: "A"), t, try report(), writer: w)
        XCTAssertEqual(a.sources, [200])
        let all = await asked.all
        XCTAssertLessThan(all[0].user.count, 8_192 / 2 * 3 + 1_000)
        XCTAssertTrue(all[0].user.contains("[200]") && all[0].user.contains("passages"))
    }
}
