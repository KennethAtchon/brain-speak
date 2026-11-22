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
    static func resumeCommand(_ session: Session) -> String? {
        let id = session.id
        guard id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        let flags = (session.state["launch_args"] as? [String] ?? []).map(shellQuoted)
        let resume: [String]
        switch session.agent {
        case "Claude" where UUID(uuidString: id) != nil: resume = ["claude"] + flags + ["--resume", id]
        case "Codex" where UUID(uuidString: id) != nil: resume = ["codex"] + flags + ["resume", id]
        case "OpenCode" where id.hasPrefix("ses_"): resume = ["opencode"] + flags + ["--session", id]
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

    enum Delivery { case sent, waitingForApproval, tabClosed, failed }

    /// Type a voice reply into the Claude Code tab an update came from, which sends it as the next prompt.
    /// Refused while that tab shows an approval prompt (its registry status is "waiting"): Return there would
    /// answer the prompt instead of sending the words.
    static func deliver(_ text: String, to item: Utterance) -> Delivery {
        guard let tab = ClaudeRegistry.tab(sessionId: item.sessionId, tty: item.tty), isTTYName(tab.tty) else { return .tabClosed }
        if tab.status == "waiting" { return .waitingForApproval }
        let typed = appleScriptString(text)
        let iTermTyped = iTermInstalled ? run("""
        if application "iTerm2" is running then
            tell application "iTerm2"
                repeat with w in windows
                    repeat with t in tabs of w
                        repeat with s in sessions of t
                            if tty of s is "/dev/\(tab.tty)" then
                                tell s to write text \(typed)
                                return "sent"
                            end if
                        end repeat
                    end repeat
                end repeat
            end tell
        end if
        return ""
        """)?.stringValue == "sent" : false
        if iTermTyped { return .sent }
        return run("""
        tell application "Terminal"
            repeat with w in windows
                repeat with t in tabs of w
                    if tty of t is "/dev/\(tab.tty)" then
                        do script \(typed) in t
                        return "sent"
                    end if
                end repeat
            end repeat
        end tell
        return ""
        """)?.stringValue == "sent" ? .sent : .failed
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
