import SwiftUI

/// Recent: unheard skipped updates pinned on top, then the newest five, then all twenty on request.
struct RecentPage: View {
    @ObservedObject var store: Store
    @ObservedObject var player: Player

    var body: some View {
        let unheard = store.unheard
        let rest = store.heardHistory
        let shown = store.showAllRecent ? rest : Array(rest.prefix(Store.recentShown))
        VStack(alignment: .leading, spacing: 0) {
            if !unheard.isEmpty {
                SkippedBanner(count: unheard.count, play: { store.playUnheard() }, markHeard: { store.markHeard(unheard) })
                    .padding(.bottom, 4)
                ForEach(unheard) { item in UpdateRow(store: store, player: player, item: item) }
                    .padding(.leading, 4)
                Spacer().frame(height: 10)
            }
            SectionLabel(title: "Latest", detail: store.history.isEmpty ? "" : "\(store.history.count) saved")
                .padding(.leading, 2)
                .padding(.bottom, 2)
            if store.history.isEmpty {
                Text("Every update an agent speaks is saved here for replay, the last 20 of them. Updates that arrive while another is playing are kept as skipped.")
                    .font(.system(size: 10.5)).foregroundStyle(Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2).padding(.vertical, 6)
            } else if rest.isEmpty {
                Text("Nothing heard yet.").font(.system(size: 10.5)).foregroundStyle(Theme.tertiary).padding(.leading, 2).padding(.vertical, 6)
            }
            ForEach(shown) { item in UpdateRow(store: store, player: player, item: item) }
            if rest.count > Store.recentShown {
                TextLink(title: store.showAllRecent ? "Show the newest \(Store.recentShown)" : "Show all \(rest.count)") { store.showAllRecent.toggle() }
                    .padding(.leading, 34).padding(.top, 6)
            }
        }
        .padding(.bottom, 8)
    }
}

/// "3 skipped, not heard yet": play them all oldest first, or mark them heard.
struct SkippedBanner: View {
    let count: Int
    let play: () -> Void
    let markHeard: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "text.bubble.fill").font(.system(size: 13)).foregroundStyle(Theme.skippedTint)
            VStack(alignment: .leading, spacing: 1.5) {
                Text("\(count) not heard yet")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text)
                Text("Saved while another spoke").font(.system(size: 10)).foregroundStyle(Theme.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            TextLink(title: "Mark heard", action: markHeard)
            Button(action: play) {
                HStack(spacing: 5) {
                    Image(systemName: "play.fill").font(.system(size: 8, weight: .bold))
                    Text("Play all").font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(Theme.hex(0x2A1A16))
                .padding(.horizontal, 9)
                .frame(height: 23)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.skippedTint))
            }
            .buttonStyle(.plain)
            .help("Play the skipped updates oldest first (⌃⌥S)")
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.skipped.fill))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Theme.skipped.border, lineWidth: 0.75))
    }
}

/// One saved update: replay button, text, where it came from, and a skipped tag when it did not play.
struct UpdateRow: View {
    @ObservedObject var store: Store
    @ObservedObject var player: Player
    let item: Utterance
    var showSource = true
    @State private var hovered = false

    var body: some View {
        let playing = player.current?.id == item.id && player.isActive
        HStack(spacing: 0) {
            Button { player.play(item) } label: {
                Image(systemName: playing ? "waveform" : (item.fromUser ? "person.fill" : "play.fill"))
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(item.unheard ? Theme.hex(0x2A1A16) : Theme.text)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(item.unheard ? Theme.skippedTint : (hovered ? Theme.hex(0x5C5F6B) : Theme.hex(0x3E414C))))
            }
            .buttonStyle(.plain)
            .padding(.leading, 3)
            VStack(alignment: .leading, spacing: 2.5) {
                Text(item.fromUser ? "You: “\(item.text)”" : "“\(item.text)”")
                    .font(.system(size: 10.5, weight: item.unheard ? .semibold : .regular))
                    .foregroundStyle(item.fromUser ? Theme.listening : Theme.text)
                HStack(spacing: 6) {
                    if item.kind == "approval" {
                        Text("Needs approval").font(.system(size: 9.5, weight: .medium)).foregroundStyle(Theme.working.text)
                    }
                    if item.skipped != nil {
                        Text(item.unheard ? item.skipLabel : "Skipped · heard later")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(item.unheard ? Theme.skippedTint : Theme.tertiary)
                    }
                    if showSource && !item.source.isEmpty {
                        Text(item.fromUser ? "to \(item.folder)" : item.source).font(.system(size: 9.5)).foregroundStyle(Theme.secondary)
                    }
                }
            }
            .lineLimit(1)
            .padding(.leading, 9)
            Spacer(minLength: 8)
            Text(clock(item.duration)).font(.system(size: 9.5).monospacedDigit()).foregroundStyle(Theme.secondary)
            Text(ago(item.createdAt, now: store.now)).font(.system(size: 9.5)).foregroundStyle(Theme.secondary)
                .frame(width: 48, alignment: .trailing)
                .padding(.trailing, 2)
        }
        .frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovered ? Theme.rowHover : .clear).padding(.horizontal, -4))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture { player.play(item) }
        .help(item.skipped == nil ? item.text : "\(item.skipReason).\n\n\(item.text)")
        .contextMenu {
            Button("Play") { player.play(item) }
            Button("Copy Text") { store.copyText(item) }
            Button("Show Audio in Finder") { store.showInFinder(item) }
            if item.unheard { Button("Mark as Heard") { store.markHeard([item]) } }
            if Conversation.canReply(item) { Button("Reply by Voice") { store.conversation.reply(to: item) } }
            if let tab = store.openTab(item), tab.session.host != nil { Button(store.showLabel(tab.session, menu: true)) { store.show(tab.session) } }
            else if !item.tty.isEmpty { Button("Show Tab in Terminal") { store.goToTab(item.tty) } }
            else if item.agent == "OpenCode", OpenCodeApp.installed { Button("Show in OpenCode") { store.show(agent: item.agent, tty: "", cwd: item.cwd) } }
        }
    }
}
