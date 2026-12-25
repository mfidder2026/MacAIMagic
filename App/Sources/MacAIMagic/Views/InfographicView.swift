import SwiftUI
import UniformTypeIdentifiers

/// The picture itself: 1600 points wide, as high as it needs, always light.
struct InfographicView: View {
    let info: Infographic
    static let width: CGFloat = 1600

    private static let ink = Color(red: 0.13, green: 0.15, blue: 0.27), soft = Color(red: 0.38, green: 0.41, blue: 0.53)

    /// A font that may be put into a PDF.
    private func font(_ size: CGFloat, _ weight: String = "Regular") -> Font { .custom("AvenirNext-" + weight, fixedSize: size) }
    private func words(_ s: String) -> String { Infographic.breakable(s, info.language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 34) {
            VStack(alignment: .leading, spacing: 14) {
                Text(info.badge.uppercased()).font(font(19, "Bold")).kerning(1.6).foregroundStyle(.white)
                    .padding(.horizontal, 20).padding(.vertical, 8).background(Capsule().fill(Color(red: 0.36, green: 0.38, blue: 0.83)))
                Text(words(info.title)).font(font(58, "Bold")).fixedSize(horizontal: false, vertical: true)
                Text(words(info.subtitle)).font(font(23, "Medium")).foregroundStyle(Self.soft).fixedSize(horizontal: false, vertical: true)
                if !info.outcome.isEmpty {
                    Text(words(info.outcome)).font(font(30, "Medium")).lineSpacing(5).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
                }
            }
            if !info.tiles.isEmpty {
                HStack(alignment: .top, spacing: 24) {
                    ForEach(Array(info.tiles.enumerated()), id: \.offset) { _, t in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(words(t.value)).font(font(42, "Bold")).foregroundStyle(Color(red: 0.36, green: 0.38, blue: 0.83)).fixedSize(horizontal: false, vertical: true)
                            Text(words(t.label)).font(font(21, "Medium")).foregroundStyle(Self.soft).fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(26).background(RoundedRectangle(cornerRadius: 26).fill(.white.opacity(0.85)))
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if info.right.isEmpty { column(info.left) } else {
                HStack(alignment: .top, spacing: 28) {
                    column(info.left).frame(width: 800)
                    column(info.right).frame(width: 652)
                }
            }
            if !info.also.isEmpty {
                Text(words(L("Ook in het verslag: \(info.also.joined(separator: ", "))"))).font(font(21, "Medium")).foregroundStyle(Self.soft).fixedSize(horizontal: false, vertical: true)
            }
            Text(L("Automatisch gemaakt uit een opname, op de eigen Mac. Controleer wat belangrijk is.")).font(font(18, "Medium")).foregroundStyle(Self.soft)
        }
        .foregroundStyle(Self.ink)
        .multilineTextAlignment(.leading)
        .padding(60)
        .frame(width: Self.width, alignment: .topLeading)
        .background(LinearGradient(colors: [Color(red: 0.95, green: 0.96, blue: 1), Color(red: 1, green: 0.96, blue: 0.95)], startPoint: .topLeading, endPoint: .bottomTrailing))
        .environment(\.colorScheme, .light)
        .environment(\.dynamicTypeSize, .large)
    }

    private func column(_ cards: [Infographic.Card]) -> some View {
        VStack(alignment: .leading, spacing: 28) { ForEach(Array(cards.enumerated()), id: \.offset) { _, c in card(c) } }
    }

    private func card(_ c: Infographic.Card) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 18) {
                c.icon.path.stroke(c.tone.strong, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)).frame(width: 24, height: 24)
                    .scaleEffect(1.5).frame(width: 60, height: 60).background(RoundedRectangle(cornerRadius: 18).fill(.white.opacity(0.9)))
                Text(words(c.title)).font(font(31, "Bold")).fixedSize(horizontal: false, vertical: true).padding(.top, 9)
                Spacer(minLength: 0)
                if let s = c.status {
                    Text(s).font(font(18, "DemiBold")).foregroundStyle(c.tone.strong).fixedSize().padding(.horizontal, 14).padding(.vertical, 7)
                        .background(Capsule().fill(.white.opacity(0.9))).padding(.top, 12)
                }
            }
            ForEach(Array(c.blocks.enumerated()), id: \.offset) { _, b in block(b, c.tone) }
        }
        .padding(30)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 32).fill(c.tone.light))
    }

    @ViewBuilder private func block(_ b: Infographic.Block, _ tone: Infographic.Tone) -> some View {
        switch b {
        case .text(let s): Text(words(s)).font(font(20, "Medium")).foregroundStyle(Self.soft).fixedSize(horizontal: false, vertical: true)
        case .bullets(let all):
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(all.enumerated()), id: \.offset) { _, p in
                    HStack(alignment: .top, spacing: 14) {
                        Circle().fill(tone.strong).frame(width: 10, height: 10).padding(.top, 13)
                        (Text(p.lead.isEmpty ? "" : words(p.lead) + ": ").font(font(24, "Bold")) + Text(words(p.text)).font(font(24, "Medium")))
                            .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        case .quote(let s, let who):
            HStack(alignment: .top, spacing: 18) {
                RoundedRectangle(cornerRadius: 3).fill(tone.strong).frame(width: 6)
                VStack(alignment: .leading, spacing: 6) {
                    Text("“" + words(s) + "”").font(font(25, "MediumItalic")).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    if let who { Text(words(who)).font(font(20, "DemiBold")).foregroundStyle(tone.strong) }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        case .action(let t):
            HStack(alignment: .top, spacing: 16) {
                RoundedRectangle(cornerRadius: 7).strokeBorder(tone.strong, lineWidth: 2.5).frame(width: 28, height: 28)
                    .overlay { if t.done { Path { $0.move(to: CGPoint(x: 7, y: 14)); $0.addLine(to: CGPoint(x: 12, y: 20)); $0.addLine(to: CGPoint(x: 21, y: 8)) }
                        .stroke(tone.strong, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round)) } }
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 6) {
                    Text(words(t.text)).font(font(24, "Medium")).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    if t.who != nil || t.due != nil {
                        Text(words([t.who, t.due].compactMap { $0 }.joined(separator: "  ·  "))).font(font(20, "DemiBold")).foregroundStyle(tone.strong).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                if let d = t.day {
                    VStack(spacing: -2) {
                        Text(d.formatted(Date.FormatStyle(locale: Voice.locale).day())).font(font(28, "Bold"))
                        Text(d.formatted(Date.FormatStyle(locale: Voice.locale).month(.abbreviated))).font(font(17, "DemiBold")).foregroundStyle(tone.strong)
                    }
                    .fixedSize().frame(width: 74).padding(.vertical, 8).background(RoundedRectangle(cornerRadius: 16).fill(.white.opacity(0.9)))
                }
            }
        }
    }
}

private extension Infographic.Tone {
    var light: Color {
        switch self {
        case .blue: return Color(red: 0.87, green: 0.92, blue: 1)
        case .mint: return Color(red: 0.85, green: 0.95, blue: 0.90)
        case .peach: return Color(red: 1, green: 0.90, blue: 0.84)
        case .lilac: return Color(red: 0.92, green: 0.88, blue: 0.99)
        case .rose: return Color(red: 0.99, green: 0.88, blue: 0.92)
        case .sand: return Color(red: 0.99, green: 0.94, blue: 0.81)
        }
    }
    /// Readable on the light tone and on white.
    var strong: Color {
        switch self {
        case .blue: return Color(red: 0.13, green: 0.36, blue: 0.72)
        case .mint: return Color(red: 0.05, green: 0.42, blue: 0.30)
        case .peach: return Color(red: 0.67, green: 0.27, blue: 0.10)
        case .lilac: return Color(red: 0.40, green: 0.25, blue: 0.70)
        case .rose: return Color(red: 0.66, green: 0.16, blue: 0.36)
        case .sand: return Color(red: 0.50, green: 0.35, blue: 0.03)
        }
    }
}

/// The picture as a file. Nothing is written until the user asks for it.
@MainActor
enum InfographicImage {
    static func image(_ info: Infographic, scale: CGFloat = 2) -> CGImage? {
        let r = ImageRenderer(content: InfographicView(info: info))
        r.scale = scale
        r.isOpaque = true
        return r.cgImage
    }

    static func png(_ info: Infographic) -> Data? {
        guard let image = image(info) else { return nil }
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = NSSize(width: image.width / 2, height: image.height / 2)
        return rep.representation(using: .png, properties: [:])
    }

    /// One page of the picture's own size; the text stays text.
    static func pdf(_ info: Infographic) -> Data? {
        let data = NSMutableData()
        guard let to = CGDataConsumer(data: data) else { return nil }
        ImageRenderer(content: InfographicView(info: info)).render { size, draw in
            var box = CGRect(origin: .zero, size: size)
            guard let c = CGContext(consumer: to, mediaBox: &box, nil) else { return }
            c.beginPDFPage(nil)
            draw(c)
            c.endPDFPage()
            c.closePDF()
        }
        return data.length > 0 ? data as Data : nil
    }
}

/// The picture on the report's page.
struct InfographicCard: View {
    let report: MeetingReport
    let meeting: Meeting
    let transcript: MeetingTranscript?
    @State private var drawn: NSImage?
    @State private var large = false
    @State private var problem: String?

    private var info: Infographic { Infographic(report, meeting: meeting, transcript: transcript) }

    var body: some View {
        GlassCard(title: L("Afbeelding"), icon: "photo") {
            if let drawn {
                Button { large = true } label: {
                    Image(nsImage: drawn).resizable().scaledToFit().frame(maxHeight: 440).clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain).frame(maxWidth: .infinity).help(L("Vergroot")).accessibilityLabel(L("Afbeelding van het verslag"))
            }
            HStack(spacing: 12) {
                Button { large = true } label: { Label(L("Vergroot"), systemImage: "arrow.up.left.and.arrow.down.right") }
                Button(action: copy) { Label(L("Kopieer"), systemImage: "doc.on.doc") }
                Button { save(.png) } label: { Label(L("Bewaar als PNG…"), systemImage: "square.and.arrow.down") }
                Button { save(.pdf) } label: { Label(L("Bewaar als PDF…"), systemImage: "doc.richtext") }
            }
            .buttonStyle(.borderless)
            if let problem { Text(problem).font(.callout).foregroundStyle(Theme.amber) }
        }
        // drawn again when anything in it changed, so it is never behind the report
        .task(id: info) { draw() }
        .sheet(isPresented: $large) {
            VStack(spacing: 0) {
                ScrollView { if let drawn { Image(nsImage: drawn).resizable().scaledToFit() } }
                HStack { Spacer(); Button(L("Sluit")) { large = false }.keyboardShortcut(.cancelAction) }.padding(12)
            }
            .frame(width: 1000, height: 760)
        }
    }

    private func draw() {
        guard let image = InfographicImage.image(info, scale: 1.25) else { return }
        drawn = NSImage(cgImage: image, size: NSSize(width: Double(image.width) / 1.25, height: Double(image.height) / 1.25))
    }

    private func copy() {
        guard let png = InfographicImage.png(info) else { return failed() }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(png, forType: .png)
    }

    private func save(_ type: UTType) {
        guard let data = type == .pdf ? InfographicImage.pdf(info) : InfographicImage.png(info) else { return failed() }
        guard let url = MeetingExport.place(meeting.title, type == .pdf ? "pdf" : "png") else { return }
        do { try data.write(to: url, options: .atomic); problem = nil } catch { problem = error.localizedDescription }
    }

    private func failed() { problem = L("De afbeelding kon niet worden gemaakt.") }
}
