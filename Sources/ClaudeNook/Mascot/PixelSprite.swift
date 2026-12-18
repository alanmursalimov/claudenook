import SwiftUI
import NookCore

/// Little Claude, drawn from code as pixel art.
///
/// Grid: 13 columns × 8 rows for the body (rows 0–5) and legs (rows 6–7), facing right.
/// Accessories (laptop, hoverboard) extend past the grid. Row 8 is the ground line.
enum PixelSprite {
    enum Ink: Int, CaseIterable {
        case body, shade, eye, laptop, screen, glow, board, cream, thread
    }

    struct Pixel {
        var x: Int
        var y: Int
        var ink: Ink
    }

    static func color(_ ink: Ink) -> Color {
        switch ink {
        case .body: return ClaudeTheme.orange
        case .shade: return ClaudeTheme.orangeDeep
        case .eye: return Color(white: 0.07)
        case .laptop: return Color(red: 0.79, green: 0.77, blue: 0.72)
        case .screen: return Color(red: 0.25, green: 0.24, blue: 0.23)
        case .glow: return ClaudeTheme.orangeSoft
        case .board: return Color(red: 0.23, green: 0.22, blue: 0.21)
        case .cream: return ClaudeTheme.cream
        case .thread: return ClaudeTheme.cream.opacity(0.7)
        }
    }

    static let gridWidth = 13
    static let gridHeight = 8

    // MARK: Building blocks

    /// Body rows 0–5 shifted down by `drop` rows, arms on row 3, eyes on rows 1–2.
    private static func body(drop: Int, look: Int, eyes: EyeState, arms: Arms, frame: Int, into px: inout [Pixel]) {
        for row in 0...5 {
            for col in 2...10 {
                px.append(Pixel(x: col, y: row + drop, ink: row == 5 ? .shade : .body))
            }
        }
        // Eyes
        let left = 4 + look, right = 8 + look
        switch eyes {
        case .open:
            for row in 1...2 {
                px.append(Pixel(x: left, y: row + drop, ink: .eye))
                px.append(Pixel(x: right, y: row + drop, ink: .eye))
            }
        case .closed:
            px.append(Pixel(x: left, y: 2 + drop, ink: .eye))
            px.append(Pixel(x: right, y: 2 + drop, ink: .eye))
            px.append(Pixel(x: left - 1, y: 2 + drop, ink: .shade))
            px.append(Pixel(x: right + 1, y: 2 + drop, ink: .shade))
        }
        // Arms
        let r = 3 + drop
        switch arms {
        case .down:
            px += [Pixel(x: 0, y: r, ink: .body), Pixel(x: 1, y: r, ink: .body),
                   Pixel(x: 11, y: r, ink: .body), Pixel(x: 12, y: r, ink: .body)]
        case .wave:
            px += [Pixel(x: 0, y: r, ink: .body), Pixel(x: 1, y: r, ink: .body), Pixel(x: 11, y: r - 1, ink: .body)]
            if frame % 2 == 0 {
                px += [Pixel(x: 12, y: r - 2, ink: .body), Pixel(x: 12, y: r - 3, ink: .body)]
            } else {
                px += [Pixel(x: 12, y: r - 2, ink: .body), Pixel(x: 13, y: r - 3, ink: .body)]
            }
        case .typing:
            px += [Pixel(x: 1, y: r, ink: .body), Pixel(x: 11, y: r, ink: .body), Pixel(x: 12, y: r, ink: .body)]
            px.append(Pixel(x: 13, y: frame % 2 == 0 ? r + 1 : r, ink: .body))
        case .climb:
            if frame % 2 == 0 {
                px += [Pixel(x: 1, y: r - 1, ink: .body), Pixel(x: 0, y: r - 2, ink: .body),
                       Pixel(x: 11, y: r, ink: .body), Pixel(x: 12, y: r, ink: .body)]
            } else {
                px += [Pixel(x: 0, y: r, ink: .body), Pixel(x: 1, y: r, ink: .body),
                       Pixel(x: 11, y: r - 1, ink: .body), Pixel(x: 12, y: r - 2, ink: .body)]
            }
        }
    }

    private enum EyeState { case open, closed }
    private enum Arms { case down, wave, typing, climb }
    private enum Legs { case stand, stride, tucked, none }

    private static func legs(_ legs: Legs, into px: inout [Pixel]) {
        switch legs {
        case .stand:
            for col in [2, 4, 8, 10] {
                px.append(Pixel(x: col, y: 6, ink: .body))
                px.append(Pixel(x: col, y: 7, ink: .body))
            }
        case .stride:
            for col in [2, 4, 8, 10] { px.append(Pixel(x: col, y: 6, ink: .body)) }
            for col in [1, 5, 7, 11] { px.append(Pixel(x: col, y: 7, ink: .body)) }
        case .tucked:
            for col in [3, 4, 8, 9] { px.append(Pixel(x: col, y: 6, ink: .body)) }
        case .none:
            break
        }
    }

    /// Side view of an open laptop in front of him (cols 13–19), base on `row`.
    private static func laptopOpen(baseRow: Int, frame: Int, into px: inout [Pixel]) {
        for col in 13...19 { px.append(Pixel(x: col, y: baseRow, ink: .laptop)) }
        for row in (baseRow - 5)...(baseRow - 1) { px.append(Pixel(x: 19, y: row, ink: .laptop)) }
        // Screen glow on the inside of the lid, flickering like text scrolling by.
        for row in (baseRow - 4)...(baseRow - 2) where (row + frame) % 3 != 0 {
            px.append(Pixel(x: 18, y: row, ink: .glow))
        }
    }

    private static func laptopClosed(baseRow: Int, into px: inout [Pixel]) {
        for col in 13...18 {
            px.append(Pixel(x: col, y: baseRow, ink: .laptop))
            px.append(Pixel(x: col, y: baseRow - 1, ink: .screen))
        }
    }

    /// Hoverboard under his feet: rows 8–9, sparks below.
    private static func hoverboard(frame: Int, into px: inout [Pixel]) {
        for col in -3...19 { px.append(Pixel(x: col, y: 8, ink: .board)) }
        for col in -2...18 { px.append(Pixel(x: col, y: 9, ink: col % 4 == frame % 4 ? .glow : .body)) }
        for i in 0..<3 {
            let col = -1 + ((frame * 3 + i * 7) % 19)
            px.append(Pixel(x: col, y: 10 + (frame + i) % 2, ink: .glow))
        }
    }

    // MARK: Poses

    /// Pixels for a pose, facing right, right side up.
    static func pixels(for pose: MascotPose, time: Double) -> [Pixel] {
        var px: [Pixel] = []
        px.reserveCapacity(120)
        let fast = Int(time * 8)
        let typing = Int(time * 7)
        let blink = (time.truncatingRemainder(dividingBy: 4.2)) > 4.05
        let eyes: EyeState = blink ? .closed : .open

        switch pose {
        case .walk:
            body(drop: 0, look: 1, eyes: eyes, arms: .down, frame: fast, into: &px)
            legs(fast % 2 == 0 ? .stand : .stride, into: &px)
        case .stand:
            body(drop: 0, look: 0, eyes: eyes, arms: .down, frame: 0, into: &px)
            legs(.stand, into: &px)
        case .lookAround:
            let look = [-1, 0, 1, 0][Int(time * 1.6) % 4]
            body(drop: 0, look: look, eyes: eyes, arms: .down, frame: 0, into: &px)
            legs(.stand, into: &px)
        case .jump:
            body(drop: 0, look: 1, eyes: .open, arms: .wave, frame: 1, into: &px)
            legs(.tucked, into: &px)
        case .wave:
            body(drop: 0, look: 0, eyes: eyes, arms: .wave, frame: Int(time * 4), into: &px)
            legs(.stand, into: &px)
        case .sit:
            body(drop: 2, look: 0, eyes: eyes, arms: .down, frame: 0, into: &px)
        case .type:
            body(drop: 2, look: 1, eyes: eyes, arms: .typing, frame: typing, into: &px)
            laptopOpen(baseRow: 7, frame: typing, into: &px)
        case .sleep:
            body(drop: 2, look: 0, eyes: .closed, arms: .down, frame: 0, into: &px)
        case .hoverCruise:
            body(drop: 0, look: 1, eyes: eyes, arms: .down, frame: 0, into: &px)
            legs(.stand, into: &px)
            laptopClosed(baseRow: 7, into: &px)
            hoverboard(frame: fast, into: &px)
        case .hoverType:
            body(drop: 2, look: 1, eyes: eyes, arms: .typing, frame: typing, into: &px)
            laptopOpen(baseRow: 7, frame: typing, into: &px)
            hoverboard(frame: fast, into: &px)
        case .hoverWave:
            body(drop: 0, look: 0, eyes: eyes, arms: .wave, frame: Int(time * 4), into: &px)
            legs(.stand, into: &px)
            laptopClosed(baseRow: 7, into: &px)
            hoverboard(frame: fast, into: &px)
        case .hoverSleep:
            body(drop: 2, look: 0, eyes: .closed, arms: .down, frame: 0, into: &px)
            laptopClosed(baseRow: 7, into: &px)
            hoverboard(frame: Int(time * 3), into: &px)
        case .hangDrop, .hang:
            body(drop: 0, look: 0, eyes: eyes, arms: .down, frame: 0, into: &px)
            legs(.stand, into: &px)
        case .hangClimb:
            body(drop: 0, look: 0, eyes: .open, arms: .climb, frame: fast, into: &px)
            legs(fast % 2 == 0 ? .stand : .stride, into: &px)
        case .hangSleep:
            body(drop: 0, look: 0, eyes: .closed, arms: .down, frame: 0, into: &px)
            legs(.stand, into: &px)
        }
        return px
    }

    // MARK: Drawing

    /// Draws the sprite.
    /// - Parameters:
    ///   - anchor: right side up: the ground point under his feet (bottom of row 7) at the body's center.
    ///             Upside down: the point his legs hang from (top of row 7 after flipping).
    ///   - pixel: point size of one pixel.
    static func draw(_ pose: MascotPose, in ctx: GraphicsContext, at anchor: CGPoint, pixel p: CGFloat,
                     facing: Int, time: Double, upsideDown: Bool = false) {
        let pixels = pixels(for: pose, time: time)
        var paths: [Ink: Path] = [:]
        for pixel in pixels {
            let col = facing >= 0 ? pixel.x : (gridWidth - 1 - pixel.x)
            let x = anchor.x + (CGFloat(col) - CGFloat(gridWidth) / 2) * p
            let y: CGFloat
            if upsideDown {
                y = anchor.y + CGFloat(gridHeight - 1 - pixel.y) * p
            } else {
                y = anchor.y + CGFloat(pixel.y - gridHeight) * p
            }
            paths[pixel.ink, default: Path()].addRect(CGRect(x: x, y: y, width: p, height: p))
        }
        for ink in Ink.allCases {
            if let path = paths[ink] { ctx.fill(path, with: .color(color(ink))) }
        }
    }

    /// Floating "z z z" above a sleeping Claude. `head` is the top center of his head.
    static func drawZzz(in ctx: GraphicsContext, head: CGPoint, pixel p: CGFloat, time: Double) {
        let glyph = ["oooo", "..o.", ".o..", "oooo"]
        for i in 0..<3 {
            let phase = (time * 0.45 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
            let scale = p * (0.55 + 0.35 * phase)
            let origin = CGPoint(x: head.x + p * 4 + CGFloat(phase) * p * 6,
                                 y: head.y - p * 3 - CGFloat(phase) * p * 10)
            var path = Path()
            for (row, line) in glyph.enumerated() {
                for (col, char) in line.enumerated() where char == "o" {
                    path.addRect(CGRect(x: origin.x + CGFloat(col) * scale, y: origin.y + CGFloat(row) * scale,
                                        width: scale, height: scale))
                }
            }
            let fade = phase < 0.75 ? 1 : (1 - phase) * 4
            ctx.fill(path, with: .color(ClaudeTheme.cream.opacity(0.85 * fade)))
        }
    }

    /// A small "!" speech bubble: Claude Code wants your attention.
    static func drawAlert(in ctx: GraphicsContext, head: CGPoint, pixel p: CGFloat, time: Double) {
        let bounce = CGFloat(sin(time * 6)) * p * 0.6
        let rect = CGRect(x: head.x + p * 3, y: head.y - p * 9 + bounce, width: p * 5, height: p * 7)
        ctx.fill(Path(roundedRect: rect, cornerRadius: p * 1.2), with: .color(ClaudeTheme.cream))
        var mark = Path()
        mark.addRect(CGRect(x: rect.minX + p * 2, y: rect.minY + p, width: p, height: p * 3))
        mark.addRect(CGRect(x: rect.minX + p * 2, y: rect.minY + p * 5, width: p, height: p))
        ctx.fill(mark, with: .color(ClaudeTheme.orangeDeep))
    }
}

/// A tiny animated Claude for the notch (live activity, chat "thinking" state).
struct MiniClaude: View {
    var pose: MascotPose = .type
    var pixel: CGFloat = 1.5

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 12)) { timeline in
            Canvas { ctx, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                let anchor = CGPoint(x: size.width / 2 - pixel * 3, y: size.height - pixel * 1)
                PixelSprite.draw(pose, in: ctx, at: anchor, pixel: pixel, facing: 1, time: t)
                if pose.isAsleep {
                    PixelSprite.drawZzz(in: ctx, head: CGPoint(x: anchor.x, y: anchor.y - pixel * 6), pixel: pixel * 0.8, time: t)
                }
            }
        }
        .frame(width: pixel * 22, height: pixel * 12)
    }
}
