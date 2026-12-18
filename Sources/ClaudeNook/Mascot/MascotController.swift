import AppKit
import SwiftUI
import NookCore

/// Owns the transparent, click-through window across the top of the screen where little Claude lives.
final class MascotController: ObservableObject {
    struct Layout: Equatable {
        var width: CGFloat = 1440
        /// Notch rect in the window's coordinates (origin top-left).
        var notch: CGRect?
        var menuBarHeight: CGFloat = 24
        var stripHeight: CGFloat = 0
    }

    static let windowHeight: CGFloat = 170

    @Published private(set) var state = MascotState(x: 300)
    @Published private(set) var context: ScreenContext = .windowed
    @Published private(set) var layout = Layout()
    @Published private(set) var opacity: Double = 0
    @Published private(set) var time: Double = 0
    @Published var pixel: CGFloat = 2

    /// Read every frame.
    var activityProvider: () -> Activity = { .idle }
    /// What the notch panel covers right now, in screen x points from the left edge (read every frame).
    var obstacleProvider: () -> ClosedRange<Double>? = { nil }

    private var brain = MascotBrain(x: 300)
    private var rng = SystemRandom()
    private var panel: NSPanel?
    private var frameTimer: Timer?
    private var contextTimer: Timer?
    private var lastStep = CACurrentMediaTime()
    private var geometry = NotchGeometry.detect()
    private var observers: [NSObjectProtocol] = []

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
        panel?.setFrame(NSRect(x: frame.minX, y: frame.maxY - Self.windowHeight,
                               width: frame.width, height: Self.windowHeight), display: true)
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
        let world = MascotWorld(width: Double(layout.width), notch: notchRange,
                                context: context, activity: activityProvider())
        brain.halfWidth = Double(pixel) * 7
        brain.step(dt: dt, world: world, rng: &rng)
        state = brain.state
        time = now
    }

    private func refreshContext() {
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

        let systemFullScreen = NSApp.currentSystemPresentationOptions.contains(.fullScreen)
        let newContext = ScreenContextClassifier.classify(
            screen: screenCG, systemFullScreen: systemFullScreen, menuBarVisible: menuBarVisible,
            windows: windows, ownPID: ProcessInfo.processInfo.processIdentifier)

        if newContext != context || opacity == 0 {
            opacity = 0
            context = newContext
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                withAnimation(.easeIn(duration: 0.45)) { self?.opacity = 1 }
            }
        }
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

        switch controller.context {
        case .windowed, .fullscreen:
            let ground = controller.context == .windowed ? layout.menuBarHeight : layout.stripHeight
            if ground <= 1 {
                // Fullscreen on a screen without a notch: walk on the ceiling.
                let anchor = CGPoint(x: x, y: 0)
                PixelSprite.draw(pose, in: ctx, at: anchor, pixel: p, facing: state.facing, time: t, upsideDown: true)
                return
            }
            let anchor = CGPoint(x: x, y: ground - CGFloat(state.lift))
            PixelSprite.draw(pose, in: ctx, at: anchor, pixel: p, facing: state.facing, time: t)
            let head = CGPoint(x: x, y: anchor.y - spriteHeight + (pose == .sit || pose == .type || pose == .sleep ? 2 * p : 0))
            if pose.isAsleep { PixelSprite.drawZzz(in: ctx, head: head, pixel: p, time: t) }
            if alert { PixelSprite.drawAlert(in: ctx, head: head, pixel: p, time: t) }

        case .desktop:
            let top = layout.notch?.maxY ?? layout.menuBarHeight
            if pose.isHanging {
                let thread = CGFloat(state.thread)
                let swingSpeed = pose == .hangSleep ? 0.8 : 1.7
                let swing = CGFloat(sin(t * swingSpeed)) * p * 1.5 * (thread / 44)
                let attach = CGPoint(x: x + swing, y: top + thread)
                var line = Path()
                line.move(to: CGPoint(x: x, y: top))
                line.addLine(to: CGPoint(x: attach.x, y: attach.y + p))
                ctx.stroke(line, with: .color(ClaudeTheme.cream.opacity(0.65)), lineWidth: max(1, p * 0.45))
                PixelSprite.draw(pose, in: ctx, at: attach, pixel: p, facing: state.facing, time: t, upsideDown: true)
                let bottom = CGPoint(x: attach.x, y: attach.y + spriteHeight)
                if pose == .hangSleep { PixelSprite.drawZzz(in: ctx, head: CGPoint(x: bottom.x, y: bottom.y + p * 8), pixel: p, time: t) }
                if alert { PixelSprite.drawAlert(in: ctx, head: CGPoint(x: bottom.x, y: bottom.y + p * 10), pixel: p, time: t) }
            } else {
                let bobSpeed = pose == .hoverSleep ? 0.9 : 2.2
                let bob = CGFloat(sin(t * bobSpeed)) * p
                let feet = layout.menuBarHeight + 8 + spriteHeight + bob
                let anchor = CGPoint(x: x, y: feet)
                PixelSprite.draw(pose, in: ctx, at: anchor, pixel: p, facing: state.facing, time: t)
                let seated = pose == .hoverType || pose == .hoverSleep
                let head = CGPoint(x: x, y: anchor.y - spriteHeight + (seated ? 2 * p : 0))
                if pose.isAsleep { PixelSprite.drawZzz(in: ctx, head: head, pixel: p, time: t) }
                if alert { PixelSprite.drawAlert(in: ctx, head: head, pixel: p, time: t) }
            }
        }
    }
}
