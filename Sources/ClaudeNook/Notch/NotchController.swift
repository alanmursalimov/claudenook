import AppKit
import SwiftUI
import NookCore

final class NotchPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        // Only take keyboard focus when the text field is clicked, never on hover.
        becomesKeyOnlyIfNeeded = true
        ignoresMouseEvents = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class NotchViewState: ObservableObject {
    @Published var isOpen = false
    @Published var geometry: NotchGeometry
    /// A file drag is hovering over the open notch.
    @Published var dragActive = false
    @Published var inputFocused = false
    /// Bumped to move keyboard focus into the chat field.
    @Published var focusRequest = 0

    init(geometry: NotchGeometry) {
        self.geometry = geometry
    }
}

enum NotchSizes {
    static let window = CGSize(width: 720, height: 380)
    static let chat = CGSize(width: 480, height: 330)
    static let box = CGSize(width: 640, height: 262)
    static let boxSessionsExtra: CGFloat = 34
    /// How far the live activity sticks out on each side of the notch.
    static let wing: CGFloat = 84
    /// The concave "ears" where the panel meets the top of the screen.
    static let ear: CGFloat = 10
}

/// Opens the notch on hover, closes it when the mouse leaves, and catches file drags.
final class NotchController {
    let panel = NotchPanel()
    let state: NotchViewState
    private unowned let model: AppModel
    private var mouseTimer: Timer?
    private var hoverStart: Date?
    private var lastInside = Date()
    private var wasPressed = false
    private var dragCountAtPress = 0
    private var clickMonitor: Any?

    init(model: AppModel) {
        self.model = model
        state = NotchViewState(geometry: NotchGeometry.detect())
        let host = NSHostingView(rootView: NotchRootView(model: model, chat: model.chat, state: state))
        host.sizingOptions = []
        panel.contentView = host
        relayout(state.geometry)
        panel.orderFrontRegardless()

        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.pollMouse() }
        RunLoop.main.add(timer, forMode: .common)
        mouseTimer = timer

        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.state.isOpen else { return }
            if !self.openRect().contains(NSEvent.mouseLocation) { self.close() }
        }
    }

    func relayout(_ geometry: NotchGeometry) {
        state.geometry = geometry
        let size = NotchSizes.window
        let notch = geometry.notchRect
        let frame = NSRect(x: notch.midX - size.width / 2, y: geometry.screenFrame.maxY - size.height,
                           width: size.width, height: size.height)
        panel.setFrame(frame, display: true)
    }

    /// Size of the open panel for the current mode.
    var openSize: CGSize {
        switch model.mode {
        case .claude:
            return NotchSizes.chat
        case .box:
            var size = NotchSizes.box
            if !model.sessions.isEmpty { size.height += NotchSizes.boxSessionsExtra }
            return size
        }
    }

    func openRect() -> NSRect {
        let size = openSize
        let notch = state.geometry.notchRect
        let top = state.geometry.screenFrame.maxY
        return NSRect(x: notch.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height)
    }

    private func hotRect() -> NSRect {
        let notch = state.geometry.notchRect
        var rect = NSRect(x: notch.minX - 10, y: notch.minY - 6, width: notch.width + 20, height: notch.height + 8)
        if model.collapsed != .none {
            rect = rect.insetBy(dx: -NotchSizes.wing, dy: 0)
        }
        return rect
    }

    func open(mode: NookMode? = nil, focusInput: Bool = false) {
        if let mode { model.mode = mode }
        lastInside = Date()
        if !state.isOpen {
            state.isOpen = true
            panel.ignoresMouseEvents = false
        }
        if focusInput {
            panel.makeKey()
            state.focusRequest += 1
        }
    }

    func close() {
        guard state.isOpen else { return }
        state.isOpen = false
        state.dragActive = false
        state.inputFocused = false
        panel.ignoresMouseEvents = true
        panel.makeFirstResponder(nil)
        if panel.isKeyWindow {
            // Hand the keyboard back to whatever app you were using.
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
    }

    func toggle() {
        state.isOpen ? close() : open()
    }

    private func pollMouse() {
        let point = NSEvent.mouseLocation
        let now = Date()
        let pressed = (NSEvent.pressedMouseButtons & 1) != 0
        let dragCount = NSPasteboard(name: .drag).changeCount
        if pressed && !wasPressed { dragCountAtPress = dragCount }
        wasPressed = pressed
        let dragging = pressed && dragCount != dragCountAtPress

        if !state.isOpen {
            if hotRect().contains(point) {
                if dragging {
                    open(mode: .box)
                } else if !pressed {
                    if hoverStart == nil { hoverStart = now }
                    if let start = hoverStart, now.timeIntervalSince(start) >= 0.12 {
                        hoverStart = nil
                        open()
                    }
                }
            } else {
                hoverStart = nil
            }
            return
        }

        let inside = openRect().insetBy(dx: -14, dy: -14).contains(point)
        if inside { lastInside = now }
        if state.dragActive != (dragging && inside) { state.dragActive = dragging && inside }
        let pinned = state.inputFocused || (model.mode == .claude && model.chat.isStreaming) || dragging
        if !inside && !pinned && now.timeIntervalSince(lastInside) > 0.45 {
            close()
        }
    }
}
