import XCTest
import PDFKit
@testable import MacAIMagic

/// The picture of a report. All reports here are invented.
@MainActor
final class InfographicTests: XCTestCase {
    static let long = ["arbeidsongeschiktheidsverzekeringsadviseur", "meervoudigepersoonlijkheidsstoornis", "vrachtwagencombinatieverhuurbedrijf",
                       "gemeentelijkebestemmingsplanwijziging", "aansprakelijkheidswaardevaststellingsveranderingen", "magazijnstellingeninspectie"]
    static let sentences = ["De offerte ligt klaar en gaat morgen de deur uit.", "Er is overleg nodig met de gemeente over de inrit aan de noordzijde van het terrein, omdat vrachtwagens daar nu niet kunnen draaien.",
                            "Akkoord.", "De levertijd is twaalf weken. Dat is langer dan gehoopt. Daarom zoeken we een tweede leverancier, die ook in het weekend kan leveren en die ervaring heeft met koelruimtes van deze omvang."]

    /// Report number `n` of twenty: each with other amounts of everything.
    static func example(_ n: Int) -> (MeetingReport, Meeting, MeetingTranscript) {
        let t = MeetingReportTests.transcript
        func text(_ i: Int) -> String { let w = long[(n + i) % long.count]; return i % 3 == 0 ? "De \(w) controleert dit nog een keer." : sentences[(n + i) % sentences.count] }
        func big(_ i: Int) -> String { long[(n + i) % long.count].capitalized }
        func points(_ count: Int, _ seed: Int) -> [MeetingReport.Point] {
            (0..<count).map { i in
                var lead = ""
                if i % 2 == 0 { lead = n % 4 == 0 ? big(i + seed) : "Planning" }
                return MeetingReport.Point(lead: lead, text: text(i + seed), sources: [1 + i % 3])
            }
        }
        let icons = MeetingIcon.allCases
        var r = MeetingReport()
        r.kind = MeetingReport.Kind.allCases[n % 4]
        r.outcome = n % 5 == 4 ? "" : text(n + 1)
        r.chapters = (0..<(n % 9)).map { i in
            let title = i % 3 == 1 ? big(i) : "Onderwerp \(i + 1)"
            return MeetingReport.Chapter(title: title, start: Double(i), points: points(1 + (i + n) % 6, i), icon: icons[(n + i) % icons.count])
        }
        r.decisions = points(n % 4, 2)
        let friday = MeetingReportTests.tuesday.addingTimeInterval(3 * 86_400)
        r.actions = (0..<((n * 3) % 11)).map { i in
            var a = MeetingReport.Action(text: text(i + 1), sources: [2])
            if i % 3 != 2 { a.owner = i % 2 == 0 ? "S1" : big(i) }
            if i % 2 == 0 { a.due = "vóór vrijdag"; a.day = friday }
            a.done = i % 4 == 1
            return a
        }
        r.openQuestions = points((n + 1) % 3, 4)
        let values = ["€ 1.240.000", "12 weken", "3", "4.500 m²"]
        r.facts = (0..<(n % 5)).map { i in MeetingReport.Fact(value: values[i], label: i == 1 ? big(0) : "budget", sources: [1]) }
        if n % 2 == 1 { r.quote = .init(text: "Er is overleg nodig over de inrit", source: 2) }
        let title = n % 3 == 0 ? "Overleg met de \(long[n % long.count]) over het nieuwe magazijn" : "Nieuw magazijn Zwolle"
        return (r, Meeting(title: title, date: MeetingReportTests.tuesday, duration: 3_725), t)
    }

    func testTwentyReportsAreDrawnWhole() throws {
        let to = ProcessInfo.processInfo.environment["MACAIMAGIC_SNAPSHOTS"].map { URL(fileURLWithPath: $0) }
        for n in 0..<20 {
            let (r, m, t) = Self.example(n), info = Infographic(r, meeting: m, transcript: t)
            XCTAssertLessThanOrEqual(info.cards.count, Infographic.mostCards, "\(n)")
            let image = try XCTUnwrap(InfographicImage.image(info), "\(n)")
            XCTAssertEqual(image.width, 3_200, "\(n)")
            XCTAssertLessThan(image.height, 9_000, "\(n)")
            if let to { try InfographicImage.png(info)?.write(to: to.appendingPathComponent("info-\(n).png")) }
            // every word is in it: nothing was cut off
            let page = try XCTUnwrap(PDFDocument(data: try XCTUnwrap(InfographicImage.pdf(info)))?.page(at: 0))
            XCTAssertEqual(page.bounds(for: .mediaBox).width, 1_600, accuracy: 1)
            func bare(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
            let there = bare(page.string ?? "")
            XCTAssertFalse((page.string ?? "").contains("…"), "\(n)")
            var wanted = [info.title, info.outcome] + info.also + info.tiles.flatMap { [$0.value, $0.label] } + info.cards.map(\.title)
            for b in info.cards.flatMap(\.blocks) {
                switch b {
                case .text(let s): wanted.append(s)
                case .bullets(let all): wanted += all.map(\.text)
                case .quote(let s, _): wanted.append(s)
                case .action(let a): wanted += [a.text, a.who ?? "", a.due ?? ""]
                }
            }
            for w in wanted where !w.isEmpty { XCTAssertTrue(there.contains(bare(w)), "\(n): \(w)") }
        }
    }

    func testItTakesTheReportsOwnWords() throws {
        let t = MeetingReportTests.transcript
        var r = try MeetingReport(json: XCTUnwrap(MeetingReport.object(in: MeetingReportTests.good)), transcript: t, recorded: MeetingReportTests.tuesday)
        let m = Meeting(title: "Mijn titel", date: MeetingReportTests.tuesday, duration: 60)
        func all(_ i: Infographic) -> String { "\(i)" }
        let first = Infographic(r, meeting: m, transcript: t)
        XCTAssertEqual(first.title, "Mijn titel")
        XCTAssertFalse(all(first).contains("zwembad"), "what was not found back does not go into a picture")
        XCTAssertTrue(all(first).contains("vrijdag") && all(first).contains("Anna"))
        // a correction and a tick are in it at once
        r.edit(point: r.chapters[0].points[0].id, "De aannemer begint op 1 maart.")
        r.edit(action: r.actions[0].id) { $0.done = true }
        let second = Infographic(r, meeting: m, transcript: t)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(all(second).contains("begint op 1 maart"))
        XCTAssertTrue(all(second).contains(L("\(1) van \(r.actions.filter { !$0.isUnfounded }.count) klaar")))
        // nothing but an intro: still a picture
        XCTAssertNotNil(InfographicImage.image(Infographic(MeetingReport(), meeting: m, transcript: nil), scale: 1))
    }

    /// Found in the trial with a real model: a quote about the date stood under the tent, two chapters were gone without a
    /// word, and an action nobody had taken did not say so.
    func testNothingGoesMissingInSilence() {
        var t = MeetingTranscript()
        t.segments = (1...12).map { .init(id: $0, speaker: "S1", start: Double($0) * 10, end: Double($0) * 10 + 8, text: "Zin nummer \($0) van het gesprek.") }
        var r = MeetingReport()
        r.chapters = (0..<9).map { i in
            .init(title: "Hoofdstuk \(i)", start: Double(i + 1) * 10, points: (0..<(i == 0 ? 1 : 2)).map { _ in .init(text: "Iets.", sources: [i + 1]) })
        }
        r.actions = [.init(text: "De koffer nakijken", sources: [2])]
        let m = Meeting(title: "Overleg", date: MeetingReportTests.tuesday, duration: 60)
        func quoted(_ i: Infographic) -> [String] { i.cards.filter { $0.blocks.contains { if case .quote = $0 { return true }; return false } }.map(\.title) }
        r.quote = .init(text: "Zin nummer 1 van het gesprek.", source: 1)
        var info = Infographic(r, meeting: m, transcript: t)
        XCTAssertEqual(info.also, ["Hoofdstuk 0", "Hoofdstuk 7", "Hoofdstuk 8"])
        XCTAssertEqual(quoted(info), [], "its chapter is not in the picture")
        r.quote = .init(text: "Zin nummer 4 van het gesprek.", source: 4)
        info = Infographic(r, meeting: m, transcript: t)
        XCTAssertEqual(quoted(info), ["Hoofdstuk 3"])
        XCTAssertTrue("\(info)".contains(L("Nog niemand")))
    }

    func testNumbersAndQuotesMustHaveBeenSaid() {
        var t = MeetingReportTests.transcript
        t.correct(1, "Het budget is 40.000 euro, zei de directeur gisteren nog.")
        XCTAssertTrue(MeetingReport.said("€ 40.000", [1], t))
        XCTAssertFalse(MeetingReport.said("€ 45.000", [1], t))
        XCTAssertFalse(MeetingReport.said("€ 40.000", [2], t), "in another paragraph")
        XCTAssertFalse(MeetingReport.said("€ 40.000", [], t))
        XCTAssertFalse(MeetingReport.said("€", [1], t))
        XCTAssertEqual(MeetingReport.quote("“het budget is 40.000 euro”", t)?.source, 1)
        XCTAssertNil(MeetingReport.quote("Het budget is 45.000 euro", t))
        XCTAssertNil(MeetingReport.quote("het budget", t), "too short to be a quote")
        t.correct(1, "Zullen we het budget op 40.000 euro zetten?")
        XCTAssertNil(MeetingReport.quote("Zullen we het budget op 40.000 euro zetten?", t), "a question")
    }

    func testLongTextIsShortenedAtASentence() {
        let s = Self.sentences[3]
        XCTAssertEqual(Infographic.short(s), "De levertijd is twaalf weken. Dat is langer dan gehoopt.")
        let one = String(repeating: "woord ", count: 40) + "einde."
        XCTAssertEqual(Infographic.short(one), one, "one long sentence stays whole")
        let w = Infographic.breakable("De " + Self.long[0], "nl")
        XCTAssertTrue(w.contains("\u{AD}"))
        XCTAssertEqual(w.replacingOccurrences(of: "\u{AD}", with: ""), "De " + Self.long[0])
        XCTAssertEqual(Infographic.breakable("korte woorden", "nl"), "korte woorden")
    }

    /// Avenir Next allows that it is put into a document (fsType 0, or bit 2 or 3).
    func testTheFontMayGoIntoAPDF() throws {
        for w in ["Regular", "Medium", "MediumItalic", "DemiBold", "Bold"] {
            let f = CTFontCreateWithName("AvenirNext-\(w)" as CFString, 20, nil)
            XCTAssertEqual(CTFontCopyPostScriptName(f) as String, "AvenirNext-\(w)")
            let os2 = try XCTUnwrap(CTFontCopyTable(f, CTFontTableTag(kCTFontTableOS2), [])) as Data
            let type = Int(os2[8]) << 8 | Int(os2[9])
            print("fsType \(w): \(type)")
            XCTAssertNotEqual(type & 0xF, 2, "restricted")
        }
    }
}
