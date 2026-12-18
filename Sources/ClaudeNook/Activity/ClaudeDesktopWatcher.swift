import AppKit
import ApplicationServices

/// Experimental: tells whether the Claude desktop app is generating a reply, by looking for its
/// "Stop" button through the Accessibility API. Needs Accessibility permission and may break when
/// the app's interface changes.
final class ClaudeDesktopWatcher {
    static let bundleIDs = ["com.anthropic.claudefordesktop", "com.anthropic.claude"]

    var onChange: ((Bool) -> Void)?
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "claudenook.desktop-watcher", qos: .utility)
    private var lastBusy = false
    private var primed = Set<pid_t>()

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
        queue.async { [weak self] in self?.report(false) }
    }

    private func poll() {
        guard AXIsProcessTrusted(),
              let app = Self.bundleIDs.lazy.compactMap({ NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }).first
        else {
            report(false)
            return
        }
        let pid = app.processIdentifier
        let element = AXUIElementCreateApplication(pid)
        if !primed.contains(pid) {
            // Electron apps only build their accessibility tree when asked to.
            AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            primed.insert(pid)
        }
        var budget = 4000
        var busy = false
        for window in children(of: element, attribute: kAXWindowsAttribute as String) {
            if search(window, depth: 0, budget: &budget) {
                busy = true
                break
            }
        }
        report(busy)
    }

    private func search(_ element: AXUIElement, depth: Int, budget: inout Int) -> Bool {
        guard budget > 0, depth < 45 else { return false }
        budget -= 1
        if (string(element, kAXRoleAttribute as String)) == (kAXButtonRole as String) {
            let label = [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute]
                .compactMap { string(element, $0 as String) }
                .joined(separator: " ")
                .lowercased()
            if label.contains("stop response") || label.contains("stop generating")
                || label == "stop" || label.hasPrefix("stop ") {
                return true
            }
        }
        for child in children(of: element, attribute: kAXChildrenAttribute as String) {
            if search(child, depth: depth + 1, budget: &budget) { return true }
        }
        return false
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

    private func report(_ busy: Bool) {
        guard busy != lastBusy else { return }
        lastBusy = busy
        DispatchQueue.main.async { [weak self] in self?.onChange?(busy) }
    }
}
