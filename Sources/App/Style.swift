import SwiftUI
import AppKit

extension Color {
    static let ink = Color(red: 0.27, green: 0.31, blue: 0.82)
    static let ocean = Color(red: 0.08, green: 0.55, blue: 0.55)
    static let statusGold = Color(red: 0.79, green: 0.47, blue: 0.08)
    static let textMuted = Color(nsColor: .secondaryLabelColor)
}

struct NightSky: View {
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack {
                LinearGradient(stops: [
                    .init(color: Color(red: 0.085, green: 0.104, blue: 0.24), location: 0),
                    .init(color: Color(red: 0.15, green: 0.20, blue: 0.45), location: 0.55),
                    .init(color: Color(red: 0.38, green: 0.40, blue: 0.78), location: 1)
                ], startPoint: .topLeading, endPoint: .bottomTrailing)
                Canvas { ctx, size in
                    let x = w - 136, y = h * 0.39
                    let moon = CGPoint(x: x, y: y)
                    ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .radialGradient(
                        Gradient(colors: [.init(red: 0.55, green: 0.63, blue: 1, opacity: 0.56), .clear]),
                        center: moon, startRadius: 1, endRadius: 160))
                    for i in 1...68 {
                        let a = CGFloat((i * 79 + i * i * 5) % 353)
                        let b = CGFloat((i * 37 + i * i * 7) % 107)
                        let r = CGFloat(i % 3 == 0 ? 1.7 : 1.0)
                        ctx.fill(Path(ellipseIn: CGRect(x: w - 6 - a, y: b + 6, width: r, height: r)),
                                 with: .color(.white.opacity(i % 4 == 0 ? 0.9 : 0.45)))
                    }
                    for (dx, dy, d) in [(64, -15, 5), (-85, -13, 4), (-135, 34, 3), (35, 23, 3)] {
                        let center = CGPoint(x: x + CGFloat(dx), y: y + CGFloat(dy))
                        let radius = CGFloat(d)
                        var star = Path()
                        for k in 0..<8 {
                            let angle = CGFloat(k) * .pi / 4, length = k % 2 == 0 ? radius : radius * 0.22
                            let p = CGPoint(x: center.x + cos(angle) * length, y: center.y + sin(angle) * length)
                            if k == 0 { star.move(to: p) } else { star.addLine(to: p) }
                        }
                        star.closeSubpath()
                        ctx.fill(star, with: .color(.white.opacity(0.95)))
                    }
                    var crescent = Path()
                    crescent.move(to: CGPoint(x: x + 2, y: y - 28))
                    crescent.addCurve(to: CGPoint(x: x + 26, y: y + 10), control1: CGPoint(x: x - 10, y: y - 10), control2: CGPoint(x: x + 4, y: y + 13))
                    crescent.addCurve(to: CGPoint(x: x - 26, y: y + 5), control1: CGPoint(x: x + 15, y: y + 40), control2: CGPoint(x: x - 23, y: y + 31))
                    crescent.addCurve(to: CGPoint(x: x + 2, y: y - 28), control1: CGPoint(x: x - 29, y: y - 13), control2: CGPoint(x: x - 13, y: y - 27))
                    ctx.fill(crescent, with: .linearGradient(Gradient(colors: [.white, Color(red: 1, green: 0.87, blue: 0.66)]),
                                                            startPoint: CGPoint(x: x, y: y - 28), endPoint: CGPoint(x: x, y: y + 28)))
                    let ridges: [[(CGFloat, CGFloat)]] = [
                        [(420,0),(338,29),(315,25),(267,50),(211,29),(161,37),(88,24),(21,58),(0,51)],
                        [(370,0),(304,27),(260,12),(211,24),(176,16),(139,22),(95,14),(48,34),(0,25)],
                        [(270,0),(203,12),(132,5),(92,11),(68,8),(18,19),(0,18)]]
                    let colors: [Color] = [.white.opacity(0.11), Color(red: 0.22, green: 0.26, blue: 0.55), Color(red: 0.13, green: 0.18, blue: 0.40)]
                    for (i, ridge) in ridges.enumerated() {
                        var p = Path()
                        p.move(to: CGPoint(x: w, y: h))
                        for point in ridge { p.addLine(to: CGPoint(x: w - point.0, y: h - point.1)) }
                        p.closeSubpath()
                        ctx.fill(p, with: .color(colors[i]))
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

struct Pane<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    let content: Content
    init(@ViewBuilder _ block: () -> Content) { content = block() }
    var body: some View {
        content.background(scheme == .light ? .white : Color(nsColor: .controlBackgroundColor),
                           in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(.primary.opacity(0.075), lineWidth: 1))
            .shadow(color: .black.opacity(0.022), radius: 4, y: 2)
    }
}

struct FilledButton: ButtonStyle {
    var white = false
    var secondary = false
    var compact = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let color: Color = white ? (secondary ? .white.opacity(0.14) : .white) : (secondary ? .ink.opacity(0.1) : .ink)
        return configuration.label.font(.system(size: compact ? 12 : 13, weight: .semibold))
            .foregroundStyle(white ? (secondary ? Color.white : .ink) : (secondary ? Color.accentColor : .white))
            .padding(.horizontal, compact ? 12 : 16).frame(height: compact ? 29 : 34)
            .background(color, in: RoundedRectangle(cornerRadius: compact ? 8 : 9, style: .continuous))
            .opacity(!enabled ? 0.44 : (configuration.isPressed ? 0.68 : 1))
            .contentShape(Rectangle())
    }
}

struct Tag: View {
    let name: String
    let color: Color
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(name).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
        }
        .fixedSize().foregroundStyle(color).padding(.horizontal, 8).frame(height: 22)
        .background(color.opacity(0.105), in: Capsule())
    }
}

extension ProviderRegistry {
    func displayName(for host: Host) -> String {
        resume(for: host)?.name ?? host.rawValue
    }
}

@MainActor enum ServiceArtwork {
    private static var cache = [ProviderIcon: (light: NSImage?, dark: NSImage?)]()

    private static func image(_ resource: String, icon: ProviderIcon) -> NSImage? {
        var locations: [URL] = []
        if let root = Bundle.main.resourceURL {
            locations.append(root.appendingPathComponent("Services/" + resource))
        }
        let installed = icon.bundleID.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
        let standard = icon.app.map { URL(fileURLWithPath: "/Applications/" + $0 + ".app") }
        for root in [installed, standard].compactMap({ $0 }) {
            locations.append(root.appendingPathComponent("Contents/Resources/" + resource))
        }
        for url in locations {
            guard let icon = NSImage(contentsOf: url), icon.isValid else { continue }
            icon.isTemplate = false
            return icon
        }
        return nil
    }
    static func icon(for icon: ProviderIcon, dark: Bool) -> NSImage? {
        if cache[icon] == nil {
            let lightImage = icon.light.flatMap { image($0, icon: icon) }
            let darkImage = icon.dark.flatMap { image($0, icon: icon) }
            cache[icon] = (lightImage ?? darkImage, darkImage ?? lightImage)
        }
        return dark ? cache[icon]?.dark : cache[icon]?.light
    }
}

struct ServiceIcon: View {
    let icon: ProviderIcon
    let name: String
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme

    init(provider: any UsageProvider, size: CGFloat) {
        self.icon = provider.icon
        self.name = provider.name
        self.size = size
    }
    init(host: Host, providers: ProviderRegistry, size: CGFloat) {
        let source = providers.resume(for: host)
        let usage = source?.usage.flatMap { providers.usage(for: $0) }
        self.icon = usage?.icon ?? ProviderIcon()
        self.name = usage?.name ?? source?.name ?? host.rawValue
        self.size = size
    }
    var body: some View {
        Group {
            if let image = ServiceArtwork.icon(for: icon, dark: scheme == .dark) {
                Image(nsImage: image).renderingMode(.original).resizable()
                    .interpolation(.high).scaledToFit()
                    .frame(width: size * 1.18, height: size * 1.18)
                    .shadow(color: .black.opacity(0.12), radius: 0.8, y: 0.6)
            } else if let symbol = icon.symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
                Image(nsImage: image).resizable().scaledToFit().frame(width: size, height: size)
            } else {
                Text(String(name.prefix(1)).uppercased())
                    .font(.system(size: size * 0.52, weight: .semibold))
                    .frame(width: size, height: size)
                    .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

