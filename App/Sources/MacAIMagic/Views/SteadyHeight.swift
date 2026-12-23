import SwiftUI

/// Keeps the height its content had while `active`: an answer that is being written does not become shorter. The chat
/// holds on to its end, so each time something in the answer folded or went away (a thought that was done, a line of
/// progress) the whole conversation fell down, and rose again at the next word. The room stays, and what comes next
/// fills it. More than `most` is given back: a long piece that folds must not leave an empty screen.
struct SteadyHeight: Layout {
    var active: Bool
    var most: CGFloat = 160

    struct Cache { var width: CGFloat = -1, height: CGFloat = 0 }
    func makeCache(subviews: Subviews) -> Cache { Cache() }
    /// The default starts anew at every change of the content, which is just when the height must be remembered.
    func updateCache(_ cache: inout Cache, subviews: Subviews) {}

    /// The height to take: at least what it was, but never more than `most` above what is needed.
    static func height(needed: CGFloat, before: CGFloat, most: CGFloat) -> CGFloat { max(needed, min(before, needed + most)) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        guard let view = subviews.first else { return .zero }
        var size = view.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        // only the width it is really laid out at: a stack also asks for the smallest and the largest size
        guard active, let width = proposal.width, width > 1, width.isFinite else { return size }
        if abs(width - cache.width) > 0.5 { cache = Cache(width: width, height: 0) }
        size.height = Self.height(needed: size.height, before: cache.height, most: most)
        cache.height = size.height
        return size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

/// The thinking as it is written: always the same number of lines, so the box stands still. A long line is broken at
/// the words, from its start: what is on screen keeps its place while the model goes on.
struct LiveThought: View {
    let text: String

    var body: some View {
        // the lines that give the box its height; the text itself lies over them
        Text(String(repeating: "\n", count: PartView.gistLines - 1) + " ")
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay {
                GeometryReader { geo in
                    // a letter of the caption font is some 5.5 points wide on average, a little less in Dutch prose
                    let lines = Self.lines(text, columns: Int(geo.size.width / 5.6))
                    Text(lines.joined(separator: "\n")).lineLimit(PartView.gistLines).frame(width: geo.size.width, alignment: .topLeading)
                }
            }
            .clipped()
            .accessibilityHidden(true)      // it changes several times a second; the button above opens the whole thought
    }

    /// The last lines of a text, broken at words after at most `columns` characters. Only the end of a long text is
    /// looked at, from a place that moves in large steps: were it to move with every word, all breaks would move too.
    nonisolated static func lines(_ text: String, columns: Int, count: Int = PartView.gistLines) -> [String] {
        let columns = max(20, columns), step = 4000
        var part = text[...]
        let size = text.utf8.count
        if size > 2 * step {
            var at = text.utf8.index(text.startIndex, offsetBy: (size / step - 1) * step)
            while at < text.endIndex, at.samePosition(in: text) == nil { at = text.utf8.index(after: at) }
            part = text[at...]
            if let space = part.firstIndex(where: \.isWhitespace) { part = part[space...] }
        }
        var out: [String] = []
        for raw in part.split(whereSeparator: \.isNewline) {
            var line = "", width = 0
            for word in raw.split(whereSeparator: \.isWhitespace) {
                var word = word, length = word.count
                if width > 0, width + 1 + length > columns { out.append(line); line = ""; width = 0 }
                while length > columns { out.append(String(word.prefix(columns))); word = word.dropFirst(columns); length -= columns }
                if width > 0 { line += " "; width += 1 }
                line += word
                width += length
            }
            if width > 0 { out.append(line) }
        }
        return Array(out.suffix(count))
    }
}
