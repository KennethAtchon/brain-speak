import AppKit
import CryptoKit
import Darwin
import Foundation

/// One spoken update, as the engine saved it in recent/<id>.json next to its WAV.
struct Utterance: Identifiable, Equatable {
    let id: String
    let text: String
    let wav: URL
    let sessionId: String?
    let agent: String
    let title: String
    let cwd: String
    let tty: String
    let createdAt: Double
    let duration: Double

    init?(_ json: [String: Any]) {
        guard let id = json["id"] as? String, let wav = json["wav"] as? String else { return nil }
        self.id = id
        text = json["text"] as? String ?? ""
        self.wav = URL(fileURLWithPath: wav)
        sessionId = json["session_id"] as? String
        agent = json["agent"] as? String ?? ""
        title = json["title"] as? String ?? ""
        cwd = json["cwd"] as? String ?? ""
        tty = json["tty"] as? String ?? ""
        createdAt = json["created_at"] as? Double ?? 0
        duration = json["duration"] as? Double ?? 0
    }
    var folder: String { cwd.isEmpty ? "" : URL(fileURLWithPath: cwd).lastPathComponent }
    var heading: String { [folder, title].filter { !$0.isEmpty }.joined(separator: " · ").nonEmpty ?? "Brain Speak" }
    var source: String { [folder, agent].filter { !$0.isEmpty }.joined(separator: " · ") }
}

/// One agent session (a terminal tab), from sessions/<sha256(id)>.json and Claude's live registry.
struct Session: Identifiable {
    let file: URL
    var state: [String: Any]
    var id: String { state["session_id"] as? String ?? "" }
    var pid: Int32 { Int32(state["pid"] as? Int ?? 0) }
    var tty: String { state["tty"] as? String ?? "" }
    var agent: String { state["agent"] as? String ?? "Agent" }
    var quiet: Bool { state["quiet"] as? Bool ?? false }
    var cwd: String { state["cwd"] as? String ?? "" }
    var folder: String { cwd.isEmpty ? "" : URL(fileURLWithPath: cwd).lastPathComponent }
    var path: String { cwd.replacingOccurrences(of: NSHomeDirectory(), with: "~") }
    var spokeAt: Double { state["last_spoken_at"] as? Double ?? 0 }
    var activeAt: Double { max(spokeAt, state["seen_at"] as? Double ?? 0) }
    var busy: Bool { (state["status"] as? String) == "busy" }
    var skipped: [[String: Any]] { state["skipped"] as? [[String: Any]] ?? [] }
    var title: String {
        let own = (state["title"] as? String)?.nonEmpty ?? (state["name"] as? String)?.nonEmpty
        if let own { return folder.isEmpty ? own : "\(folder) · \(own)" }
        return folder.nonEmpty ?? "\(agent) session \(id.prefix(8))"
    }
}

/// A row in the Agents list: one terminal tab, which may have had several session ids (each /clear starts one).
struct Tab: Identifiable {
    let id: String
    let session: Session
    let members: [Session]
    let live: Bool
    var skippedCount: Int { members.reduce(0) { $0 + $1.skipped.count } }
}

extension String { var nonEmpty: String? { isEmpty ? nil : self } }

func agentGroupName(_ agent: String) -> String { agent == "Claude" ? "Claude Code" : agent }

/// The controlling terminal of a live process ("ttys002"), "" when it has none, nil when it is gone.
func liveTTY(_ pid: Int32) -> String? {
    guard pid > 1 else { return nil }
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
    let dev = info.kp_eproc.e_tdev
    guard dev != -1, let name = devname(dev, S_IFCHR) else { return "" }
    return String(cString: name)
}

enum Files {
    static var root: URL {
        if let custom = ProcessInfo.processInfo.environment["BRAIN_SPEAK_HOME"] { return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Brain Speak/voice")
    }
    static func read(_ url: URL) -> [String: Any] {
        guard let data = try? Data(contentsOf: url), let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return value
    }
    static func write(_ value: [String: Any], _ url: URL) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: value).write(to: url, options: .atomic)
        } catch { NSLog("Brain Speak: %@", error.localizedDescription) }
    }
    static func sessionFile(_ id: String) -> URL {
        let digest = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent("sessions/\(digest).json")
    }
}

@MainActor
final class Store: ObservableObject {
    @Published var tabs: [Tab] = []
    @Published var closed: [Session] = []
    @Published var recent: [Utterance] = []
    @Published var voices: [String] = []
    @Published var voice = "af_heart"
    @Published var speed = 1.0
    @Published var showClosed = false
    @Published var now = Date()
    let player: Player
    private var titles: [String: (Date, String?)] = [:]
    private let home = FileManager.default.homeDirectoryForCurrentUser
    var fixture = false

    init(player: Player) { self.player = player }

    var openCount: Int { tabs.count }
    var allMuted: Bool { !tabs.isEmpty && tabs.allSatisfy { $0.session.quiet } }
    var groups: [(String, [Tab])] {
        let order = ["Claude", "Codex", "OpenCode"]
        let names = Array(Set(tabs.map(\.session.agent))).sorted { (order.firstIndex(of: $0) ?? 9, $0) < (order.firstIndex(of: $1) ?? 9, $1) }
        return names.map { name in (agentGroupName(name), tabs.filter { $0.session.agent == name }) }
    }

    func refresh() {
        guard !fixture else { now = Date(); return }
        now = Date()
        let settings = Files.read(Files.root.appendingPathComponent("settings.json"))
        voice = settings["voice"] as? String ?? "af_heart"
        speed = settings["speed"] as? Double ?? 1.0
        player.speed = speed
        recent = loadRecent()
        loadSessions()
    }

    func loadRecent() -> [Utterance] {
        let folder = Files.root.appendingPathComponent("recent")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { Utterance(Files.read($0)) }
            .filter { FileManager.default.fileExists(atPath: $0.wav.path) }
            .sorted { $0.createdAt > $1.createdAt }.prefix(3).map { $0 }
    }

    /// Claude's own tab title, the last "ai-title" in the transcript tail; cached until the file changes.
    func claudeTitle(_ id: String, cwd: String) -> String? {
        let slug = String(cwd.map { $0.isLetter || $0.isNumber ? $0 : "-" })
        let url = home.appendingPathComponent(".claude/projects").appendingPathComponent(slug).appendingPathComponent("\(id).jsonl")
        guard let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
        if let cached = titles[id], cached.0 == modified { return cached.1 }
        var found: String?
        if let handle = try? FileHandle(forReadingFrom: url) {
            let size = (try? handle.seekToEnd()) ?? 0
            try? handle.seek(toOffset: size > 2_000_000 ? size - 2_000_000 : 0)
            let data = handle.readDataToEndOfFile()
            try? handle.close()
            for line in data.split(separator: UInt8(ascii: "\n")).reversed() where line.count < 4000 {
                if let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any], object["type"] as? String == "ai-title" {
                    found = object["aiTitle"] as? String; break
                }
            }
        }
        titles[id] = (modified, found)
        return found
    }

    /// Open tabs: Claude's live registry (~/.claude/sessions/<pid>.json) plus any other agent whose recorded
    /// process is still alive on the same tty. Everything else is a closed session.
    func loadSessions() {
        let folder = Files.root.appendingPathComponent("sessions")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var known = files.filter { $0.pathExtension == "json" }.map { Session(file: $0, state: Files.read($0)) }.filter { !$0.id.isEmpty }
        var byTab: [String: [Session]] = [:]
        var open: [(String, Session)] = []
        let registry = (try? FileManager.default.contentsOfDirectory(at: home.appendingPathComponent(".claude/sessions"), includingPropertiesForKeys: nil)) ?? []
        for entry in registry where entry.pathExtension == "json" {
            let info = Files.read(entry)
            guard let pid = info["pid"] as? Int, let id = info["sessionId"] as? String, let tty = liveTTY(Int32(pid)) else { continue }
            let key = "\(pid)|\(tty)"
            let saved = known.first { $0.id == id }?.state ?? [:]
            var state = saved.merging(["session_id": id, "pid": pid, "tty": tty, "agent": "Claude", "status": info["status"] ?? ""]) { $1 }
            if state["cwd"] == nil { state["cwd"] = info["cwd"] }
            if let cwd = info["cwd"] as? String, let title = claudeTitle(id, cwd: cwd) { state["title"] = title }
            if saved["title"] == nil && state["title"] == nil { state["name"] = info["name"] }
            if saved["quiet"] == nil, let sibling = known.filter({ $0.pid == Int32(pid) && $0.state["quiet"] != nil }).max(by: { $0.activeAt < $1.activeAt }) {
                state["quiet"] = sibling.quiet  // a /clear keeps the tab's mute
            }
            let current = Session(file: Files.sessionFile(id), state: state)
            byTab[key] = [current] + known.filter { $0.pid == Int32(pid) && $0.id != id }
            known.removeAll { $0.pid == Int32(pid) || $0.id == id }
            open.append((key, current))
        }
        var closedSessions: [Session] = []
        for session in known {
            if let tty = liveTTY(session.pid), tty == session.tty, session.agent != "Claude" {
                let key = "\(session.pid)|\(tty)"
                if byTab[key] == nil { open.append((key, session)) }
                byTab[key, default: []].append(session)
            } else { closedSessions.append(session) }
        }
        tabs = open.map { key, first in
            let members = byTab[key] ?? [first]
            let shown = first.agent == "Claude" ? first : members.max { $0.activeAt < $1.activeAt } ?? first
            return Tab(id: key, session: shown, members: members, live: true)
        }.sorted { $0.session.activeAt > $1.session.activeAt }
        closed = closedSessions.sorted { $0.activeAt > $1.activeAt }
    }

    func isSpeaking(_ tab: Tab) -> Bool {
        guard let item = player.current, player.isActive, let session = item.sessionId else { return false }
        return tab.members.contains { $0.id == session }
    }

    // MARK: actions

    func setQuiet(_ tab: Tab, _ quiet: Bool) {
        for member in tab.members {
            var state = Files.read(member.file).merging(member.state.filter { ["session_id", "pid", "tty", "agent", "cwd", "title"].contains($0.key) }) { old, _ in old }
            state["quiet"] = quiet
            Files.write(state, member.file)
        }
        if quiet, let item = player.current, tab.members.contains(where: { $0.id == item.sessionId }) { player.stop() }
        refresh()
    }

    func muteAll() {
        let quiet = !allMuted
        for tab in tabs { setQuiet(tab, quiet) }
    }

    func setVoice(_ name: String) {
        voice = name
        writeSettings()
    }

    func setSpeed(_ value: Double) {
        speed = value
        player.speed = value
        writeSettings()
    }

    private func writeSettings() {
        let url = Files.root.appendingPathComponent("settings.json")
        Files.write(Files.read(url).merging(["voice": voice, "speed": speed]) { $1 }, url)
    }

    func forgetClosed() {
        for session in closed { try? FileManager.default.removeItem(at: session.file) }
        showClosed = false
        refresh()
    }

    /// Speak the newest update this tab dropped while another was playing, then clear the list.
    func speakSkipped(_ tab: Tab) {
        let latest = tab.members.flatMap(\.skipped).max { ($0["at"] as? Double ?? 0) < ($1["at"] as? Double ?? 0) }
        for member in tab.members where !member.skipped.isEmpty {
            var state = Files.read(member.file)
            state["skipped"] = []
            Files.write(state, member.file)
        }
        if let text = latest?["text"] as? String { runEngine(["say", text, "--background", "--session-id", tab.session.id]) }
        refresh()
    }

    func loadVoices() {
        guard !fixture else { return }
        runEngine(["voices"]) { [weak self] output in
            guard let data = output.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let names = json["voices"] as? [String] else { return }
            self?.voices = names
        }
    }

    /// Runs the engine the way it last described itself in engine.json (its python and package path).
    func runEngine(_ arguments: [String], completion: ((String) -> Void)? = nil) {
        let info = Files.read(Files.root.appendingPathComponent("engine.json"))
        guard let python = info["python"] as? String, let path = info["pythonpath"] as? String else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = ["-m", "brainspeak"] + arguments
        process.environment = ProcessInfo.processInfo.environment.merging(["PYTHONPATH": path]) { $1 }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in
            let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            DispatchQueue.main.async { completion?(output) }
        }
        try? process.run()
    }

    func openDataFolder() { NSWorkspace.shared.open(Files.root) }

    /// Bring the terminal tab on this tty to the front (iTerm2, then Terminal).
    func goToTab(_ tty: String) {
        guard !tty.isEmpty, tty.allSatisfy({ $0.isLetter || $0.isNumber }) else { return }
        let source = """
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
                                return
                            end if
                        end repeat
                    end repeat
                end repeat
            end tell
        end if
        if application "Terminal" is running then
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
        end if
        """
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error { NSLog("Brain Speak: go to tab failed %@", error) }
    }

    /// "iTerm tab 3" for a tty, asked once per tty and cached.
    private var tabNames: [String: String] = [:]
    private static let scriptQueue = DispatchQueue(label: "brain-speak.applescript")
    func terminalTabName(_ tty: String) -> String? {
        if fixture { return "iTerm tab 3" }
        guard !tty.isEmpty, tty.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        if let cached = tabNames[tty] { return cached.nonEmpty }
        tabNames[tty] = ""
        let source = """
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
        """
        Store.scriptQueue.async {
            var error: NSDictionary?
            let name = NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue ?? ""
            DispatchQueue.main.async { [weak self] in self?.tabNames[tty] = name; self?.objectWillChange.send() }
        }
        return nil
    }
}
