import XCTest
@testable import NookCore

final class PermissionInputEchoTests: XCTestCase {
    private func decision(_ json: String, _ answer: PermissionDecision) throws -> [String: Any]? {
        let info = try XCTUnwrap(PermissionRequestInfo.decode(Data(json.utf8)))
        let body = info.responseBody(for: answer)
        guard !body.isEmpty else { return nil }
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let output = try XCTUnwrap(object["hookSpecificOutput"] as? [String: Any])
        return output["decision"] as? [String: Any]
    }

    private let question = #"""
    {"hook_event_name":"PermissionRequest","session_id":"s","tool_name":"AskUserQuestion","tool_input":{"questions":[
      {"question":"Which one?","header":"Pick","multiSelect":true,
       "options":[{"label":"A","description":"a"},{"label":"B","description":"b"},{"label":"C","description":""}]}]}}
    """#

    /// Claude Code ignores "allow" for a plan unless its input comes back.
    func testPlanSendsItsInputBack() throws {
        let plan = #"{"session_id":"s","tool_name":"ExitPlanMode","tool_input":{"plan":"do it","planFilePath":"/p.md"}}"#
        let allow = try XCTUnwrap(try decision(plan, .allow))
        XCTAssertEqual(allow["updatedInput"] as? [String: String], ["plan": "do it", "planFilePath": "/p.md"])
        XCTAssertNil(try decision(plan, .deny)?["updatedInput"])
        let bash = #"{"session_id":"s","tool_name":"Bash","tool_input":{"command":"ls"}}"#
        XCTAssertNil(try decision(bash, .allow)?["updatedInput"])
    }

    func testQuestionAnswers() throws {
        let info = try XCTUnwrap(PermissionRequestInfo.decode(Data(question.utf8)))
        XCTAssertFalse(info.prefersTerminal)
        let first = try XCTUnwrap(info.questions.first)
        XCTAssertTrue(first.multiSelect)
        XCTAssertNil(first.options[2].description)
        XCTAssertEqual(first.answer(picked: [2, 0]), "A, C")

        let answered = try XCTUnwrap(try decision(question, .answer(["Which one?": "B"])))
        XCTAssertEqual(answered["behavior"] as? String, "allow")
        let input = try XCTUnwrap(answered["updatedInput"] as? [String: Any])
        XCTAssertEqual(input["answers"] as? [String: String], ["Which one?": "B"])
        XCTAssertEqual((input["questions"] as? [[String: Any]])?.count, 1)
        // "Allow" isn't an answer.
        XCTAssertNil(try decision(question, .allow))
    }

    func testAlwaysAllowLeavesTheSessionModeAlone() {
        let rule: [String: Any] = ["type": "addRules"]
        let mode: [String: Any] = ["type": "setMode", "mode": "acceptEdits"]
        XCTAssertEqual(PermissionDecision.alwaysUpdates([rule, mode]).count, 1)
        XCTAssertEqual(PermissionDecision.alwaysUpdates([mode]).count, 1)
    }

    func testMatchesAppPromptWithHookRequest() {
        func info(_ tool: String, _ detail: String) -> PermissionRequestInfo {
            PermissionRequestInfo(sessionId: "s", cwd: nil, toolName: tool, title: tool, detail: detail)
        }
        XCTAssertTrue(DesktopPermission.asksTheSame(info("", "swift build -c…"), info("Bash", "swift build -c release")))
        XCTAssertFalse(DesktopPermission.asksTheSame(info("Bash", "rm -rf build"), info("Bash", "swift test")))
        XCTAssertTrue(DesktopPermission.mayAskTheSame(info("Bash", "rm -rf build"), info("Bash", "swift test")))
        for clock in ["12s", "1m 05s", "0:42", "(3.5 s)"] { XCTAssertTrue(DesktopPermission.isClock(clock), clock) }
        for text in ["ls", "12 files", "make 3s"] { XCTAssertFalse(DesktopPermission.isClock(text), text) }
    }
}

final class PermissionRequestInfoTests: XCTestCase {
    private func decode(_ json: String) -> PermissionRequestInfo? {
        PermissionRequestInfo.decode(Data(json.utf8))
    }

    private let docsExample = #"""
    {"session_id":"abc123","transcript_path":"/t.jsonl","cwd":"/Users/me/claudenook","permission_mode":"default",
     "hook_event_name":"PermissionRequest","tool_name":"Bash",
     "tool_input":{"command":"rm -rf node_modules","description":"Remove node_modules directory"},
     "permission_suggestions":[{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"rm -rf node_modules"}],
                                "behavior":"allow","destination":"localSettings"}]}
    """#

    func testDecodesBash() throws {
        let info = try XCTUnwrap(decode(docsExample))
        XCTAssertEqual(info.sessionId, "abc123")
        XCTAssertEqual(info.projectName, "claudenook")
        XCTAssertEqual(info.toolName, "Bash")
        XCTAssertNil(info.mcpServer)
        XCTAssertEqual(info.title, "Bash")
        XCTAssertEqual(info.detail, "rm -rf node_modules")
        XCTAssertEqual(info.description, "Remove node_modules directory")
        XCTAssertTrue(info.hasAlwaysOption)
        XCTAssertFalse(info.prefersTerminal)
    }

    func testTitlesAndDetails() throws {
        let edit = try XCTUnwrap(decode(#"""
        {"hook_event_name":"PermissionRequest","session_id":"s","tool_name":"Edit",
         "tool_input":{"file_path":"/p/Package.swift","old_string":"let a = 1\nmore","new_string":"let a = 2"}}
        """#))
        XCTAssertEqual(edit.title, "Edit · Package.swift")
        XCTAssertEqual(edit.detail, "/p/Package.swift\n− let a = 1\n+ let a = 2")
        XCTAssertFalse(edit.hasAlwaysOption)
        XCTAssertEqual(edit.projectName, "Claude Code")

        let write = try XCTUnwrap(decode(#"{"session_id":"s","tool_name":"Write","tool_input":{"file_path":"/p/a.txt","content":"1\n2\n3"}}"#))
        XCTAssertEqual(write.title, "Write · a.txt")
        XCTAssertEqual(write.detail, "/p/a.txt\n3 lines")

        let multi = try XCTUnwrap(decode(#"{"tool_name":"MultiEdit","tool_input":{"file_path":"/p/b.swift","edits":[{},{}]}}"#))
        XCTAssertEqual(multi.title, "Edit · b.swift")
        XCTAssertEqual(multi.detail, "/p/b.swift\n2 edits")

        let fetch = try XCTUnwrap(decode(#"{"tool_name":"WebFetch","tool_input":{"url":"https://example.com/a?b=1","prompt":"x"}}"#))
        XCTAssertEqual(fetch.title, "Fetch · example.com")
        XCTAssertEqual(fetch.detail, "https://example.com/a?b=1")

        let search = try XCTUnwrap(decode(#"{"tool_name":"WebSearch","tool_input":{"query":"swift nwlistener"}}"#))
        XCTAssertEqual(search.detail, "swift nwlistener")

        let grep = try XCTUnwrap(decode(#"{"tool_name":"Grep","tool_input":{"pattern":"TODO","path":"/src"}}"#))
        XCTAssertEqual(grep.title, "Grep")
        XCTAssertEqual(grep.detail, "TODO\n/src")

        let read = try XCTUnwrap(decode(#"{"tool_name":"Read","tool_input":{"file_path":"/etc/hosts"}}"#))
        XCTAssertEqual(read.title, "Read · hosts")

        let ask = try XCTUnwrap(decode(#"{"tool_name":"AskUserQuestion","tool_input":{"questions":[]}}"#))
        XCTAssertTrue(ask.prefersTerminal)
    }

    func testMCPAndFallbackJSON() throws {
        let mcp = try XCTUnwrap(decode(#"""
        {"tool_name":"mcp__github__create_issue","mcp_server":{"name":"github"},
         "tool_input":{"title":"Bug","body":"It/broke"}}
        """#))
        XCTAssertEqual(mcp.mcpServer, "github")
        XCTAssertEqual(mcp.title, "github · create_issue")
        XCTAssertEqual(mcp.detail, #"{"body":"It/broke","title":"Bug"}"#)

        let bare = try XCTUnwrap(decode(#"{"tool_name":"mcp__memory__store_note","tool_input":{}}"#))
        XCTAssertEqual(bare.mcpServer, "memory")
        XCTAssertEqual(bare.title, "memory · store_note")
        XCTAssertEqual(bare.detail, "")

        let long = String(repeating: "x", count: 2000)
        let big = try XCTUnwrap(decode(#"{"tool_name":"Task","tool_input":{"prompt":"\#(long)"}}"#))
        XCTAssertEqual(big.title, "Task")
        XCTAssertEqual(big.detail.count, PermissionRequestInfo.maxJSONDetail + 1)
        XCTAssertTrue(big.detail.hasSuffix("…"))
    }

    func testRejectsOtherPayloads() {
        XCTAssertNil(decode("not json"))
        XCTAssertNil(decode(#"{"hook_event_name":"PreToolUse","tool_name":"Bash"}"#))
        XCTAssertNil(decode(#"{"hook_event_name":"PermissionRequest"}"#))
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func decision(_ data: Data) throws -> [String: Any] {
        let output = try XCTUnwrap(try object(data)["hookSpecificOutput"] as? [String: Any])
        XCTAssertEqual(output["hookEventName"] as? String, "PermissionRequest")
        return try XCTUnwrap(output["decision"] as? [String: Any])
    }

    func testResponses() throws {
        let info = try XCTUnwrap(decode(docsExample))

        let allow = try decision(info.responseBody(for: .allow))
        XCTAssertEqual(allow["behavior"] as? String, "allow")
        XCTAssertNil(allow["updatedPermissions"])

        let always = try decision(info.responseBody(for: .allowAlways))
        XCTAssertEqual(always["behavior"] as? String, "allow")
        let updates = try XCTUnwrap(always["updatedPermissions"] as? [[String: Any]])
        XCTAssertEqual(updates.count, 1)
        XCTAssertEqual(updates[0]["type"] as? String, "addRules")
        XCTAssertEqual(updates[0]["destination"] as? String, "localSettings")
        let rules = try XCTUnwrap(updates[0]["rules"] as? [[String: Any]])
        XCTAssertEqual(rules[0]["ruleContent"] as? String, "rm -rf node_modules")

        let deny = try decision(info.responseBody(for: .deny))
        XCTAssertEqual(deny["behavior"] as? String, "deny")
        XCTAssertEqual(deny["message"] as? String, "Denied from ClaudeNook")

        XCTAssertTrue(info.responseBody(for: .passToTerminal).isEmpty)

        // Without suggestions "Always allow" is a plain allow.
        let plain = try decision(PermissionDecision.allowAlways.responseBody(suggestions: nil))
        XCTAssertEqual(plain.count, 1)
        XCTAssertEqual(plain["behavior"] as? String, "allow")
    }
}

final class PermissionHookSettingsTests: XCTestCase {
    private func permissionGroups(_ settings: [String: Any]) -> [[String: Any]] {
        ((settings["hooks"] as? [String: Any])?["PermissionRequest"] as? [[String: Any]]) ?? []
    }

    func testInstallAddsWaitingPermissionHook() throws {
        let existing: [String: Any] = [
            "hooks": ["PermissionRequest": [["matcher": "Bash", "hooks": [["type": "command", "command": "my-hook"]]]]],
        ]
        let installed = HookSettingsMerger.install(into: existing, port: 47823)
        XCTAssertTrue(installed.added.contains("PermissionRequest"))
        let groups = permissionGroups(installed.settings)
        XCTAssertEqual(groups.count, 2, "user hook + ours")
        let ours = try XCTUnwrap(groups.last)
        XCTAssertEqual(ours["matcher"] as? String, "*")
        let entry = try XCTUnwrap((ours["hooks"] as? [[String: Any]])?.first)
        XCTAssertEqual(entry["timeout"] as? Int, 600)
        let command = try XCTUnwrap(entry["command"] as? String)
        XCTAssertEqual(command, HookSettingsMerger.permissionCommand(port: 47823))
        XCTAssertTrue(command.contains("127.0.0.1:47823/permission"))
        XCTAssertTrue(command.contains("-m 590"))
        XCTAssertFalse(command.contains(" >/dev/null"), "the answer must reach stdout")
        XCTAssertTrue(command.hasSuffix(HookSettingsMerger.marker))

        // The other events keep their quick fire-and-forget command.
        let stop = (installed.settings["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]]
        let stopCommand = (stop?.first?["hooks"] as? [[String: Any]])?.first?["command"] as? String
        XCTAssertEqual(stopCommand, HookSettingsMerger.command(port: 47823))

        // Reinstalling doesn't duplicate; uninstalling keeps the user's own hook.
        let again = HookSettingsMerger.install(into: installed.settings, port: 47823).settings
        XCTAssertEqual(permissionGroups(again).count, 2)
        let removed = HookSettingsMerger.uninstall(from: again).settings
        XCTAssertEqual(permissionGroups(removed).count, 1)
        XCTAssertEqual(permissionGroups(removed).first?["matcher"] as? String, "Bash")
    }

    func testIsCurrent() throws {
        XCTAssertFalse(HookSettingsMerger.isCurrent([:]))

        let fresh = HookSettingsMerger.install(into: [:], port: 47823).settings
        XCTAssertTrue(HookSettingsMerger.isCurrent(fresh))
        XCTAssertTrue(HookSettingsMerger.isCurrent(fresh, port: 47823))
        XCTAssertFalse(HookSettingsMerger.isCurrent(fresh, port: 5000), "port changed: needs a reinstall")

        // An install from before approve/deny existed: installed but outdated.
        var old = fresh
        var hooks = try XCTUnwrap(old["hooks"] as? [String: Any])
        hooks["PermissionRequest"] = nil
        old["hooks"] = hooks
        XCTAssertTrue(HookSettingsMerger.isInstalled(old))
        XCTAssertFalse(HookSettingsMerger.isCurrent(old))
        XCTAssertTrue(HookSettingsMerger.isCurrent(HookSettingsMerger.install(into: old, port: 47823).settings))

        // Survives a JSON round trip (timeout comes back as NSNumber).
        let data = try JSONSerialization.data(withJSONObject: fresh)
        let back = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertTrue(HookSettingsMerger.isCurrent(back, port: 47823))
    }
}

final class PermissionRoutingTests: XCTestCase {
    func testRouteAndJSONResponse() throws {
        let body = #"{"tool_name":"Bash"}"#
        let raw = "POST /permission?x=1 HTTP/1.1\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        guard case .complete(let request) = HTTPRequest.parse(Data(raw.utf8)) else { return XCTFail() }
        XCTAssertEqual(request.path, "/permission?x=1")
        XCTAssertEqual(request.route, "/permission")

        let payload = Data(#"{"a":1}"#.utf8)
        let response = String(decoding: HTTPRequest.response(contentType: "application/json", body: payload), as: UTF8.self)
        XCTAssertTrue(response.hasPrefix("HTTP/1.1 200 OK\r\n"))
        XCTAssertTrue(response.contains("Content-Type: application/json\r\n"))
        XCTAssertTrue(response.contains("Content-Length: 7\r\n"))
        XCTAssertTrue(response.hasSuffix("\r\n\r\n{\"a\":1}"))

        let empty = String(decoding: HTTPRequest.response(contentType: "application/json", body: Data()), as: UTF8.self)
        XCTAssertTrue(empty.contains("Content-Length: 0\r\n"))
        XCTAssertTrue(empty.hasSuffix("\r\n\r\n"))
    }

    func testTrackerAfterAnswer() {
        let t0 = Date(timeIntervalSince1970: 1000)
        var tracker = ActivityTracker(now: t0)
        tracker.apply(HookEvent(kind: .toolStarted("Bash"), sessionId: "a"), at: t0)
        tracker.apply(HookEvent(kind: .permissionRequest(nil), sessionId: "a"), at: t0 + 1)
        XCTAssertEqual(tracker.activity(at: t0 + 1), .waiting)
        tracker.apply(HookEvent(kind: .permissionAnswered("Bash"), sessionId: "a"), at: t0 + 2)
        XCTAssertEqual(tracker.activity(at: t0 + 2), .thinking)
        XCTAssertEqual(tracker.detail(at: t0 + 2), "Bash")
        XCTAssertEqual(tracker.sessions["a"]?.state, .thinking)
        // The tool finishes: nothing left open, so the stop ends the turn as usual.
        tracker.apply(HookEvent(kind: .toolFinished("Bash"), sessionId: "a"), at: t0 + 3)
        tracker.apply(HookEvent(kind: .stop, sessionId: "a"), at: t0 + 4)
        XCTAssertEqual(tracker.activity(at: t0 + 4), .idle)
    }
}

final class ChatSettingsTests: XCTestCase {
    func testSettingsJSONHoldsThePermissionHook() throws {
        let text = ChatSettings.json(port: 47823)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let hooks = try XCTUnwrap(object["hooks"] as? [String: Any])
        XCTAssertEqual(Array(hooks.keys), ["PermissionRequest"])
        let groups = try XCTUnwrap(hooks["PermissionRequest"] as? [[String: Any]])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0]["matcher"] as? String, "*")
        let handlers = try XCTUnwrap(groups[0]["hooks"] as? [[String: Any]])
        XCTAssertEqual(handlers.count, 1)
        XCTAssertEqual(handlers[0]["type"] as? String, "command")
        XCTAssertEqual(handlers[0]["command"] as? String, HookSettingsMerger.permissionCommand(port: 47823))
        XCTAssertEqual(handlers[0]["timeout"] as? Int, HookSettingsMerger.permissionTimeout)
        // Same handler as the installer adds, so Claude Code runs it only once.
        let installed = HookSettingsMerger.install(into: [:], port: 47823).settings
        let installedGroups = (installed["hooks"] as? [String: Any])?["PermissionRequest"] as? [[String: Any]]
        XCTAssertEqual((installedGroups?[0]["hooks"] as? [[String: Any]])?[0]["command"] as? String,
                       handlers[0]["command"] as? String)
    }

    func testEffortLevels() {
        XCTAssertEqual(ChatEffort.levels(for: "claude-opus-5-6"), ["low", "medium", "high", "xhigh", "max"])
        XCTAssertEqual(ChatEffort.levels(for: "claude-sonnet-4-6"), ["low", "medium", "high", "max"])
        XCTAssertEqual(ChatEffort.levels(for: "something-else"), [])
        XCTAssertEqual(ChatEffort.valid("xhigh", for: "claude-fable-5-2"), "xhigh")
        XCTAssertEqual(ChatEffort.valid("xhigh", for: "claude-opus-4-6"), "")
        XCTAssertEqual(ChatEffort.valid("bogus", for: "claude-opus-5-6"), "")
        XCTAssertEqual(ChatEffort.name(""), "Default")
        XCTAssertEqual(ChatEffort.name("xhigh"), "Extra high")
        XCTAssertEqual(ChatEffort.name("max"), "Max")
    }
}
