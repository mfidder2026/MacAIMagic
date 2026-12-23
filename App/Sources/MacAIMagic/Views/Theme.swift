import AppKit
import SwiftUI

enum Theme {
    static let accent = Color(red: 0.36, green: 0.48, blue: 1.0)          // electric blue
    static let violet = Color(red: 0.62, green: 0.36, blue: 1.0)
    static let cyan = Color(red: 0.20, green: 0.86, blue: 0.95)
    static let pink = Color(red: 1.0, green: 0.36, blue: 0.68)
    static let mint = Color(red: 0.30, green: 0.95, blue: 0.62)
    static let amber = Color(red: 1.0, green: 0.72, blue: 0.25)
    static let night = Color(red: 0.035, green: 0.04, blue: 0.09)
    /// The cards' frosted look as a fixed colour. A material blurs what lies behind it again whenever anything in the
    /// window changes, on the GPU the model needs (with a spinner on screen GLM-5.3-Flash Compact wrote 8 instead of
    /// 22 tokens/s, M3 Max); over the still, already soft background a light tint looks nearly the same.
    static let glass = Color(red: 0.55, green: 0.58, blue: 0.75).opacity(0.10)

    static let brand = LinearGradient(colors: [accent, violet, pink], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let cool = LinearGradient(colors: [cyan, accent], startPoint: .leading, endPoint: .trailing)
    static let userBubble = LinearGradient(colors: [accent.opacity(0.55), violet.opacity(0.45)], startPoint: .topLeading, endPoint: .bottomTrailing)

    /// The colour of an engine's state, in the status pill and on the model chip: green runs, amber loads, pink failed,
    /// blue unloads, grey off. (A family colour on the chip read as "not loaded".)
    static func status(_ s: EngineController.State) -> Color {
        switch s {
        case .running: return mint
        case .starting: return amber
        case .failed: return pink
        case .stopping: return Color(red: 0.4, green: 0.6, blue: 1.0)
        case .stopped: return Color(white: 0.55)
        }
    }

    /// What that state means, as a tooltip.
    static func statusText(_ s: EngineController.State) -> String {
        switch s {
        case .running: return L("Model geladen")
        case .starting(let message): return message
        case .failed: return L("Engine fout")
        case .stopping: return L("Model ontladen…")
        case .stopped: return L("Model niet geladen")
        }
    }

    static func family(_ f: String) -> Color { f == "glm" ? mint : (f == "qwen" ? amber : accent) }
    static func familyGradient(_ f: String) -> LinearGradient {
        switch f {
        case "glm": return LinearGradient(colors: [mint, cyan], startPoint: .topLeading, endPoint: .bottomTrailing)
        case "qwen": return LinearGradient(colors: [amber, pink], startPoint: .topLeading, endPoint: .bottomTrailing)
        default: return LinearGradient(colors: [accent, violet], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

/// Soft colour blobs behind everything. Still by default (a moving, brightening background is busy);
/// "Bewegende achtergrond" in the settings lets them drift and light up while the model writes.
///
/// The still background takes nothing that changes, so SwiftUI draws it once. It used to take the writing speed (only
/// used when animated): that changed twice a second while a model wrote, and every change drew the blurred canvas of the
/// whole window again. One such drawing keeps the M3 Max's GPU at ~80% for over a second, and the model shares that GPU:
/// in Vergelijken GLM-5.3-Flash Compact wrote 4.2 tokens/s instead of 22.
struct AuroraBackground: View {
    @AppStorage("animatedBackground") private var animated = false

    var body: some View {
        Group {
            if animated { MovingAurora() }
            else if let still = Self.still { Image(nsImage: still).resizable().interpolation(.medium).accessibilityHidden(true) }
            else { AuroraCanvas(t: 0, energy: 0) }
        }
        .ignoresSafeArea()
    }

    /// The still background as a picture, blurred once. Drawn as a Canvas, its full-window blur was worked out again
    /// whenever anything in the window changed (a spinner, the live dashboard twice a second), on the GPU the model
    /// needs: GLM-5.3-Flash Compact wrote 4-5 tokens/s in Vergelijken with the window visible, 22 with it hidden
    /// (M3 Max). Stretched to the window it looks the same: it is all soft colour.
    @MainActor private static let still: NSImage? = {
        let r = ImageRenderer(content: AuroraCanvas(t: 0, energy: 0).frame(width: 1440, height: 900))
        r.scale = 1
        return r.nsImage
    }()
}

/// The moving background, with the live writing speed as its energy (0…1).
private struct MovingAurora: View {
    @EnvironmentObject var metrics: LiveMetrics

    var body: some View {
        let energy = min((metrics.current?.tokensPerSec ?? 0) / 20, 1)
        TimelineView(.animation(minimumInterval: 1 / 30)) { tl in
            AuroraCanvas(t: tl.date.timeIntervalSinceReferenceDate * (0.05 + 0.10 * energy), energy: energy)
        }
    }
}

private struct AuroraCanvas: View, Equatable {
    var t: Double
    var energy: Double

    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.night))
            let blobs: [(Color, Double, Double, Double)] = [
                (Theme.accent, 0.0, 0.55, 0.9), (Theme.violet, 2.1, 0.45, 0.8),
                (Theme.cyan, 4.2, 0.35, 0.6), (Theme.pink, 5.3, 0.30, 0.5),
            ]
            ctx.addFilter(.blur(radius: min(size.width, size.height) * 0.12))
            for (color, phase, radius, strength) in blobs {
                let x = size.width * (0.5 + 0.38 * sin(t * 0.9 + phase))
                let y = size.height * (0.5 + 0.34 * cos(t * 0.7 + phase * 1.3))
                let r = min(size.width, size.height) * radius
                let rect = CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)
                ctx.fill(Path(ellipseIn: rect), with: .color(color.opacity((0.16 + 0.14 * energy) * strength)))
            }
        }
    }
}

/// A frosted glass card with a soft gradient edge.
struct GlassCard<Content: View>: View {
    var title: String? = nil
    var icon: String? = nil
    var glow: Color = Theme.accent
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                HStack(spacing: 8) {
                    if let icon {
                        Image(systemName: icon).font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(glow).frame(width: 24, height: 24)
                            .background(glow.opacity(0.15), in: RoundedRectangle(cornerRadius: 7))
                    }
                    Text(title).font(.system(.headline, design: .rounded))
                }
            }
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.glass, in: RoundedRectangle(cornerRadius: 18))
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .stroke(LinearGradient(colors: [glow.opacity(0.55), .white.opacity(0.06), glow.opacity(0.15)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
        )
        .shadow(color: glow.opacity(0.12), radius: 18, y: 6)
    }
}

/// A ring gauge with an angular gradient and a glowing tip.
struct GaugeRing: View {
    var value: Double           // current
    var maximum: Double
    var label: String
    var unit: String
    var gradient = AngularGradient(colors: [Theme.cyan, Theme.accent, Theme.violet, Theme.pink, Theme.cyan], center: .center)
    var size: CGFloat = 200
    /// Springs and glows. Off in the sidebar: there every new sample (twice a second while a model runs) started an
    /// animation, and each of its frames made macOS redraw the glass sidebar on the GPU the model uses
    /// (GLM-5.3-Flash Compact in Vergelijken: 4-8 tokens/s, 20.5 with the sidebar hidden, M3 Max).
    var lively = true

    var body: some View {
        let fraction = min(max(value / maximum, 0), 1)
        ZStack {
            Circle().stroke(.white.opacity(0.06), style: StrokeStyle(lineWidth: size * 0.075))
            Circle()
                .trim(from: 0, to: fraction * 0.999)
                .stroke(gradient, style: StrokeStyle(lineWidth: size * 0.075, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: Theme.accent.opacity(lively ? 0.8 : 0), radius: lively ? 10 : 0)
                .animation(lively ? .spring(response: 0.6, dampingFraction: 0.8) : nil, value: fraction)
            // the number in the very middle of the ring, what belongs to it below that
            Text(value, format: .number.precision(.fractionLength(1)))
                .font(.system(size: size * 0.26, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: size * 0.72)
                .contentTransition(lively ? .numericText(value: value) : .identity)
                .animation(lively ? .snappy : nil, value: value)
                .foregroundStyle(Theme.cool)
                .overlay(alignment: .bottom) {
                    VStack(spacing: 2) {
                        Text(unit).font(.system(size: size * 0.07, weight: .medium, design: .rounded)).foregroundStyle(.secondary)
                        if !label.isEmpty {
                            Text(label).font(.system(size: size * 0.065, weight: .semibold, design: .rounded)).foregroundStyle(.tertiary)
                        }
                    }
                    .fixedSize()
                    .alignmentGuide(.bottom) { $0[.top] }
                }
        }
        .frame(width: size, height: size)
    }
}

/// A moving highlight across text or a shape ("the model is busy").
struct Shimmer: ViewModifier {
    var active: Bool
    @State private var phase: CGFloat = -1
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        content
            .overlay {
                if active && !still {
                    GeometryReader { geo in
                        LinearGradient(colors: [.clear, .white.opacity(0.55), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: geo.size.width * 0.5)
                            .offset(x: phase * geo.size.width * 1.5)
                            .blendMode(.plusLighter)
                    }
                    .mask(content)
                    .onAppear {
                        withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) { phase = 1 }
                    }
                }
            }
    }
}

extension View {
    func shimmer(_ active: Bool) -> some View { modifier(Shimmer(active: active)) }
}

/// A pulsing glow ring around the assistant avatar while it writes (nothing at all otherwise). Core Animation runs it
/// (see TurningGradient).
struct PulseRing: View {
    var active: Bool

    var body: some View {
        if active { PulseLayer() }
    }
}

private struct PulseLayer: NSViewRepresentable {
    func makeNSView(context: Context) -> PulseView { PulseView() }
    func updateNSView(_ view: PulseView, context: Context) {}

    final class PulseView: NSView {
        private let gradient = CAGradientLayer(), ring = CAShapeLayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            gradient.colors = [Theme.accent, Theme.violet, Theme.pink].map { NSColor($0).cgColor }
            gradient.startPoint = CGPoint(x: 0, y: 1)
            gradient.endPoint = CGPoint(x: 1, y: 0)
            ring.fillColor = nil
            ring.strokeColor = NSColor.black.cgColor
            ring.lineWidth = 2
            gradient.mask = ring
            layer?.addSublayer(gradient)
        }
        required init?(coder: NSCoder) { fatalError() }
        // only to look at: clicks go to what is underneath
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            gradient.frame = bounds
            ring.frame = bounds
            ring.path = CGPath(ellipseIn: bounds.insetBy(dx: 1, dy: 1), transform: nil)
            CATransaction.commit()
            start()
        }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); start() }

        private func start() {
            guard window != nil, gradient.animation(forKey: "pulse") == nil else { return }
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { gradient.opacity = 0.6; return }
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 1; scale.toValue = 1.45
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.9; fade.toValue = 0
            let group = CAAnimationGroup()
            group.animations = [scale, fade]
            group.duration = 1.2
            group.repeatCount = .infinity
            group.isRemovedOnCompletion = false
            gradient.opacity = 0
            gradient.add(group, forKey: "pulse")
        }
    }
}

/// An angular gradient that turns: in a circle (`edge` nil) or as the edge of a rounded rectangle. The gradient is
/// drawn once into an image, and Core Animation turns it in the window server. Drawn by SwiftUI 30 times a second, the
/// gradients took a quarter to half of the app's main thread while a model wrote (measured on the M3 Max with a test
/// window: the old edge, two marks and two rings ±25% of a core, this way ±0%).
/// With "Reduce motion" on in macOS it stands still.
struct TurningGradient: NSViewRepresentable {
    var colors: [Color]
    var period: Double
    var edge: CGFloat? = nil
    var lineWidth: CGFloat = 2

    func makeNSView(context: Context) -> TurnView {
        let v = TurnView()
        v.colors = colors
        v.period = period
        v.edge = edge
        v.lineWidth = lineWidth
        return v
    }
    func updateNSView(_ view: TurnView, context: Context) {}

    final class TurnView: NSView {
        var colors: [Color] = []
        var period = 4.0
        var edge: CGFloat?
        var lineWidth: CGFloat = 2
        private let spin = CALayer(), shape = CAShapeLayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.addSublayer(spin)
        }
        required init?(coder: NSCoder) { fatalError() }
        // only to look at: clicks go to the text field underneath
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            let b = bounds
            guard b.width > 0, b.height > 0 else { return }
            let d = ceil(hypot(b.width, b.height))
            CATransaction.begin(); CATransaction.setDisableActions(true)
            if spin.bounds.width != d || spin.contents == nil {
                spin.bounds = CGRect(x: 0, y: 0, width: d, height: d)
                let scale = window?.backingScaleFactor ?? 2
                spin.contentsScale = scale
                spin.contents = Self.conic(colors, size: d, scale: scale)
            }
            spin.position = CGPoint(x: b.midX, y: b.midY)
            if let r = edge {
                shape.fillColor = nil
                shape.strokeColor = NSColor.black.cgColor
                shape.lineWidth = lineWidth
                let inset = lineWidth / 2
                shape.path = CGPath(roundedRect: b.insetBy(dx: inset, dy: inset), cornerWidth: max(r - inset, 0),
                                    cornerHeight: max(r - inset, 0), transform: nil)
            } else {
                shape.fillColor = NSColor.black.cgColor
                shape.path = CGPath(ellipseIn: b, transform: nil)
            }
            shape.frame = b
            layer?.mask = shape
            CATransaction.commit()
            start()
        }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); start() }

        private func start() {
            guard window != nil, spin.contents != nil, spin.animation(forKey: "turn") == nil,
                  !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = 0
            turn.toValue = -2 * Double.pi       // clockwise, as before
            turn.duration = period
            turn.repeatCount = .infinity
            turn.isRemovedOnCompletion = false
            spin.add(turn, forKey: "turn")
        }

        /// The gradient once, as an image: the same AngularGradient SwiftUI drew before.
        @MainActor static func conic(_ colors: [Color], size: CGFloat, scale: CGFloat) -> CGImage? {
            let r = ImageRenderer(content: Circle().fill(AngularGradient(colors: colors, center: .center)).frame(width: size, height: size))
            r.scale = scale
            return r.cgImage
        }
    }
}

/// The app mark: a gradient orb with sparkles; it only turns while the model writes (an endless animation keeps the
/// window server busy and the fans spinning).
struct BrandMark: View {
    var size: CGFloat = 30
    var active = false

    var body: some View {
        ZStack {
            if active {
                TurningGradient(colors: Self.colors, period: 3)
            } else {
                Circle().fill(AngularGradient(colors: Self.colors, center: .center))
            }
            Circle().fill(Theme.night.opacity(0.35)).padding(size * 0.08)
            Image(systemName: "sparkles").font(.system(size: size * 0.45, weight: .bold)).foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        // the shadow on a still circle under the mark: on the turning one it was worked out again every frame
        .background(Circle().fill(Theme.violet).shadow(color: Theme.violet.opacity(active ? 0.9 : 0.4), radius: active ? 12 : 6))
    }

    static let colors = [Theme.accent, Theme.violet, Theme.pink, Theme.cyan, Theme.accent]
}

extension UInt64 {
    var gbShort: String { String(format: "%.0f GB", Double(self) / 1e9) }
}
