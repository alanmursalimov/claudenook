import AppKit
import SwiftUI
import WebKit

/// Owns the one claude.ai web view. It lives as long as the app, so the page (and a reply that's
/// still streaming) survives the notch closing or switching to Code and back.
final class WebChatController: NSObject, ObservableObject {
    static let shared = WebChatController()

    static let home = URL(string: "https://claude.ai/new")!
    /// A current Safari, so claude.ai serves its normal site rather than an "unsupported browser" page.
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.2 Safari/605.1.15"
    /// Main-frame navigation stays inside the notch only for these sites (and their subdomains).
    static let allowedHosts = ["claude.ai", "claude.com", "anthropic.com", "accounts.google.com", "appleid.apple.com"]

    @Published private(set) var isLoading = false
    /// The first page load finished (until then a dark placeholder covers the white flash).
    @Published private(set) var hasLoaded = false
    @Published private(set) var loadError: String?
    /// On claude.ai's login / sign-up pages.
    @Published private(set) var onLoginPage = false

    /// Called with true when you click into the page, false when it loses keyboard focus.
    var onFocusChange: ((Bool) -> Void)?

    private var busy = false
    private var urlObservation: NSKeyValueObservation?
    private var clickMonitor: Any?
    private lazy var view: NookWebView = makeWebView()

    /// Creates and loads the web view the first time it's asked for.
    var webView: NookWebView { view }

    private func makeWebView() -> NookWebView {
        let contentController = WKUserContentController()
        contentController.addUserScript(WKUserScript(source: Self.activityScript, injectionTime: .atDocumentEnd,
                                                     forMainFrameOnly: true))
        // The content controller keeps its handlers alive; the proxy breaks the cycle.
        contentController.add(WeakScriptHandler(self), name: "nook")

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default() // persistent cookies: log in once
        config.userContentController = contentController

        let webView = NookWebView(frame: .zero, configuration: config)
        webView.customUserAgent = Self.userAgent
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.underPageBackgroundColor = NSColor(calibratedRed: 0.149, green: 0.149, blue: 0.141, alpha: 1)
        webView.onFocusChange = { [weak self] focused in self?.focusChanged(focused) }
        urlObservation = webView.observe(\.url, options: [.initial, .new]) { [weak self] webView, _ in
            let url = webView.url
            DispatchQueue.main.async { self?.urlChanged(url) }
        }
        // Belt and braces for NookWebView.mouseDown: a click that lands on one of WebKit's own
        // subviews still has to make the (non-activating) panel key.
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            self?.clicked(event)
            return event
        }
        // Dark like the notch, unless you picked a theme on claude.ai.
        webView.appearance = NSAppearance(named: .darkAqua)
        // No @Published changes here: this runs while SwiftUI builds the view.
        webView.load(URLRequest(url: Self.home))
        return webView
    }

    // MARK: Actions

    func reload() {
        loadError = nil
        if view.url == nil {
            view.load(URLRequest(url: Self.home))
        } else {
            view.reload()
        }
    }

    func goHome() {
        loadError = nil
        view.load(URLRequest(url: Self.home))
    }

    func openInBrowser() {
        NSWorkspace.shared.open(view.url ?? Self.home)
    }

    /// Moves keyboard focus into the page (e.g. when the notch opens with "focus input").
    func focus(retry: Bool = true) {
        guard let window = view.window else {
            // The notch may still be building the view.
            if retry {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.focus(retry: false) }
            }
            return
        }
        window.makeKey()
        window.makeFirstResponder(view)
    }

    /// Pastes the clipboard (a screenshot) into claude.ai's message box. Best effort: it relies on
    /// the page's composer being a contenteditable / textarea that takes pasted images.
    func pasteIntoComposer() {
        focus()
        let webView = view
        let script = #"""
        (function () {
          var box = document.querySelector('div[contenteditable="true"]') || document.querySelector('textarea');
          if (box) { box.focus(); return true; }
          return false;
        })();
        """#
        webView.evaluateJavaScript(script) { _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                _ = NSApp.sendAction(#selector(NSText.paste(_:)), to: webView, from: webView)
            }
        }
    }

    private func clicked(_ event: NSEvent) {
        let webView = view
        guard let window = webView.window, event.window === window, !webView.isHiddenOrHasHiddenAncestor,
              webView.bounds.contains(webView.convert(event.locationInWindow, from: nil)) else { return }
        if !window.isKeyWindow { window.makeKey() }
        if (window.firstResponder as? NSView)?.isDescendant(of: webView) != true {
            window.makeFirstResponder(webView)
        }
        focusChanged(true)
    }

    // MARK: State

    private func setBusy(_ busy: Bool) {
        guard busy != self.busy else { return }
        self.busy = busy
        AppModel.shared.setWebChatBusy(busy)
    }

    private func focusChanged(_ focused: Bool) {
        // Outside of the current view update / responder change.
        DispatchQueue.main.async { [weak self] in self?.onFocusChange?(focused) }
    }

    private func urlChanged(_ url: URL?) {
        let path = url?.path.lowercased() ?? ""
        let login = Self.isAllowed(url) && ["/login", "/signup", "/magic-link", "/verify"].contains { path.hasPrefix($0) }
        if login != onLoginPage { onLoginPage = login }
    }

    fileprivate func handle(_ message: WKScriptMessage) {
        // Only trust the page we loaded, not whatever a frame or a foreign page posts.
        guard message.frameInfo.isMainFrame,
              Self.isAllowedHost(message.frameInfo.securityOrigin.host),
              let body = message.body as? [String: Any] else { return }
        if let busy = body["busy"] as? Bool { setBusy(busy) }
        if (body["typing"] as? Bool) == true { AppModel.shared.noteTyping() }
    }

    static func isAllowed(_ url: URL?) -> Bool {
        isAllowedHost(url?.host)
    }

    static func isAllowedHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty else { return false }
        return allowedHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Watches for claude.ai's "Stop response" button (= Claude is answering) and for typing.
    static let activityScript = """
    (function () {
      if (window.__nookInstalled) { return; }
      window.__nookInstalled = true;
      function post(message) {
        try { window.webkit.messageHandlers.nook.postMessage(message); } catch (e) {}
      }
      var unrelated = /dictat|record|voice|listen|audio|shar|video|camera|screen/;
      var last = null;
      function check() {
        var busy = false;
        var buttons = document.querySelectorAll('button[aria-label*="stop" i], button[aria-label*="cancel" i]');
        for (var i = 0; i < buttons.length; i++) {
          var label = (buttons[i].getAttribute('aria-label') || '').toLowerCase();
          if (unrelated.test(label)) { continue; }
          if (label.indexOf('cancel') !== -1 && !/respon|generat|compact/.test(label)) { continue; }
          if (buttons[i].getClientRects().length === 0) { continue; }
          busy = true;
          break;
        }
        if (busy !== last) { last = busy; post({ busy: busy }); }
      }
      var scheduled = false;
      new MutationObserver(function () {
        if (scheduled) { return; }
        scheduled = true;
        setTimeout(function () { scheduled = false; check(); }, 250);
      }).observe(document.documentElement, {
        childList: true, subtree: true, attributes: true, attributeFilter: ['aria-label', 'disabled', 'hidden']
      });
      setInterval(check, 1000);
      check();
      var lastKey = 0;
      document.addEventListener('keydown', function () {
        var now = Date.now();
        if (now - lastKey > 300) { lastKey = now; post({ typing: true }); }
      }, true);
      window.addEventListener('pagehide', function () { post({ busy: false }); });
    })();
    """
}

// MARK: - WebKit delegates

extension WebChatController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if ["about", "data", "blob"].contains(scheme) {
            decisionHandler(.allow)
            return
        }
        guard scheme == "http" || scheme == "https" else {
            // mailto:, claude:, ... belong to other apps.
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        // Frames (captcha, payments, embeds) do what the page wants; only top-level pages are policed.
        let mainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        if !mainFrame || Self.isAllowed(url) {
            decisionHandler(.allow)
        } else {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        loadError = nil
        setBusy(false) // a new page: the script reports again once it's loaded
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        // didFinish can take long on a busy page; don't hide it behind the placeholder forever.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, !self.hasLoaded else { return }
            self.hasLoaded = true
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        hasLoaded = true
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        setBusy(false)
        isLoading = false
        webView.reload()
    }

    private func failed(_ error: Error) {
        isLoading = false
        let nsError = error as NSError
        // Cancelled loads (we opened a link in the browser, or the page navigated again) aren't errors.
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 { return } // frame load interrupted
        loadError = nsError.localizedDescription
        setBusy(false)
    }
}

extension WebChatController: WKUIDelegate {
    /// Links with target="_blank" and window.open.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url {
            if Self.isAllowed(url) {
                webView.load(URLRequest(url: url))
            } else if url.scheme?.lowercased().hasPrefix("http") == true {
                NSWorkspace.shared.open(url)
            }
        }
        return nil
    }

    /// File attachments ("+" → upload).
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.canChooseFiles = true
        NSApp.activate(ignoringOtherApps: true)
        completionHandler(panel.runModal() == .OK ? panel.urls : nil)
    }
}

/// Forwards script messages without the content controller retaining the controller.
private final class WeakScriptHandler: NSObject {
    weak var target: WebChatController?

    init(_ target: WebChatController) {
        self.target = target
    }
}

extension WeakScriptHandler: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.handle(message)
    }
}

// MARK: - The web view

/// Takes keyboard focus when clicked, even though the notch panel only becomes key when needed,
/// and gives the usual ⌘ shortcuts (there's no Edit menu in an accessory app).
final class NookWebView: WKWebView {
    var onFocusChange: ((Bool) -> Void)?

    override var needsPanelToBecomeKey: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if let window {
            if !window.isKeyWindow { window.makeKey() }
            if window.firstResponder !== self { window.makeFirstResponder(self) }
        }
        onFocusChange?(true)
        super.mouseDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange?(true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { onFocusChange?(false) }
        return accepted
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // Undo/redo stay with the page (claude.ai's editor keeps its own history).
        if flags == .command, (window?.firstResponder as? NSView)?.isDescendant(of: self) == true,
           let key = event.charactersIgnoringModifiers?.lowercased() {
            let action: Selector?
            switch key {
            case "x": action = #selector(NSText.cut(_:))
            case "c": action = #selector(NSText.copy(_:))
            case "v": action = #selector(NSText.paste(_:))
            case "a": action = #selector(NSText.selectAll(_:))
            default: action = nil
            }
            if let action, NSApp.sendAction(action, to: self, from: self) { return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - SwiftUI

/// claude.ai inside the notch.
struct WebChatView: View {
    @ObservedObject var web: WebChatController
    /// Mirrors "the page has keyboard focus" (pins the notch open while you type).
    var onFocusChange: (Bool) -> Void

    var body: some View {
        ZStack {
            WebViewHost(controller: web, onFocusChange: onFocusChange)
                .opacity(web.hasLoaded ? 1 : 0)
            if !web.hasLoaded {
                VStack(spacing: 10) {
                    if let error = web.loadError {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.system(size: 18))
                            .foregroundStyle(ClaudeTheme.tertiary)
                        Text(error)
                            .font(ClaudeTheme.sans(11))
                            .foregroundStyle(ClaudeTheme.secondary)
                            .multilineTextAlignment(.center)
                        Button("Try again") { web.reload() }
                            .buttonStyle(.plain)
                            .font(ClaudeTheme.sans(11, weight: .semibold))
                            .foregroundStyle(ClaudeTheme.orange)
                    } else {
                        SparkShape().fill(ClaudeTheme.orange).frame(width: 22, height: 22)
                            .phaseAnimator([0.4, 1.0]) { view, opacity in view.opacity(opacity) } animation: { _ in .easeInOut(duration: 0.8) }
                        Text("Opening claude.ai…")
                            .font(ClaudeTheme.sans(11))
                            .foregroundStyle(ClaudeTheme.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(ClaudeTheme.card))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(ClaudeTheme.stroke))
        .overlay(alignment: .bottom) {
            if web.onLoginPage {
                LoginHint().padding(8)
            }
        }
    }
}

/// Google blocks its sign-in inside embedded web views.
private struct LoginHint: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle.fill").font(.system(size: 10))
            Text("Google sign-in doesn't work in here – continue with email and enter the code you get.")
                .font(ClaudeTheme.sans(10.5))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(ClaudeTheme.cream)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Capsule().fill(ClaudeTheme.ink.opacity(0.92)))
        .overlay(Capsule().stroke(ClaudeTheme.stroke))
        .allowsHitTesting(false)
    }
}

/// Hosts the shared web view in a fresh container, so SwiftUI tearing down one host (the notch
/// closing) never pulls the web view out of the next one.
private struct WebViewHost: NSViewRepresentable {
    let controller: WebChatController
    let onFocusChange: (Bool) -> Void

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        let webView = controller.webView
        webView.removeFromSuperview()
        webView.frame = container.bounds
        webView.autoresizingMask = [.width, .height]
        container.addSubview(webView)
        controller.onFocusChange = onFocusChange
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        controller.onFocusChange = onFocusChange
        let webView = controller.webView
        if webView.superview !== container {
            webView.removeFromSuperview()
            webView.frame = container.bounds
            container.addSubview(webView)
        }
    }

    static func dismantleNSView(_ container: NSView, coordinator: ()) {
        for subview in container.subviews where subview is NookWebView {
            subview.removeFromSuperview()
        }
    }
}
