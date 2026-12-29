import AppKit
import CoreText
import SwiftUI
import UniformTypeIdentifiers

/// A report or text as a file to pass on. Nothing here reads anything but what is handed over.
enum MeetingExport {
    enum Format: String, CaseIterable, Identifiable {
        case word, pdf, markdown, picture, subtitles, sound
        var id: String { rawValue }
        var name: String {
            switch self {
            case .word: return L("Afbeelding, verslag en transcript als Word-document…")
            case .pdf: return L("Afbeelding, verslag en transcript als PDF…")
            case .markdown: return L("Verslag en transcript als Markdown…")
            case .picture: return L("Afbeelding als PNG…")
            case .subtitles: return L("Transcript als ondertitels (SRT)…")
            case .sound: return L("Geluid…")
            }
        }
        var ending: String {
            switch self {
            case .word: return "docx"
            case .pdf: return "pdf"
            case .markdown: return "md"
            case .picture: return "png"
            case .subtitles: return "srt"
            case .sound: return "m4a"
            }
        }
        /// What must be there for it.
        func fits(report: Bool, transcript: Bool, sound: Bool) -> Bool {
            switch self {
            case .word, .pdf, .picture: return report
            case .markdown: return report || transcript
            case .subtitles: return transcript
            case .sound: return sound
            }
        }
    }

    // MARK: the report as lines

    enum Line: Equatable {
        case title(String), small(String), heading(String), lead(String), body(String), strong(String)
        /// A paragraph of the conversation.
        case said(who: String, at: String, text: String)
        /// `done`: a box, ticked or not; nil: a plain point.
        case point(done: Bool?, lead: String, text: String, after: String)
    }

    static func flat(_ s: String) -> String { s.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ") }

    @MainActor static func facts(_ m: Meeting, _ t: MeetingTranscript?) -> String {
        var o = [m.date.formatted(Date.FormatStyle(date: .long, time: .shortened, locale: Voice.locale)), MeetingPlayer.clock(m.duration)]
        if let t { o.append(t.speakers.map { flat(t.name($0.id)) }.joined(separator: ", ")) }
        if m.informed == true { o.append(L("deelnemers geïnformeerd")) }
        return o.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @MainActor static func lines(_ r: MeetingReport, _ m: Meeting, _ t: MeetingTranscript?) -> [Line] {
        func times(_ sources: [Int], _ unfounded: Bool) -> String {
            if unfounded { return "(" + L("niet teruggevonden") + ")" }
            let all = sources.prefix(3).compactMap { t?[$0].map { MeetingPlayer.clock($0.start) } }
            return all.isEmpty ? "" : "(" + all.joined(separator: ", ") + ")"
        }
        func points(_ all: [MeetingReport.Point]) -> [Line] { all.map { .point(done: nil, lead: flat($0.lead), text: flat($0.text), after: times($0.sources, $0.isUnfounded)) } }
        var o: [Line] = [.title(flat(m.title)), .small(facts(m, t))]
        if !r.outcome.isEmpty { o.append(.lead(flat(r.outcome))) }
        if !r.intro.isEmpty { o.append(.body(flat(r.intro))) }
        for c in r.chapters { o.append(.heading(flat(c.title))); o += points(c.points) }
        if !r.decisions.isEmpty { o.append(.heading(L("Besluiten"))); o += points(r.decisions) }
        if !r.actions.isEmpty {
            o.append(.heading(L("Acties")))
            for group in r.actionsPerPerson(t) {
                o.append(.strong(flat(group.name ?? L("Nog niemand"))))
                for a in group.actions {
                    var due = a.due ?? ""
                    if let day = a.day { due += " (" + day.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: Voice.locale)) + ")" }
                    o.append(.point(done: a.done, lead: "", text: flat(a.text) + (due.isEmpty ? "" : ", " + flat(due)), after: times(a.sources, a.isUnfounded)))
                }
            }
        }
        if !r.openQuestions.isEmpty { o.append(.heading(L("Open vragen"))); o += points(r.openQuestions) }
        o.append(.small(L("Automatisch gemaakt uit een opname, op de eigen Mac. Controleer wat belangrijk is.")))
        return o
    }

    /// The whole conversation, nothing left out.
    static func lines(_ t: MeetingTranscript, _ m: Meeting) -> [Line] {
        [.heading(L("Volledig transcript"))] + t.items(m.gaps).map { i in
            if case .said(let s) = i { return .said(who: flat(t.name(s.speaker)), at: MeetingPlayer.clock(s.start), text: flat(s.text)) }
            return .small(i.note ?? "")
        }
    }

    // MARK: Markdown and Word

    static func markdown(_ lines: [Line], boxes: Bool = true) -> String {
        var o = "", list = false
        for l in lines {
            var isPoint = false, text = ""
            switch l {
            case .title(let s): text = "# " + s
            case .small(let s): text = "*" + s + "*"
            case .heading(let s): text = "## " + s
            case .lead(let s), .strong(let s): text = "**" + s + "**"
            case .body(let s): text = s
            case .said(let who, let at, let s): text = "**\(who)** (\(at))\n\n\(s)"
            case .point(let done, let lead, let s, let after):
                isPoint = true
                // Word gets a sign: a task list is no list there
                let box = done.map { boxes ? ($0 ? "[x] " : "[ ] ") : ($0 ? "☑ " : "☐ ") } ?? ""
                text = "- " + box + (lead.isEmpty ? "" : "**\(lead):** ") + s + (after.isEmpty ? "" : " " + after)
            }
            o += (o.isEmpty ? "" : isPoint && list ? "\n" : "\n\n") + text
            list = isPoint
        }
        return o + "\n"
    }

    /// The picture, the report and the whole conversation.
    @MainActor static func word(_ r: MeetingReport, _ m: Meeting, _ t: MeetingTranscript?, to url: URL) throws {
        let name = "afbeelding.png", picture = InfographicImage.png(Infographic(r, meeting: m, transcript: t))
        var text = markdown(lines(r, m, t) + (t.map { lines($0, m) } ?? []), boxes: false)
        if picture != nil { text = "![\(L("Afbeelding van het verslag"))](\(name))\n\n" + text }
        let made = try DocxCompose.build(template: nil, markdown: text, cover: false, to: url, images: { $0 == name ? picture.map { ($0, "png") } : nil })
        if let why = made.problems.first { throw MeetingStore.ImportError(errorDescription: why) }
    }

    // MARK: subtitles

    /// Pieces of at most two lines of 42 letters, with the time divided by the letters. The speaker is named where it changes.
    static func srt(_ t: MeetingTranscript) -> String {
        func stamp(_ s: Double) -> String {
            let ms = Int((max(s, 0) * 1_000).rounded())
            return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1_000 % 60, ms % 1_000)
        }
        var o = "", n = 0, last = ""
        for s in t.segments {
            let words = flat((s.speaker == last ? "" : t.name(s.speaker) + ": ") + s.text).components(separatedBy: " ")
            last = s.speaker
            var rows: [String] = []
            for w in words { if let l = rows.last, l.count + w.count + 1 <= 42 { rows[rows.count - 1] = l + " " + w } else { rows.append(w) } }
            let all = Double(max(rows.reduce(0) { $0 + $1.count }, 1)), length = max(s.end - s.start, 0.5)
            var at = s.start
            for i in stride(from: 0, to: rows.count, by: 2) {
                let part = rows[i..<min(i + 2, rows.count)], end = at + length * Double(part.reduce(0) { $0 + $1.count }) / all
                n += 1
                o += "\(n)\n\(stamp(at)) --> \(stamp(end))\n\(part.joined(separator: "\n"))\n\n"
                at = end
            }
        }
        return o
    }

    // MARK: PDF

    /// A4 pages with numbers, after a page with the picture. A very high picture gets a page of its own height: on A4 its
    /// letters would be too small.
    @MainActor static func pdf(_ lines: [Line], picture: Infographic? = nil) -> Data? {
        let text = NSMutableAttributedString()
        func font(_ size: CGFloat, _ weight: String = "Regular") -> NSFont { NSFont(name: "AvenirNext-" + weight, size: size) ?? .systemFont(ofSize: size) }
        func style(before: CGFloat, after: CGFloat, indent: CGFloat = 0) -> NSParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.paragraphSpacingBefore = before
            p.paragraphSpacing = after
            p.lineSpacing = 2
            p.headIndent = indent
            p.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
            p.hyphenationFactor = 0.9
            return p
        }
        // a heading or a name does not stand alone at the bottom of a page
        let withNext = NSAttributedString.Key("withNext")
        func add(_ s: String, _ f: NSFont, _ p: NSParagraphStyle, _ c: NSColor = .black, stays: Bool = false) {
            text.append(NSAttributedString(string: s, attributes: [.font: f, .paragraphStyle: p, .foregroundColor: c, withNext: stays]))
        }
        let grey = NSColor(white: 0.38, alpha: 1)
        for l in lines {
            switch l {
            case .title(let s): add(s + "\n", font(24, "Bold"), style(before: 0, after: 4))
            case .small(let s): add(s + "\n", font(9.5), style(before: 4, after: 10), grey)
            case .heading(let s): add(s + "\n", font(15, "DemiBold"), style(before: 14, after: 5), stays: true)
            case .lead(let s): add(s + "\n", font(12, "DemiBold"), style(before: 2, after: 6))
            case .strong(let s): add(s + "\n", font(11, "DemiBold"), style(before: 6, after: 3), stays: true)
            case .body(let s): add(s + "\n", font(11), style(before: 0, after: 6))
            case .said(let who, let at, let s):
                let p = style(before: 6, after: 1)
                add(who, font(11, "DemiBold"), p, stays: true)
                add("  " + at + "\n", font(9.5), p, grey, stays: true)
                add(s + "\n", font(11), style(before: 0, after: 6))
            case .point(let done, let lead, let s, let after):
                let p = style(before: 0, after: 4, indent: 18)
                add((done.map { $0 ? "☑" : "☐" } ?? "•") + "\t", font(11), p)
                if !lead.isEmpty { add(lead + ": ", font(11, "DemiBold"), p) }
                add(s, font(11), p)
                add((after.isEmpty ? "" : " " + after) + "\n", font(9.5), p, grey)
            }
        }
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let to = CGDataConsumer(data: data), let c = CGContext(consumer: to, mediaBox: &box, nil) else { return nil }
        let setter = CTFramesetterCreateWithAttributedString(text)
        var at = 0, page = 1
        if let picture {
            ImageRenderer(content: InfographicView(info: picture)).render { size, draw in
                let fits = min((box.width - 40) / size.width, (box.height - 40) / size.height), small = fits * size.width < box.width * 0.6
                let scale = small ? box.width / size.width : fits
                var own = small ? CGRect(x: 0, y: 0, width: box.width, height: size.height * scale) : box
                c.beginPDFPage([kCGPDFContextMediaBox as String: Data(bytes: &own, count: MemoryLayout<CGRect>.size)] as CFDictionary)
                c.translateBy(x: (own.width - size.width * scale) / 2, y: (own.height - size.height * scale) / 2)
                c.scaleBy(x: scale, y: scale)
                draw(c)
                c.endPDFPage()
            }
            page = 2
        }
        while at < text.length {
            c.beginPDFPage(nil)
            let paper = CGPath(rect: box.insetBy(dx: 60, dy: 64), transform: nil)
            var frame = CTFramesetterCreateFrame(setter, CFRange(location: at, length: 0), paper, nil)
            let full = CTFrameGetVisibleStringRange(frame).length
            var length = full
            while length > 0, at + length < text.length, text.attribute(withNext, at: at + length - 1, effectiveRange: nil) as? Bool == true { length -= 1 }
            if length > 0, length < full { frame = CTFramesetterCreateFrame(setter, CFRange(location: at, length: length), paper, nil) }
            CTFrameDraw(frame, c)
            let number = CTLineCreateWithAttributedString(NSAttributedString(string: "\(page)", attributes: [.font: font(9), .foregroundColor: grey]))
            c.textPosition = CGPoint(x: box.midX - 3, y: 34)
            CTLineDraw(number, c)
            c.endPDFPage()
            let drawn = CTFrameGetVisibleStringRange(frame).length
            guard drawn > 0 else { break }
            at += drawn
            page += 1
        }
        c.closePDF()
        return data as Data
    }

    // MARK: where it goes

    static func fileName(_ title: String) -> String {
        let bare = flat(title.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-"))
        let safe = String(bare.drop { $0 == "." }.prefix(120))
        return safe.isEmpty ? L("Gesprek") : safe
    }

    /// A folder that macOS sends to iCloud, or another cloud's folder.
    static func isCloud(_ url: URL) -> Bool {
        let folder = url.deletingLastPathComponent().resolvingSymlinksInPath()
        if FileManager.default.isUbiquitousItem(at: folder) { return true }
        return ["/Library/Mobile Documents/", "/Library/CloudStorage/"].contains { (folder.path + "/").contains($0) }
    }

    /// Asks where, and warns when that place leaves this Mac. Nil: not now.
    @MainActor static func place(_ title: String, _ ending: String) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: ending) ?? .data]
        panel.nameFieldStringValue = fileName(title) + "." + ending
        guard panel.runModal() == .OK, let url = panel.url, mayGo(url) else { return nil }
        return url
    }

    @MainActor static func mayGo(_ url: URL) -> Bool {
        !isCloud(url) || Confirm.ask(L("Naar een map in de cloud?"), L("Deze map wordt gekopieerd naar iCloud of een andere clouddienst. Het gesprek blijft dan niet alleen op deze Mac."),
                                     yes: L("Toch bewaren"), destructive: false)
    }

    @MainActor static func write(_ format: Format, _ m: Meeting, report r: MeetingReport?, transcript t: MeetingTranscript?, sound: URL?, others: URL? = nil, to url: URL) async throws {
        func put(_ data: Data?) throws {
            guard let data else { throw MeetingStore.ImportError(errorDescription: L("Het bestand kon niet worden gemaakt.")) }
            try data.write(to: url, options: .atomic)
        }
        switch format {
        case .word: if let r { try word(r, m, t, to: url) }
        case .pdf: if let r { try put(pdf(lines(r, m, t) + (t.map { lines($0, m) } ?? []), picture: Infographic(r, meeting: m, transcript: t))) }
        case .picture: if let r { try put(InfographicImage.png(Infographic(r, meeting: m, transcript: t))) }
        case .markdown:
            var text = r.map { markdown(lines($0, m, t)) } ?? "# \(flat(m.title))\n\n*\(facts(m, t))*\n"
            if let t { text += "\n" + markdown(lines(t, m)) }
            try put(Data(text.utf8))
        case .subtitles: if let t { try put(Data(srt(t).utf8)) }
        case .sound:
            guard let sound else { return }
            try await Task.detached {
                // beside it first: what stood there goes only when the new one is whole
                let part = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString)." + url.pathExtension)
                defer { try? FileManager.default.removeItem(at: part) }
                if sound.pathExtension == "caf" || others != nil { try MeetingAudio.compress(sound, with: others, to: part) } else { try FileManager.default.copyItem(at: sound, to: part) }
                if FileManager.default.fileExists(atPath: url.path) { _ = try FileManager.default.replaceItemAt(url, withItemAt: part) }
                else { try FileManager.default.moveItem(at: part, to: url) }
            }.value
        }
    }
}
