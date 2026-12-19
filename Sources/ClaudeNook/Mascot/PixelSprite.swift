import SwiftUI
import NookCore

/// Little Claude, drawn from code as pixel art.
///
/// Grid: 13 columns × 8 rows for the body (rows 0–5) and legs (rows 6–7), facing right.
/// Accessories (laptop, hoverboard) extend past the grid. Row 8 is the ground line.
enum PixelSprite {
    enum Ink: Int, CaseIterable {
        case body, shade, eye, laptop, screen, glow, board, cream, thread, headset, headsetCup, headsetShine, led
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
        // Mid grey so it shows on the black notch strip and on a light menu bar alike.
        case .headset: return Color(white: 0.58)
        case .headsetCup: return Color(white: 0.36)
        case .headsetShine: return Color(red: 0.96, green: 0.93, blue: 0.86)
        case .led: return Color(red: 0.35, green: 0.85, blue: 0.95)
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
            // Both hands on the keyboard, taking turns: the near arm in front, the far one (shaded) behind it.
            let nearDown = frame % 2 == 0
            px += [Pixel(x: 11, y: r, ink: .body), Pixel(x: 12, y: r, ink: .body),
                   Pixel(x: 13, y: nearDown ? r + 1 : r, ink: .body)]
            px += [Pixel(x: 11, y: r - 1, ink: .shade), Pixel(x: 12, y: r - 1, ink: .shade),
                   Pixel(x: 13, y: r - 1, ink: .shade), Pixel(x: 14, y: r, ink: .shade)]
            if !nearDown { px.append(Pixel(x: 14, y: r + 1, ink: .shade)) }
        case .pump:
            // Running: one arm swings forward and up while the other swings back.
            if frame % 2 == 0 {
                px += [Pixel(x: 1, y: r, ink: .body), Pixel(x: 0, y: r + 1, ink: .body),
                       Pixel(x: 11, y: r, ink: .body), Pixel(x: 12, y: r - 1, ink: .body)]
            } else {
                px += [Pixel(x: 1, y: r, ink: .body), Pixel(x: 0, y: r - 1, ink: .body),
                       Pixel(x: 11, y: r, ink: .body), Pixel(x: 12, y: r + 1, ink: .body)]
            }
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
    private enum Arms { case down, wave, typing, pump, climb }
    private enum Legs { case stand, stride, leap, tucked, grip, gripOpen, none }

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
        case .leap:
            // Mid-stride while running: legs flung wide.
            for col in [1, 3, 9, 11] { px.append(Pixel(x: col, y: 6, ink: .body)) }
            for col in [0, 12] { px.append(Pixel(x: col, y: 7, ink: .body)) }
        case .tucked:
            for col in [3, 4, 8, 9] { px.append(Pixel(x: col, y: 6, ink: .body)) }
        case .grip:
            // Hanging: all four legs meet at the thread (col 6, the anchor) like a triangle.
            for col in [3, 4, 8, 9] { px.append(Pixel(x: col, y: 6, ink: .body)) }
            for col in [5, 6, 7] { px.append(Pixel(x: col, y: 7, ink: .body)) }
        case .gripOpen:
            // Climbing: one pair reaches up the thread while the other lets go a little.
            for col in [2, 4, 8, 10] { px.append(Pixel(x: col, y: 6, ink: .body)) }
            for col in [5, 6, 7] { px.append(Pixel(x: col, y: 7, ink: .body)) }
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

    /// Shifts pixels: `dx` columns forward, `dy` rows down, only those on `rows` if given.
    private static func shift(_ px: inout [Pixel], dx: Int = 0, dy: Int = 0, rows: ClosedRange<Int>? = nil) {
        for i in px.indices where rows?.contains(px[i].y) ?? true {
            px[i].x += dx
            px[i].y += dy
        }
    }

    /// Standing and looking toward the chat; bobbing along and leaning in while you type.
    private static func watcher(time: Double, eyes: EyeState, nodding: Bool, into px: inout [Pixel]) {
        var figure: [Pixel] = []
        let nod = nodding && Int(time * 5) % 2 == 0
        body(drop: nod ? 1 : 0, look: 1, eyes: eyes, arms: .down, frame: 0, into: &figure)
        // Lean in as one piece (shifting only some rows shears him and throws off where his eyes look).
        if nodding { shift(&figure, dx: 1) }
        if nod {
            for col in [2, 4, 8, 10] { figure.append(Pixel(x: col, y: 7, ink: .body)) }
        } else {
            legs(.stand, into: &figure)
        }
        px += figure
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
    /// - Parameters:
    ///   - progress: how far through a timed pose (getting on or off the board) he is, 0...1.
    ///   - nodding: you are typing in the chat he watches.
    static func pixels(for pose: MascotPose, time: Double, progress: Double = 0, nodding: Bool = false) -> [Pixel] {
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
        case .run:
            let cycle = Int(time * 14)
            var figure: [Pixel] = []
            body(drop: 0, look: 1, eyes: eyes, arms: .pump, frame: cycle, into: &figure)
            shift(&figure, dx: 1, rows: 0...2) // leaning into it
            legs(cycle % 2 == 0 ? .stride : .leap, into: &figure)
            px += figure
            // Speed lines behind him.
            for (i, row) in [1, 3, 5].enumerated() where (cycle + i) % 3 != 0 {
                let back = (cycle + i) % 2
                px.append(Pixel(x: -1 - back, y: row, ink: .thread))
                px.append(Pixel(x: -2 - back, y: row, ink: .thread))
            }
        case .watch:
            watcher(time: time, eyes: eyes, nodding: nodding, into: &px)
        case .stand:
            body(drop: 0, look: 0, eyes: eyes, arms: .down, frame: 0, into: &px)
            legs(.stand, into: &px)
        case .lookAround:
            let look = [-1, 0, 1, 0][Int(time * 1.6) % 4]
            body(drop: 0, look: look, eyes: eyes, arms: .down, frame: 0, into: &px)
            legs(.stand, into: &px)
        case .jump, .hop:
            body(drop: 0, look: 1, eyes: .open, arms: .wave, frame: 1, into: &px)
            legs(.tucked, into: &px)
        case .swing:
            // One hand up on the web (the view draws it to col 13, row 0), legs trailing.
            body(drop: 0, look: 1, eyes: .open, arms: .wave, frame: 1, into: &px)
            legs(Int(time * 6) % 2 == 0 ? .tucked : .stride, into: &px)
        case .peer:
            // Crouched at the edge and leaning over, eyes down, running along the lines in the window below.
            var figure: [Pixel] = []
            let scan = [-1, 0, 1, -1][Int(time * 1.3) % 4]
            body(drop: 1, look: scan, eyes: eyes, arms: .down, frame: 0, into: &figure)
            for i in figure.indices where figure[i].ink == .eye { figure[i].y += 1 }
            shift(&figure, dx: 1) // the whole body leans over the edge, the feet stay
            for col in [2, 4, 8, 10] { figure.append(Pixel(x: col, y: 7, ink: .body)) }
            px += figure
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
        case .hoverWatch:
            watcher(time: time, eyes: eyes, nodding: nodding, into: &px)
            laptopClosed(baseRow: 7, into: &px)
            hoverboard(frame: fast, into: &px)
        case .boardUp, .boardDown:
            // Up: the board flies in from behind, he hops on (the view then lifts them both).
            // Down: (the view lowers them both) he hops off and the board zooms away ahead.
            let up = pose == .boardUp
            let p = min(1, max(0, progress))
            let offset: Int
            let hop: Int
            if up {
                offset = p < 0.4 ? -Int(((0.4 - p) / 0.4 * 26).rounded()) : 0
                hop = p >= 0.4 && p < 0.58 ? (p < 0.49 ? 2 : 1) : 0
            } else {
                offset = p > 0.6 ? Int(((p - 0.6) / 0.4 * 30).rounded()) : 0
                hop = p >= 0.45 && p < 0.62 ? (p < 0.53 ? 2 : 1) : 0
            }
            var figure: [Pixel] = []
            let watchingBoard = up ? p < 0.4 : p > 0.62
            body(drop: 0, look: watchingBoard ? (up ? -1 : 1) : 0, eyes: hop > 0 ? .open : eyes,
                 arms: hop > 0 ? .wave : .down, frame: 1, into: &figure)
            legs(hop > 0 ? .tucked : .stand, into: &figure)
            shift(&figure, dy: -hop)
            px += figure
            var board: [Pixel] = []
            laptopClosed(baseRow: 7, into: &board)
            hoverboard(frame: fast, into: &board)
            shift(&board, dx: offset)
            px += board
        case .hangDrop, .hang:
            body(drop: 0, look: 0, eyes: eyes, arms: .down, frame: 0, into: &px)
            legs(.grip, into: &px)
        case .hangClimb:
            body(drop: 0, look: 0, eyes: .open, arms: .climb, frame: fast, into: &px)
            legs(fast % 2 == 0 ? .grip : .gripOpen, into: &px)
        case .hangSleep:
            body(drop: 0, look: 0, eyes: .closed, arms: .down, frame: 0, into: &px)
            legs(.grip, into: &px)
        }
        return px
    }

    // MARK: Extras

    /// The body's top row and its leftmost column (the head moves with leaning and crouching).
    /// - Parameter fallback: without a full-width row, use the topmost body row (for the headset).
    private static func headTop(_ px: [Pixel], fallback: Bool = false) -> (x: Int, y: Int)? {
        var rows: [Int: (count: Int, minX: Int)] = [:]
        for pixel in px where pixel.ink == .body {
            let row = rows[pixel.y] ?? (0, Int.max)
            rows[pixel.y] = (row.count + 1, min(row.minX, pixel.x))
        }
        let candidates = fallback && !rows.contains(where: { $0.value.count >= 7 }) ? rows : rows.filter { $0.value.count >= 7 }
        guard let top = candidates.min(by: { $0.key < $1.key }) else { return nil }
        return (top.value.minX, top.key)
    }

    /// Moves open eyes to look `dx` columns sideways (in sprite columns, facing right) and `dy` rows up or down.
    private static func look(_ px: inout [Pixel], dx: Int, dy: Int) {
        let eyes = px.indices.filter { px[$0].ink == .eye }
        guard eyes.count == 4, let head = headTop(px), let leftEye = eyes.map({ px[$0].x }).min() else { return }
        // Eyes sit at columns 4 + look and 8 + look of a body starting at column 2.
        let current = leftEye - (head.x + 2)
        let shift = max(-1, min(1, dx)) - current
        for i in eyes {
            px[i].x += shift
            px[i].y += max(-1, min(1, dy))
        }
    }

    /// A gaming headset: a grey band with a shine over his head and darker cups on both sides,
    /// with a light on each.
    private static func headset(_ px: inout [Pixel]) {
        guard let head = headTop(px, fallback: true) else { return }
        let (x0, y0) = head
        for col in x0...(x0 + 8) {
            px.append(Pixel(x: col, y: y0 - 1, ink: col == x0 + 2 || col == x0 + 3 ? .headsetShine : .headset))
        }
        for side in [x0 - 1, x0 + 9] {
            px.append(Pixel(x: side, y: y0 - 1, ink: .headsetCup))
            px.append(Pixel(x: side, y: y0, ink: .headsetCup))
            px.append(Pixel(x: side, y: y0 + 1, ink: .led))
            px.append(Pixel(x: side, y: y0 + 2, ink: .headsetCup))
        }
    }

    /// The hoverboard with his closed laptop on it, without him (it flies off or comes to pick him up).
    static func drawBoard(in ctx: GraphicsContext, at anchor: CGPoint, pixel p: CGFloat, facing: Int,
                          time: Double, opacity: Double = 1) {
        var px: [Pixel] = []
        laptopClosed(baseRow: 7, into: &px)
        hoverboard(frame: Int(time * 8), into: &px)
        render(px, in: ctx, at: anchor, pixel: p, facing: facing, upsideDown: false, opacity: opacity)
    }

    // MARK: Drawing

    /// Draws the sprite.
    /// - Parameters:
    ///   - anchor: right side up: the ground point under his feet (bottom of row 7) at the body's center.
    ///             Upside down: the point his legs hang from (top of row 7 after flipping).
    ///   - pixel: point size of one pixel.
    ///   - gaze: where his eyes look on screen (right side up only); nil leaves them as the pose has them.
    ///   - headset: wearing the gaming headset.
    static func draw(_ pose: MascotPose, in ctx: GraphicsContext, at anchor: CGPoint, pixel p: CGFloat,
                     facing: Int, time: Double, upsideDown: Bool = false,
                     progress: Double = 0, nodding: Bool = false,
                     gaze: MascotGaze? = nil, headset wearsHeadset: Bool = false) {
        var pixels = pixels(for: pose, time: time, progress: progress, nodding: nodding)
        if let gaze, !upsideDown {
            // Sprite columns face right; mirrored when he faces left.
            look(&pixels, dx: gaze.dx * (facing >= 0 ? 1 : -1), dy: gaze.dy)
        }
        if wearsHeadset { headset(&pixels) }
        render(pixels, in: ctx, at: anchor, pixel: p, facing: facing, upsideDown: upsideDown)
    }

    private static func render(_ pixels: [Pixel], in ctx: GraphicsContext, at anchor: CGPoint, pixel p: CGFloat,
                               facing: Int, upsideDown: Bool, opacity: Double = 1) {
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
            if let path = paths[ink] { ctx.fill(path, with: .color(color(ink).opacity(opacity))) }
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
    /// Above his head, or beside it (behind him) when there is no room above before the top of the screen.
    static func drawAlert(in ctx: GraphicsContext, head: CGPoint, pixel p: CGFloat, time: Double, facing: Int = 1) {
        let bounce = CGFloat(sin(time * 6)) * p * 0.6
        var rect = CGRect(x: head.x + p * 3, y: head.y - p * 9 + bounce, width: p * 5, height: p * 7)
        if rect.minY < 1 {
            rect.origin.x = facing >= 0 ? head.x - p * 12 : head.x + p * 7
            rect.origin.y = max(1, head.y + bounce)
        }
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
