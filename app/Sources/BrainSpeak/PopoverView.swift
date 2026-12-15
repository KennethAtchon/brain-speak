import AppKit
import SwiftUI

// Layout follows docs/design/mock.png at 1pt = 2 mock px: popover 380pt wide, 13pt side margins.
// Below the now-playing card, two pages: Recent (updates, skipped ones pinned on top) and Agents (tabs).

let popoverWidth: CGFloat = 380
let margin: CGFloat = 13
let pageHeight: CGFloat = 330

struct PopoverView: View {
    @ObservedObject var store: Store
    @ObservedObject var player: Player

    var body: some View {
        Group {
            switch Layout(rawValue: store.layout) ?? .classic {
            case .classic: classic
            case .deck: DeckLayout(store: store, player: player)
            case .mixer: MixerLayout(store: store, player: player)
            case .spotlight: SpotlightLayout(store: store, player: player)
            }
        }
        .background(Theme.background)
        .environment(\.colorScheme, .dark)
        .id("\(store.theme)|\(store.layout)")  // a new theme or layout redraws everything
    }

    private var classic: some View {
        VStack(alignment: .leading, spacing: 0) {
            Header(store: store, player: player)
                .frame(height: 51)
            NowPlayingCard(store: store, player: player)
                .frame(height: 187.5)
            if store.conversation.phase != .idle {
                ConversationStrip(conversation: store.conversation).padding(.top, 8)
            }
            PageBar(store: store)
                .padding(.top, 12)
                .padding(.bottom, 8)
            PageScroll(fixture: store.fixture) {
                switch store.page {
                case .recent: RecentPage(store: store, player: player)
                case .agents: AgentsPage(store: store, player: player)
                }
            }
            Hairline()
            Footer(store: store)
                .frame(height: 41)
                .padding(.bottom, 7)
        }
        .padding(.horizontal, margin)
        .frame(width: popoverWidth)
    }
}

/// A scrolling page of fixed height; snapshots show its top flat, since ImageRenderer cannot draw an NSScrollView.
struct PageScroll<Content: View>: View {
    let fixture: Bool
    @ViewBuilder let content: () -> Content
    var body: some View {
        if fixture {
            content().frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                .frame(height: pageHeight, alignment: .top).clipped()
        } else {
            ScrollView(.vertical) { content().frame(maxWidth: .infinity, alignment: .leading) }.frame(height: pageHeight)
        }
    }
}

// MARK: header

struct AppIcon: View {
    var size: CGFloat = 24.5
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(LinearGradient(colors: [Theme.iconTop, Theme.iconBottom], startPoint: .top, endPoint: .bottom))
            .overlay(Image(systemName: "waveform").font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(.white))
            .frame(width: size, height: size)
    }
}

struct Header: View {
    @ObservedObject var store: Store
    @ObservedObject var player: Player

    var body: some View {
        HStack(spacing: 0) {
            AppIcon().padding(.leading, 2.5)
            Text("Brain Speak")
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(Theme.text)
                .padding(.leading, 9)
            StatusPill(player: player, conversation: store.conversation)
                .padding(.leading, 11)
            Spacer()
            Button { store.setConversation(!store.conversationOn) } label: {
                Image(systemName: store.conversationOn ? "mic.fill" : "mic.slash")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(store.conversationOn ? Theme.listening : Theme.secondary)
                    .frame(width: 22.5, height: 22.5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.control))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.controlBorder, lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .help(store.conversationOn ? "Reply by voice is on: after a Claude Code update, speak within 5 s to answer (⌃⌥V any time)"
                                       : "Reply by voice is off (⌃⌥V still replies to the newest update)")
            .padding(.trailing, 6)
            MenuButton(items: { settingsMenu(store: store, player: player) }) {
                Image(systemName: "gearshape")
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundStyle(Theme.text)
                    .frame(width: 22.5, height: 22.5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.control))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.controlBorder, lineWidth: 0.75))
            }
            .help("Settings and shortcuts")
            .padding(.trailing, 2.5)
        }
    }
}

@MainActor
func settingsMenu(store: Store, player: Player) -> [MenuItem] {
    [
        MenuItem(title: "Voice engine", header: true) {},
        MenuItem(title: "Kokoro", detail: "fast and light", checked: store.engine == "kokoro") { store.setEngine("kokoro") },
        MenuItem(title: "Qwen", detail: store.installed["qwen"] == true ? "expressive, streams" : "run brain-speak setup --qwen",
                 checked: store.engine == "qwen") { store.setEngine("qwen") },
        MenuItem(title: "Look", header: true) {},
        MenuItem(title: "Layout", detail: (Layout(rawValue: store.layout) ?? .classic).name) {
            Dropdown.shared.reopen(layoutMenu(store: store))
        },
        MenuItem(title: "Theme", detail: Theme.all.first { $0.id == store.theme }?.name ?? "Brain Speak") {
            Dropdown.shared.reopen(themeMenu(store: store))
        },
        MenuItem(title: "Speech", header: true) {},
        MenuItem(title: "Reply by voice after updates", detail: "OpenWhispr", checked: store.conversationOn) { store.setConversation(!store.conversationOn) },
        MenuItem(title: "A different voice for each tab", checked: store.voicePerTab) { store.setVoicePerTab(!store.voicePerTab) },
        MenuItem(title: "Say the project name first", checked: store.announce) { store.setAnnounce(!store.announce) },
        MenuItem(title: "Hold speech while the mic is on", checked: store.holdForMic) { store.setHoldForMic(!store.holdForMic) },
        MenuItem(title: "Shortcuts, anywhere", header: true) {},
        MenuItem(title: player.paused ? "Resume speech" : "Pause speech", shortcut: "p") { player.togglePause() },
        MenuItem(title: "Stop", shortcut: ".") { player.stop() },
        MenuItem(title: "Replay the latest", shortcut: "r") { store.replayLatest() },
        MenuItem(title: "Play skipped updates", shortcut: "s") { store.playUnheard() },
        MenuItem(title: "Reply by voice", shortcut: "v") { store.replyByVoice() },
        MenuItem(title: "Open data folder", separatorBefore: true) { store.openDataFolder() },
        MenuItem(title: "Forget closed sessions") { store.forgetClosed() },
        MenuItem(title: "Quit Brain Speak", detail: "speech off") { NSApp.terminate(nil) },
    ]
}

struct StatusPill: View {
    @ObservedObject var player: Player
    @ObservedObject var conversation: Conversation
    var body: some View {
        let (label, dot): (String, Color) = if conversation.busy {
            ("Listening", Theme.listening)
        } else if player.status == .playing {
            ("Speaking", Theme.live)
        } else if player.paused {
            ("Paused · new updates are saved", Theme.working.text)
        } else if player.holding {
            ("Mic in use · holding", Theme.skippedTint)
        } else {
            ("Ready", Theme.tertiary)
        }
        HStack(spacing: 6) {
            Circle().fill(dot).frame(width: 6, height: 6)
            Text(label).font(.system(size: 9.5)).foregroundStyle(Theme.text).lineLimit(1)
        }
        .padding(.horizontal, 7.5)
        .frame(height: 20)
        .background(RoundedRectangle(cornerRadius: 6.5).fill(Theme.control))
        .overlay(RoundedRectangle(cornerRadius: 6.5).stroke(Theme.controlBorder, lineWidth: 0.75))
    }
}

// MARK: pages

struct PageBar: View {
    @ObservedObject var store: Store
    var body: some View {
        HStack(spacing: 3) {
            PageButton(title: "Recent", count: store.unheard.count, detail: "", selected: store.page == .recent) { store.page = .recent }
            PageButton(title: "Agents", count: store.tabs.reduce(0) { $0 + store.unheard($1.memberIds).count },
                       detail: "\(store.tabs.count) open", selected: store.page == .agents) { store.page = .agents }
        }
        .padding(2.5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.control))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.controlBorder, lineWidth: 0.75))
    }
}

struct PageButton: View {
    let title: String
    let count: Int  // unheard skipped updates on this page
    let detail: String
    let selected: Bool
    let select: () -> Void
    var body: some View {
        Button(action: select) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(selected ? Theme.text : Theme.secondary)
                if !detail.isEmpty { Text(detail).font(.system(size: 10)).foregroundStyle(Theme.secondary) }
                if count > 0 {
                    Text("\(count) skipped")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Theme.skipped.text)
                        .padding(.horizontal, 6)
                        .frame(height: 16)
                        .background(Capsule().fill(Theme.skipped.fill))
                        .overlay(Capsule().stroke(Theme.skipped.border, lineWidth: 0.75))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(selected ? Theme.card : .clear))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(selected ? Theme.controlBorder : .clear, lineWidth: 0.75))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: footer

struct Footer: View {
    @ObservedObject var store: Store
    var body: some View {
        HStack(spacing: 0) {
            MenuButton(items: { voiceMenu(store: store) }) {
                HStack(spacing: 0) {
                    Text("Voice: \(store.label(store.activeVoice)) (\(store.engineName))").font(.system(size: 10))
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .semibold))
                }
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 10)
                .frame(width: 146, height: 22.5)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.control))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.controlBorder, lineWidth: 0.75))
            }
            Spacer()
            Button { store.muteAll() } label: {
                Text(store.allMuted ? "Unmute all" : "Mute all")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.text)
                    .frame(width: 70, height: 22.5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.control))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.controlBorder, lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            Button("Quit") { NSApp.terminate(nil) }
                .help("Quit and turn speech off until Brain Speak is opened again")
                .buttonStyle(.plain)
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.secondary)
                .padding(.leading, 18)
                .padding(.trailing, 3.5)
        }
    }
}

/// Brain Speak's own look, then OpenCode's themes (scripts/import-opencode-themes.py), each with its colours.
@MainActor
func themeMenu(store: Store) -> [MenuItem] {
    [MenuItem(title: "Themes, from OpenCode", header: true) {}]
        + Theme.all.map { theme in
            MenuItem(title: theme.name, detail: theme.id == "brainspeak" ? "default" : "", checked: theme.id == store.theme,
                     swatches: theme.palette.swatches) { store.setTheme(theme.id) }
        }
}

@MainActor
func voiceMenu(store: Store) -> [MenuItem] {
    if store.engine == "qwen" {
        let names = store.qwenVoices.isEmpty ? [store.qwenVoice] : store.qwenVoices
        return [MenuItem(title: "Qwen voices", header: true) {}]
            + names.map { name in MenuItem(title: store.label(name), detail: store.describe(name), checked: name == store.qwenVoice) { store.setVoice(name) } }
    }
    let names = store.voices.isEmpty ? [store.voice] : store.voices
    var items: [MenuItem] = []
    var accent = ""
    for name in names {
        if voiceAccent(name) != accent {
            accent = voiceAccent(name)
            items.append(MenuItem(title: accent, header: true) {})
        }
        let gender = name.dropFirst().prefix(1) == "f" ? "female" : "male"
        items.append(MenuItem(title: voiceLabel(name), detail: gender, checked: name == store.voice) { store.setVoice(name) })
    }
    return items
}
