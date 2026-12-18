import SwiftUI

/// Claude-flavoured colours and type.
enum ClaudeTheme {
    static let orange = Color(red: 0.851, green: 0.467, blue: 0.341)      // #D97757
    static let orangeDeep = Color(red: 0.710, green: 0.341, blue: 0.227)  // #B5573A
    static let orangeSoft = Color(red: 0.941, green: 0.647, blue: 0.494)  // #F0A57E
    static let cream = Color(red: 0.961, green: 0.957, blue: 0.929)       // #F5F4ED
    static let ink = Color(red: 0.122, green: 0.118, blue: 0.114)         // #1F1E1D
    static let card = Color(red: 0.165, green: 0.161, blue: 0.153)        // #2A2927
    static let cardHigh = Color(red: 0.212, green: 0.204, blue: 0.196)
    static let stroke = Color.white.opacity(0.08)
    static let secondary = cream.opacity(0.6)
    static let tertiary = cream.opacity(0.38)
    static let green = Color(red: 0.49, green: 0.78, blue: 0.47)

    static func serif(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }

    static func sans(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .default)
    }

    static func mono(_ size: CGFloat) -> Font {
        .system(size: size, design: .monospaced)
    }
}

/// A hand-drawn sunburst spark (the Claude-ish asterisk).
struct SparkShape: Shape {
    var rays = 10

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let outer = min(rect.width, rect.height) / 2
        for i in 0..<rays {
            let angle = Double(i) / Double(rays) * 2 * .pi - .pi / 2
            let length = outer * (i.isMultiple(of: 2) ? 1.0 : 0.78)
            let width = outer * 0.17
            let dir = CGVector(dx: cos(angle), dy: sin(angle))
            let normal = CGVector(dx: -dir.dy, dy: dir.dx)
            let base = CGPoint(x: center.x + dir.dx * outer * 0.12, y: center.y + dir.dy * outer * 0.12)
            let tip = CGPoint(x: center.x + dir.dx * length, y: center.y + dir.dy * length)
            path.move(to: CGPoint(x: base.x + normal.dx * width / 2, y: base.y + normal.dy * width / 2))
            path.addLine(to: CGPoint(x: tip.x + normal.dx * width * 0.18, y: tip.y + normal.dy * width * 0.18))
            path.addQuadCurve(to: CGPoint(x: tip.x - normal.dx * width * 0.18, y: tip.y - normal.dy * width * 0.18),
                              control: CGPoint(x: tip.x + dir.dx * width * 0.4, y: tip.y + dir.dy * width * 0.4))
            path.addLine(to: CGPoint(x: base.x - normal.dx * width / 2, y: base.y - normal.dy * width / 2))
            path.closeSubpath()
        }
        path.addEllipse(in: CGRect(x: center.x - outer * 0.2, y: center.y - outer * 0.2,
                                   width: outer * 0.4, height: outer * 0.4))
        return path
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 10
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(ClaudeTheme.card))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(ClaudeTheme.stroke))
    }
}

struct CardTitle: View {
    let text: String
    var systemImage: String?

    var body: some View {
        HStack(spacing: 5) {
            if let systemImage {
                Image(systemName: systemImage).font(.system(size: 9, weight: .semibold))
            }
            Text(text.uppercased()).font(ClaudeTheme.sans(9, weight: .semibold)).tracking(0.6)
        }
        .foregroundStyle(ClaudeTheme.tertiary)
    }
}
