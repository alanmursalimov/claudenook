import AppKit
import ApplicationServices
import NookCore

/// Experimental: tells whether the Claude desktop app is generating a reply, by looking for its
/// "Stop" button through the Accessibility API. Needs Accessibility permission and may break when
/// the app's interface changes. Keeps showing "busy" while the app's window is on another desktop or
/// closed, and while a busy view (a Code session, a chat) is off screen because you switched to another.
final class ClaudeDesktopWatcher {
    static let bundleIDs = ["com.anthropic.claudefordesktop", "com.anthropic.claude"]

    var onChange: ((Bool) -> Void)?
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "claudenook.desktop-watcher", qos: .utility)
    private var lastBusy = false
    private var primed = Set<pid_t>()
    /// Two misses in a row before going idle; keeps the last state while the window is on another Space,
    /// closed, or showing another view than the busy one.
    private var filter = DesktopBusyFilter()
    /// The composer: the container the stop (or send) button was last found in. Searched first, so
    /// most polls don't have to walk the whole conversation.
    private var anchor: AXUIElement?
    private var pollCount = 0
    /// A send button seen during the last full search (to find the composer while idle).
    private var sendButton: AXUIElement?

    /// Roles whose children never hold a button worth finding; skipping them keeps long
    /// conversations (thousands of text nodes) inside the search budget.
    private static let leafRoles: Set<String> = [
        kAXStaticTextRole as String, kAXImageRole as String, kAXTextAreaRole as String,
        kAXTextFieldRole as String, "AXLink", "AXHeading",
    ]

    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func start() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1.5, leeway: .milliseconds(300))
        timer.setEventHandler { [weak self] in self?.poll() }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
        queue.async { [weak self] in
            guard let self else { return }
            self.anchor = nil
            self.sendButton = nil
            self.observe(.gone)
        }
    }

    private func poll() {
        guard AXIsProcessTrusted(),
              let app = Self.bundleIDs.lazy.compactMap({ NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }).first
        else {
            anchor = nil
            observe(.gone)
            return
        }
        let pid = app.processIdentifier
        let element = AXUIElementCreateApplication(pid)
        if !primed.contains(pid) {
            // Electron apps only build their accessibility tree when asked to.
            AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            primed.insert(pid)
        }

        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value)
        let windows = (value as? [AnyObject])?.map { $0 as! AXUIElement } ?? []
        if windows.isEmpty {
            // kAXWindows only lists windows on the current Space: after switching desktops (or with
            // the app fullscreen elsewhere) it's empty although the app keeps working. A closed window
            // doesn't stop a running Code session either. Keep the last state until we can look again.
            observe(.hidden)
            return
        }

        // Fast path: the stop button appears where the send button was. Still walk the whole
        // window every few polls in case it shows up somewhere else.
        pollCount += 1
        if let anchor, string(anchor, kAXRoleAttribute as String) != nil {
            var budget = 600
            if let button = findStop(anchor, depth: 0, budget: &budget) {
                observe(.busy, views: viewKey(of: button).map { [$0] } ?? [])
                return
            }
            if pollCount % 4 != 0 {
                observe(.idle, views: visibleViews(near: anchor, windows: windows))
                return
            }
        }
        var budget = 8000
        sendButton = nil
        for window in windows {
            if let button = findStop(window, depth: 0, budget: &budget) {
                anchor = composer(around: button)
                observe(.busy, views: viewKey(of: button).map { [$0] } ?? [])
                return
            }
        }
        if let sendButton { anchor = composer(around: sendButton) }
        sendButton = nil
        let shown = anchor.flatMap { string($0, kAXRoleAttribute as String) != nil ? $0 : nil }
        observe(.idle, views: visibleViews(near: shown, windows: windows))
    }

    /// Every view on screen: the composer's page, plus each page (web area) in the windows, found
    /// breadth-first a few levels below the window without walking into them.
    private func visibleViews(near anchor: AXUIElement?, windows: [AXUIElement]) -> [String] {
        var keys: [String] = []
        if let key = viewKey(of: anchor) { keys.append(key) }
        var queue = windows
        var budget = 400
        while !queue.isEmpty, budget > 0 {
            let element = queue.removeFirst()
            budget -= 1
            guard let role = string(element, kAXRoleAttribute as String) else { continue }
            if role == "AXWebArea" {
                if let url = pageURL(element), let key = DesktopBusyFilter.viewKey(forURL: url), !keys.contains(key) {
                    keys.append(key)
                }
                continue
            }
            if Self.leafRoles.contains(role) || role == (kAXButtonRole as String) { continue }
            queue += children(of: element, attribute: kAXChildrenAttribute as String)
        }
        return keys
    }

    /// Which part of the app (the chats, the Code tab, ...) an element is in, from the URL of the page
    /// around it. nil when it can't be told; the filter then just counts misses.
    private func viewKey(of element: AXUIElement?) -> String? {
        var node = element
        var steps = 0
        while let current = node, steps < 80 {
            if string(current, kAXRoleAttribute as String) == "AXWebArea" {
                guard let url = pageURL(current) else { return nil }
                return DesktopBusyFilter.viewKey(forURL: url)
            }
            node = parent(of: current)
            steps += 1
        }
        return nil
    }

    private func pageURL(_ webArea: AXUIElement) -> String? {
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(webArea, "AXURL" as CFString, &value) == .success, let value {
            if CFGetTypeID(value) == CFURLGetTypeID() {
                return CFURLGetString((value as! CFURL)) as String
            }
            if let text = value as? String, !text.isEmpty { return text }
        }
        if let document = string(webArea, "AXDocument"), !document.isEmpty { return document }
        return nil
    }

    private func composer(around button: AXUIElement) -> AXUIElement? {
        guard let parent = parent(of: button) else { return nil }
        return self.parent(of: parent) ?? parent
    }

    private static func isSendLabel(_ label: String) -> Bool {
        let lower = label.lowercased()
        return ["send", "senden", "envoyer", "enviar", "invia"].contains { lower.hasPrefix($0) }
    }

    /// Depth-first, last child first: the composer (and its stop button) sits at the end of the
    /// window, after the whole conversation.
    private func findStop(_ element: AXUIElement, depth: Int, budget: inout Int) -> AXUIElement? {
        guard budget > 0, depth < 80 else { return nil }
        budget -= 1
        guard let role = string(element, kAXRoleAttribute as String) else { return nil }
        if role == (kAXButtonRole as String) {
            let label = [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute]
                .compactMap { string(element, $0 as String) }
                .joined(separator: " ")
            if StopButtonLabel.matches(label) { return element }
            if sendButton == nil, Self.isSendLabel(label) { sendButton = element }
            return nil
        }
        if Self.leafRoles.contains(role) { return nil }
        for child in children(of: element, attribute: kAXChildrenAttribute as String).reversed() {
            if let hit = findStop(child, depth: depth + 1, budget: &budget) { return hit }
        }
        return nil
    }

    private func parent(of element: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private func children(of element: AXUIElement, attribute: String) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let array = value as? [AnyObject] else { return [] }
        return array.map { $0 as! AXUIElement }
    }

    private func observe(_ observation: DesktopBusyFilter.Observation, views: [String] = []) {
        report(filter.observe(observation, views: views, at: Date()))
    }

    private func report(_ busy: Bool) {
        guard busy != lastBusy else { return }
        lastBusy = busy
        DispatchQueue.main.async { [weak self] in self?.onChange?(busy) }
    }
}
