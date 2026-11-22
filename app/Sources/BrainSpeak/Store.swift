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
    @Published var speed = 1.0
    @Published var announce = false
    @Published var holdForMic = true
    @Published var page = Page.recent
    @Published var showAllRecent = false
    @Published var showClosed = false
    @Published var expanded: Set<String> = []
    @Published var now = Date()
    let player: Player
    private let titles = ClaudeTitles()
    private var tabNames: [String: String] = [:]
    private static let scriptQueue = DispatchQueue(label: "brain-speak.applescript")
    var fixture = false

    init(player: Player) { self.player = player }

    var unheard: [Utterance] { history.filter(\.unheard) }
    /// Everything except the unheard skipped updates, which Recent pins above the rest.
    var heardHistory: [Utterance] { history.filter { !$0.unheard } }
    var allMuted: Bool { !tabs.isEmpty && tabs.allSatisfy { $0.session.quiet } }
    var groups: [(String, [Tab])] {
        let order = ["Claude", "Codex", "OpenCode"]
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
        assign(\.speed, settings["speed"] as? Double ?? 1.0)
        assign(\.announce, settings["announce"] as? Bool ?? false)
        assign(\.holdForMic, settings["hold_for_mic"] as? Bool ?? true)
        player.speed = speed
        player.holdForMic = holdForMic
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

    func copyText(_ item: Utterance) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.text, forType: .string)
    }

    func showInFinder(_ item: Utterance) { NSWorkspace.shared.activateFileViewerSelecting([item.wav]) }

    func setQuiet(_ tab: Tab, _ quiet: Bool) {
        for member in tab.members {
            var state = Files.read(member.file).merging(member.state.filter { ["session_id", "pid", "tty", "agent", "cwd", "title"].contains($0.key) }) { old, _ in old }
            state["quiet"] = quiet
            Files.write(state, member.file)
        }
        if quiet, let item = player.current, tab.memberIds.contains(item.sessionId ?? "") { player.stop() }
        refresh()
    }

    func muteAll() {
        let quiet = !allMuted
        for tab in tabs { setQuiet(tab, quiet) }
    }

    func setVoice(_ name: String) { voice = name; writeSettings() }
    func setSpeed(_ value: Double) { speed = value; player.speed = value; writeSettings() }
    func setAnnounce(_ on: Bool) { announce = on; writeSettings() }
    func setHoldForMic(_ on: Bool) { holdForMic = on; player.holdForMic = on; writeSettings() }

    private func writeSettings() {
        let values: [String: Any] = ["voice": voice, "speed": (speed * 100).rounded() / 100, "announce": announce, "hold_for_mic": holdForMic]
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
        assign(\.voices, Files.read(Files.root.appendingPathComponent("voices.json"))["voices"] as? [String] ?? [])
    }
}
