import Foundation

/// `BrainSpeak --self-test`: the rules a voice reply relies on, run through the real code (the Command Line
/// Tools ship no Swift test framework). Exits 1 on the first broken rule.
enum SelfTest {
    static func run() -> Int32 {
        var failures: [String] = []
        func expect(_ condition: Bool, _ rule: String) { if !condition { failures.append(rule) } }

        let claudePrompt = """
         Bash command
           git push origin main
         Do you want to proceed?
         ❯ 1. Yes
           2. Yes, and don't ask again for git push commands
           3. No, and tell Claude what to do differently (esc)
        """
        let codexPrompt = "Would you like to run the following command?\n  $ rm -rf build\n› 1. Yes, proceed\n  2. No, and tell Codex what to do differently"
        let idleClaude = "● Done. Do you want to ship it today?\n\n> \n  ⏵⏵ auto mode on"
        expect(Terminal.showsApproval(claudePrompt), "a Claude Code permission prompt blocks typing")
        expect(Terminal.showsApproval(codexPrompt), "a Codex approval prompt blocks typing")
        expect(Terminal.showsApproval("Permission required\n  Allow once   Allow always   Reject"), "an OpenCode permission prompt blocks typing")
        let geminiPrompt = """
        ● Called 1 MCP tool (second-brain/brain_speak) (ctrl+o to expand)
        MCP
        second-brain/brain_speak
        Allow calling this tool?
        > 1. Yes, allow tool call
          2. Yes, and always allow tool 'second-brain/brain_speak' in this conversation
          3. Yes, and always allow tool 'second-brain/brain_speak' (Persist to settings.json)
          4. No, deny tool call
          5. No, and always deny tool 'second-brain/brain_speak' in this conversation
          6. No, and always deny tool 'second-brain/brain_speak' (Persist to settings.json)

          ↑/↓ Navigate · tab Amend
        esc to cancel                                                    auto · Gemini 3.8 Flash · low
        """
        let idleGemini = "> Reply with only the word ok.\n\n  ok\n\n>\n? for shortcuts                    auto · Gemini 3.8 Flash · low"
        expect(Terminal.showsApproval(geminiPrompt), "a Gemini (agy) tool approval blocks typing")
        expect(Terminal.showsApproval(geminiPrompt.replacingOccurrences(of: "  ↑/↓ Navigate · tab Amend\n", with: "")),
               "a Gemini approval blocks typing by its choices alone")
        expect(!Terminal.showsApproval(idleGemini), "an idle Gemini tab takes a reply")
        expect(Terminal.showsApproval("Overwrite file? [y/N]"), "a [y/N] question blocks typing")
        expect(Terminal.showsApproval("Do you want to make this edit to main.swift?\n> 1. Yes\n  2. No"), "a prompt drawn with > still blocks typing")
        expect(!Terminal.showsApproval(idleClaude), "a question in the agent's own reply does not block typing")
        let quoted = claudePrompt + "\n" + (1...10).map { "● line \($0) of the agent's reply" }.joined(separator: "\n") + "\n> \n  ⏵⏵ auto mode on"
        expect(!Terminal.showsApproval(quoted), "a prompt quoted higher up the screen does not block typing")

        expect(Transcriber.meaningful("um") == nil, "a filler take is dropped")
        expect(Transcriber.meaningful(" Thank you. ") == nil, "a silence hallucination is dropped")
        expect(Transcriber.meaningful("/compact the plan") == "compact the plan", "a leading slash is not sent as a command")
        expect(Transcriber.meaningful("Yes, go ahead.") == "Yes, go ahead.", "a short real answer is kept")

        func session(_ agent: String, _ id: String, _ extra: [String: Any] = [:]) -> Session {
            Session(file: URL(fileURLWithPath: "/dev/null"), state: ["session_id": id, "agent": agent, "cwd": "/tmp/it's here"].merging(extra) { $1 })
        }
        let uuid = "6f1c2a9e-0000-4000-8000-00000000c1a5"
        expect(Terminal.resumeCommand(session("Claude", uuid, ["tty": "ttys001", "launch_env": ["CLAUDE_CODE_EXPERIMENTAL_CODE_MODE": "1"], "launch_args": ["--dangerously-skip-permissions"]]))
               == "cd '/tmp/it'\\''s here' && CLAUDE_CODE_EXPERIMENTAL_CODE_MODE='1' claude '--dangerously-skip-permissions' --resume \(uuid)",
               "Claude resumes with its flags, in its folder")
        expect(Terminal.resumeCommand(session("Codex", uuid))?.hasSuffix("codex resume \(uuid)") == true, "Codex resumes by thread id")
        expect(Terminal.resumeCommand(session("OpenCode", "ses_abc123"))?.hasSuffix("opencode --session ses_abc123") == true, "OpenCode resumes by session id")
        expect(Terminal.resumeCommand(session("Gemini", uuid, ["tty": "ttys001", "launch_args": ["--dangerously-skip-permissions"]]))?
                   .hasSuffix("agy '--dangerously-skip-permissions' --conversation=\(uuid)") == true, "Gemini resumes by conversation id")
        expect(Terminal.resumeCommand(session("Codex", "codex-1234")) == nil, "a made-up id is not resumed")

        let tui = OpenCodeTerminal.client(pid: 7, tty: "ttys010", cwd: "/tmp", arguments: ["opencode"], started: 100)
        expect(tui?.directory == OpenCodeTerminal.normalized("/tmp") && tui?.session == nil, "a bare opencode in a tab is a client in its folder")
        expect(OpenCodeTerminal.client(pid: 7, tty: "ttys010", cwd: "/tmp", arguments: ["opencode", "--auto", "-s", "ses_x", "/var"], started: 0)
               .map { ($0.session, $0.directory) } ?? (nil, "") == ("ses_x", OpenCodeTerminal.normalized("/var")), "--session and a folder argument are read")
        expect(OpenCodeTerminal.client(pid: 7, tty: "", cwd: "/tmp", arguments: ["opencode", "serve", "--service"], started: 0) == nil, "the service is not a client")
        expect(OpenCodeTerminal.client(pid: 7, tty: "ttys010", cwd: "/tmp", arguments: ["opencode", "run", "fix it"], started: 0)?.directory
               == OpenCodeTerminal.normalized("/tmp"), "opencode run's message is not a folder")
        let served = session("OpenCode", "ses_y", ["cwd": "/tmp", "tty": "", "seen_at": 200.0])
        expect(OpenCodeTerminal.client(for: served, among: [tui!])?.tty == "ttys010", "a service session shows in the client on its folder")
        expect(OpenCodeTerminal.client(for: session("OpenCode", "ses_y", ["cwd": "/tmp", "tty": "", "seen_at": 50.0]), among: [tui!]) == nil,
               "a session idle since before the client started is closed")
        expect(OpenCodeTerminal.client(for: session("OpenCode", "ses_y", ["cwd": "/elsewhere", "tty": "", "seen_at": 200.0]), among: [tui!]) == nil,
               "a client in another folder is not the session's tab")
        let explore = Utterance(["id": "u", "wav": "/dev/null", "session_id": "s", "agent": "Claude", "cwd": "/x/azelify", "subagent": "Explore"])!
        expect(explore.source == "azelify · Claude · Explore subagent", "a subagent's update is labelled with it")
        expect(MainActor.assumeIsolated { !Conversation.canReply(explore) }, "a subagent's update does not open a voice reply")

        func tab(_ session: Session) -> Tab { Tab(id: session.id, session: session, members: [session]) }
        // Antigravity runs every conversation, subagents included, in one process
        let open = [tab(session("Gemini", "asked", ["pid": 50])), tab(session("Gemini", "other", ["pid": 50])), tab(session("Claude", "claude", ["pid": 70]))]
        let auditor = session("Gemini", "auditor", ["pid": 50, "parent_session": "asked"])
        let run = session("Claude", "run", ["pid": 80, "parent_pid": 70]), nested = session("Codex", "nested", ["pid": 90, "parent_pid": 80])
        let unknown = session("Claude", "unknown", ["pid": 81, "parent_pid": 50]), orphan = session("Gemini", "orphan", ["pid": 50, "parent_session": "closed"])
        let helpers = [auditor, run, nested, unknown, orphan]
        func owner(_ helper: Session) -> String? { MainActor.assumeIsolated { SessionScan.owner(of: helper, among: helpers, in: open) }.map { open[$0].id } }
        expect(helpers.allSatisfy(\.isHelper) && !open.contains { $0.session.isHelper }, "a session with a parent is a helper, never a tab")
        expect(owner(auditor) == "asked", "a subagent belongs to the conversation that spawned it, not its process's other one")
        expect(owner(run) == "claude" && owner(nested) == "claude", "a headless run, and a run it starts, belong to the tab at the top")
        expect(owner(unknown) == nil, "a run is not pinned on a guess when its starter's process has several tabs")
        expect(owner(orphan) == nil, "a closed tab's subagent moves to no other tab")
        var working = open[0]
        working.helpers = [auditor]
        working.helpersWorking = 1
        expect(working.busy && !open[0].busy && working.helpersNote == "1 subagent" && open[0].helpersNote == nil, "a tab works while its subagents do")
        expect(working.memberIds == ["asked", "auditor"], "what a subagent says is its tab's")

        failures.forEach { print("FAIL: \($0)") }
        print(failures.isEmpty ? "self-test: all rules hold" : "self-test: \(failures.count) broken")
        return failures.isEmpty ? 0 : 1
    }

    /// `BrainSpeak --listen-test`: listen once the way a voice reply does (8 s to start talking), then transcribe
    /// what was heard through OpenWhispr. Nothing is typed anywhere.
    /// `BrainSpeak --list-tabs`: the Agents page as the app sees it now, open tabs then closed sessions, one per line.
    @MainActor static func listTabs() -> Int32 {
        let (tabs, closed) = SessionScan(titles: ClaudeTitles()).scan()
        for tab in tabs {
            let place = tab.session.host.map { "\tin \($0.name)" } ?? ""
            print("open   \(tab.session.agent)\t\(tab.session.tty.isEmpty ? "-" : tab.session.tty)\t\(tab.session.id)\t\(tab.session.title)\t(\(tab.members.count) session\(tab.members.count == 1 ? "" : "s"))\(place)\(tab.busy ? "\tworking" : "")")
            for helper in tab.helpers { print("  helper \(helper.agent)\t\(helper.id)\t\(helper.state["subagent"] as? String ?? "")\(SessionScan.working(helper) ? "\tworking" : "")") }
        }
        for session in closed { print("closed \(session.agent)\t\(session.tty.isEmpty ? "-" : session.tty)\t\(session.id)\t\(session.title)") }
        return 0
    }

    @MainActor static func listen() -> Int32 {
        final class Result { var outcome: Listener.Outcome?; var peak: Float = 0; var text = "" }
        let result = Result()
        print("listening with \(AudioApps.listeningMicrophone() ?? "the default microphone")…")
        Task { @MainActor in
            let outcome = await Listener().record(startWindow: 8) { level, _ in result.peak = max(result.peak, level) }
            if case .heard(let samples) = outcome { result.text = (try? await Transcriber.transcribe(samples)) ?? "(OpenWhispr did not answer)" }
            result.outcome = outcome
        }
        while result.outcome == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        switch result.outcome {
        case .heard(let samples):
            print(String(format: "heard %.1f s (peak level %.3f): %@", Double(samples.count) / Listener.sampleRate, result.peak, result.text))
            return 0
        case .failed(let message):
            print("failed: \(message)")
            return 1
        default:
            print(String(format: "silence (peak level %.3f)", result.peak))
            return 2
        }
    }

    /// `BrainSpeak --check-tab ttys003`: what a voice reply would find in that tab right now.
    static func checkTab(_ tty: String) -> Int32 {
        guard let screen = Terminal.screen(tty: tty) else { print("unreadable: no iTerm2 or Terminal tab on \(tty)"); return 1 }
        print(Terminal.showsApproval(screen) ? "approval prompt: a reply would not be typed" : "clear: a reply would be typed")
        return 0
    }
}
