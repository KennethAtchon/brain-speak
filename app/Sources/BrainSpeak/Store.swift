import AppKit
import Foundation

/// What the popover shows: saved updates, open and closed tabs, and the settings the app and engine share.
@MainActor
final class Store: ObservableObject {
    enum Page { case recent, agents }

    static let recentShown = 5
    static let tabUpdatesShown = 5

    @Published var tabs: [Tab] = []
    @Published var closed: [Session] = []
    @Published var history: [Utterance] = []
    @Published var voices: [String] = []
    @Published var voice = "af_heart"
    /// The voice engine ("kokoro" or "qwen"), Qwen's main voice and its voices, and which engines are downloaded.
    @Published var engine = "kokoro"
    @Published var qwenVoice = "ryan"
    @Published var qwenVoices: [String] = []
    @Published var qwenLabels: [String: String] = [:]
    @Published var installed: [String: Bool] = ["kokoro": true]
    /// The look (Theme.all: Brain Speak's own or one of OpenCode's), settings.json "theme".
    @Published var theme = "brainspeak"
    /// The popover's arrangement (Layout: classic, deck, mixer, spotlight), settings.json "layout".
    @Published var layout = "classic"
    /// Spotlight's reply target: the tab ⌘1–⌘4 picked (nil: the newest that can take a reply).
    @Published var target: String?
    @Published var speed = 1.0
    @Published var announce = false
    @Published var holdForMic = true
    @Published var conversationOn = true
    @Published var voicePerTab = true
    @Published var page = Page.recent
    @Published var showAllRecent = false
    @Published var showClosed = false
    @Published var expanded: Set<String> = []
    @Published var now = Date()
    let player: Player
    let conversation: Conversation
    private let titles = ClaudeTitles()
    private var tabNames: [String: String] = [:]
    private static let scriptQueue = DispatchQueue(label: "brain-speak.applescript")
    var fixture = false

    init(player: Player, conversation: Conversation) {
        self.player = player
        self.conversation = conversation
    }

    var unheard: [Utterance] { history.filter(\.unheard) }
    /// Everything except the unheard skipped updates, which Recent pins above the rest.
    var heardHistory: [Utterance] { history.filter { !$0.unheard } }
    var allMuted: Bool { !tabs.isEmpty && tabs.allSatisfy { $0.session.quiet } }
    var groups: [(String, [Tab])] {
        let order = ["Claude", "Codex", "OpenCode", "Gemini"]
        let names = Array(Set(tabs.map(\.session.agent))).sorted { (order.firstIndex(of: $0) ?? 9, $0) < (order.firstIndex(of: $1) ?? 9, $1) }
        return names.map { name in (agentGroupName(name), tabs.filter { $0.session.agent == name }) }
    }

    func updates(_ ids: Set<String>) -> [Utterance] { history.filter { $0.sessionId.map(ids.contains) ?? false } }
    func unheard(_ ids: Set<String>) -> [Utterance] { updates(ids).filter(\.unheard) }

    /// Every second: settings and saved updates (the menu-bar badge counts unheard ones).
    func tick() {
        guard !fixture else { return }
        let settings = Files.read(Files.settings)
        assign(\.voice, settings["voice"] as? String ?? "af_heart")
        assign(\.engine, settings["engine"] as? String == "qwen" ? "qwen" : "kokoro")
        assign(\.qwenVoice, settings["qwen_voice"] as? String ?? "ryan")
        if Theme.use(settings["theme"] as? String ?? "brainspeak") { theme = Theme.id }
        assign(\.layout, Layout(rawValue: settings["layout"] as? String ?? "")?.rawValue ?? "classic")
        assign(\.speed, settings["speed"] as? Double ?? 1.0)
        assign(\.announce, settings["announce"] as? Bool ?? false)
        assign(\.holdForMic, settings["hold_for_mic"] as? Bool ?? true)
        assign(\.conversationOn, settings["conversation"] as? Bool ?? true)
        assign(\.voicePerTab, settings["voice_per_tab"] as? Bool ?? true)
        player.speed = speed
        player.holdForMic = holdForMic
        conversation.enabled = conversationOn
        let loaded = History.load()
        if loaded != history { history = loaded }
        loadVoices()
    }

    /// Publishes only a change, so the once-a-second tick does not redraw an unchanged popover.
    private func assign<Value: Equatable>(_ key: ReferenceWritableKeyPath<Store, Value>, _ value: Value) {
        if self[keyPath: key] != value { self[keyPath: key] = value }
    }

    /// While the popover is open: everything, tabs included.
    func refresh() {
        now = Date()
        guard !fixture else { return }
        tick()
        (tabs, closed) = SessionScan(titles: titles).scan()
    }

    func isSpeaking(_ ids: Set<String>) -> Bool {
        guard let session = player.current?.sessionId, player.isActive else { return false }
        return ids.contains(session)
    }

    func toggleExpanded(_ id: String) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }

    // MARK: actions

    /// Catch up: play the unheard skipped updates oldest first.
    func playUnheard(_ items: [Utterance]) {
        player.playAll(items.sorted { $0.createdAt < $1.createdAt })
        tick()
    }

    func playUnheard() { playUnheard(unheard) }

    func markHeard(_ items: [Utterance]) {
        History.markHeard(items)
        tick()
    }

    func replayLatest() {
        if let latest = history.first { player.play(latest) }
    }

    /// The newest update a voice reply can go to: from a Claude Code tab, not an approval or the user's own.
    var replyTarget: Utterance? {
        let shown = player.current.map { [$0] } ?? []
        return (shown + history).first(where: Conversation.canReply)
    }

    func replyByVoice() { conversation.reply(to: replyTarget) }

    func copyText(_ item: Utterance) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.text, forType: .string)
    }

    func showInFinder(_ item: Utterance) { NSWorkspace.shared.activateFileViewerSelecting([item.wav]) }

    /// Mutes or unmutes a tab, and with it the subagents and runs working for it.
    func setQuiet(_ tab: Tab, _ quiet: Bool) {
        for helper in tab.helpers where FileManager.default.fileExists(atPath: helper.file.path) {
            Files.write(Files.read(helper.file).merging(["quiet": quiet]) { $1 }, helper.file)
        }
        for member in tab.members {
            var state = Files.read(member.file).merging(member.state.filter { ["session_id", "pid", "tty", "agent", "cwd", "title"].contains($0.key) }) { old, _ in old }
            state["quiet"] = quiet
            Files.write(state, member.file)
        }
        if quiet, let item = player.current, tab.memberIds.contains(item.sessionId ?? "") { player.stop() }
        refresh()
    }

    /// Every open tab, and every other live session too: one with no terminal tab of its own (a headless `codex exec`
    /// another agent started) is not listed, yet speaks.
    func muteAll() {
        let quiet = !allMuted
        for tab in tabs { setQuiet(tab, quiet) }
        let listed = Set(tabs.flatMap(\.memberIds))
        forEachSessionFile { state in
            guard let id = state["session_id"] as? String, !listed.contains(id), let pid = state["pid"] as? Int, pid > 0,
                  kill(pid_t(pid), 0) == 0 else { return }
            state["quiet"] = quiet
        }
        refresh()  // the player stops a muted session's update on its next tick
    }

    /// The main voice of the engine in use, and its voice list.
    var activeVoice: String { engine == "qwen" ? qwenVoice : voice }
    var activeVoices: [String] { engine == "qwen" ? qwenVoices : voices.filter { $0.hasPrefix("a") || $0.hasPrefix("b") } }
    var engineName: String { engine == "qwen" ? "Qwen" : "Kokoro" }

    /// "Ryan" for a Qwen speaker, "Heart" for a Kokoro voice.
    func label(_ name: String) -> String {
        guard engine == "qwen" || qwenVoices.contains(name) else { return voiceLabel(name) }
        return qwenLabels[name].map { String($0.split(separator: "·").first ?? "").trimmingCharacters(in: .whitespaces) } ?? name.capitalized
    }

    /// "male, English" for a Qwen speaker, the accent for a Kokoro voice.
    func describe(_ name: String) -> String {
        guard engine == "qwen" else { return voiceAccent(name) }
        return qwenLabels[name].flatMap { $0.split(separator: "·").dropFirst().first.map { $0.trimmingCharacters(in: .whitespaces) } } ?? ""
    }

    /// A new main voice also re-deals the voices handed to tabs, so the first tab to speak gets the new one.
    func setVoice(_ name: String) {
        if engine == "qwen" { qwenVoice = name } else { voice = name }
        writeSettings()
        let auto = engine == "qwen" ? "qwen_auto_voice" : "auto_voice"
        forEachSessionFile { state in state.removeValue(forKey: auto) }
    }

    func setLayout(_ id: String) {
        layout = Layout(rawValue: id)?.rawValue ?? "classic"
        writeSettings()
    }

    func setTheme(_ id: String) {
        Theme.use(id)
        theme = Theme.id
        writeSettings()
    }

    /// Kokoro or Qwen; each keeps its own voices, so switching back finds them as they were.
    func setEngine(_ name: String) {
        guard installed[name] == true else { return }
        engine = name
        writeSettings()
    }

    func setSpeed(_ value: Double) { speed = value; player.speed = value; writeSettings() }
    func setAnnounce(_ on: Bool) { announce = on; writeSettings() }
    func setHoldForMic(_ on: Bool) { holdForMic = on; player.holdForMic = on; writeSettings() }
    func setConversation(_ on: Bool) { conversationOn = on; conversation.enabled = on; writeSettings(); if !on { conversation.cancel() } }
    func setVoicePerTab(_ on: Bool) { voicePerTab = on; writeSettings() }

    /// The voice one tab speaks with (nil: let Brain Speak hand it one).
    func setTabVoice(_ tab: Tab, _ name: String?) {
        for member in tab.members {
            var state = Files.read(member.file).merging(member.state.filter { ["session_id", "pid", "tty", "agent", "cwd", "title"].contains($0.key) }) { old, _ in old }
            state[engine == "qwen" ? "qwen_voice" : "voice"] = name
            state.removeValue(forKey: engine == "qwen" ? "qwen_auto_voice" : "auto_voice")
            Files.write(state, member.file)
        }
        refresh()
    }

    private func forEachSessionFile(_ change: (inout [String: Any]) -> Void) {
        let folder = Files.root.appendingPathComponent("sessions")
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "json" {
            var state = Files.read(file)
            let before = state as NSDictionary
            change(&state)
            if !before.isEqual(to: state) { Files.write(state, file) }
        }
    }

    private func writeSettings() {
        let values: [String: Any] = ["voice": voice, "engine": engine, "qwen_voice": qwenVoice, "theme": theme, "layout": layout, "speed": (speed * 100).rounded() / 100,
                                     "announce": announce, "hold_for_mic": holdForMic, "conversation": conversationOn, "voice_per_tab": voicePerTab]
        Files.write(Files.read(Files.settings).merging(values) { $1 }, Files.settings)
    }

    func forgetClosed() {
        for session in closed { try? FileManager.default.removeItem(at: session.file) }
        showClosed = false
        refresh()
    }

    func canResume(_ session: Session) -> Bool { Terminal.resumeCommand(session) != nil }
    func resume(_ session: Session) { Terminal.resume(session) }
    func goToTab(_ tty: String) { Terminal.show(tty: tty) }

    func show(_ session: Session) { show(agent: session.agent, tty: session.tty, cwd: session.cwd, host: session.host) }
    func canShow(_ session: Session) -> Bool { canShow(agent: session.agent, tty: session.tty, host: session.host) }
    /// The arrow's tooltip and the right-click item: where showing the tab takes the user.
    func showLabel(_ session: Session, menu: Bool = false) -> String {
        if let host = session.host { return "Show in \(host.name)" }
        if session.tty.isEmpty && session.agent == "OpenCode" { return menu ? "Show in OpenCode" : "Show this project in OpenCode" }
        return menu ? "Show in Terminal" : "Show this tab in the terminal"
    }

    /// The open tab an update came from.
    func openTab(_ item: Utterance) -> Tab? { item.sessionId.flatMap { id in tabs.first { $0.memberIds.contains(id) } } }
    func show(_ item: Utterance) {
        if let tab = openTab(item) { return show(tab.session) }
        show(agent: item.agent, tty: item.tty, cwd: item.cwd)
    }
    func canShow(_ item: Utterance) -> Bool { openTab(item).map { canShow($0.session) } ?? (!item.tty.isEmpty || item.agent == "OpenCode") }

    /// Bring a tab forward: the app it is open in (the Claude app, an IDE, a terminal app Brain Speak cannot script),
    /// its iTerm2 or Terminal tab, or for a session OpenCode's service runs (no terminal of its own), the OpenCode client
    /// in a terminal tab on its folder, else the OpenCode app on its project.
    func show(agent: String, tty: String, cwd: String, host: HostApp? = nil) {
        if let host { return host.activate() }
        if tty.isEmpty, agent == "OpenCode" {
            let folder = OpenCodeTerminal.normalized(cwd)
            if let client = OpenCodeTerminal.clients().filter({ $0.directory == folder }).max(by: { $0.started < $1.started }) {
                return Terminal.show(tty: client.tty)
            }
            return OpenCodeApp.open(project: cwd)
        }
        Terminal.show(tty: tty)
    }

    func canShow(agent: String, tty: String, host: HostApp? = nil) -> Bool { host != nil || !tty.isEmpty || (agent == "OpenCode" && OpenCodeApp.installed) }
    func openDataFolder() { NSWorkspace.shared.open(Files.root) }

    /// "iTerm tab 3" for a tty, asked once per tty off the main thread and cached.
    func terminalTabName(_ tty: String) -> String? {
        if fixture { return "iTerm tab 3" }
        guard Terminal.isTTYName(tty) else { return nil }
        if let cached = tabNames[tty] { return cached.nonEmpty }
        tabNames[tty] = ""
        Store.scriptQueue.async {
            let name = Terminal.tabName(tty: tty)
            DispatchQueue.main.async { [weak self] in self?.tabNames[tty] = name; self?.objectWillChange.send() }
        }
        return nil
    }

    /// The voice list the engine keeps in voices.json (the app never runs the engine: it lives where macOS
    /// would ask the user for folder access).
    func loadVoices() {
        guard !fixture else { return }
        let list = Files.read(Files.root.appendingPathComponent("voices.json"))
        assign(\.voices, list["voices"] as? [String] ?? [])
        assign(\.qwenVoices, list["qwen_voices"] as? [String] ?? [])
        assign(\.qwenLabels, list["qwen_labels"] as? [String: String] ?? [:])
        assign(\.installed, list["engines"] as? [String: Bool] ?? ["kokoro": true])
    }
}
