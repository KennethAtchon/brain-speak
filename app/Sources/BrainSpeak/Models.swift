import Foundation

/// One saved update, as the engine wrote it to recent/<id>.json next to its WAV.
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
    /// Why it could not play when it arrived ("busy", "microphone"); nil when it was spoken.
    let skipped: String?
    let heardAt: Double?
    /// "approval": a tab announcing it waits for the user.
    let kind: String?
    /// Said by a subagent of the session (its agent type, such as Explore), not the main agent of the tab.
    let subagent: String?
    /// The user's own voice reply to a tab, saved by the app after it was sent.
    let fromUser: Bool
    /// A Qwen update still being made: its samples so far (float32 mono at sampleRate); the WAV follows.
    let stream: URL?
    let sampleRate: Double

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
        skipped = (json["skipped"] as? String)?.nonEmpty
        heardAt = json["heard_at"] as? Double
        kind = (json["kind"] as? String)?.nonEmpty
        subagent = (json["subagent"] as? String)?.nonEmpty
        fromUser = json["from_user"] as? Bool ?? false
        stream = (json["stream"] as? String)?.nonEmpty.map { URL(fileURLWithPath: $0) }
        sampleRate = json["sample_rate"] as? Double ?? Double(json["sample_rate"] as? Int ?? 24000)
    }

    var unheard: Bool { skipped != nil && heardAt == nil }
    var folder: String { cwd.isEmpty ? "" : URL(fileURLWithPath: cwd).lastPathComponent }
    var heading: String { [folder, title].filter { !$0.isEmpty }.joined(separator: " · ").nonEmpty ?? "Brain Speak" }
    var source: String { [folder, agent, speaker ?? ""].filter { !$0.isEmpty }.joined(separator: " · ") }
    /// "Explore subagent" for a subagent's update; nil for the tab's main agent.
    var speaker: String? { subagent.map { "\($0) subagent" } }
    var skipLabel: String { skipped == "microphone" ? "Skipped · mic on" : skipped == "paused" ? "Paused" : skipped == "waited" ? "Waited too long" : "Skipped" }
    var skipReason: String {
        switch skipped {
        case "microphone": return "Held because an app was using the microphone"
        case "paused": return "You paused it, then a newer update played"
        case "waited": return "Waited 20 minutes for the speaker, so it was saved for later"
        default: return "Arrived while another update was playing"
        }
    }
}

/// One agent session (a terminal tab, or a session open in an app), from sessions/<sha256(id)>.json and Claude's live registry.
struct Session: Identifiable {
    let file: URL
    var state: [String: Any]
    /// The app it is open in when that is not an iTerm2 or Terminal tab (the Claude app, an IDE), found by the scan.
    var host: HostApp? = nil
    var id: String { state["session_id"] as? String ?? "" }
    var pid: Int32 { Int32(state["pid"] as? Int ?? 0) }
    var tty: String { state["tty"] as? String ?? "" }
    var agent: String { state["agent"] as? String ?? "Agent" }
    var quiet: Bool { state["quiet"] as? Bool ?? false }
    var cwd: String { state["cwd"] as? String ?? "" }
    var folder: String { cwd.isEmpty ? "" : URL(fileURLWithPath: cwd).lastPathComponent }
    var path: String { cwd.replacingOccurrences(of: NSHomeDirectory(), with: "~") }
    var spokeAt: Double { state["last_spoken_at"] as? Double ?? 0 }
    /// Picked for this tab in the menu bar, for one voice engine (each keeps its own picks).
    func chosenVoice(_ engine: String) -> String? { (state[engine == "qwen" ? "qwen_voice" : "voice"] as? String)?.nonEmpty }
    /// The voice it speaks with in that engine: the chosen one, or the one Brain Speak handed it.
    func voice(_ engine: String) -> String? { chosenVoice(engine) ?? (state[engine == "qwen" ? "qwen_auto_voice" : "auto_voice"] as? String)?.nonEmpty }
    var activeAt: Double { max(spokeAt, state["seen_at"] as? Double ?? 0) }
    var busy: Bool { (state["status"] as? String) == "busy" }
    /// The tab a helper works for, and for a run another agent started (a headless `claude -p`), that agent's process. A
    /// helper is a subagent with a conversation of its own (Gemini, Codex, OpenCode) or such a run: never a tab itself.
    var parent: String? { (state["parent_session"] as? String)?.nonEmpty }
    var parentPid: Int32 { Int32(state["parent_pid"] as? Int ?? 0) }
    var isHelper: Bool { parent != nil || parentPid > 0 }
    var title: String {
        let own = (state["title"] as? String)?.nonEmpty ?? (state["name"] as? String)?.nonEmpty
        if let own { return folder.isEmpty ? own : "\(folder) · \(own)" }
        return folder.nonEmpty ?? "\(agent) session \(id.prefix(8))"
    }
}

/// A row in the Agents list: one terminal tab or app session, which may have had several session ids (each /clear starts one).
struct Tab: Identifiable {
    let id: String
    let session: Session
    let members: [Session]
    /// The tab's subagents and the runs it started. They have no row, switch or voice of their own: the tab's mute is
    /// theirs, the tab reads Working while they work, and what they said (when allowed to) is the tab's.
    var helpers: [Session] = []
    var helpersWorking = 0
    var memberIds: Set<String> { Set((members + helpers).map(\.id)) }
    var busy: Bool { session.busy || helpersWorking > 0 }
    /// "3 subagents" while they work, for a quiet word in the tab's second line; nil otherwise.
    var helpersNote: String? { helpersWorking == 0 ? nil : "\(helpersWorking) subagent\(helpersWorking == 1 ? "" : "s")" }
}

extension String { var nonEmpty: String? { isEmpty ? nil : self } }

func agentGroupName(_ agent: String) -> String { agent == "Claude" ? "Claude Code" : agent }
