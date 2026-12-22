import AppKit
import Darwin

/// The app a session runs inside when no iTerm2 or Terminal tab runs it: a desktop app's own agent (the Claude app's Code
/// tab, Codex in the ChatGPT app), an IDE's agent panel or extension (Claude Code in Cursor or VS Code, Gemini in the
/// Antigravity IDE), or an IDE's built-in terminal or another terminal app that Brain Speak cannot script by tty.
struct HostApp: Equatable {
    let pid: Int32
    let name: String
    let bundleId: String

    /// Bring the app forward. Its sessions live in its own windows, which other apps cannot pick out, so this is as close
    /// to "show this tab" as the app allows.
    func activate() { NSRunningApplication(processIdentifier: pid)?.activate() }
}

enum Hosts {
    /// Terminals whose tabs Terminal.show finds by tty: a tab in one of them needs no host.
    static let scriptedTerminals: Set = ["com.googlecode.iterm2", "com.apple.Terminal"]
    /// Agent processes. One between a process and its app means another agent started it (a headless `claude -p`,
    /// `codex exec` or `agy` run, such as a reviewer a studio script starts): it is not a session open in that app.
    static let agentExecutables: Set = ["claude", "codex", "opencode", "agy", "language_server"]

    /// The agent process that started this one, nil for a session the user opened: the engine's agent_above (state.py).
    /// Matched on the executable's own exact name: the Claude app's is "Claude", the Claude Code it runs is "claude".
    static func agent(above pid: Int32) -> Int32? {
        var current = pid
        for _ in 0..<32 {
            guard let up = Terminal.parent(current), up > 1 else { return nil }
            let path = executable(up)
            let name = URL(fileURLWithPath: path).lastPathComponent
            if name == "language_server" ? path.contains("/Antigravity.app/") : agentExecutables.contains(name) { return up }
            current = up
        }
        return nil
    }

    /// The app above a live process: its nearest ancestor that is a regular app (one with a Dock icon). nil when there is
    /// none (launchd runs it), when the app is iTerm2 or Terminal, or when another agent process sits in between.
    static func app(above pid: Int32) -> HostApp? {
        var current = pid
        for _ in 0..<32 {
            guard let up = Terminal.parent(current), up > 1 else { return nil }
            if let app = NSRunningApplication(processIdentifier: up), app.activationPolicy == .regular {
                let bundle = app.bundleIdentifier ?? ""
                if scriptedTerminals.contains(bundle) { return nil }
                return HostApp(pid: up, name: app.localizedName ?? "its app", bundleId: bundle)
            }
            if agentExecutables.contains(executableName(up)) { return nil }
            current = up
        }
        return nil
    }

    /// The live app a recorded session runs inside, for an update whose tab is not in the scan at hand (a voice reply).
    static func app(sessionId: String?, agent: String) -> HostApp? {
        guard let sessionId else { return nil }
        if agent == "Claude" { return ClaudeRegistry.entries().first { $0.sessionId == sessionId }?.host }
        let pid = Int32(Files.read(Files.sessionFile(sessionId))["pid"] as? Int ?? 0)
        guard Terminal.liveTTY(pid) != nil else { return nil }
        return app(above: pid)
    }

    private static func executableName(_ pid: Int32) -> String { URL(fileURLWithPath: executable(pid)).lastPathComponent.lowercased() }

    private static func executable(_ pid: Int32) -> String {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return "" }
        return String(cString: path)
    }
}
