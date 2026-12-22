import SwiftUI

/// The popover's layouts, picked under Look in the gear menu (settings.json "layout"). Classic is the original popover
/// (PopoverView); the other three follow the designs Ken chose from (Gemini, 2026-12-13): a wide Command Deck with the
/// voice thread beside the agent switchboard, a Studio Mixer with a hero tile over a grid of agent tiles, and a
/// keyboard-first Spotlight with a chip rail and one voice timeline. All of them read the same store and player.
enum Layout: String, CaseIterable {
    case classic, deck, mixer, spotlight

    var name: String {
        switch self {
        case .classic: "Classic"
        case .deck: "Command Deck"
        case .mixer: "Studio Mixer"
        case .spotlight: "Spotlight"
        }
    }

    var detail: String {
        switch self {
        case .classic: "player, Recent and Agents"
        case .deck: "wide: thread beside agents"
        case .mixer: "now playing over agent tiles"
        case .spotlight: "⌘1–⌘4 targets, one timeline"
        }
    }

    var width: CGFloat {
        switch self {
        case .classic: popoverWidth
        case .deck: 704
        case .mixer: 420
        case .spotlight: 452
        }
    }
}

@MainActor
func layoutMenu(store: Store) -> [MenuItem] {
    [MenuItem(title: "Layout", header: true) {}]
        + Layout.allCases.map { layout in
            MenuItem(title: layout.name, detail: layout.detail, checked: store.layout == layout.rawValue) { store.setLayout(layout.rawValue) }
        }
}

@MainActor
func speedMenu(store: Store) -> [MenuItem] {
    [0.8, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0].map { value in
        MenuItem(title: speedLabel(value), checked: abs(store.speed - value) < 0.001) { store.setSpeed(value) }
    }
}

// MARK: what a tab is doing

/// Speaking, waiting on the user (an approval prompt), working, or idle: one colour each, used for dots and borders.
enum TabState {
    case speaking, needsInput, working, idle, muted

    var color: Color {
        switch self {
        case .speaking: Theme.accent
        case .needsInput: Theme.listening
        case .working: Theme.working.text
        case .idle: Theme.tertiary
        case .muted: Theme.tertiary.opacity(0.5)
        }
    }
}

extension Store {
    func latest(_ tab: Tab) -> Utterance? { updates(tab.memberIds).first }

    /// Waiting for the user: its agent shows an approval or question (Claude's registry), or its newest update asks for one.
    func needsInput(_ tab: Tab) -> Bool {
        let status = (tab.session.state["status"] as? String ?? "").lowercased()
        if ["wait", "input", "permission", "approval"].contains(where: status.contains) { return true }
        guard let latest = latest(tab), latest.kind == "approval" else { return false }
        return Date().timeIntervalSince1970 - latest.createdAt < 600 && !tab.busy
    }

    func state(_ tab: Tab) -> TabState {
        if isSpeaking(tab.memberIds) { return .speaking }
        if tab.session.quiet { return .muted }
        if needsInput(tab) { return .needsInput }
        return tab.busy ? .working : .idle
    }

    /// "Tab 3" for an iTerm or Terminal tab, the app's name for a session open in an app ("Cursor"), "App" for the OpenCode app.
    func tabLabel(_ tab: Tab) -> String {
        if let host = tab.session.host { return host.name }
        if tab.session.tty.isEmpty { return tab.session.agent == "OpenCode" ? "App" : "" }
        guard let name = terminalTabName(tab.session.tty), let number = name.split(separator: " ").last else { return "" }
        return "Tab \(number)"
    }

    /// What the tab is called without its folder ("Qwen TTS local setup"), falling back to the folder.
    func taskName(_ tab: Tab) -> String {
        let own = (tab.session.state["title"] as? String)?.nonEmpty ?? (tab.session.state["name"] as? String)?.nonEmpty
        return own ?? tab.session.folder.nonEmpty ?? tab.session.agent
    }

    /// The second line of a row: its folder, its subagents while they work, and what it last said or whether it is idle.
    func context(_ tab: Tab) -> String {
        let last = latest(tab).map { "“\($0.text)”" } ?? (tab.busy ? "Working" : "Idle")
        return [tab.session.folder, tab.helpersNote ?? "", last].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Tabs with the ones waiting on the user first, then by activity.
    var tabsByUrgency: [Tab] {
        tabs.sorted { (needsInput($0) ? 0 : 1, -$0.session.activeAt) < (needsInput($1) ? 0 : 1, -$1.session.activeAt) }
    }

    /// The update a voice reply goes to: the chosen target tab's newest one it can take, else the newest of any tab.
    var spotlightTarget: Tab? { tabs.first { $0.id == target } ?? tabs.first { tab in updates(tab.memberIds).contains(where: Conversation.canReply) } ?? tabs.first }

    func reply(to tab: Tab?) {
        guard let tab else { return replyByVoice() }
        conversation.reply(to: updates(tab.memberIds).first(where: Conversation.canReply) ?? replyTarget)
    }
}

// MARK: shared pieces

struct StateDot: View {
    let state: TabState
    var size: CGFloat = 7
    var body: some View {
        Circle().fill(state == .needsInput || state == .speaking ? state.color : .clear)
            .overlay(Circle().stroke(state.color, lineWidth: state == .needsInput || state == .speaking ? 0 : 1.5))
            .frame(width: size, height: size)
    }
}

/// 🔊 or 🔇: whether this tab may speak (the same mute as the Classic switch).
struct SpeakerToggle: View {
    @ObservedObject var store: Store
    let tab: Tab
    var body: some View {
        let quiet = tab.session.quiet
        Button { store.setQuiet(tab, !quiet) } label: {
            Image(systemName: quiet ? "speaker.slash" : "speaker.wave.2.fill")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(quiet ? Theme.tertiary : Theme.text)
                .frame(width: 22, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(quiet ? "Muted: click to let this tab speak" : "Speaking aloud: click to mute this tab")
    }
}

/// A key or shortcut in a small mono box ("⌃⌥V", "⌘1", "TAB 3").
struct KeyBadge: View {
    let text: String
    var tint = Theme.secondary
    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .medium, design: .monospaced))
            .foregroundStyle(tint)
            .padding(.horizontal, 5)
            .frame(height: 16)
            .background(RoundedRectangle(cornerRadius: 4).fill(Theme.control))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.controlBorder, lineWidth: 0.75))
    }
}

/// The main action once an agent has spoken: answer it by voice.
struct ReplyButton: View {
    @ObservedObject var store: Store
    var tab: Tab? = nil
    var compact = false
    var body: some View {
        Button { store.reply(to: tab) } label: {
            HStack(spacing: 6) {
                Image(systemName: store.conversation.busy ? "waveform" : "mic.fill").font(.system(size: 10.5, weight: .semibold))
                Text(store.conversation.busy ? "Listening" : "Reply").font(.system(size: 11, weight: .semibold))
                if !compact { Text("⌃⌥V").font(.system(size: 9.5, weight: .medium)).opacity(0.55) }
            }
            .foregroundStyle(Theme.background)
            .padding(.horizontal, 11)
            .frame(height: 29)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.text))
        }
        .buttonStyle(.plain)
        .help("Answer by voice: OpenWhispr hears you and the words go to the agent (⌃⌥V anywhere)")
    }
}

struct RoundControl: View {
    let symbol: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.text)
                .frame(width: 29, height: 29)
                .background(Circle().fill(Theme.control))
                .overlay(Circle().stroke(Theme.controlBorder, lineWidth: 0.75))
        }
        .buttonStyle(.plain)
    }
}

struct SpeedPill: View {
    @ObservedObject var store: Store
    var body: some View {
        MenuButton(items: { speedMenu(store: store) }) {
            Text(speedLabel(store.speed)).font(.system(size: 10.5).monospacedDigit()).foregroundStyle(Theme.text)
                .padding(.horizontal, 9).frame(height: 29)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.control))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.controlBorder, lineWidth: 0.75))
        }
    }
}

struct GearButton: View {
    @ObservedObject var store: Store
    @ObservedObject var player: Player
    var body: some View {
        MenuButton(items: { settingsMenu(store: store, player: player) }) {
            Image(systemName: "gearshape").font(.system(size: 10.5)).foregroundStyle(Theme.text)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.control))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.controlBorder, lineWidth: 0.75))
        }
        .help("Settings, layout, theme and shortcuts")
    }
}

struct MuteAllButton: View {
    @ObservedObject var store: Store
    var body: some View {
        Button { store.muteAll() } label: {
            HStack(spacing: 5) {
                Image(systemName: store.allMuted ? "speaker.wave.2" : "speaker.slash").font(.system(size: 9.5))
                Text(store.allMuted ? "Unmute all" : "Mute all").font(.system(size: 10.5))
            }
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 9).frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.control))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.controlBorder, lineWidth: 0.75))
        }
        .buttonStyle(.plain)
    }
}

struct VoicePill: View {
    @ObservedObject var store: Store
    var body: some View {
        MenuButton(items: { voiceMenu(store: store) }) {
            HStack(spacing: 6) {
                Text("Voice: \(store.label(store.activeVoice))").font(.system(size: 10))
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .semibold))
            }
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 9).frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.control))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.controlBorder, lineWidth: 0.75))
        }
    }
}

/// A list of fixed height: a scroll view live, drawn flat in snapshots (ImageRenderer cannot draw an NSScrollView).
struct Scrolled<Content: View>: View {
    let fixture: Bool
    let height: CGFloat
    @ViewBuilder let content: () -> Content
    var body: some View {
        if fixture {
            content().frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                .frame(height: height, alignment: .top).clipped()
        } else {
            ScrollView(.vertical) { content().frame(maxWidth: .infinity, alignment: .leading) }.frame(height: height)
        }
    }
}

/// What is playing, or the newest update: shared by the layouts' hero areas.
@MainActor
struct NowItem {
    let item: Utterance?
    let active: Bool
    let duration: Double
    let position: Double
    let bars: [Float]

    init(store: Store, player: Player) {
        item = player.current ?? store.history.first
        active = player.isActive && player.current != nil
        duration = active ? player.duration : (item?.duration ?? 0)
        position = active ? player.position : 0
        bars = active ? player.bars : (item.map { Waveform.bars($0.wav, count: 64) } ?? [])
    }

    var progress: Double { duration > 0 ? position / duration : 0 }
}

// MARK: 1. Command Deck

struct DeckLayout: View {
    @ObservedObject var store: Store
    @ObservedObject var player: Player

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                AppIcon()
                Text("Brain Speak").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                StatusPill(player: player, conversation: store.conversation)
                Spacer()
                MuteAllButton(store: store)
                GearButton(store: store, player: player)
            }
            .padding(.horizontal, 14).frame(height: 50)
            Hairline()
            HStack(spacing: 0) {
                DeckThread(store: store, player: player).frame(width: 330)
                Rectangle().fill(Theme.hairline).frame(width: 1)
                DeckRoster(store: store, player: player).frame(maxWidth: .infinity)
            }
            .frame(height: 452)
        }
        .frame(width: Layout.deck.width)
    }
}

/// The left pane: who has the floor, what they said and your last answer, the transport, and the skipped strip.
struct DeckThread: View {
    @ObservedObject var store: Store
    @ObservedObject var player: Player

    var body: some View {
        let now = NowItem(store: store, player: player)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                AgentBadge(agent: now.item?.agent ?? "", size: 28, light: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(now.item?.heading ?? "Nothing spoken yet").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.text)
                    Text(now.item.map { [$0.source, ago($0.createdAt, now: store.now)].filter { !$0.isEmpty }.joined(separator: " · ") } ?? "Agents speak here")
                        .font(.system(size: 10)).foregroundStyle(Theme.secondary)
                }
                .lineLimit(1)
            }
            .padding(14)
            Hairline()
            VStack(alignment: .leading, spacing: 10) {
                if let item = now.item {
                    Bubble(label: agentGroupName(item.agent), symbol: nil, text: item.text, mine: false) {
                        HStack(spacing: 8) {
                            WaveformView(bars: now.bars, progress: now.progress).frame(height: 22)
                                .onTapGesture { if !now.active { player.play(item) } }
                            Text("\(clock(now.position)) / \(clock(now.duration))").font(.system(size: 9.5).monospacedDigit()).foregroundStyle(Theme.secondary)
                        }
                    }
                    if let mine = store.history.first(where: { $0.fromUser && $0.sessionId == item.sessionId && $0.createdAt >= item.createdAt - 1 }) {
                        Bubble(label: "You", symbol: "person.fill", text: mine.text, mine: true) { EmptyView() }
                            .padding(.leading, 28)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxHeight: .infinity, alignment: .top)
            if store.conversation.phase != .idle { ConversationStrip(conversation: store.conversation).padding(.horizontal, 10).padding(.bottom, 8) }
            Hairline()
            HStack(spacing: 8) {
                ReplyButton(store: store)
                RoundControl(symbol: player.status == .playing ? "pause.fill" : "play.fill") {
                    if now.active { player.togglePause() } else if let item = now.item { player.play(item) }
                }
                RoundControl(symbol: "stop.fill") { player.stop() }
                Spacer()
                SpeedPill(store: store)
            }
            .padding(.horizontal, 14).frame(height: 52)
            Hairline()
            SkippedStrip(store: store).padding(.horizontal, 14).frame(height: 36)
        }
    }
}

struct Bubble<Footer: View>: View {
    let label: String
    let symbol: String?
    let text: String
    let mine: Bool
    @ViewBuilder let footer: () -> Footer
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).font(.system(size: 8)) }
                Text(label).font(.system(size: 9.5, weight: .semibold))
            }
            .foregroundStyle(mine ? Theme.secondary : Theme.accent)
            .padding(.horizontal, 6).frame(height: 17)
            .background(RoundedRectangle(cornerRadius: 5).fill(Theme.control))
            Text("“\(text)”").font(.system(size: 11.5)).foregroundStyle(Theme.text).lineLimit(4).fixedSize(horizontal: false, vertical: true)
            footer()
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Theme.cardBorder, lineWidth: 0.75))
    }
}

/// "2 skipped in queue · Azelify Landing Page +1 ›": plays them oldest first.
struct SkippedStrip: View {
    @ObservedObject var store: Store
    var body: some View {
        let unheard = store.unheard
        Button { store.playUnheard() } label: {
            HStack(spacing: 7) {
                Image(systemName: "forward.end.fill").font(.system(size: 9)).foregroundStyle(unheard.isEmpty ? Theme.tertiary : Theme.skippedTint)
                if unheard.isEmpty {
                    Text("Nothing skipped").font(.system(size: 10.5)).foregroundStyle(Theme.tertiary)
                } else {
                    Text("\(unheard.count) skipped").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.text)
                    Text("· \(unheard.last?.heading ?? "")\(unheard.count > 1 ? " +\(unheard.count - 1)" : "")")
                        .font(.system(size: 10.5)).foregroundStyle(Theme.secondary).lineLimit(1)
                }
                Spacer()
                if !unheard.isEmpty { Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(Theme.secondary) }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(unheard.isEmpty)
        .help("Play the skipped updates, oldest first (⌃⌥S)")
    }
}

/// The right pane: Agents (needs input pinned, then by tool) or History.
struct DeckRoster: View {
    @ObservedObject var store: Store
    @ObservedObject var player: Player

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                PageButton(title: "Agents", count: 0, detail: "\(store.tabs.count)", selected: store.page == .agents) { store.page = .agents }
                PageButton(title: "History", count: 0, detail: "\(store.history.count)", selected: store.page == .recent) { store.page = .recent }
            }
            .padding(2.5)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.control))
            .padding(12)
            Scrolled(fixture: store.fixture, height: 388) {
                if store.page == .agents {
                    Switchboard(store: store, player: player).padding(.horizontal, 10)
                } else {
                    RecentPage(store: store, player: player).padding(.horizontal, 12)
                }
            }
        }
    }
}

/// Agents for one-second scanning: waiting on you first, then each tool's tabs, a dot for what each is doing.
struct Switchboard: View {
    @ObservedObject var store: Store
    @ObservedObject var player: Player

    var body: some View {
        let waiting = store.tabs.filter(store.needsInput)
        VStack(alignment: .leading, spacing: 2) {
            if !waiting.isEmpty {
                RosterHeader(title: "Needs input", count: waiting.count)
                ForEach(waiting) { tab in SwitchboardRow(store: store, player: player, tab: tab) }
            }
            ForEach(store.groups, id: \.0) { group in
                let rest = group.1.filter { !store.needsInput($0) }
                if !rest.isEmpty {
                    RosterHeader(title: group.0, count: rest.count)
                    ForEach(rest) { tab in SwitchboardRow(store: store, player: player, tab: tab) }
                }
            }
            if store.tabs.isEmpty {
                Text("No agent tabs open. They appear when an agent first speaks.").font(.system(size: 10.5)).foregroundStyle(Theme.tertiary).padding(8)
            }
        }
        .padding(.bottom, 10)
    }
}

struct RosterHeader: View {
    let title: String
    let count: Int
    var body: some View {
        Text("\(title.uppercased()) · \(count)")
            .font(.system(size: 9.5, weight: .semibold)).tracking(0.4).foregroundStyle(Theme.tertiary)
            .padding(.horizontal, 6).padding(.top, 10).padding(.bottom, 3)
    }
}

struct SwitchboardRow: View {
    @ObservedObject var store: Store
    @ObservedObject var player: Player
    let tab: Tab
    @State private var hover = false

    var body: some View {
        let state = store.state(tab)
        HStack(spacing: 9) {
            StateDot(state: state)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(store.taskName(tab)).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text)
                    let label = store.tabLabel(tab)
                    if !label.isEmpty { Text("· \(label)").font(.system(size: 10)).foregroundStyle(Theme.secondary) }
                }
                Text(store.context(tab)).font(.system(size: 10)).foregroundStyle(Theme.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            if state == .speaking {
                WaveformView(bars: Array(player.bars.suffix(14)), progress: 1).frame(width: 34, height: 14)
            }
            if hover || state == .needsInput {
                IconButton(symbol: "arrow.up.right", help: store.showLabel(tab.session)) { store.show(tab.session) }
                    .disabled(!store.canShow(tab.session))
            }
            SpeakerToggle(store: store, tab: tab)
        }
        .padding(.horizontal, 8)
        .frame(height: 40)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(state == .speaking ? Theme.rowHover : (hover ? Theme.control : .clear)))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { if let latest = store.latest(tab) { player.play(latest) } }
        .contextMenu { TabVoiceMenu(store: store, tab: tab) }
        .help("Click to replay its newest update; right-click for its voice")
    }
}

// MARK: 2. Studio Mixer

struct MixerLayout: View {
    @ObservedObject var store: Store
    @ObservedObject var player: Player

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 9) {
                AppIcon()
                Text("Brain Speak").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                MonoStatus(player: player, conversation: store.conversation)
                Spacer()
                MuteAllButton(store: store)
                GearButton(store: store, player: player)
            }
            .frame(height: 30)
            MixerHero(store: store, player: player)
            if store.conversation.phase != .idle { ConversationStrip(conversation: store.conversation) }
            Scrolled(fixture: store.fixture, height: 230) {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(store.tabsByUrgency) { tab in ChannelTile(store: store, player: player, tab: tab) }
                }
                .padding(1)
            }
            HStack {
                SkippedStrip(store: store).frame(height: 22)
                VoicePill(store: store)
            }
        }
        .padding(14)
        .frame(width: Layout.mixer.width)
    }
}

/// "● HOLDING", "● SPEAKING": the status as a small mono tag.
struct MonoStatus: View {
    @ObservedObject var player: Player
    @ObservedObject var conversation: Conversation
    var body: some View {
        let (label, color): (String, Color) = conversation.busy ? ("LISTENING", Theme.listening)
            : player.status == .playing ? ("SPEAKING", Theme.live)
            : player.paused ? ("PAUSED", Theme.working.text)
            : player.holding ? ("HOLDING", Theme.skippedTint) : ("READY", Theme.tertiary)
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(label).font(.system(size: 9, weight: .semibold, design: .monospaced)).foregroundStyle(color)
        }
        .padding(.horizontal, 6).frame(height: 18)
        .background(RoundedRectangle(cornerRadius: 4).fill(color.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(color.opacity(0.4), lineWidth: 0.75))
    }
}

struct MixerHero: View {
    @ObservedObject var store: Store
    @ObservedObject var player: Player

    var body: some View {
        let now = NowItem(store: store, player: player)
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                AgentBadge(agent: now.item?.agent ?? "", size: 30, light: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(now.item?.heading ?? "Nothing spoken yet").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.text)
                    Text(now.item?.source ?? "Agents speak here").font(.system(size: 10)).foregroundStyle(Theme.secondary)
                }
                .lineLimit(1)
                Spacer()
                if let item = now.item {
                    let tab = store.terminalTabName(item.tty).flatMap { $0.split(separator: " ").last.map { "TAB \($0)" } }
                    KeyBadge(text: [tab, ago(item.createdAt, now: store.now)].compactMap { $0 }.joined(separator: " · "))
                }
            }
            WaveformView(bars: now.bars, progress: now.progress).frame(height: 40)
            HStack(spacing: 10) {
                Scrubber(progress: now.progress) { fraction in if now.active { player.seek(to: fraction * now.duration) } }
                Text("\(clock(now.position)) / \(clock(now.duration))").font(.system(size: 9.5).monospacedDigit()).foregroundStyle(Theme.secondary)
            }
            .frame(height: 12)
            Text(now.item.map { "“\($0.text)”" } ?? " ").font(.system(size: 11)).foregroundStyle(Theme.secondary).lineLimit(2)
            HStack(spacing: 8) {
                ReplyButton(store: store)
                ControlButton(symbol: player.status == .playing ? "pause.fill" : "play.fill", width: 33) {
                    if now.active { player.togglePause() } else if let item = now.item { player.play(item) }
                }
                ControlButton(symbol: "stop.fill", width: 33, size: 10) { player.stop() }
                SpeedPill(store: store)
                Spacer()
            }
        }
        .padding(13)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(Theme.cardBorder, lineWidth: 0.75))
    }
}

/// One agent as a channel strip: what it is doing in its border, a tag for its tool and tab, and its last line.
struct ChannelTile: View {
    @ObservedObject var store: Store
    @ObservedObject var player: Player
    let tab: Tab

    var body: some View {
        let state = store.state(tab)
        let lit = state == .needsInput || state == .speaking || state == .working
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                StateDot(state: state)
                Text(store.taskName(tab)).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Spacer(minLength: 2)
                SpeakerToggle(store: store, tab: tab)
            }
            if state == .needsInput {
                KeyBadge(text: "NEEDS INPUT", tint: Theme.listening)
            } else {
                KeyBadge(text: [tab.session.agent, store.tabLabel(tab)].filter { !$0.isEmpty }.joined(separator: " · "), tint: lit ? state.color : Theme.secondary)
            }
            Text(store.latest(tab).map { "“\($0.text)”" } ?? (tab.busy ? ["Working", tab.helpersNote].compactMap { $0 }.joined(separator: " · ") : "Idle"))
                .font(.system(size: 10, design: .monospaced)).foregroundStyle(Theme.secondary).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(height: 104)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(lit ? state.color.opacity(0.08) : Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(lit ? state.color.opacity(0.7) : Theme.cardBorder, lineWidth: lit ? 1.2 : 0.75))
        .contentShape(Rectangle())
        .onTapGesture { if let latest = store.latest(tab) { player.play(latest) } }
        .contextMenu {
            TabVoiceMenu(store: store, tab: tab)
        }
        .help("Click to replay its newest update; right-click for its voice or to show the tab" + (tab.helpersNote.map { "\n\($0) working" } ?? ""))
    }
}

// MARK: 3. Spotlight

struct SpotlightLayout: View {
    @ObservedObject var store: Store
    @ObservedObject var player: Player

    var body: some View {
        let target = store.spotlightTarget
        let now = NowItem(store: store, player: player)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle().fill(store.conversation.busy || player.status == .playing ? Theme.skippedTint : Theme.tertiary).frame(width: 9, height: 9)
                Text("Brain Speak").font(.system(size: 11)).foregroundStyle(Theme.secondary)
                Spacer()
                KeyBadge(text: "⌃⌥V", tint: Theme.text)
                GearButton(store: store, player: player)
            }
            .frame(height: 28)
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.conversation.busy ? "Listening for" : "Talking to").font(.system(size: 10)).foregroundStyle(Theme.secondary)
                    HStack(spacing: 5) {
                        Text(target.map(store.taskName) ?? "No agent yet").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                        if let target, !store.tabLabel(target).isEmpty {
                            Text("· \(store.tabLabel(target))").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                        }
                    }
                    .lineLimit(1)
                }
                Spacer(minLength: 6)
                GlowWave(bars: now.active ? now.bars : [], progress: now.progress).frame(width: 150, height: 34)
            }
            .padding(.top, 8)
            ChipRail(store: store).padding(.top, 12)
            if store.conversation.phase != .idle { ConversationStrip(conversation: store.conversation).padding(.top, 10) }
            Hairline().padding(.top, 12)
            Text("VOICE TIMELINE").font(.system(size: 9.5, weight: .semibold)).tracking(0.5).foregroundStyle(Theme.tertiary).padding(.top, 10).padding(.bottom, 6)
            Scrolled(fixture: store.fixture, height: 372) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(timeline(now)) { item in TimelineRow(store: store, player: player, item: item, live: now.active && player.current?.id == item.id) }
                    if store.history.isEmpty {
                        Text("Every update an agent speaks lands here, skipped ones included.").font(.system(size: 10.5)).foregroundStyle(Theme.tertiary).padding(6)
                    }
                }
            }
            Hairline()
            HStack(spacing: 10) {
                TextLink(title: store.allMuted ? "Unmute all" : "Mute all") { store.muteAll() }
                VoicePill(store: store)
                Spacer()
                Circle().fill(store.conversationOn ? Theme.live : Theme.tertiary).frame(width: 6, height: 6)
                TextLink(title: store.conversationOn ? "Reply by voice: On" : "Reply by voice: Off") { store.setConversation(!store.conversationOn) }
            }
            .frame(height: 38)
        }
        .padding(.horizontal, 15)
        .padding(.top, 10)
        .frame(width: Layout.spotlight.width)
    }

    /// One stream: the update playing first, then skipped ones not heard yet, then the rest, newest first.
    private func timeline(_ now: NowItem) -> [Utterance] {
        let live = now.active ? [player.current].compactMap { $0 } : []
        let rest = store.history.filter { item in !live.contains { $0.id == item.id } && !item.fromUser }
        return live + rest.filter(\.unheard) + rest.filter { !$0.unheard }.prefix(12)
    }
}

/// The waveform of what is speaking now, drawn in the accent colour fading out at both ends.
struct GlowWave: View {
    let bars: [Float]
    let progress: Double
    var body: some View {
        WaveformView(bars: bars.isEmpty ? Array(repeating: 0.1, count: 40) : bars, progress: 1)
            .foregroundStyle(Theme.accent)
            .colorMultiply(Theme.accent)
            .mask(LinearGradient(colors: [.clear, .white, .white, .clear], startPoint: .leading, endPoint: .trailing))
            .shadow(color: Theme.accent.opacity(0.5), radius: 6)
    }
}

/// ⌘1–⌘4: the tab a voice reply goes to, one key each; the rest behind "+N".
struct ChipRail: View {
    @ObservedObject var store: Store

    var body: some View {
        let tabs = store.tabsByUrgency
        let target = store.spotlightTarget
        HStack(spacing: 6) {
            ForEach(Array(tabs.prefix(4).enumerated()), id: \.element.id) { index, tab in
                Button { store.target = tab.id } label: {
                    HStack(spacing: 5) {
                        Text("⌘\(index + 1)").font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.tertiary)
                        StateDot(state: store.state(tab), size: 6)
                        Text(store.taskName(tab)).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                    }
                    .padding(.horizontal, 8).frame(height: 24)
                    .frame(maxWidth: 110)
                    .background(RoundedRectangle(cornerRadius: 7).fill(target?.id == tab.id ? Theme.rowHover : Theme.control))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(target?.id == tab.id ? Theme.text.opacity(0.35) : Theme.controlBorder, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                .help("Talk to this tab: Reply (⌃⌥V) answers it" + (tab.helpersNote.map { "\n\($0) working" } ?? ""))
            }
            if tabs.count > 4 {
                Text("+\(tabs.count - 4)").font(.system(size: 10)).foregroundStyle(Theme.secondary)
                    .padding(.horizontal, 7).frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Theme.control))
            }
            Spacer(minLength: 0)
        }
    }
}

struct TimelineRow: View {
    @ObservedObject var store: Store
    @ObservedObject var player: Player
    let item: Utterance
    let live: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if live { AgentBadge(agent: item.agent, size: 22, light: true) }
                else { Circle().fill(item.unheard ? Theme.listening : Theme.tertiary.opacity(0.6)).frame(width: 7, height: 7).padding(.top, 5) }
            }
            .frame(width: 22)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if item.unheard {
                        Text("Skipped").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.skipped.text)
                            .padding(.horizontal, 5).frame(height: 15)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Theme.skipped.fill))
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.skipped.border, lineWidth: 0.75))
                    }
                    Text(item.heading).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Text("· \(live ? "Now" : ago(item.createdAt, now: store.now))").font(.system(size: 10)).foregroundStyle(Theme.secondary)
                }
                Text([agentGroupName(item.agent), item.speaker].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 9.5)).foregroundStyle(Theme.tertiary)
                Text("“\(item.text)”").font(.system(size: 11)).foregroundStyle(Theme.text.opacity(0.9)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    if live {
                        SmallButton(symbol: player.status == .playing ? "pause.fill" : "play.fill", title: nil) { player.togglePause() }
                        SmallButton(symbol: nil, title: speedLabel(store.speed)) { cycleSpeed() }
                    } else {
                        SmallButton(symbol: "play.fill", title: "Play") { player.play(item) }
                    }
                    if Conversation.canReply(item) {
                        SmallButton(symbol: "mic", title: "Reply") { store.conversation.reply(to: item) }
                    }
                    if store.canShow(item) {
                        SmallButton(symbol: "arrow.up.right", title: nil) { store.show(item) }
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(live ? 10 : 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(live ? Theme.card : .clear))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(live ? Theme.cardBorder : .clear, lineWidth: 0.75))
    }

    private func cycleSpeed() {
        let steps = [1.0, 1.25, 1.5, 2.0]
        store.setSpeed(steps.first { $0 > store.speed + 0.001 } ?? steps[0])
    }
}

struct SmallButton: View {
    let symbol: String?
    let title: String?
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).font(.system(size: 8.5, weight: .semibold)) }
                if let title { Text(title).font(.system(size: 10).monospacedDigit()) }
            }
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 7).frame(height: 21)
            .background(RoundedRectangle(cornerRadius: 5).fill(Theme.control))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Theme.controlBorder, lineWidth: 0.75))
        }
        .buttonStyle(.plain)
    }
}
