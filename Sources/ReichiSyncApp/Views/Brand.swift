import AppKit
import SwiftUI
import ReichiSyncCore

// MARK: - Farben und Maße (reichi.cloud Brand Kit)

/// Farben, Schriften und Maße aus dem reichi.cloud Brand Kit. Die Oberfläche ist für
/// Dunkel entworfen (Night/Panel/Paper) und hat eine helle Entsprechung (Daylight/Ink).
enum Theme {
    static let radius: CGFloat = 4

    /// Night / Daylight – Grundfläche.
    static let background = dynamic(light: 0xF5F2EB, dark: 0x0B0B0E)
    /// Panel – Karten und Seitenleiste.
    static let panel = dynamic(light: 0xFBF9F5, dark: 0x111115)
    /// Panel Raised – erhöhte Flächen und Hover.
    static let raised = dynamic(light: 0xECE8DF, dark: 0x18181E)
    /// Paper / Ink – Text.
    static let ink = dynamic(light: 0x15151A, dark: 0xF3EFE7)
    static let inkSecondary = dynamic(light: 0x55524C, dark: 0xB9B3A8)
    static let inkTertiary = dynamic(light: 0x7A766E, dark: 0x8F8A80)
    /// Cloud Blue (auf Hell: Cloud Blue Deep).
    static let accent = dynamic(light: 0x2563D9, dark: 0x4D8DFF)
    static let accentHover = dynamic(light: 0x1D54BD, dark: 0x6EA3FF)
    /// Text auf Akzentflächen.
    static let onAccent = dynamic(light: 0xFFFFFF, dark: 0x0B0B0E)
    /// Cloud Blue des Logos – in beiden Erscheinungsbildern gleich.
    static let brandBlue = Color(red: 0x4D / 255, green: 0x8D / 255, blue: 1)
    /// Signal Green – alles in Ordnung.
    static let ok = dynamic(light: 0x2E9A4B, dark: 0x7BD88F)
    static let warning = dynamic(light: 0xA86400, dark: 0xF0B45A)
    static let danger = dynamic(light: 0xC8321F, dark: 0xFF6B5E)
    static let line = dynamic(light: 0x15151A, dark: 0xF3EFE7, alpha: 0.12)
    static let lineStrong = dynamic(light: 0x15151A, dark: 0xF3EFE7, alpha: 0.28)

    static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    private static func dynamic(light: UInt32, dark: UInt32, alpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let value = isDark ? dark : light
            return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                           blue: CGFloat(value & 0xFF) / 255, alpha: alpha)
        })
    }
}

extension SyncHealth {
    /// Farbliche Zuordnung der Zustände (immer zusammen mit Text verwendet).
    var tint: Color {
        switch self {
        case .synced: return Theme.ok
        case .syncing, .setupRequired: return Theme.accent
        case .offline, .paused: return Theme.inkTertiary
        case .conflicts, .attention: return Theme.warning
        }
    }
}

// MARK: - Bildmarke

/// Geometrie der reichi.cloud-Bildmarke im Raster 100 × 100: Familien-Sechseck, Wolke und
/// der ausgesparte Upload-Pfeil.
enum MarkGeometry {
    static let arrowLineWidth: CGFloat = 4.4

    static func hexagon() -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 92.31, y: 24.01))
        path.addLine(to: CGPoint(x: 51.35, y: 0.36))
        path.addCurve(to: CGPoint(x: 48.65, y: 0.36), control1: CGPoint(x: 50.51, y: -0.12), control2: CGPoint(x: 49.49, y: -0.12))
        path.addLine(to: CGPoint(x: 7.69, y: 24.01))
        path.addCurve(to: CGPoint(x: 6.33, y: 26.35), control1: CGPoint(x: 6.84, y: 24.48), control2: CGPoint(x: 6.33, y: 25.38))
        path.addLine(to: CGPoint(x: 6.33, y: 73.65))
        path.addCurve(to: CGPoint(x: 7.69, y: 75.99), control1: CGPoint(x: 6.33, y: 74.62), control2: CGPoint(x: 6.84, y: 75.51))
        path.addLine(to: CGPoint(x: 48.65, y: 99.64))
        path.addCurve(to: CGPoint(x: 51.35, y: 99.64), control1: CGPoint(x: 49.49, y: 100.12), control2: CGPoint(x: 50.51, y: 100.12))
        path.addLine(to: CGPoint(x: 92.31, y: 75.99))
        path.addCurve(to: CGPoint(x: 93.67, y: 73.65), control1: CGPoint(x: 93.16, y: 75.52), control2: CGPoint(x: 93.67, y: 74.62))
        path.addLine(to: CGPoint(x: 93.67, y: 26.35))
        path.addCurve(to: CGPoint(x: 92.31, y: 24.01), control1: CGPoint(x: 93.67, y: 25.38), control2: CGPoint(x: 93.16, y: 24.49))
        path.closeSubpath()
        path.move(to: CGPoint(x: 83.86, y: 67.99))
        path.addCurve(to: CGPoint(x: 82.5, y: 70.33), control1: CGPoint(x: 83.86, y: 68.96), control2: CGPoint(x: 83.34, y: 69.84))
        path.addLine(to: CGPoint(x: 51.35, y: 88.32))
        path.addCurve(to: CGPoint(x: 48.65, y: 88.32), control1: CGPoint(x: 50.51, y: 88.8), control2: CGPoint(x: 49.49, y: 88.8))
        path.addLine(to: CGPoint(x: 17.5, y: 70.33))
        path.addCurve(to: CGPoint(x: 16.14, y: 67.99), control1: CGPoint(x: 16.66, y: 69.86), control2: CGPoint(x: 16.14, y: 68.96))
        path.addLine(to: CGPoint(x: 16.14, y: 32.02))
        path.addCurve(to: CGPoint(x: 17.5, y: 29.68), control1: CGPoint(x: 16.14, y: 31.05), control2: CGPoint(x: 16.66, y: 30.17))
        path.addLine(to: CGPoint(x: 48.65, y: 11.69))
        path.addCurve(to: CGPoint(x: 51.35, y: 11.69), control1: CGPoint(x: 49.49, y: 11.22), control2: CGPoint(x: 50.51, y: 11.22))
        path.addLine(to: CGPoint(x: 82.5, y: 29.68))
        path.addCurve(to: CGPoint(x: 83.86, y: 32.02), control1: CGPoint(x: 83.34, y: 30.16), control2: CGPoint(x: 83.86, y: 31.05))
        path.closeSubpath()
        return path
    }

    static func cloud() -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 33.544, y: 66.488))
        path.addCurve(to: CGPoint(x: 24.328, y: 57.777), control1: CGPoint(x: 28.650, y: 66.483), control2: CGPoint(x: 24.608, y: 62.663))
        path.addCurve(to: CGPoint(x: 32.488, y: 48.070), control1: CGPoint(x: 24.048, y: 52.891), control2: CGPoint(x: 27.626, y: 48.634))
        path.addCurve(to: CGPoint(x: 42.427, y: 35.985), control1: CGPoint(x: 32.653, y: 42.244), control2: CGPoint(x: 36.743, y: 37.271))
        path.addCurve(to: CGPoint(x: 56.600, y: 42.614), control1: CGPoint(x: 48.111, y: 34.699), control2: CGPoint(x: 53.944, y: 37.427))
        path.addCurve(to: CGPoint(x: 65.282, y: 44.167), control1: CGPoint(x: 59.579, y: 41.777), control2: CGPoint(x: 62.778, y: 42.349))
        path.addCurve(to: CGPoint(x: 69.448, y: 51.942), control1: CGPoint(x: 67.786, y: 45.985), control2: CGPoint(x: 69.321, y: 48.850))
        path.addCurve(to: CGPoint(x: 75.822, y: 59.540), control1: CGPoint(x: 73.230, y: 52.423), control2: CGPoint(x: 76.006, y: 55.732))
        path.addCurve(to: CGPoint(x: 68.744, y: 66.488), control1: CGPoint(x: 75.638, y: 63.349), control2: CGPoint(x: 72.555, y: 66.374))
        path.closeSubpath()
        return path
    }

    static func arrow() -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 50.0, y: 62.968))
        path.addLine(to: CGPoint(x: 50.0, y: 49.768))
        path.move(to: CGPoint(x: 44.192, y: 55.576))
        path.addLine(to: CGPoint(x: 50.0, y: 49.768))
        path.addLine(to: CGPoint(x: 55.808, y: 55.576))
        return path
    }
}

private struct MarkShape: Shape {
    enum Part {
        case hexagon, cloud, arrow
    }

    let part: Part

    func path(in rect: CGRect) -> Path {
        let source: CGPath
        switch part {
        case .hexagon: source = MarkGeometry.hexagon()
        case .cloud: source = MarkGeometry.cloud()
        case .arrow: source = MarkGeometry.arrow()
        }
        let scale = min(rect.width, rect.height) / 100
        let transform = CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: scale, y: scale)
        return Path(source).applying(transform)
    }
}

/// Die Bildmarke: Sechseck in Textfarbe, Wolke in Cloud Blue, Pfeil ausgespart.
struct BrandMark: View {
    var size: CGFloat = 28
    var ring: Color = Theme.ink
    var cloud: Color = Theme.brandBlue

    var body: some View {
        ZStack {
            MarkShape(part: .hexagon)
                .fill(ring, style: FillStyle(eoFill: true))
            ZStack {
                MarkShape(part: .cloud)
                    .fill(cloud)
                MarkShape(part: .arrow)
                    .stroke(Color.black, style: StrokeStyle(lineWidth: MarkGeometry.arrowLineWidth * size / 100, lineCap: .round, lineJoin: .round))
                    .blendMode(.destinationOut)
            }
            .compositingGroup()
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Wortmarke „reichi“ mit dem „.cloud“-Chip.
struct BrandWordmark: View {
    var markSize: CGFloat = 26
    var fontSize: CGFloat = 17

    var body: some View {
        HStack(spacing: 8) {
            BrandMark(size: markSize)
            HStack(spacing: 5) {
                Text("reichi")
                    .font(.system(size: fontSize, weight: .heavy))
                    .tracking(-0.4)
                    .foregroundStyle(Theme.ink)
                Text(".cloud")
                    .font(Theme.mono(fontSize * 0.62, weight: .bold))
                    .foregroundStyle(Color(red: 0x0B / 255, green: 0x0B / 255, blue: 0x0E / 255))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Theme.brandBlue, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("reichi.cloud")
    }
}

/// Symbol für die Menüleiste: die Bildmarke als Schablone, bei Bedarf mit Zustandszeichen.
///
/// Die Bilder werden einmal erzeugt und wiederverwendet. Ein bei jeder Aktualisierung neu
/// erzeugtes Bild sähe für SwiftUI jedes Mal wie eine Änderung aus und hielte die
/// Menüleiste ständig in Bewegung.
@MainActor
enum MenuBarIcon {
    private enum Badge: Hashable {
        case none, syncing, paused, attention, offline
    }

    private static var cache: [Badge: NSImage] = [:]

    static func image(for health: SyncHealth) -> NSImage {
        let badge: Badge
        switch health {
        case .synced, .setupRequired: badge = .none
        case .syncing: badge = .syncing
        case .paused: badge = .paused
        case .conflicts, .attention: badge = .attention
        case .offline: badge = .offline
        }
        if let cached = cache[badge] { return cached }
        let image = NSImage(size: NSSize(width: 21, height: 18), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(badge: badge, in: context)
            return true
        }
        image.isTemplate = true
        cache[badge] = image
        return image
    }

    private nonisolated static func draw(badge: Badge, in context: CGContext) {
        let markSize: CGFloat = 17
        context.saveGState()
        context.translateBy(x: 0.5, y: 0.5)
        context.scaleBy(x: markSize / 100, y: markSize / 100)
        context.setFillColor(NSColor.black.cgColor)
        context.addPath(MarkGeometry.hexagon())
        context.fillPath(using: .evenOdd)
        context.addPath(MarkGeometry.cloud())
        context.fillPath()
        context.setBlendMode(.clear)
        context.setLineWidth(MarkGeometry.arrowLineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.addPath(MarkGeometry.arrow())
        context.strokePath()
        context.restoreGState()

        guard badge != .none else { return }
        let center = CGPoint(x: 16, y: 13)
        // Freiraum um das Zeichen, damit es sich von der Marke abhebt.
        context.setBlendMode(.clear)
        context.fillEllipse(in: CGRect(x: center.x - 5.5, y: center.y - 5.5, width: 11, height: 11))
        context.setBlendMode(.normal)
        context.setFillColor(NSColor.black.cgColor)
        context.setStrokeColor(NSColor.black.cgColor)
        switch badge {
        case .none:
            break
        case .syncing:
            context.setLineWidth(1.6)
            context.strokeEllipse(in: CGRect(x: center.x - 3.2, y: center.y - 3.2, width: 6.4, height: 6.4))
        case .paused:
            context.fill(CGRect(x: center.x - 3, y: center.y - 3.5, width: 2.2, height: 7))
            context.fill(CGRect(x: center.x + 0.8, y: center.y - 3.5, width: 2.2, height: 7))
        case .attention:
            context.fillEllipse(in: CGRect(x: center.x - 4.2, y: center.y - 4.2, width: 8.4, height: 8.4))
            context.setBlendMode(.clear)
            context.fill(CGRect(x: center.x - 0.7, y: center.y - 2.8, width: 1.4, height: 3.4))
            context.fill(CGRect(x: center.x - 0.7, y: center.y + 1.5, width: 1.4, height: 1.4))
            context.setBlendMode(.normal)
        case .offline:
            context.setLineWidth(1.6)
            context.setLineCap(.round)
            context.move(to: CGPoint(x: center.x - 3, y: center.y - 3))
            context.addLine(to: CGPoint(x: center.x + 3, y: center.y + 3))
            context.move(to: CGPoint(x: center.x + 3, y: center.y - 3))
            context.addLine(to: CGPoint(x: center.x - 3, y: center.y + 3))
            context.strokePath()
        }
    }
}

// MARK: - Bausteine

/// Kleine Zeile über Überschriften: Linie, dann Versalien in Monospace.
struct Kicker: View {
    let text: String
    var color: Color = Theme.inkTertiary

    init(_ text: String, color: Color = Theme.inkTertiary) {
        self.text = text
        self.color = color
    }

    var body: some View {
        HStack(spacing: 8) {
            Rectangle()
                .fill(Theme.accent)
                .frame(width: 18, height: 1)
                .accessibilityHidden(true)
            Text(text.uppercased())
                .font(Theme.mono(10.5, weight: .medium))
                .tracking(1.3)
                .foregroundStyle(color)
        }
    }
}

/// Überschrift, die mit einem blauen Punkt endet.
struct BrandHeadline: View {
    let text: String
    var size: CGFloat = 26

    init(_ text: String, size: CGFloat = 26) {
        self.text = text
        self.size = size
    }

    var body: some View {
        Text(attributed)
            .font(.system(size: size, weight: .bold))
            .tracking(-0.4)
            .foregroundStyle(Theme.ink)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(text)
            .accessibilityAddTraits(.isHeader)
    }

    private var attributed: AttributedString {
        var value = AttributedString(text)
        var dot = AttributedString(".")
        dot.swiftUI.foregroundColor = Theme.accent
        value.append(dot)
        return value
    }
}

/// Karte: Panel-Fläche mit feiner Linie und 4-px-Radius.
struct CardModifier: ViewModifier {
    var padding: CGFloat = 14
    var accent: Color?

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                    .strokeBorder(accent?.opacity(0.55) ?? Theme.line, lineWidth: 1)
            )
    }
}

extension View {
    func card(padding: CGFloat = 14, accent: Color? = nil) -> some View {
        modifier(CardModifier(padding: padding, accent: accent))
    }
}

/// Schaltflächen im Markenstil.
struct BrandButtonStyle: ButtonStyle {
    enum Kind {
        case primary, secondary, quiet, danger
    }

    var kind: Kind = .secondary
    var compact = false
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12 : 13, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, compact ? 10 : 14)
            .padding(.vertical, compact ? 5 : 8)
            .foregroundStyle(foreground)
            .background(background(pressed: configuration.isPressed), in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                    .strokeBorder(border, lineWidth: 1)
            )
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }

    private var foreground: Color {
        switch kind {
        case .primary: return Theme.onAccent
        case .secondary, .quiet: return Theme.ink
        case .danger: return Theme.danger
        }
    }

    private func background(pressed: Bool) -> Color {
        let active = hovering && isEnabled
        switch kind {
        case .primary: return pressed ? Theme.accent.opacity(0.8) : (active ? Theme.accentHover : Theme.accent)
        case .secondary, .danger: return pressed || active ? Theme.raised : Theme.panel
        case .quiet: return pressed || active ? Theme.raised : Color.clear
        }
    }

    private var border: Color {
        switch kind {
        case .primary, .quiet: return Color.clear
        case .secondary: return Theme.lineStrong
        case .danger: return Theme.danger.opacity(0.5)
        }
    }
}

/// Farbiger Punkt für Zustände.
struct StatusDot: View {
    let color: Color
    var size: CGFloat = 8

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Dünner Fortschrittsbalken in Cloud Blue.
struct BrandProgressBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle().fill(Theme.line)
                Rectangle()
                    .fill(Theme.accent)
                    .frame(width: max(0, min(1, fraction)) * proxy.size.width)
            }
        }
        .frame(height: 3)
        .clipShape(RoundedRectangle(cornerRadius: 1.5, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel("Fortschritt")
        .accessibilityValue("\(Int(max(0, min(1, fraction)) * 100)) Prozent")
    }
}

/// Leerer Zustand mit Marke, Überschrift und Erklärung.
struct EmptyState<Actions: View>: View {
    let title: String
    let message: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 12) {
            BrandMark(size: 44, ring: Theme.lineStrong, cloud: Theme.lineStrong)
            BrandHeadline(title, size: 20)
            Text(message)
                .font(.callout)
                .foregroundStyle(Theme.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            actions()
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension EmptyState where Actions == EmptyView {
    init(title: String, message: String) {
        self.init(title: title, message: message) { EmptyView() }
    }
}
