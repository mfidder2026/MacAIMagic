// Renders the MacAIMagic app icon into an .iconset folder: swift make_icon.swift <out.iconset> [--test]
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let test = CommandLine.arguments.contains("--test")
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let inset = s * 0.09
    let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let path = NSBezierPath(roundedRect: rect, xRadius: s * 0.2, yRadius: s * 0.2)
    NSGradient(colors: [NSColor(red: 0.20, green: 0.33, blue: 0.98, alpha: 1),
                        NSColor(red: 0.09, green: 0.12, blue: 0.42, alpha: 1)])!.draw(in: path, angle: -60)
    let cfg = NSImage.SymbolConfiguration(pointSize: s * 0.42, weight: .semibold)
        .applying(.init(paletteColors: [.white]))
    if let sym = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
        let size = sym.size
        sym.draw(in: NSRect(x: (s - size.width) / 2, y: (s - size.height) / 2 + s * 0.02, width: size.width, height: size.height))
    }
    if test {
        // the test version: an orange band with its name along the bottom
        path.addClip()
        NSColor(red: 0.96, green: 0.50, blue: 0.10, alpha: 1).setFill()
        let band = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s * 0.24)
        band.fill()
        let text = NSAttributedString(string: "TEST", attributes: [.font: NSFont.systemFont(ofSize: s * 0.17, weight: .heavy), .foregroundColor: NSColor.white])
        text.draw(at: NSPoint(x: (s - text.size().width) / 2, y: band.midY - text.size().height / 2))
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try render(base).write(to: out.appendingPathComponent("icon_\(base)x\(base).png"))
    try render(base * 2).write(to: out.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
