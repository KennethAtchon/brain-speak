import AppKit
import SwiftUI

// Layout follows docs/design/mock.png at 1pt = 2 mock px: popover 380pt wide, 13pt side margins.

let popoverWidth: CGFloat = 380
let margin: CGFloat = 13

struct PopoverView: View {
    @ObservedObject var store: Store
    @ObservedObject var player: Player

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Header(store: store, player: player)
                .frame(height: 51)
            NowPlayingCard(store: store, player: player)
                .frame(height: 187.5)
            RecentSection(store: store, player: player)
                .padding(.top, 14)
            Hairline().padding(.top, 7)
            AgentsSection(store: store, player: player)
            Hairline()
            ClosedSessions(store: store)
            Hairline()
            Footer(store: store)
                .frame(height: 41)
                .padding(.bottom, 7)
        }
        .padding(.horizontal, margin)
        .frame(width: popoverWidth)
        .background(Theme.background)
        .environment(\.colorScheme, .dark)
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
            StatusPill(status: player.status)
                .padding(.leading, 11)
            Spacer()
            MenuButton(items: {
                [
                    MenuItem(title: "Open Data Folder") { store.openDataFolder() },
                    MenuItem(title: "Forget Closed Sessions") { store.forgetClosed() },
                    MenuItem(title: "Quit Brain Speak") { NSApp.terminate(nil) },
                ]
            }) {
                Image(systemName: "gearshape")
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(Theme.text)
                    .frame(width: 22.5, height: 22.5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.control))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.controlBorder, lineWidth: 0.75))
            }
            .padding(.trailing, 2.5)
        }
    }
}

struct StatusPill: View {
    let status: Player.Status
    var body: some View {
        let (label, dot): (String, Color) = switch status {
        case .playing: ("Speaking", Theme.live)
        case .paused: ("Paused", Theme.working.text)
        default: ("Ready", Theme.tertiary)
        }
        HStack(spacing: 6) {
            Circle().fill(dot).frame(width: 6, height: 6)
            Text(label).font(.system(size: 9)).foregroundStyle(Theme.text)
        }
        .padding(.horizontal, 7.5)
        .frame(height: 20)
        .background(RoundedRectangle(cornerRadius: 6.5).fill(Theme.control))
        .overlay(RoundedRectangle(cornerRadius: 6.5).stroke(Theme.controlBorder, lineWidth: 0.75))
    }
}

// MARK: now playing

struct AgentBadge: View {
    let agent: String
    var size: CGFloat = 33
    var light = false  // the now-playing card uses a light tile, list rows a dark one
    var body: some View {
        let (symbol, tint, fill): (String, Color, Color) = switch agent {
        case "Claude": ("asterisk", Theme.hex(0xE3693E), light ? Theme.hex(0xF6E7E1) : Theme.hex(0x3B3E48))
        case "Codex": ("circle.hexagongrid", Theme.text, Theme.hex(0x3B3E48))
        case "OpenCode": ("chevron.left.forwardslash.chevron.right", Theme.text, Theme.hex(0x3B3E48))
        default: ("terminal", Theme.text, Theme.hex(0x3B3E48))
        }
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(fill)
            .overlay(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).stroke(Color.white.opacity(light ? 0 : 0.1), lineWidth: 0.75))
            .overlay(Image(systemName: symbol).font(.system(size: size * (agent == "Claude" ? 0.56 : 0.46), weight: agent == "Claude" ? .bold : .regular)).foregroundStyle(tint))
            .frame(width: size, height: size)
    }
}

func clock(_ seconds: Double) -> String {
    let total = max(0, Int(seconds.rounded()))
    return "\(total / 60):" + String(format: "%02d", total % 60)
}

func ago(_ time: Double, now: Date) -> String {
    let seconds = Int(now.timeIntervalSince1970 - time)
    if seconds < 60 { return "just now" }
    if seconds < 3600 { return "\(seconds / 60)m ago" }
    if seconds < 86400 { return "\(seconds / 3600)h ago" }
    return "\(seconds / 86400)d ago"
}

struct NowPlayingCard: View {
    @ObservedObject var store: Store
    @ObservedObject var player: Player

    var item: Utterance? { player.current ?? store.recent.first }

    var subtitle: String {
        guard let item else { return "Agents speak here when they call speak" }
        var parts = [agentGroupName(item.agent)].filter { !$0.isEmpty }
        if let tab = store.terminalTabName(item.tty) { parts.append(tab) } else if !item.tty.isEmpty { parts.append(item.tty) }
        parts.append(player.isActive ? "started \(clock(store.now.timeIntervalSince(player.startedAt))) ago" : ago(item.createdAt, now: store.now))
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let active = player.isActive && player.current != nil
        let duration = active ? player.duration : (item?.duration ?? 0)
        let position = active ? player.position : 0
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                AgentBadge(agent: item?.agent ?? "", light: true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item?.heading ?? "Nothing spoken yet")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text(subtitle)
                        .font(.system(size: 9.5))
                        .foregroundStyle(Theme.secondary)
                }
                .lineLimit(1)
                .padding(.leading, 13)
                .padding(.top, 0.5)
                Spacer(minLength: 0)
            }
            .padding(.top, 12)
            WaveformView(bars: active ? player.bars : (item.map { Waveform.bars($0.wav, count: 64) } ?? []), progress: duration > 0 ? position / duration : 0)
                .frame(height: 30)
                .padding(.top, 7)
                .padding(.horizontal, 1.5)
            HStack(spacing: 11) {
                Scrubber(progress: duration > 0 ? position / duration : 0) { fraction in
                    if active { player.seek(to: fraction * duration) }
                }
                Text("\(clock(position)) / \(clock(duration))")
                    .font(.system(size: 9).monospacedDigit())
                    .foregroundStyle(Theme.secondary)
            }
            .frame(height: 12)
            .padding(.top, 5)
            Text(item.map { "“\($0.text)”" } ?? " ")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.secondary)
                .lineLimit(2)
                .frame(maxWidth: 282, alignment: .leading)
                .lineSpacing(1.5)
                .frame(height: 30, alignment: .topLeading)
                .padding(.top, 5)
            HStack(spacing: 10) {
                Button {
                    if active { player.togglePause() } else if let item { player.play(item) }
                } label: {
                    Image(systemName: player.status == .playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Theme.hex(0x1D2030))
                        .frame(width: 33, height: 33)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.hex(0xE8EBF5)))
                }
                .buttonStyle(.plain)
                .disabled(item == nil)
                ControlButton(symbol: "gobackward.10", width: 37.5) { player.skipBack() }.disabled(!active)
                ControlButton(symbol: "stop.fill", width: 37.5, size: 10) { player.stop() }.disabled(!active)
                Rectangle().fill(Theme.hairline).frame(width: 1, height: 25).padding(.horizontal, 1.5)
                MenuButton(items: {
                    [0.8, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0].map { value in
                        MenuItem(title: speedLabel(value), checked: abs(store.speed - value) < 0.001) { store.setSpeed(value) }
                    }
                }) {
                    HStack(spacing: 13) {
                        Text(speedLabel(store.speed)).font(.system(size: 10))
                        Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .semibold))
                    }
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 11)
                    .frame(height: 24.5)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Theme.control))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.controlBorder, lineWidth: 0.75))
                }
            }
            .padding(.top, 10)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(Theme.cardBorder, lineWidth: 1))
    }
}

func speedLabel(_ value: Double) -> String {
    let text = String(format: "%.2f", value).replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
    return (text.hasSuffix(".") ? text + "0" : text) + "×"
}

struct ControlButton: View {
    let symbol: String
    var width: CGFloat = 37.5
    var size: CGFloat = 13
    let action: () -> Void
    @Environment(\.isEnabled) var enabled
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(Theme.text.opacity(enabled ? 1 : 0.4))
                .frame(width: width, height: 29)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.control))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.controlBorder, lineWidth: 0.75))
        }
        .buttonStyle(.plain)
    }
}

struct WaveformView: View {
    let bars: [Float]
    let progress: Double
    var body: some View {
        Canvas { context, size in
            let shown = bars.isEmpty ? Array(repeating: Float(0.12), count: 64) : bars
            let pitch = size.width / CGFloat(shown.count)
            let width = max(1.5, pitch * 0.5)
            for (index, level) in shown.enumerated() {
                let height = max(3, CGFloat(level) * size.height)
                let rect = CGRect(x: CGFloat(index) * pitch + (pitch - width) / 2, y: (size.height - height) / 2, width: width, height: height)
                let played = (Double(index) + 0.5) / Double(shown.count) <= progress
                context.fill(Path(roundedRect: rect, cornerRadius: width / 2), with: .color(played ? Theme.text : Theme.waveUnplayed))
            }
        }
    }
}

struct Scrubber: View {
    let progress: Double
    let seek: (Double) -> Void
    var body: some View {
        GeometryReader { geometry in
            let x = geometry.size.width * CGFloat(min(max(progress, 0), 1))
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.hex(0x5A5D6A)).frame(height: 3)
                Capsule().fill(Theme.hex(0xD9DCE6)).frame(width: max(3, x), height: 3)
                Circle().fill(Theme.hex(0xF4F5F9)).frame(width: 9.5, height: 9.5).offset(x: x - 4.75)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in seek(Double(value.location.x / geometry.size.width)) })
        }
    }
}

// MARK: recent

struct RecentSection: View {
    @ObservedObject var store: Store
    @ObservedObject var player: Player
    @State var hovered: String?

    init(store: Store, player: Player) {
        self.store = store
        self.player = player
        _hovered = State(initialValue: store.fixture ? store.recent.first?.id : nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Recent").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.text)
                Text("Saved last 3").font(.system(size: 9)).foregroundStyle(Theme.secondary)
            }
            .padding(.leading, 2)
            .frame(height: 16)
            .padding(.bottom, 7)
            if store.recent.isEmpty {
                Text("The last three updates stay here for replay.")
                    .font(.system(size: 9.5)).foregroundStyle(Theme.tertiary)
                    .frame(height: 31).padding(.leading, 2)
            }
            ForEach(Array(store.recent.enumerated()), id: \.element.id) { index, item in
                RecentRow(item: item, now: store.now, playing: player.current?.id == item.id && player.isActive, hovered: hovered == item.id) {
                    player.play(item)
                }
                .onHover { inside in hovered = inside ? item.id : (hovered == item.id ? nil : hovered) }
                if index < store.recent.count - 1 && hovered != item.id && hovered != store.recent[index + 1].id { Hairline() } else if index < store.recent.count - 1 { Color.clear.frame(height: 1) }
            }
        }
    }
}

struct RecentRow: View {
    let item: Utterance
    let now: Date
    let playing: Bool
    let hovered: Bool
    let replay: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: replay) {
                Image(systemName: playing ? "waveform" : "play.fill")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .frame(width: 21, height: 21)
                    .background(Circle().fill(hovered ? Theme.hex(0x5C5F6B) : Theme.hex(0x3E414C)))
            }
            .buttonStyle(.plain)
            .padding(.leading, 3)
            VStack(alignment: .leading, spacing: 2) {
                Text("“\(item.text)”").font(.system(size: 9)).foregroundStyle(Theme.text)
                Text(item.source).font(.system(size: 8.5)).foregroundStyle(Theme.secondary)
            }
            .lineLimit(1)
            .padding(.leading, 9.5)
            Spacer(minLength: 8)
            Text(clock(item.duration)).font(.system(size: 8.5).monospacedDigit()).foregroundStyle(Theme.secondary)
            Text(ago(item.createdAt, now: now)).font(.system(size: 8.5)).foregroundStyle(Theme.secondary)
                .frame(width: 44, alignment: .trailing)
                .padding(.trailing, 2)
        }
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovered ? Theme.rowHover : .clear).padding(.horizontal, -4))
        .contentShape(Rectangle())
        .onTapGesture(perform: replay)
    }
}

// MARK: agents

struct AgentsSection: View {
    @ObservedObject var store: Store
    @ObservedObject var player: Player

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text("Agents").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.text)
                Text("  ·  \(store.openCount) open").font(.system(size: 9.5)).foregroundStyle(Theme.secondary)
            }
            .frame(height: 22)
            .padding(.top, 3)
            if store.tabs.isEmpty {
                Text("No agent tabs open. A tab appears when its session starts or speaks.")
                    .font(.system(size: 9.5)).foregroundStyle(Theme.tertiary)
                    .padding(.vertical, 10)
            }
            ForEach(Array(store.groups.enumerated()), id: \.element.0) { groupIndex, group in
                if groupIndex > 0 { Hairline() }
                Text(group.0)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
                    .frame(height: 14)
                    .padding(.top, 3)
                ForEach(Array(group.1.enumerated()), id: \.element.id) { index, tab in
                    if index > 0 { Hairline() }
                    AgentRow(store: store, tab: tab, speaking: store.isSpeaking(tab))
                }
            }
        }
        .padding(.bottom, 3)
    }
}

struct AgentRow: View {
    @ObservedObject var store: Store
    let tab: Tab
    let speaking: Bool

    var chip: (String, Theme.Chip) {
        if speaking { return ("Speaking", Theme.speaking) }
        if tab.session.busy { return ("Working", Theme.working) }
        return (tab.session.spokeAt > 0 ? "Idle · spoke \(ago(tab.session.spokeAt, now: store.now))" : "Idle", Theme.idle)
    }

    var body: some View {
        let muted = tab.session.quiet
        HStack(alignment: .center, spacing: 0) {
            AgentBadge(agent: tab.session.agent, size: 23.5).padding(.leading, 2)
                .opacity(muted ? 0.75 : 1)
            VStack(alignment: .leading, spacing: 1.5) {
                Text(tab.session.title).font(.system(size: 10, weight: .semibold)).foregroundStyle(muted ? Theme.secondary : Theme.text)
                Text(tab.session.path).font(.system(size: 8.5)).foregroundStyle(Theme.secondary)
                if tab.skippedCount > 0 {
                    Button { store.speakSkipped(tab) } label: {
                        HStack(spacing: 4) {
                            Text("\(tab.skippedCount) skipped while busy").font(.system(size: 8))
                            Image(systemName: "chevron.right").font(.system(size: 5.5, weight: .bold))
                        }
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, 6)
                        .frame(height: 14)
                        .background(RoundedRectangle(cornerRadius: 5).stroke(Theme.hex(0x8D909B), lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .help("Speak the newest update this tab dropped while another was playing")
                    .padding(.top, 3)
                }
            }
            .lineLimit(1)
            .padding(.leading, 9.5)
            .frame(width: 140, alignment: .leading)
            Chip(label: chip.0, style: chip.1)
                .padding(.leading, 19)
            Spacer(minLength: 6)
            Button { store.goToTab(tab.session.tty) } label: {
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .frame(width: 17.5, height: 17.5)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Theme.control))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.hex(0x9A9DA8), lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .help("Show this tab in the terminal")
            .disabled(tab.session.tty.isEmpty)
            Switch(on: !muted) { on in store.setQuiet(tab, !on) }
                .padding(.leading, 18.5)
                .padding(.trailing, 2)
                .help(muted ? "Muted: turn on to hear this tab's next update" : "On: turn off to stop this tab's speech")
        }
        .frame(minHeight: 34.5)
        .padding(.bottom, tab.skippedCount > 0 ? 3 : 0)
    }
}

struct Chip: View {
    let label: String
    let style: Theme.Chip
    var body: some View {
        Text(label)
            .font(.system(size: 8.5))
            .foregroundStyle(style.text)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .frame(height: 15.5)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(style.fill))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(style.border, lineWidth: 0.75))
    }
}

struct Switch: View {
    let on: Bool
    let toggle: (Bool) -> Void
    var body: some View {
        ZStack(alignment: on ? .trailing : .leading) {
            Capsule().fill(on ? Theme.accent : Theme.hex(0x4A4D58))
                .overlay(Capsule().stroke(Color.white.opacity(on ? 0 : 0.12), lineWidth: 0.75))
            Circle().fill(on ? Color.white : Theme.hex(0xD6D8DE)).frame(width: 12.5, height: 12.5).padding(1.5)
                .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
        }
        .frame(width: 26.5, height: 15.5)
        .contentShape(Rectangle())
        .onTapGesture { toggle(!on) }
        .animation(.easeOut(duration: 0.15), value: on)
    }
}

// MARK: closed sessions and footer

struct ClosedSessions: View {
    @ObservedObject var store: Store
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { store.showClosed.toggle() } label: {
                HStack(spacing: 11) {
                    Image(systemName: store.showClosed ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .frame(width: 10)
                    Text("Closed sessions (\(store.closed.count))").font(.system(size: 10))
                }
                .foregroundStyle(Theme.text)
                .frame(height: 29)
                .padding(.leading, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if store.showClosed {
                ForEach(store.closed.prefix(12)) { session in
                    HStack(spacing: 9) {
                        AgentBadge(agent: session.agent, size: 18).opacity(0.7)
                        Text(session.title).font(.system(size: 9.5)).foregroundStyle(Theme.secondary).lineLimit(1)
                        Spacer()
                        Text(session.spokeAt > 0 ? "spoke \(ago(session.spokeAt, now: store.now))" : "never spoke")
                            .font(.system(size: 8.5)).foregroundStyle(Theme.tertiary)
                    }
                    .frame(height: 24)
                    .padding(.leading, 5)
                }
                if !store.closed.isEmpty {
                    Button("Forget all closed sessions") { store.forgetClosed() }
                        .buttonStyle(.plain)
                        .font(.system(size: 9))
                        .foregroundStyle(Theme.secondary)
                        .padding(.leading, 5)
                        .padding(.vertical, 6)
                }
            }
        }
    }
}

func voiceLabel(_ name: String) -> String {
    let parts = name.split(separator: "_", maxSplits: 1)
    guard parts.count == 2 else { return name }
    return parts[1].prefix(1).uppercased() + parts[1].dropFirst()
}

func voiceAccent(_ name: String) -> String {
    switch name.prefix(1) {
    case "a": "American English"
    case "b": "British English"
    case "e": "Spanish"
    case "f": "French"
    case "h": "Hindi"
    case "i": "Italian"
    case "j": "Japanese"
    case "p": "Portuguese"
    case "z": "Chinese"
    default: "Other"
    }
}

struct Footer: View {
    @ObservedObject var store: Store
    var body: some View {
        HStack(spacing: 0) {
            MenuButton(items: {
                let names = store.voices.isEmpty ? [store.voice] : store.voices
                var items: [MenuItem] = []
                var accent = ""
                for name in names {
                    if voiceAccent(name) != accent {
                        accent = voiceAccent(name)
                        items.append(MenuItem(title: accent, header: true) {})
                    }
                    let gender = name.dropFirst().prefix(1) == "f" ? "female" : "male"
                    items.append(MenuItem(title: "\(voiceLabel(name)) · \(gender)", checked: name == store.voice) { store.setVoice(name) })
                }
                return items
            }) {
                HStack(spacing: 0) {
                    Text("Voice: \(voiceLabel(store.voice)) (Kokoro)").font(.system(size: 9.5))
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .semibold))
                }
                .foregroundStyle(Theme.text)
                .padding(.leading, 10)
                .padding(.trailing, 10)
                .frame(width: 138, height: 21.5)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.control))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.controlBorder, lineWidth: 0.75))
            }
            Spacer()
            Button { store.muteAll() } label: {
                Text(store.allMuted ? "Unmute all" : "Mute all")
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.text)
                    .frame(width: 65.5, height: 21.5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.control))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.controlBorder, lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            Button("Quit") { NSApp.terminate(nil) }
                .buttonStyle(.plain)
                .font(.system(size: 10))
                .foregroundStyle(Theme.secondary)
                .padding(.leading, 20.5)
                .padding(.trailing, 3.5)
        }
    }
}

struct Hairline: View {
    var body: some View { Rectangle().fill(Theme.hairline).frame(height: 1) }
}

// MARK: menus

struct MenuItem {
    let title: String
    var checked = false
    var header = false
    let action: () -> Void
}

/// A custom-drawn label that opens a native NSMenu on click (custom so it renders in snapshots too).
struct MenuButton<Label: View>: View {
    let items: () -> [MenuItem]
    @ViewBuilder let label: () -> Label
    var body: some View {
        Button(action: { MenuTarget.shared.show(items()) }, label: label)
            .buttonStyle(.plain)
    }
}

final class MenuTarget: NSObject {
    static let shared = MenuTarget()
    private var actions: [() -> Void] = []

    func show(_ items: [MenuItem]) {
        let menu = NSMenu()
        actions = items.map(\.action)
        for (index, item) in items.enumerated() {
            if item.header {
                if index > 0 { menu.addItem(.separator()) }
                menu.addItem(NSMenuItem.sectionHeader(title: item.title))
                continue
            }
            let entry = NSMenuItem(title: item.title, action: #selector(run(_:)), keyEquivalent: "")
            entry.target = self
            entry.tag = index
            entry.state = item.checked ? .on : .off
            menu.addItem(entry)
        }
        menu.appearance = NSAppearance(named: .darkAqua)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    @objc func run(_ sender: NSMenuItem) { actions[sender.tag]() }
}
