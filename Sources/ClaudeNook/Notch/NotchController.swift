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

/// Lets the first click on the (never active) panel go straight to the SwiftUI content.
final class NotchHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class NotchViewState: ObservableObject {
    @Published var isOpen = false
    @Published var geometry: NotchGeometry
    /// A file drag is hovering over the open notch.
    @Published var dragActive = false
    @Published var inputFocused = false
    /// Bumped to move keyboard focus into the chat field.
    @Published var focusRequest = 0
    /// Hovering the closed notch: it grows a little and shows a one-line preview.
    @Published var peeking = false
    /// The panel was opened by a file drag (stays a while, no shadow so dragging stays smooth).
    @Published var openedByDrag = false
    /// Clicking the peek opens the panel.
    var onPeekClick: (() -> Void)?

    init(geometry: NotchGeometry) {
        self.geometry = geometry
    }
}

enum NotchSizes {
    /// The transparent panel; big enough for every open size.
    static let window = CGSize(width: 720, height: 520)
    static let chat = CGSize(width: 480, height: 330)
    /// claude.ai in the notch needs more room than the CLI chat.
    static let webChat = CGSize(width: 540, height: 500)
    static let box = CGSize(width: 640, height: 262)
    static let boxSessionsExtra: CGFloat = 34
    /// A Claude Code permission request (approve / deny).
    static let permission = CGSize(width: 460, height: 200)
    /// A question with a list of answers.
    static let question = CGSize(width: 460, height: 300)
    /// How far the live activity sticks out on each side of the notch.
    static let wing: CGFloat = 84
    /// The concave "ears" where the panel meets the top of the screen.
    static let ear: CGFloat = 10
    /// Smaller ears of the closed notch.
    static let collapsedEar: CGFloat = ear * 0.6
    /// How far the hover peek grows on each side of the notch, and below it.
    static let peekSide: CGFloat = 90
    static let peekBelow: CGFloat = 24

    /// Size of the open panel; shared by the controller and the view so they never disagree.
    static func open(mode: NookMode, chatKind: ChatKind, hasSessions: Bool,
                     pending: PendingPermission? = nil) -> CGSize {
        if let pending { return pending.info.questions.isEmpty ? permission : question }
        switch mode {
        case .claude:
            return chatKind == .web ? webChat : chat
        case .box:
            var size = box
            if hasSessions { size.height += boxSessionsExtra }
            return size
        }
    }

    static func peek(notch: CGSize) -> CGSize {
        CGSize(width: notch.width + peekSide * 2, height: notch.height + peekBelow)
    }
}

/// Peeks on hover, opens on click (right away for a file drag), closes when the mouse leaves.
final class NotchController {
    let panel = NotchPanel()
    let state: NotchViewState
    private unowned let model: AppModel
    private var mouseTimer: Timer?
    private var hoverStart: Date?
    private var lastInside = Date()
    /// The notch showed the Code chat when a permission request came in.
    private var returnToChat = false
    private var lastDrag = Date.distantPast
    private var wasPressed = false
    private var dragCountAtPress = 0
    /// Made once: creating a new drag pasteboard 30 times a second made dragging lag.
    private let dragPasteboard = NSPasteboard(name: .drag)
    private var clickMonitor: Any?

    /// How long the hover has to rest on the notch before it peeks.
    private let hoverDelay: TimeInterval = 0.12
    /// How long the peek stays after the mouse leaves it.
    private let peekLinger: TimeInterval = 1.2
    /// How long the open notch stays after the mouse leaves it.
    private let leaveDelay: TimeInterval = 0.8
    /// Same, after a file drag (time to come back with the file).
    private let dragLeaveDelay: TimeInterval = 2.0

    init(model: AppModel) {
        self.model = model
        state = NotchViewState(geometry: NotchGeometry.detect())
        let host = NotchHostingView(rootView: NotchRootView(model: model, chat: model.chat, state: state))
        host.sizingOptions = []
        panel.contentView = host
        relayout(state.geometry)
        panel.orderFrontRegardless()
        state.onPeekClick = { [weak self] in self?.open() }

        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.pollMouse() }
        RunLoop.main.add(timer, forMode: .common)
        mouseTimer = timer

        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self else { return }
            let point = NSEvent.mouseLocation
            if self.state.isOpen {
                // A permission request stays until you answer it.
                if !self.openRect().contains(point) && self.model.permissions.isEmpty { self.close() }
            } else if self.state.peeking, !self.peekRect().contains(point) {
                self.endPeek()
            }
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
        NotchSizes.open(mode: model.mode, chatKind: model.chatKind, hasSessions: !model.sessions.isEmpty,
                        pending: model.permissions.first)
    }

    func openRect() -> NSRect { topRect(openSize) }

    func peekRect() -> NSRect { topRect(NotchSizes.peek(notch: state.geometry.notchRect.size)) }

    /// A rect of this size hanging from the top of the screen, centred on the notch.
    private func topRect(_ size: CGSize) -> NSRect {
        let notch = state.geometry.notchRect
        let top = state.geometry.screenFrame.maxY
        return NSRect(x: notch.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height)
    }

    /// Hovering here starts a peek: the notch plus whatever the closed notch shows.
    private func hotRect() -> NSRect {
        let notch = state.geometry.notchRect
        var rect = NSRect(x: notch.minX - 10, y: notch.minY - 6, width: notch.width + 20, height: notch.height + 8)
        switch model.collapsed {
        case .none:
            break
        case .activity:
            // The live activity only has a left wing; little Claude stands on the right.
            rect.origin.x -= NotchSizes.wing
            rect.size.width += NotchSizes.wing
        case .hud, .charging:
            rect = rect.insetBy(dx: -NotchSizes.wing, dy: 0)
        }
        return rect
    }

    /// While a file is dragged the zone is much bigger, so the notch opens before the cursor
    /// reaches the top edge (touching it during a drag opens Mission Control).
    private func dragHotRect() -> NSRect {
        let notch = state.geometry.notchRect
        let top = state.geometry.screenFrame.maxY
        return NSRect(x: notch.minX - 150, y: top - 120, width: notch.width + 300, height: 120 + 2)
    }

    func open(mode: NookMode? = nil, focusInput: Bool = false, byDrag: Bool = false) {
        if let mode { model.mode = mode }
        lastInside = Date()
        hoverStart = nil
        if state.peeking { state.peeking = false }
        if byDrag {
            lastDrag = Date()
            if !state.openedByDrag { state.openedByDrag = true }
        }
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
        if state.peeking { endPeek() }
        // Pinned open while Claude Code waits for an answer.
        guard state.isOpen, model.permissions.isEmpty else { return }
        state.isOpen = false
        state.dragActive = false
        state.inputFocused = false
        if state.openedByDrag { state.openedByDrag = false }
        panel.ignoresMouseEvents = true
        panel.makeFirstResponder(nil)
        if panel.isKeyWindow {
            // Hand the keyboard back to whatever app you were using.
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
    }

    /// A permission request arrived: open right away, no hover needed.
    func showPermissions() {
        // Asked while you were in the Code chat: go back to it afterwards instead of closing.
        if model.permissions.count == 1 && state.isOpen && model.mode == .claude && model.chatKind == .code {
            returnToChat = true
        }
        open()
    }

    /// The last permission request was answered: close, unless you're using the notch.
    func permissionsFinished() {
        let backToChat = returnToChat
        returnToChat = false
        guard state.isOpen else { return }
        if backToChat {
            if model.mode == .claude && model.chatKind == .code {
                open(focusInput: true)
                return
            }
        }
        lastInside = Date()
        let inside = openRect().insetBy(dx: -14, dy: -14).contains(NSEvent.mouseLocation)
        if !inside && !state.inputFocused { close() }
    }

    func toggle() {
        state.isOpen ? close() : open()
    }

    private func startPeek() {
        hoverStart = nil
        lastInside = Date()
        state.peeking = true
        panel.ignoresMouseEvents = false
    }

    private func endPeek() {
        guard state.peeking else { return }
        state.peeking = false
        panel.ignoresMouseEvents = true
    }

    /// Only the black shape takes clicks; everywhere else they go to the apps below.
    private func takeMouse(over shape: NSRect, at point: NSPoint) {
        let ignore = !shape.insetBy(dx: -1, dy: -2).contains(point)
        if panel.ignoresMouseEvents != ignore { panel.ignoresMouseEvents = ignore }
    }

    /// Runs 30 times a second: keep it cheap.
    private func pollMouse() {
        let point = NSEvent.mouseLocation
        let now = Date()
        let pressed = (NSEvent.pressedMouseButtons & 1) != 0
        var dragging = false
        if pressed {
            // The drag pasteboard is only worth asking while the button is down.
            let count = dragPasteboard.changeCount
            if !wasPressed { dragCountAtPress = count }
            dragging = count != dragCountAtPress
        }
        wasPressed = pressed
        if dragging { lastDrag = now }

        if !state.isOpen {
            if dragging && (dragHotRect().contains(point) || hotRect().contains(point)) {
                open(mode: .box, byDrag: true)
                return
            }
            if state.peeking {
                let peek = peekRect()
                takeMouse(over: peek, at: point)
                if peek.insetBy(dx: -6, dy: -6).contains(point) || hotRect().contains(point) {
                    lastInside = now
                } else if now.timeIntervalSince(lastInside) > peekLinger {
                    endPeek()
                }
                return
            }
            if !pressed && hotRect().contains(point) {
                if hoverStart == nil { hoverStart = now }
                if let start = hoverStart, now.timeIntervalSince(start) >= hoverDelay { startPeek() }
            } else {
                hoverStart = nil
            }
            return
        }

        let shape = openRect()
        var zone = shape.insetBy(dx: -14, dy: -14)
        if dragging { zone = zone.union(dragHotRect()) }
        let inside = zone.contains(point)
        if inside { lastInside = now }
        takeMouse(over: shape, at: point)
        let dragOver = dragging && inside
        if state.dragActive != dragOver { state.dragActive = dragOver }
        let recentDrag = now.timeIntervalSince(lastDrag) < dragLeaveDelay
        let pinned = state.inputFocused || (model.mode == .claude && model.chat.isStreaming) || dragging || recentDrag
            || !model.permissions.isEmpty
        let delay = state.openedByDrag ? dragLeaveDelay : leaveDelay
        if !inside && !pinned && now.timeIntervalSince(lastInside) > delay {
            close()
        }
    }
}
