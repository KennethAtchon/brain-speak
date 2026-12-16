import Foundation

/// Claude's own tab title: the last "ai-title" line in the transcript tail, cached until the file changes.
@MainActor
final class ClaudeTitles {
    private var cache: [String: (Date, String?)] = [:]
    private let projects = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")

    func title(_ id: String, cwd: String) -> String? {
        let slug = String(cwd.map { $0.isLetter || $0.isNumber ? $0 : "-" })
        let url = projects.appendingPathComponent(slug).appendingPathComponent("\(id).jsonl")
        guard let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
        if let cached = cache[id], cached.0 == modified { return cached.1 }
        let found = Self.lastTitle(url)
        cache[id] = (modified, found)
        return found
    }

    private static func lastTitle(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 2_000_000 ? size - 2_000_000 : 0)
        let data = handle.readDataToEndOfFile()
        for line in data.split(separator: UInt8(ascii: "\n")).reversed() where line.count < 4000 {
            if let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any], object["type"] as? String == "ai-title" {
                return object["aiTitle"] as? String
            }
        }
        return nil
    }
}

/// Claude Code's own registry of running sessions (~/.claude/sessions/<pid>.json): which session a process is
/// on, its folder and whether it is busy, idle or waiting for the user (an approval prompt).
enum ClaudeRegistry {
    struct Entry {
        let pid: Int32
        let sessionId: String
        let status: String
        let tty: String
        /// The app it runs in when that is not an iTerm2 or Terminal tab: the Claude app, an IDE, another terminal app.
        let host: HostApp?
        let info: [String: Any]
    }

    static func entries() -> [Entry] {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/sessions")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { file in
            let info = Files.read(file)
            guard let pid = info["pid"] as? Int, let id = info["sessionId"] as? String, let tty = Terminal.liveTTY(Int32(pid)) else { return nil }
            let status = info["status"] as? String ?? ""
            // a Claude a terminal tab is running (an IDE's built-in terminal included), or one open in an app with no
            // terminal (the Claude app's Code tab, the extension in Cursor or VS Code); not one whose tab was closed, nor
            // a headless one another agent or tool started
            if Terminal.inTab(Int32(pid)) {
                return Entry(pid: Int32(pid), sessionId: id, status: status, tty: tty, host: Hosts.app(above: Int32(pid)), info: info)
            }
            guard tty.isEmpty, (info["kind"] as? String ?? "interactive") == "interactive", let host = Hosts.app(above: Int32(pid)) else { return nil }
            return Entry(pid: Int32(pid), sessionId: id, status: status, tty: "", host: host, info: info)
        }
    }

    /// The live Claude process for a session, or the one now running in its tab (after a /clear).
    static func tab(sessionId: String?, tty: String) -> Entry? {
        let live = entries()
        return live.first { $0.sessionId == sessionId } ?? live.first { !tty.isEmpty && $0.tty == tty }
    }
}

/// Open tabs: Claude's live registry (~/.claude/sessions/<pid>.json) plus any other agent whose recorded
/// process is still alive on the same tty, in a terminal tab (Terminal.inTab); a session OpenCode's background service
/// runs (no tty) shown by an OpenCode client in a terminal tab (OpenCodeTerminal), or in the OpenCode app. Every other
/// recorded session is closed: a closed tab moves there at once, resumable. The engine prunes them.
@MainActor
struct SessionScan {
    let titles: ClaudeTitles

    func scan() -> (tabs: [Tab], closed: [Session]) {
        let folder = Files.root.appendingPathComponent("sessions")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var known = files.filter { $0.pathExtension == "json" }.map { Session(file: $0, state: Files.read($0)) }.filter { !$0.id.isEmpty }
        var byTab: [String: [Session]] = [:]
        var open: [(String, Session)] = []
        for (key, current) in claudeTabs(known) {
            byTab[key] = [current] + known.filter { $0.pid == current.pid && $0.id != current.id }
            known.removeAll { $0.pid == current.pid || $0.id == current.id }
            open.append((key, current))
        }
        var closed: [Session] = []
        var terminals: [String: String] = [:]  // a tab of service sessions → the tty of the OpenCode client showing them
        let clients = known.contains { $0.agent == "OpenCode" && $0.tty.isEmpty } ? OpenCodeTerminal.clients() : []
        for var session in known {
            let tty = session.agent == "Claude" ? nil : Terminal.liveTTY(session.pid).flatMap { $0 == session.tty ? $0 : nil }
            if session.agent == "OpenCode", session.tty.isEmpty, let client = OpenCodeTerminal.client(for: session, among: clients) {
                let key = "\(client.pid)|\(client.tty)"
                if byTab[key] == nil { open.append((key, session)) }
                byTab[key, default: []].append(session)
                terminals[key] = client.tty
            } else if let tty, tty.isEmpty ? openInOpenCodeApp(session) : Terminal.inTab(session.pid) {
                session.host = tty.isEmpty ? nil : Hosts.app(above: session.pid)
                let key = "\(session.pid)|\(tty)"
                if byTab[key] == nil { open.append((key, session)) }
                byTab[key, default: []].append(session)
            } else if tty == "", Date().timeIntervalSince1970 - session.activeAt < Self.appQuietSeconds, let host = Hosts.app(above: session.pid) {
                // Codex in the ChatGPT app or an IDE, Gemini in the Antigravity IDE: one app process runs every
                // conversation, so each session is its own row, open while that app runs and it was recently active
                session.host = host
                let key = "\(session.pid)|\(session.id)"
                open.append((key, session))
                byTab[key] = [session]
            } else { closed.append(session) }
        }
        let tabs = open.map { key, first in
            let members = byTab[key] ?? [first]
            var shown = first.agent == "Claude" ? first : members.max { $0.activeAt < $1.activeAt } ?? first
            // shown in the client's terminal tab (for jumping to it); the session file keeps no tty, so replies go
            // through OpenCode's service (OpenCodeReply)
            if let tty = terminals[key] { shown.state["tty"] = tty }
            return Tab(id: key, session: shown, members: members)
        }
        return (tabs.sorted { $0.session.activeAt > $1.session.activeAt }, closed.sorted { $0.activeAt > $1.activeAt })
    }

    /// A session in the OpenCode desktop app has no terminal, and OpenCode's background service (its process) outlives
    /// every tab, so it counts as open only while the app runs and the session was active in the last few hours.
    private func openInOpenCodeApp(_ session: Session) -> Bool {
        session.agent == "OpenCode" && OpenCodeApp.running && Date().timeIntervalSince1970 - session.activeAt < Self.appQuietSeconds
    }

    /// How long a session that shares its app's one process (the OpenCode or ChatGPT app, an IDE) counts as open after it
    /// was last active: that process outlives every conversation in the app.
    static let appQuietSeconds: Double = 3 * 3600

    /// Each live Claude Code process, as its current session merged with what the engine recorded for it.
    private func claudeTabs(_ known: [Session]) -> [(String, Session)] {
        ClaudeRegistry.entries().map { entry in
            let (pid, id, tty, info) = (Int(entry.pid), entry.sessionId, entry.tty, entry.info)
            let saved = known.first { $0.id == id }?.state ?? [:]
            var state = saved.merging(["session_id": id, "pid": pid, "tty": tty, "agent": "Claude", "status": entry.status]) { $1 }
            if state["cwd"] == nil { state["cwd"] = info["cwd"] }
            if let cwd = info["cwd"] as? String, let title = titles.title(id, cwd: cwd) { state["title"] = title }
            if state["title"] == nil { state["name"] = info["name"] }
            if saved["quiet"] == nil, let sibling = known.filter({ $0.pid == Int32(pid) && $0.state["quiet"] != nil }).max(by: { $0.activeAt < $1.activeAt }) {
                state["quiet"] = sibling.quiet  // a /clear keeps the tab's mute
            }
            return ("\(pid)|\(tty)", Session(file: Files.sessionFile(id), state: state, host: entry.host))
        }
    }
}
