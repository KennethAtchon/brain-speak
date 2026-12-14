import SwiftUI

/// What is playing (or the newest update): waveform, scrubber, text and the transport controls.
struct NowPlayingCard: View {
    @ObservedObject var store: Store
    @ObservedObject var player: Player

    var item: Utterance? { player.current ?? store.history.first }

    var subtitle: String {
        guard let item else { return "Agents speak here when they call speak" }
        var parts = [agentGroupName(item.agent), item.speaker ?? ""].filter { !$0.isEmpty }
        if let tab = store.terminalTabName(item.tty) { parts.append(tab) } else if !item.tty.isEmpty { parts.append(item.tty) }
        parts.append(player.isActive ? "started \(clock(store.now.timeIntervalSince(player.startedAt))) ago" : ago(item.createdAt, now: store.now))
        if !player.queued.isEmpty { parts.append("\(player.queued.count) more queued") }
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
                        .font(.system(size: 10))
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
                    .font(.system(size: 9.5).monospacedDigit())
                    .foregroundStyle(Theme.secondary)
            }
            .frame(height: 12)
            .padding(.top, 5)
            Text(item.map { "“\($0.text)”" } ?? " ")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.secondary)
                .lineLimit(2)
                .frame(maxWidth: 300, alignment: .leading)
                .lineSpacing(1.5)
                .frame(height: 30, alignment: .topLeading)
                .padding(.top, 5)
                .help(item?.text ?? "")
            Transport(store: store, player: player, item: item, active: active)
                .padding(.top, 10)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(Theme.cardBorder, lineWidth: 1))
    }
}

struct Transport: View {
    @ObservedObject var store: Store
    @ObservedObject var player: Player
    let item: Utterance?
    let active: Bool

    var body: some View {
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
            .help(active ? "Pause or resume (⌃⌥P)" : "Play")
            ControlButton(symbol: "gobackward.10", width: 37.5) { player.skipBack() }.disabled(!active)
            ControlButton(symbol: "stop.fill", width: 37.5, size: 10) { player.stop() }.disabled(!active).help("Stop (⌃⌥.)")
            ControlButton(symbol: "mic", width: 37.5, size: 12) { store.conversation.reply(to: item.flatMap { Conversation.canReply($0) ? $0 : nil } ?? store.replyTarget) }
                .disabled(store.replyTarget == nil)
                .help("Reply by voice to this tab (⌃⌥V)")
            Rectangle().fill(Theme.hairline).frame(width: 1, height: 25).padding(.horizontal, 1.5)
            MenuButton(items: {
                [0.8, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0].map { value in
                    MenuItem(title: speedLabel(value), checked: abs(store.speed - value) < 0.001) { store.setSpeed(value) }
                }
            }) {
                HStack(spacing: 13) {
                    Text(speedLabel(store.speed)).font(.system(size: 10.5))
                    Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .semibold))
                }
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 11)
                .frame(height: 24.5)
                .background(RoundedRectangle(cornerRadius: 7).fill(Theme.control))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.controlBorder, lineWidth: 0.75))
            }
        }
    }
}
