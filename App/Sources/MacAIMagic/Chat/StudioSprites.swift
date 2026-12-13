import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A sprite as a grid of letters: "." is transparent, A, B and C are its colours. The Studio's image tool makes one from
/// a picture of the image model, and the agent that asked for it cleans it up and writes it in the project's own format.
struct PixelSprite: Equatable {
    var format: SpriteFormat
    /// The C64 colour (0-15) of A, B and C, as many as the format has.
    var colors: [Int]
    var rows: [String]

    /// The grid with its colours, as the agent reads it.
    var text: String {
        var out = format.legend(colors) + "\n"
        out += rows.joined(separator: "\n")
        return out
    }

    /// The sprite in the C64's own bytes: 3 per row, 63 in all. Multicolour: 00 transparent, 01 A ($D025), 10 B ($D027),
    /// 11 C ($D026); hires: 1 is the sprite's colour.
    var bytes: [UInt8] {
        var out: [UInt8] = []
        for row in rows {
            var bits: [Int] = []
            for ch in row {
                switch format.pixelWidth {
                case 2: bits += ch == "A" ? [0, 1] : ch == "B" ? [1, 0] : ch == "C" ? [1, 1] : [0, 0]
                default: bits.append(ch == "." ? 0 : 1)
                }
            }
            bits += Array(repeating: 0, count: max(0, 24 - bits.count))
            for b in 0..<3 { out.append(UInt8(bits[b * 8..<b * 8 + 8].reduce(0) { $0 << 1 | $1 })) }
        }
        return out
    }
}

/// The shape of a sprite: columns of pixels that are one or two screen pixels wide, rows and colours.
struct SpriteFormat: Equatable {
    var name: String
    var columns: Int
    var pixelWidth: Int
    var rows: Int
    var colorCount: Int

    static let c64Multicolor = SpriteFormat(name: "c64-multicolor", columns: 12, pixelWidth: 2, rows: 21, colorCount: 3)
    static let c64Hires = SpriteFormat(name: "c64-hires", columns: 24, pixelWidth: 1, rows: 21, colorCount: 1)
    static let all = [c64Multicolor, c64Hires]

    static func named(_ name: String) -> SpriteFormat? {
        let n = name.lowercased().replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: "_", with: "-")
        return all.first { $0.name == n || n.hasPrefix($0.name) }
    }

    /// Screen pixels across.
    var width: Int { columns * pixelWidth }

    func legend(_ colors: [Int]) -> String {
        let names = colors.map { "\($0) \(C64Palette.names[$0])" }
        if colorCount == 1 { return ". = transparent, A = \(names.first ?? "?") (the sprite's colour, $D027+n)" }
        return ". = transparent (00), A = \(names[0]) (01, shared $D025), B = \(names[1]) (10, the sprite's own $D027+n), C = \(names[2]) (11, shared $D026)"
    }
}

/// Pepto's PAL palette of the C64, in the order of its colour numbers.
enum C64Palette {
    static let rgb: [(Double, Double, Double)] = [
        (0, 0, 0), (255, 255, 255), (104, 55, 43), (112, 164, 178), (111, 61, 134), (88, 141, 67), (53, 40, 121), (184, 199, 111),
        (111, 79, 37), (67, 57, 0), (154, 103, 89), (68, 68, 68), (108, 108, 108), (154, 210, 132), (108, 94, 181), (149, 149, 149),
    ]
    static let names = ["black", "white", "red", "cyan", "purple", "green", "blue", "yellow",
                        "orange", "brown", "light red", "dark grey", "grey", "light green", "light blue", "light grey"]
}

/// From a picture of one object on a plain background to a sprite. Tried on FLUX.2 klein's pictures of a hero
/// (RESEARCH section 42): the object is cropped and fitted into the sprite, a cell with at least 45% of the object is
/// solid, the colours are the combination of the palette that is nearest to the object's pixels, and a cell takes the
/// colour most of its pixels have.
enum SpriteConverter {
    /// What the image model is asked: one object, flat colours, on magenta, which no sprite uses.
    static func prompt(_ description: String, format: SpriteFormat) -> String {
        "8-bit pixel art game sprite of \(description). Commodore 64 style, very low resolution, big chunky pixels, only "
            + "\(format.colorCount + 1) flat colors, no gradients, no outline glow, a single object centered and filling the frame, "
            + "on a plain solid magenta background, no text, no shadow"
    }

    /// The picture's pixels as RGB, row by row.
    struct Picture {
        var width: Int
        var height: Int
        var rgb: [(Double, Double, Double)]

        subscript(x: Int, y: Int) -> (Double, Double, Double) { rgb[y * width + x] }

        init(width: Int, height: Int, rgb: [(Double, Double, Double)]) {
            self.width = width; self.height = height; self.rgb = rgb
        }

        init?(url: URL) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            let w = image.width, h = image.height
            var data = [UInt8](repeating: 0, count: w * h * 4)
            let ok = data.withUnsafeMutableBytes { buf -> Bool in
                guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            guard ok else { return nil }
            self.init(width: w, height: h, rgb: (0..<w * h).map { (Double(data[$0 * 4]), Double(data[$0 * 4 + 1]), Double(data[$0 * 4 + 2])) })
        }
    }

    static func distance(_ a: (Double, Double, Double), _ b: (Double, Double, Double)) -> Double {
        let r = a.0 - b.0, g = a.1 - b.1, bl = a.2 - b.2
        return r * r + g * g + bl * bl
    }

    /// The sprite in a picture, or nil when the picture holds nothing but its background.
    static func convert(_ p: Picture, format: SpriteFormat) -> PixelSprite? {
        // the background: the median colour of the four corners
        var corners: [(Double, Double, Double)] = []
        let edge = min(8, p.width / 4, p.height / 4)
        for (x0, y0) in [(0, 0), (p.width - edge, 0), (0, p.height - edge), (p.width - edge, p.height - edge)] {
            for y in y0..<y0 + edge { for x in x0..<x0 + edge { corners.append(p[x, y]) } }
        }
        func median(_ v: [Double]) -> Double { let s = v.sorted(); return s[s.count / 2] }
        let bg = (median(corners.map(\.0)), median(corners.map(\.1)), median(corners.map(\.2)))
        let limit = 66.0 * 66.0
        var mask = [Bool](repeating: false, count: p.width * p.height)
        var x0 = p.width, x1 = 0, y0 = p.height, y1 = 0
        for y in 0..<p.height { for x in 0..<p.width where distance(p[x, y], bg) > limit {
            mask[y * p.width + x] = true
            x0 = min(x0, x); x1 = max(x1, x + 1); y0 = min(y0, y); y1 = max(y1, y + 1)
        } }
        guard x1 > x0, y1 > y0 else { return nil }
        let w = x1 - x0, h = y1 - y0
        // fitted into the sprite's screen pixels, centred across and standing on the bottom
        let scale = min(Double(format.width) / Double(w), Double(format.rows) / Double(h))
        let dw = max(1, Int((Double(w) * scale).rounded())), dh = max(1, Int((Double(h) * scale).rounded()))
        let ox = (format.width - dw) / 2, oy = format.rows - dh
        func area(_ r: Int, _ c: Int) -> (Range<Int>, Range<Int>)? {
            let pw = Double(format.pixelWidth)
            let fx0 = (Double(c) * pw - Double(ox)) / scale, fx1 = (Double(c + 1) * pw - Double(ox)) / scale
            let fy0 = (Double(r - oy)) / scale, fy1 = (Double(r + 1 - oy)) / scale
            let ix0 = Int(max(0, fx0)), ix1 = Int(min(Double(w), max(fx0 + 1, fx1)))
            let iy0 = Int(max(0, fy0)), iy1 = Int(min(Double(h), max(fy0 + 1, fy1)))
            guard ix1 > ix0, iy1 > iy0 else { return nil }
            return (x0 + ix0..<x0 + ix1, y0 + iy0..<y0 + iy1)
        }
        // the object's pixels, at most some 6000 of them, for the choice of colours
        var object: [(Double, Double, Double)] = []
        for y in y0..<y1 { for x in x0..<x1 where mask[y * p.width + x] { object.append(p[x, y]) } }
        if object.count > 6000 {
            let step = Double(object.count) / 6000
            object = (0..<6000).map { object[Int(Double($0) * step)] }
        }
        let dist = object.map { px in C64Palette.rgb.map { distance(px, $0) } }
        var best: [Int] = [], bestScore = Double.infinity
        for combo in combinations(16, format.colorCount) {
            let score = dist.reduce(0.0) { sum, d in sum + combo.map { d[$0] }.min()! }
            if score < bestScore { bestScore = score; best = combo }
        }
        let letters = Array("ABC")
        var rows: [String] = []
        for r in 0..<format.rows {
            var line = ""
            for c in 0..<format.columns {
                guard let (xs, ys) = area(r, c) else { line.append("."); continue }
                var votes = [Int](repeating: 0, count: best.count), covered = 0
                for y in ys { for x in xs where mask[y * p.width + x] {
                    covered += 1
                    let d = best.map { distance(p[x, y], C64Palette.rgb[$0]) }
                    votes[d.indices.min { d[$0] < d[$1] }!] += 1
                } }
                if Double(covered) < 0.45 * Double(xs.count * ys.count) { line.append("."); continue }
                line.append(letters[votes.indices.max { votes[$0] < votes[$1] }!])
            }
            rows.append(line)
        }
        return PixelSprite(format: format, colors: best, rows: rows)
    }

    /// The clean-up, without a model: a pixel with no neighbour goes, a hole inside the figure is filled, and a pixel
    /// whose four neighbours all have one other colour takes that colour. A model that thought this through took 8 minutes
    /// a sprite and still gave nothing (Qwen3.8-Flash-Next, RESEARCH section 42); this takes no time.
    static func tidy(_ sprite: PixelSprite) -> PixelSprite {
        var g = sprite.rows.map { Array($0) }
        let h = g.count, w = g.first?.count ?? 0
        func at(_ r: Int, _ c: Int) -> Character { r >= 0 && r < h && c >= 0 && c < w ? g[r][c] : "." }
        func around(_ r: Int, _ c: Int) -> [Character] { [at(r - 1, c), at(r + 1, c), at(r, c - 1), at(r, c + 1)] }
        var next = g
        for r in 0..<h { for c in 0..<w where g[r][c] != "." {
            let n = around(r, c)
            if n.allSatisfy({ $0 == "." }) { next[r][c] = "." }
            else if let first = n.first, first != ".", first != g[r][c], n.allSatisfy({ $0 == first }) { next[r][c] = first }
        } }
        g = next
        for r in 0..<h { for c in 0..<w where g[r][c] == "." {
            let n = around(r, c)
            guard !n.contains(".") else { continue }
            next[r][c] = Dictionary(grouping: n, by: { $0 }).max { $0.value.count < $1.value.count }!.key
        } }
        var out = sprite
        out.rows = next.map { String($0) }
        return out
    }

    /// Every way to pick `k` of `n`, in order.
    static func combinations(_ n: Int, _ k: Int) -> [[Int]] {
        guard k > 0 else { return [[]] }
        guard k <= n else { return [] }
        var out: [[Int]] = []
        func walk(_ start: Int, _ picked: [Int]) {
            if picked.count == k { out.append(picked); return }
            for i in start..<n { walk(i + 1, picked + [i]) }
        }
        walk(0, [])
        return out
    }

    /// The sprite as the C64 shows it, `scale` times enlarged, on the C64's blue: a PNG.
    static func png(_ s: PixelSprite, scale: Int = 8) -> Data? {
        let w = s.format.width * scale, h = s.format.rows * scale
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        func fill(_ c: (Double, Double, Double), _ rect: CGRect) {
            ctx.setFillColor(red: c.0 / 255, green: c.1 / 255, blue: c.2 / 255, alpha: 1)
            ctx.fill(rect)
        }
        fill(C64Palette.rgb[6], CGRect(x: 0, y: 0, width: w, height: h))
        for (r, row) in s.rows.enumerated() {
            for (c, ch) in row.enumerated() {
                guard let i = "ABC".firstIndex(of: ch).map({ "ABC".distance(from: "ABC".startIndex, to: $0) }), i < s.colors.count else { continue }
                let pw = s.format.pixelWidth * scale
                // CoreGraphics counts rows from the bottom
                fill(C64Palette.rgb[s.colors[i]], CGRect(x: c * pw, y: h - (r + 1) * scale, width: pw, height: scale))
            }
        }
        guard let image = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}
