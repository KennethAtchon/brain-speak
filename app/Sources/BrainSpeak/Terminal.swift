import AppKit
import Darwin

/// The terminal side of a tab: its tty, bringing it to the front, its name, and resuming a closed session
/// in a new tab, in iTerm2 or Terminal. A script that names iTerm2 runs only when it is installed, since
/// macOS would otherwise ask the user where the app is.
enum Terminal {
    private static let iTermID = "com.googlecode.iterm2"
    static var iTermInstalled: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: iTermID) != nil }
    private static func running(_ id: String) -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty }
    /// Where a new tab opens: the terminal in use, iTerm2 when both or neither are running and it is installed.
    static var prefersITerm: Bool {
        iTermInstalled && (running(iTermID) || !running("com.apple.Terminal"))
    }

    /// The controlling terminal of a live process ("ttys002"), "" when it has none, nil when it is gone.
    static func liveTTY(_ pid: Int32) -> String? {
        guard pid > 1 else { return nil }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        let dev = info.kp_eproc.e_tdev
        guard dev != -1, let name = devname(dev, S_IFCHR) else { return "" }
        return String(cString: name)
    }

    /// The parent of a live process, nil when it is gone.
    static func parent(_ pid: Int32) -> Int32? {
        guard pid > 1 else { return nil }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        return info.kp_eproc.e_ppid
    }

    /// Whether this process is what a terminal tab is running. Walking up its parents on the same tty has to end at a
    /// process with no tty: the terminal app, its session server or tmux. A tab the user closed leaves a process that
    /// launchd adopted (parent 1), and a program that runs an agent in a pseudo-terminal of its own (agy starting
    /// `claude -p`) puts a process on another tty above it; neither is a tab the user has open.
    static func inTab(_ pid: Int32) -> Bool {
        guard let tty = liveTTY(pid), !tty.isEmpty else { return false }
        var current = pid
        for _ in 0..<32 {
            guard let up = parent(current), up > 1, let above = liveTTY(up) else { return false }
            if above.isEmpty { return true }
            if above != tty { return false }
            current = up
        }
        return false
    }

    static func isTTYName(_ tty: String) -> Bool { !tty.isEmpty && tty.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } }

    /// Bring the terminal tab on this tty to the front (iTerm2 first, then Terminal).
    static func show(tty: String) {
        guard isTTYName(tty) else { return }
        if iTermInstalled, run("""
        if application "iTerm2" is running then
            tell application "iTerm2"
                repeat with w in windows
                    repeat with t in tabs of w
                        repeat with s in sessions of t
                            if tty of s is "/dev/\(tty)" then
                                select w
                                select t
                                select s
                                activate
                                return "shown"
                            end if
                        end repeat
                    end repeat
                end repeat
            end tell
        end if
        return ""
        """)?.stringValue == "shown" { return }
        run("""
        tell application "Terminal"
            repeat with w in windows
                repeat with t in tabs of w
                    if tty of t is "/dev/\(tty)" then
                        set selected of t to true
                        set index of w to 1
                        activate
                        return
                    end if
                end repeat
            end repeat
        end tell
        """)
    }

    /// "iTerm tab 3" for a tty, "" when it is not an iTerm2 tab. Blocking: call it off the main thread.
    static func tabName(tty: String) -> String {
        guard isTTYName(tty), iTermInstalled else { return "" }
        return run("""
        if application "iTerm2" is running then
            tell application "iTerm2"
                repeat with w in windows
                    set n to 0
                    repeat with t in tabs of w
                        set n to n + 1
                        repeat with s in sessions of t
                            if tty of s is "/dev/\(tty)" then return "iTerm tab " & n
                        end repeat
                    end repeat
                end repeat
            end tell
        end if
        return ""
        """)?.stringValue ?? ""
    }

    /// The shell command that reopens a closed session where it ran, started the way its tab was (the
    /// engine records the agent's switches and experimental env flags), or nil when its agent cannot resume it.
    /// A session that ran in an app (the Claude app, an IDE) resumes without its switches: the app started the agent
    /// with its own wiring (`--input-format stream-json`, `--permission-prompt-tool=stdio`), which a terminal cannot answer.
    static func resumeCommand(_ session: Session) -> String? {
        let id = session.id
        guard id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        let flags = session.tty.isEmpty ? [] : (session.state["launch_args"] as? [String] ?? []).map(shellQuoted)
        let resume: [String]
        switch session.agent {
        case "Claude" where UUID(uuidString: id) != nil: resume = ["claude"] + flags + ["--resume", id]
        case "Codex" where UUID(uuidString: id) != nil: resume = ["codex"] + flags + ["resume", id]
        case "OpenCode" where id.hasPrefix("ses_"): resume = ["opencode"] + flags + ["--session", id]
        case "Gemini" where UUID(uuidString: id) != nil: resume = ["agy"] + flags + ["--conversation=\(id)"]
        default: return nil
        }
        let environment = (session.state["launch_env"] as? [String: String] ?? [:])
            .filter { key, _ in !key.isEmpty && key.allSatisfy { $0.isASCII && ($0.isUppercase || $0.isNumber || $0 == "_") } }
            .sorted { $0.key < $1.key }.map { "\($0.key)=\(shellQuoted($0.value))" }
        let command = (environment + resume).joined(separator: " ")
        return session.cwd.isEmpty ? command : "cd \(shellQuoted(session.cwd)) && \(command)"
    }

    /// Open a new terminal tab that resumes the session in its folder.
    static func resume(_ session: Session) {
        guard let command = resumeCommand(session) else { return }
        let text = appleScriptString(command)
        run(prefersITerm ? """
        tell application "iTerm2"
            activate
            if (count of windows) is 0 then
                create window with default profile
            else
                tell current window to create tab with default profile
            end if
            tell current session of current window to write text \(text)
        end tell
        """ : """
        tell application "Terminal"
            activate
            do script \(text)
        end tell
        """)
    }

    enum Delivery: Equatable { case typed(Typed), waitingForApproval, tabClosed, inApp(HostApp), failed }
    struct Typed: Equatable { let tty: String; let sessionId: String?; let wasBusy: Bool }

    /// Type a voice reply into the tab an update came from, which sends it as the next prompt. Refused while
    /// that tab shows an approval prompt (Claude's registry says "waiting", or the screen ends in one):
    /// Return there would answer the prompt instead of sending the words. A session open in an app (the Claude app, an
    /// IDE's agent panel or terminal) has no tab to type into from outside: `inApp`.
    static func deliver(_ text: String, to item: Utterance) -> Delivery {
        guard let target = replyTab(for: item) else {
            return Hosts.app(sessionId: item.sessionId, agent: item.agent).map(Delivery.inApp) ?? .tabClosed
        }
        if let host = target.host { return .inApp(host) }  // an IDE's built-in terminal, or a terminal app with no scripting
        if target.status == "waiting" { return .waitingForApproval }
        guard let screen = screen(tty: target.tty) else { return .failed }
        if showsApproval(screen) { return .waitingForApproval }
        guard type(text, tty: target.tty) else { return .failed }
        return .typed(Typed(tty: target.tty, sessionId: target.sessionId, wasBusy: target.status == "busy"))
    }

    /// Whether typed words reached the agent: an idle Claude Code or Gemini tab turns busy, or the words show on
    /// its screen (a busy tab queues them). A terminal can drop input, for example while a hook is running.
    static func received(_ text: String, _ typed: Typed) async -> Bool {
        let words = String(text.prefix(24))
        for _ in 0..<6 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if !typed.wasBusy, status(sessionId: typed.sessionId, tty: typed.tty) == "busy" { return true }
            if screen(tty: typed.tty)?.contains(words) == true { return true }
        }
        return false
    }

    /// The live tab an update came from: Claude Code's registry (which also knows about approval prompts),
    /// or for Codex, OpenCode and Gemini the recorded agent process, still alive on the same terminal. `host` is the app
    /// its terminal belongs to when that is not iTerm2 or Terminal (an IDE's built-in terminal), which cannot be typed into.
    private static func replyTab(for item: Utterance) -> (tty: String, sessionId: String?, status: String, host: HostApp?)? {
        if item.agent == "Claude" {
            guard let entry = ClaudeRegistry.tab(sessionId: item.sessionId, tty: item.tty), isTTYName(entry.tty) else { return nil }
            return (entry.tty, entry.sessionId, entry.status, entry.host)
        }
        guard let id = item.sessionId, isTTYName(item.tty) else { return nil }
        let saved = Files.read(Files.sessionFile(id))
        let pid = Int32(saved["pid"] as? Int ?? 0)
        return liveTTY(pid) == item.tty ? (item.tty, id, saved["status"] as? String ?? "", Hosts.app(above: pid)) : nil
    }

    /// Whether a tab's agent is working ("busy"): Claude Code's registry, else the status the agent's hooks
    /// record (Gemini's turn start and stop); "" for an agent that records none.
    private static func status(sessionId: String?, tty: String) -> String {
        if let entry = ClaudeRegistry.tab(sessionId: sessionId, tty: tty) { return entry.status }
        guard let sessionId else { return "" }
        return Files.read(Files.sessionFile(sessionId))["status"] as? String ?? ""
    }

    /// Whether a screen ends in an agent's approval prompt: Claude Code ("Do you want to …?" over numbered
    /// choices), Codex ("Would you like to run …?"), OpenCode (its permission choices), Gemini in agy ("Allow
    /// calling this tool?" over "Yes, and always allow …" choices and its "tab Amend" footer) or a [y/N]. The
    /// choices must be in the last lines, where a live prompt sits, so the same words higher up (an agent
    /// quoting a prompt in its reply) do not count.
    static func showsApproval(_ screen: String) -> Bool {
        let lines = screen.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let question = lines.suffix(24).joined(separator: "\n")
        let choices = lines.suffix(8).joined(separator: "\n")
        func has(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
        let numberedYes = has(choices, #"(?m)^[│|]?\s*([❯›>]\s*)?1\.\s+Yes"#)
        let claude = numberedYes && has(question, #"Do you want to [^\n]*\?"#)
        let codex = choices.contains("No, and tell Codex what to do differently") || choices.contains("Yes, proceed")
            || (numberedYes && has(question, #"Would you like to (run|make|apply|grant|allow)"#))
        let openCode = choices.contains("Reject permission") || (choices.contains("Allow once") && choices.contains("Reject"))
        let gemini = choices.contains("Navigate · tab Amend")
            || has(lines.suffix(12).joined(separator: "\n"), #"(?m)^([❯›>]\s*)?\d\.\s+(Yes, and always (allow|grant)|No, and always deny|Yes, and use Auto mode)"#)
        return claude || codex || openCode || gemini || has(lines.suffix(3).joined(separator: "\n"), #"\[[yY]/[nN]\]|\([yY]/[nN]\)"#)
    }

    /// The text a terminal tab shows now, nil when no iTerm2 or Terminal tab has that tty.
    static func screen(tty: String) -> String? {
        guard isTTYName(tty) else { return nil }
        if iTermInstalled, let text = run("""
        if application "iTerm2" is running then
            tell application "iTerm2"
                repeat with w in windows
                    repeat with t in tabs of w
                        repeat with s in sessions of t
                            if tty of s is "/dev/\(tty)" then return contents of s
                        end repeat
                    end repeat
                end repeat
            end tell
        end if
        """)?.stringValue { return text }
        return run("""
        tell application "Terminal"
            repeat with w in windows
                repeat with t in tabs of w
                    if tty of t is "/dev/\(tty)" then return contents of t
                end repeat
            end repeat
        end tell
        """)?.stringValue
    }

    /// Type a line into the tab on this tty, as if typed and followed by Return.
    private static func type(_ text: String, tty: String) -> Bool {
        let typed = appleScriptString(text)
        if iTermInstalled, run("""
        if application "iTerm2" is running then
            tell application "iTerm2"
                repeat with w in windows
                    repeat with t in tabs of w
                        repeat with s in sessions of t
                            if tty of s is "/dev/\(tty)" then
                                tell s to write text \(typed)
                                return "sent"
                            end if
                        end repeat
                    end repeat
                end repeat
            end tell
        end if
        return ""
        """)?.stringValue == "sent" { return true }
        return run("""
        tell application "Terminal"
            repeat with w in windows
                repeat with t in tabs of w
                    if tty of t is "/dev/\(tty)" then
                        do script \(typed) in t
                        return "sent"
                    end if
                end repeat
            end repeat
        end tell
        return ""
        """)?.stringValue == "sent"
    }

    static func shellQuoted(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    static func appleScriptString(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    @discardableResult
    private static func run(_ source: String) -> NSAppleEventDescriptor? {
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error { NSLog("Brain Speak: terminal script failed %@", error) }
        return result
    }
}
