import AppKit
import SwiftUI
import NookCore

/// Owns the transparent, click-through window over the screen where little Claude lives
/// (all of it: he hops down onto windows lower down and swings on his web).
final class MascotController: ObservableObject {
    struct Layout: Equatable {
        var width: CGFloat = 1440
        /// Notch rect in the window's coordinates (origin top-left).
        var notch: CGRect?
        var menuBarHeight: CGFloat = 24
        var stripHeight: CGFloat = 0
    }

    @Published private(set) var state = MascotState(x: 300)
    @Published private(set) var context: ScreenContext = .windowed
    @Published private(set) var layout = Layout()
    @Published private(set) var opacity: Double = 0
    @Published private(set) var time: Double = 0
    @Published var pixel: CGFloat = 2
    /// The mouse pointer, in points from the screen's top-left corner.
    @Published private(set) var cursor: MascotPoint?

    /// Read every frame.
    var activityProvider: () -> Activity = { .idle }
    /// What the notch panel covers right now, in screen x points from the left edge (read every frame).
    var obstacleProvider: () -> ClosedRange<Double>? = { nil }
    /// Whether the chat is open (and you are typing in it), read every frame.
    var attentionProvider: () -> MascotAttention = { .none }

    private var brain = MascotBrain(x: 300)
    private var rng = SystemRandom()
    private var panel: NSPanel?
    private var frameTimer: Timer?
    private var contextTimer: Timer?
    private var lastStep = CACurrentMediaTime()
    private var geometry = NotchGeometry.detect()
    private var observers: [NSObjectProtocol] = []
    /// Tops of windows right under the menu bar (screen x from the left edge), from the last context check.
    private var windowTops: [ClosedRange<Double>] = []
    /// Visible tops of windows lower down, from the last context check.
    private var perches: [MascotPerch] = []
    /// The app in front is a game, from the last context check.
    private var gaming = false
    /// Whether each app (by process id) is a game, and when that was checked. A game stays one; "not a game"
    /// is checked again now and then (a launcher's Java process may only get its name or window later).
    private var gameCache: [pid_t: (game: Bool, checked: CFTimeInterval)] = [:]
    /// When window tops were last read (`refreshPerches` or `refreshContext`).
    private var lastWindowRead = CACurrentMediaTime()

    var currentActivity: Activity { activityProvider() }

    func start() {
        guard panel == nil else { return }
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        // Just above the menu bar, below the notch panel.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false

        let host = NSHostingView(rootView: MascotView(controller: self))
        host.sizingOptions = []
        panel.contentView = host
        self.panel = panel

        relayout(NotchGeometry.detect())
        panel.orderFrontRegardless()

        let frame = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(frame, forMode: .common)
        frameTimer = frame

        let ctx = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in self?.refreshContext() }
        RunLoop.main.add(ctx, forMode: .common)
        contextTimer = ctx

        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // Windows move a moment after these fire.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { self?.refreshContext() }
            })
        }
        refreshContext()
    }

    func stop() {
        frameTimer?.invalidate()
        contextTimer?.invalidate()
        frameTimer = nil
        contextTimer = nil
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
        panel?.orderOut(nil)
        panel = nil
    }

    var isRunning: Bool { panel != nil }

    func relayout(_ geometry: NotchGeometry) {
        self.geometry = geometry
        let frame = geometry.screenFrame
        panel?.setFrame(frame, display: true)
        var notch: CGRect?
        if geometry.hasNotch {
            let r = geometry.notchRect
            notch = CGRect(x: r.minX - frame.minX, y: 0, width: r.width, height: r.height)
        }
        layout = Layout(width: frame.width, notch: notch, menuBarHeight: geometry.menuBarHeight,
                        stripHeight: geometry.safeTop)
        brain.state.x = min(max(brain.state.x, 40), Double(frame.width) - 40)
    }

    // MARK: Frame loop

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = min(0.1, now - lastStep)
        lastStep = now
        let notchRange = obstacleProvider() ?? layout.notch.map { Double($0.minX)...Double($0.maxX) }
        let width = Double(layout.width)
        let ground: [ClosedRange<Double>]
        switch context {
        case .fullscreen: ground = [0...width]
        case .windowed: ground = windowTops
        case .desktop: ground = []
        }
        let menuBar = Double(layout.menuBarHeight), strip = Double(layout.stripHeight)
        let spriteHeight = Double(PixelSprite.gridHeight) * Double(pixel)
        // On a window top or jumping to one: read where windows are several times a second, so he moves
        // with a window as it is dragged instead of floating above it or sinking into it for up to a second.
        if context == .windowed, brain.state.perch != nil || brain.state.pose.isTraveling,
           now - lastWindowRead >= 0.2 {
            refreshPerches()
        }
        let mouse = NSEvent.mouseLocation
        let screen = geometry.screenFrame
        let pointer = MascotPoint(x: Double(mouse.x - screen.minX), y: Double(screen.maxY - mouse.y))
        if pointer != cursor { cursor = pointer }
        let world = MascotWorld(width: width, notch: notchRange, context: context, activity: activityProvider(),
                                attention: attentionProvider(), ground: ground,
                                perches: context == .windowed ? perches : [],
                                edgeY: context == .fullscreen ? strip : menuBar,
                                hoverY: max(menuBar, strip) + 8 + spriteHeight,
                                cursor: pointer, gaming: gaming)
        brain.halfWidth = Double(pixel) * 7
        brain.step(dt: dt, world: world, rng: &rng)
        state = brain.state
        time = now
    }

    /// The windows on screen, front to back, and whether the menu bar shows on our screen.
    private func readWindows() -> (windows: [WindowSnapshot], menuBarVisible: Bool) {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let info = (CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]) ?? []
        let screenCG = geometry.screenFrameCG
        let menuLevel = Int(CGWindowLevelForKey(.mainMenuWindow))
        var windows: [WindowSnapshot] = []
        var menuBarVisible = false

        for entry in info {
            guard let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else { continue }
            let layer = (entry[kCGWindowLayer as String] as? Int) ?? 0
            let pid = Int32((entry[kCGWindowOwnerPID as String] as? Int) ?? 0)
            let owner = entry[kCGWindowOwnerName as String] as? String
            let alpha = (entry[kCGWindowAlpha as String] as? Double) ?? 1

            if layer == menuLevel, bounds.height < 80, bounds.width > screenCG.width * 0.5,
               abs(bounds.minY - screenCG.minY) < 2, bounds.intersects(screenCG) {
                menuBarVisible = true
            }
            windows.append(WindowSnapshot(bounds: bounds, layer: layer, alpha: alpha, ownerPID: pid, ownerName: owner))
        }
        return (windows, menuBarVisible)
    }

    /// Window tops only, without the rest of the context check.
    private func refreshPerches() {
        lastWindowRead = CACurrentMediaTime()
        let windows = readWindows().windows
        let screenCG = geometry.screenFrameCG
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let menuBar = Double(geometry.menuBarHeight)
        windowTops = ScreenContextClassifier.topSpans(screen: screenCG, windows: windows, menuBarHeight: menuBar, ownPID: ownPID)
        perches = ScreenContextClassifier.perches(screen: screenCG, windows: windows, menuBarHeight: menuBar, ownPID: ownPID)
    }

    private func refreshContext() {
        lastWindowRead = CACurrentMediaTime()
        let (windows, menuBarVisible) = readWindows()
        let screenCG = geometry.screenFrameCG

        let systemFullScreen = NSApp.currentSystemPresentationOptions.contains(.fullScreen)
            || frontWindowIsFullScreen(on: screenCG)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let newContext = ScreenContextClassifier.classify(
            screen: screenCG, systemFullScreen: systemFullScreen, menuBarVisible: menuBarVisible,
            windows: windows, ownPID: ownPID)
        windowTops = ScreenContextClassifier.topSpans(
            screen: screenCG, windows: windows, menuBarHeight: Double(geometry.menuBarHeight), ownPID: ownPID)
        perches = ScreenContextClassifier.perches(
            screen: screenCG, windows: windows, menuBarHeight: Double(geometry.menuBarHeight), ownPID: ownPID)
        gaming = frontmostIsGame()
        let roam = UserDefaults.standard.double(forKey: SettingsKey.mascotRoam)
        brain.roam = roam > 0 ? roam : 300

        if newContext != context || opacity == 0 {
            opacity = 0
            context = newContext
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                withAnimation(.easeIn(duration: 0.45)) { self?.opacity = 1 }
            }
        }
    }

    /// The app in front is a game (its Info.plist says so, it is a launcher or a Steam game, or it is
    /// Minecraft or another Java game).
    private func frontmostIsGame() -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication else { return false }
        let pid = app.processIdentifier
        let now = CACurrentMediaTime()
        if let known = gameCache[pid], known.game || now - known.checked < 10 { return known.game }
        let url = app.bundleURL
        let category = url.flatMap { Bundle(url: $0)?.infoDictionary?["LSApplicationCategoryType"] as? String }
        let name = app.localizedName
        let executable = app.executableURL?.path
        let java = GameDetector.isJava(executablePath: executable, name: name)
        let arguments = java ? Self.processArguments(pid) : []
        let title = java || app.bundleIdentifier == nil ? Self.frontWindowTitle(of: pid) : nil
        let game = GameDetector.isGame(category: category, bundleID: app.bundleIdentifier, bundlePath: url?.path,
                                       name: name, executablePath: executable, arguments: arguments,
                                       windowTitle: title)
        if gameCache.count > 200 { gameCache.removeAll() }
        gameCache[pid] = (game, now)
        return game
    }

    /// A process's command line, read with the `KERN_PROCARGS2` sysctl (empty if it cannot be read).
    private static func processArguments(_ pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_ARGMAX]
        var argmax: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctl(&mib, 2, &argmax, &size, nil, 0) == 0, argmax > 0 else { return [] }
        var length = Int(argmax)
        var buffer = [UInt8](repeating: 0, count: length)
        mib = [CTL_KERN, KERN_PROCARGS2, pid]
        let status = buffer.withUnsafeMutableBytes { raw in
            sysctl(&mib, 3, raw.baseAddress, &length, nil, 0)
        }
        guard status == 0, length > 0 else { return [] }
        return GameDetector.parseProcessArguments(Array(buffer.prefix(min(length, buffer.count))))
    }

    /// The title of a process's frontmost normal window on screen (nil without Screen Recording access).
    private static func frontWindowTitle(of pid: pid_t) -> String? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let info = (CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]) ?? []
        for entry in info {
            guard Int32((entry[kCGWindowOwnerPID as String] as? Int) ?? 0) == pid,
                  (entry[kCGWindowLayer as String] as? Int) == 0,
                  let title = entry[kCGWindowName as String] as? String, !title.isEmpty else { continue }
            return title
        }
        return nil
    }

    /// The frontmost app's focused window is in macOS fullscreen on this screen (needs Accessibility).
    /// More reliable than the presentation options, which mostly describe our own app.
    private func frontWindowIsFullScreen(on screen: CGRect) -> Bool {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return false }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let window = value, CFGetTypeID(window) == AXUIElementGetTypeID() else { return false }
        let axWindow = window as! AXUIElement
        var full: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axWindow, "AXFullScreen" as CFString, &full) == .success,
              (full as? Bool) == true else { return false }
        var pos: CFTypeRef?
        var point = CGPoint.zero
        if AXUIElementCopyAttributeValue(axWindow, kAXPositionAttribute as CFString, &pos) == .success,
           let pos, CFGetTypeID(pos) == AXValueGetTypeID() {
            AXValueGetValue(pos as! AXValue, .cgPoint, &point)
            // AX positions are global, origin top-left, like the CG screen frame.
            return screen.insetBy(dx: -1, dy: -1).contains(CGPoint(x: point.x + 1, y: point.y + 1))
        }
        return true
    }
}

/// Places and draws little Claude for the current context.
struct MascotView: View {
    @ObservedObject var controller: MascotController

    var body: some View {
        Canvas { ctx, _ in
            draw(in: ctx)
        }
        .opacity(controller.opacity)
        .allowsHitTesting(false)
    }

    private func draw(in ctx: GraphicsContext) {
        let state = controller.state
        let layout = controller.layout
        let p = controller.pixel
        let t = controller.time
        let pose = state.pose
        let x = CGFloat(state.x)
        let alert = controller.currentActivity == .waiting
        let spriteHeight = CGFloat(PixelSprite.gridHeight) * p
        let context = controller.context
        let headset = state.headset

        if pose.isHanging {
            let top = layout.notch?.maxY ?? layout.menuBarHeight
            let thread = CGFloat(state.thread)
            let swingSpeed = pose == .hangSleep ? 0.8 : 1.7
            let swing = CGFloat(sin(t * swingSpeed)) * p * 1.5 * (thread / 44)
            let attach = CGPoint(x: x + swing, y: top + thread)
            var line = Path()
            line.move(to: CGPoint(x: x, y: top))
            line.addLine(to: CGPoint(x: attach.x, y: attach.y + p))
            ctx.stroke(line, with: .color(ClaudeTheme.cream.opacity(0.65)), lineWidth: max(1, p * 0.45))
            PixelSprite.draw(pose, in: ctx, at: attach, pixel: p, facing: state.facing, time: t, upsideDown: true,
                             headset: headset)
            let bottom = CGPoint(x: attach.x, y: attach.y + spriteHeight)
            if pose == .hangSleep { PixelSprite.drawZzz(in: ctx, head: CGPoint(x: bottom.x, y: bottom.y + p * 8), pixel: p, time: t) }
            if alert { PixelSprite.drawAlert(in: ctx, head: CGPoint(x: bottom.x, y: bottom.y + p * 10), pixel: p, time: t, facing: state.facing) }
            return
        }

        // Feet on the edge: the bottom of the menu bar (over a window) or of the black strip.
        let edge = context == .fullscreen ? layout.stripHeight : layout.menuBarHeight
        // Fullscreen on a screen without a notch: he walks upside down on the ceiling.
        let ceiling = context == .fullscreen && edge <= 1
        // Feet on the hoverboard, below the menu bar.
        let bobSpeed = pose == .hoverSleep ? 0.9 : 2.2
        let bob = CGFloat(sin(t * bobSpeed)) * p
        let hover = max(layout.menuBarHeight, layout.stripHeight) + 8 + spriteHeight + bob

        if pose.isTraveling, let travel = state.travel {
            drawTravel(travel, in: ctx, hover: hover, alert: alert)
            return
        }

        if pose.isOnEdge && ceiling {
            PixelSprite.draw(pose, in: ctx, at: CGPoint(x: x, y: 0), pixel: p, facing: state.facing,
                             time: t, upsideDown: true, nodding: state.typing, headset: headset)
            return
        }

        let feet: CGFloat
        if let y = state.feetY {
            // On a window top lower down (or rising from it on the board).
            feet = CGFloat(y) - CGFloat(state.lift)
        } else if pose.isOnEdge {
            feet = edge - CGFloat(state.lift)
        } else {
            // Getting on or off the board slides between the two heights, so nothing jumps.
            let air = Self.airborne(pose, progress: state.progress)
            let ground = ceiling ? spriteHeight + p : edge
            feet = ground + (hover - ground) * air
        }
        let anchor = CGPoint(x: x, y: feet)
        var gaze: MascotGaze?
        if MascotGaze.follows(pose), let cursor = controller.cursor {
            // His eyes follow the mouse pointer.
            gaze = MascotGaze.toward(cursor, from: MascotPoint(x: Double(x), y: Double(feet - spriteHeight * 0.75)))
        }
        PixelSprite.draw(pose, in: ctx, at: anchor, pixel: p, facing: state.facing, time: t,
                         progress: state.progress, nodding: state.typing, gaze: gaze, headset: headset)
        let seated: Set<MascotPose> = [.sit, .type, .sleep, .hoverType, .hoverSleep]
        let crouch: CGFloat = seated.contains(pose) ? 2 * p : (pose == .peer ? p : 0)
        let head = CGPoint(x: x, y: anchor.y - spriteHeight + crouch)
        if pose.isAsleep { PixelSprite.drawZzz(in: ctx, head: head, pixel: p, time: t) }
        if alert { PixelSprite.drawAlert(in: ctx, head: head, pixel: p, time: t, facing: state.facing) }
    }

    /// A hop or a web swing: him in the air, the web up to the menu bar edge, and the board if it is involved.
    private func drawTravel(_ travel: MascotTravel, in ctx: GraphicsContext, hover: CGFloat, alert: Bool) {
        let state = controller.state
        let p = controller.pixel
        let t = controller.time
        let x = CGFloat(state.x)
        let feet = CGFloat(state.feetY ?? travel.from.y)
        let progress = state.progress
        let facing = state.facing >= 0 ? 1 : -1

        if let web = travel.anchor {
            // From the menu bar edge to his raised hand (sprite column 13, row 0).
            var line = Path()
            line.move(to: CGPoint(x: CGFloat(web.x), y: CGFloat(web.y)))
            line.addLine(to: CGPoint(x: x + CGFloat(facing) * 7 * p, y: feet - 8 * p))
            ctx.stroke(line, with: .color(ClaudeTheme.cream.opacity(0.75)), lineWidth: max(1, p * 0.45))
        }

        // The board keeps pace under him, zooms off ahead when he jumps off, or swoops in to pick him up.
        let fromBoard = travel.start == .board, toBoard = travel.end == .board
        let span = CGFloat(travel.to.x - travel.from.x)
        if fromBoard && toBoard {
            PixelSprite.drawBoard(in: ctx, at: CGPoint(x: CGFloat(travel.from.x) + span * CGFloat(progress), y: hover),
                                  pixel: p, facing: facing, time: t)
        } else if fromBoard && progress < 0.5 {
            let boardX = CGFloat(travel.from.x) + CGFloat(facing) * CGFloat(progress) * 500
            PixelSprite.drawBoard(in: ctx, at: CGPoint(x: boardX, y: hover), pixel: p, facing: facing, time: t,
                                  opacity: 1 - progress * 2)
        } else if toBoard && progress > 0.5 {
            let boardX = CGFloat(travel.to.x) - CGFloat(facing) * CGFloat(1 - progress) * 500
            PixelSprite.drawBoard(in: ctx, at: CGPoint(x: boardX, y: hover), pixel: p, facing: facing, time: t,
                                  opacity: (progress - 0.5) * 2)
        }

        PixelSprite.draw(state.pose, in: ctx, at: CGPoint(x: x, y: feet), pixel: p, facing: state.facing, time: t,
                         progress: progress, headset: state.headset)
        if alert {
            let head = CGPoint(x: x, y: feet - CGFloat(PixelSprite.gridHeight) * p)
            PixelSprite.drawAlert(in: ctx, head: head, pixel: p, time: t, facing: state.facing)
        }
    }

    /// 0 on the edge, 1 at hover height.
    static func airborne(_ pose: MascotPose, progress: Double) -> CGFloat {
        CGFloat(pose.airLift(progress: progress))
    }
}
