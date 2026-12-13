import SwiftUI

/// Agents: open tabs grouped by tool, each with its own saved updates, then recently closed sessions
/// that can be resumed in a new terminal tab.
struct AgentsPage: View {
    @ObservedObject var store: Store
    @ObservedObject var player: Player

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.tabs.isEmpty {
                Text("No agent tabs open. A tab appears when its session starts or speaks.")
                    .font(.system(size: 10.5)).foregroundStyle(Theme.tertiary)
                    .padding(.vertical, 10).padding(.leading, 2)
            }
            ForEach(store.groups, id: \.0) { name, tabs in
                Text(name)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
                    .frame(height: 16)
                    .padding(.top, 4)
                    .padding(.leading, 2)
                ForEach(tabs) { tab in
                    AgentRow(store: store, tab: tab, speaking: store.isSpeaking(tab.memberIds))
                    if store.expanded.contains(tab.id) { TabUpdates(store: store, player: player, ids: tab.memberIds) }
                    Hairline()
                }
            }
            ClosedSection(store: store, player: player)
        }
        .padding(.bottom, 8)
    }
}

struct AgentRow: View {
    @ObservedObject var store: Store
    let tab: Tab
    let speaking: Bool

    var chip: (String, Theme.Chip) {
        if speaking { return ("Speaking", Theme.speaking) }
        if tab.session.quiet { return ("Muted", Theme.muted) }
        if tab.session.busy { return ("Working", Theme.working) }
        return ("Idle", Theme.idle)
    }

    var detail: String {
        let spoke = tab.session.spokeAt > 0 ? "spoke \(ago(tab.session.spokeAt, now: store.now))" : "has not spoken"
        let voice = tab.session.voice(store.engine).map { "voice \(store.label($0))" } ?? ""
        return [tab.session.path, spoke, voice].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        let muted = tab.session.quiet
        let unheard = store.unheard(tab.memberIds)
        let open = store.expanded.contains(tab.id)
        HStack(alignment: .center, spacing: 0) {
            Image(systemName: open ? "chevron.down" : "chevron.right")
                .font(.system(size: 7.5, weight: .semibold)).foregroundStyle(Theme.secondary).frame(width: 11)
            AgentBadge(agent: tab.session.agent, size: 23.5).padding(.leading, 3).opacity(muted ? 0.7 : 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(tab.session.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(muted ? Theme.secondary : Theme.text)
                Text(detail).font(.system(size: 9.5)).foregroundStyle(Theme.secondary)
            }
            .lineLimit(1)
            .padding(.leading, 9)
            Spacer(minLength: 6)
            if !unheard.isEmpty { SkippedChip(count: unheard.count) { store.playUnheard(unheard) }.padding(.trailing, 6) }
            Chip(label: chip.0, style: chip.1)
            IconButton(symbol: "arrow.up.right", help: tab.session.tty.isEmpty && tab.session.agent == "OpenCode" ? "Show this project in OpenCode" : "Show this tab in the terminal") {
                store.show(agent: tab.session.agent, tty: tab.session.tty, cwd: tab.session.cwd)
            }
                .disabled(!store.canShow(agent: tab.session.agent, tty: tab.session.tty))
                .padding(.leading, 8)
            Switch(on: !muted) { on in store.setQuiet(tab, !on) }
                .padding(.leading, 10)
                .padding(.trailing, 2)
                .help(muted ? "Muted: turn on to hear this tab's next update" : "On: turn off to stop this tab's speech")
        }
        .frame(height: 42)
        .contentShape(Rectangle())
        .onTapGesture { store.toggleExpanded(tab.id) }
        .contextMenu { TabVoiceMenu(store: store, tab: tab) }
    }
}

/// Right-click a tab: pick the voice it speaks with, or let Brain Speak hand it one.
struct TabVoiceMenu: View {
    @ObservedObject var store: Store
    let tab: Tab
    var body: some View {
        let chosen = tab.session.chosenVoice(store.engine)
        // the voices sit in a submenu, so the right-click menu stays short however many voices there are
        Menu("Voice: \(chosen.map(store.label) ?? "automatic")") {
            Button((chosen == nil ? "✓ " : "") + "Automatic") { store.setTabVoice(tab, nil) }
            Divider()
            ForEach(store.activeVoices, id: \.self) { name in
                Button((chosen == name ? "✓ " : "") + "\(store.label(name)) · \(store.describe(name))") { store.setTabVoice(tab, name) }
            }
        }
        Divider()
        if tab.session.tty.isEmpty && tab.session.agent == "OpenCode" {
            Button("Show in OpenCode") { store.show(agent: tab.session.agent, tty: "", cwd: tab.session.cwd) }
        } else {
            Button("Show in Terminal") { store.goToTab(tab.session.tty) }
        }
    }
}

/// The saved updates of one tab or closed session, newest first.
struct TabUpdates: View {
    @ObservedObject var store: Store
    @ObservedObject var player: Player
    let ids: Set<String>

    var body: some View {
        let updates = store.updates(ids)
        VStack(alignment: .leading, spacing: 0) {
            if updates.isEmpty {
                Text("No saved updates from this tab. The last 20 updates across all tabs are kept.")
                    .font(.system(size: 10)).foregroundStyle(Theme.tertiary).padding(.vertical, 6)
            }
            ForEach(updates.prefix(Store.tabUpdatesShown)) { item in UpdateRow(store: store, player: player, item: item, showSource: false) }
            if updates.count > Store.tabUpdatesShown {
                Text("\(updates.count - Store.tabUpdatesShown) older in Recent").font(.system(size: 9.5)).foregroundStyle(Theme.tertiary).padding(.leading, 34)
            }
        }
        .padding(.leading, 26)
        .padding(.bottom, 6)
    }
}

struct ClosedSection: View {
    @ObservedObject var store: Store
    @ObservedObject var player: Player

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { store.showClosed.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: store.showClosed ? "chevron.down" : "chevron.right")
                        .font(.system(size: 7.5, weight: .semibold)).frame(width: 11)
                    Text("Recently closed").font(.system(size: 11, weight: .semibold))
                    Text(store.closed.isEmpty ? "none" : "\(store.closed.count) · kept two days").font(.system(size: 10)).foregroundStyle(Theme.secondary)
                }
                .foregroundStyle(Theme.text)
                .frame(height: 32)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if store.showClosed {
                ForEach(store.closed) { session in
                    ClosedRow(store: store, session: session)
                    if store.expanded.contains(session.id) { TabUpdates(store: store, player: player, ids: [session.id]) }
                }
                if !store.closed.isEmpty {
                    TextLink(title: "Forget all closed sessions") { store.forgetClosed() }.padding(.leading, 19).padding(.vertical, 6)
                }
            }
        }
    }
}

struct ClosedRow: View {
    @ObservedObject var store: Store
    let session: Session

    var body: some View {
        let last = store.updates([session.id]).first
        let open = store.expanded.contains(session.id)
        HStack(spacing: 0) {
            Image(systemName: open ? "chevron.down" : "chevron.right")
                .font(.system(size: 7.5, weight: .semibold)).foregroundStyle(Theme.secondary).frame(width: 11)
            AgentBadge(agent: session.agent, size: 20).opacity(0.7).padding(.leading, 3)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.title).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.text)
                Text(last.map { "“\($0.text)”" } ?? (session.spokeAt > 0 ? "spoke \(ago(session.spokeAt, now: store.now))" : "never spoke"))
                    .font(.system(size: 9.5)).foregroundStyle(Theme.secondary)
            }
            .lineLimit(1)
            .padding(.leading, 9)
            Spacer(minLength: 6)
            Text(ago(session.activeAt, now: store.now)).font(.system(size: 9.5)).foregroundStyle(Theme.tertiary).padding(.trailing, 8)
            Button { store.resume(session) } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.counterclockwise").font(.system(size: 8, weight: .semibold))
                    Text("Resume").font(.system(size: 10, weight: .medium))
                }
                .foregroundStyle(Theme.text.opacity(store.canResume(session) ? 1 : 0.35))
                .padding(.horizontal, 7)
                .frame(height: 20)
                .background(RoundedRectangle(cornerRadius: 5).fill(Theme.control))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Theme.controlBorder, lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .disabled(!store.canResume(session))
            .help(store.canResume(session) ? "Open a new terminal tab that resumes this session in its folder" : "This agent's session cannot be resumed")
            .padding(.trailing, 2)
        }
        .frame(height: 38)
        .contentShape(Rectangle())
        .onTapGesture { store.toggleExpanded(session.id) }
    }
}
