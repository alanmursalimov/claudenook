import XCTest
@testable import NookCore

final class DesktopPermissionTests: XCTestCase {
    func testClassifiesButtonLabels() {
        let cases: [(String, PermissionButtonKind)] = [
            ("Allow", .allow), ("allow once", .allow), ("Yes", .allow), ("Approve", .allow), ("Accept", .allow),
            ("1. Yes", .allow), ("Allow ⌘⏎", .allow), ("Erlauben", .allow), ("Autoriser", .allow), ("Sí", .allow),
            ("Always allow", .allowAlways), ("Allow always", .allowAlways), ("Allow for this session", .allowAlways),
            ("Yes, and don't ask again for git commands", .allowAlways), ("Yes, allow all edits during this session", .allowAlways),
            ("Immer erlauben", .allowAlways), ("Für diese Sitzung erlauben", .allowAlways),
            ("Erlauben für diese Sitzung", .allowAlways), ("Toujours autoriser", .allowAlways),
            ("Deny", .deny), ("Reject", .deny), ("Don't allow", .deny), ("Don’t Allow", .deny), ("Do not allow", .deny),
            ("No", .deny), ("No, and tell Claude what to do differently", .deny), ("Decline", .deny),
            ("Ablehnen", .deny), ("Nicht erlauben", .deny), ("Refuser", .deny), ("Nein", .deny),
            ("Stop", .other), ("Send message", .other), ("Notifications", .other), ("Allowed tools", .other),
            ("", .other), ("Copy", .other), ("Yesterday", .other),
            (String(repeating: "allow ", count: 40), .other),
        ]
        for (label, kind) in cases {
            XCTAssertEqual(DesktopPermission.classify(label), kind, label)
        }
    }

    func testKeyHintsAndQuestions() {
        let cases: [(String, PermissionButtonKind)] = [
            ("Allow (Enter)", .allow), ("Allow ⌘↵", .allow), ("Allow ↵", .allow), ("Allow ⌘ Return", .allow),
            ("Yes, allow", .allow), ("Allow once ⌘⏎", .allow), ("Always allow (Tab)", .allowAlways),
            ("Esc Deny", .deny), ("Deny (Esc)", .deny), ("Deny esc", .deny), ("Enter", .other), ("Esc", .other),
            ("Allow Claude to run this command?", .other), ("Allow this edit?", .other), ("Allow?", .other),
        ]
        for (label, kind) in cases {
            XCTAssertEqual(DesktopPermission.classify(label), kind, label)
        }
    }

    func testPrefersRealButtons() {
        XCTAssertEqual(DesktopPermission.preferredIndex(roles: ["AXRadioButton", "AXButton"]), 1)
        XCTAssertEqual(DesktopPermission.preferredIndex(roles: ["AXMenuItem", "AXRadioButton", "AXButton", "AXButton"]), 2)
        XCTAssertEqual(DesktopPermission.preferredIndex(roles: ["AXRadioButton", "AXMenuItem"]), 1)
        XCTAssertEqual(DesktopPermission.preferredIndex(roles: ["AXButton", "AXButton"]), 0)
        XCTAssertNil(DesktopPermission.preferredIndex(roles: []))
    }

    func testNeedsAllowAndDeny() {
        XCTAssertTrue(DesktopPermission.isPrompt([.allow, .deny]))
        XCTAssertTrue(DesktopPermission.isPrompt([.other, .allowAlways, .deny]))
        XCTAssertFalse(DesktopPermission.isPrompt([.allow, .allowAlways]))
        XCTAssertFalse(DesktopPermission.isPrompt([.deny, .other]))
        XCTAssertFalse(DesktopPermission.isPrompt([]))
    }

    func testSummaryOfBashPrompt() {
        let info = DesktopPermission.summary(
            texts: ["Allow Claude to run this command?", "Bash", "npm test -- --watch=false", "Allow", "Deny"],
            buttonLabels: ["Allow", "Deny"])
        XCTAssertEqual(info.toolName, "Bash")
        XCTAssertEqual(info.title, "Bash")
        XCTAssertEqual(info.detail, "npm test -- --watch=false")
        XCTAssertEqual(info.description, "Allow Claude to run this command?")
        XCTAssertEqual(info.sessionId, DesktopPermission.sessionId)
        XCTAssertNil(info.cwd)
        XCTAssertFalse(info.hasAlwaysOption)
        XCTAssertFalse(info.prefersTerminal)
    }

    func testSummaryOfCLIStyleLines() {
        let bash = DesktopPermission.summary(texts: ["Bash(git push origin main)", "Do you want to proceed?"])
        XCTAssertEqual(bash.toolName, "Bash")
        XCTAssertEqual(bash.detail, "git push origin main")

        let edit = DesktopPermission.summary(texts: ["Edit: /Users/me/app/Sources/main.swift"])
        XCTAssertEqual(edit.title, "Edit · main.swift")
        XCTAssertEqual(edit.detail, "/Users/me/app/Sources/main.swift")

        let mcp = DesktopPermission.summary(texts: ["Claude wants to use mcp__github__create_issue", "repo: claudenook"])
        XCTAssertEqual(mcp.toolName, "mcp__github__create_issue")
        XCTAssertEqual(mcp.mcpServer, "github")
        XCTAssertEqual(mcp.title, "github · create_issue")
    }

    func testSummaryGuessesToolFromQuestion() {
        let edit = DesktopPermission.summary(texts: ["Claude wants to edit a file.", "/p/Package.swift"])
        XCTAssertEqual(edit.toolName, "Edit")
        XCTAssertEqual(edit.title, "Edit · Package.swift")
        XCTAssertEqual(edit.detail, "/p/Package.swift")

        let fetch = DesktopPermission.summary(texts: ["Allow fetching this page?", "https://example.com/docs"])
        XCTAssertEqual(fetch.toolName, "WebFetch")
        XCTAssertEqual(fetch.title, "Fetch · example.com")

        let url = DesktopPermission.summary(texts: ["https://example.com/a"])
        XCTAssertEqual(url.toolName, "WebFetch")

        let unknown = DesktopPermission.summary(texts: [])
        XCTAssertEqual(unknown.toolName, "")
        XCTAssertEqual(unknown.title, "this action")
        XCTAssertEqual(unknown.detail, "")
        XCTAssertNil(unknown.description)
    }

    func testDuplicateOfHookRequest() {
        let now = Date()
        XCTAssertFalse(DesktopPermission.isDuplicate(promptSeenAt: now, lastHookRequestAt: nil))
        XCTAssertTrue(DesktopPermission.isDuplicate(promptSeenAt: now, lastHookRequestAt: now.addingTimeInterval(-1.5)))
        XCTAssertTrue(DesktopPermission.isDuplicate(promptSeenAt: now, lastHookRequestAt: now.addingTimeInterval(1)))
        XCTAssertFalse(DesktopPermission.isDuplicate(promptSeenAt: now, lastHookRequestAt: now.addingTimeInterval(-3)))
    }

    func testSignatureChangesWithContent() {
        let a = DesktopPermission.summary(texts: ["Bash", "ls"])
        let b = DesktopPermission.summary(texts: ["Bash", "rm -rf build"])
        XCTAssertNotEqual(DesktopPermission.signature(buttonLabels: ["Allow", "Deny"], info: a),
                          DesktopPermission.signature(buttonLabels: ["Allow", "Deny"], info: b))
        XCTAssertEqual(DesktopPermission.signature(buttonLabels: ["Allow", "Deny"], info: a),
                       DesktopPermission.signature(buttonLabels: ["Allow", "Deny"], info: a))
    }

    func testDebounceNeedsTwoSightings() {
        var debounce = DesktopPermissionDebounce()
        XCTAssertEqual(debounce.observe("a"), .none)
        XCTAssertEqual(debounce.observe("a"), .appeared("a"))
        XCTAssertEqual(debounce.observe("a"), .none)
        XCTAssertEqual(debounce.shown, "a")
        XCTAssertEqual(debounce.observe(nil), .gone("a"))
        XCTAssertNil(debounce.shown)
        XCTAssertEqual(debounce.observe(nil), .none)
    }

    func testDebounceResetsOnMissAndChange() {
        var debounce = DesktopPermissionDebounce()
        XCTAssertEqual(debounce.observe("a"), .none)
        XCTAssertEqual(debounce.observe(nil), .none)
        XCTAssertEqual(debounce.observe("a"), .none)
        XCTAssertEqual(debounce.observe("b"), .none)
        XCTAssertEqual(debounce.observe("b"), .appeared("b"))
        // Another prompt in its place: the old one is gone at once, the new one needs its own sightings.
        XCTAssertEqual(debounce.observe("c"), .gone("b"))
        XCTAssertEqual(debounce.observe("c"), .appeared("c"))
    }
}
