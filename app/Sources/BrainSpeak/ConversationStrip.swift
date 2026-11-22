import SwiftUI

/// Under the now-playing card while a voice reply is under way: listening (with the mic level), hearing,
/// transcribing, the words about to be sent (with Cancel), then what happened.
struct ConversationStrip: View {
    @ObservedObject var conversation: Conversation

    var body: some View {
        let folder = conversation.target?.folder.nonEmpty ?? "the tab"
        HStack(spacing: 10) {
            icon
            VStack(alignment: .leading, spacing: 2) {
                Text(title(folder)).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text)
                detail
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            actions
        }
        .padding(.horizontal, 11)
        .frame(height: 46)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(tint.opacity(0.6), lineWidth: 1))
    }

    private var tint: Color {
        switch conversation.phase {
        case .failed: Theme.skippedTint
        case .sent: Theme.live
        default: Theme.listening
        }
    }

    private var icon: some View {
        let symbol = switch conversation.phase {
        case .transcribing: "text.bubble"
        case .sending, .sent: "arrow.up.message.fill"
        case .failed: "exclamationmark.bubble"
        default: "mic.fill"
        }
        return Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(tint).frame(width: 18)
    }

    private func title(_ folder: String) -> String {
        switch conversation.phase {
        case .listening: "Listening for your reply to \(folder)"
        case .hearing: "Hearing you…"
        case .transcribing: "Transcribing with OpenWhispr…"
        case .sending: "Sending to \(folder)…"
        case .sent: "Sent"
        case .failed: "Not sent"
        case .idle: ""
        }
    }

    @ViewBuilder private var detail: some View {
        switch conversation.phase {
        case .listening, .hearing:
            LevelBar(level: conversation.level).frame(width: 150, height: 5).padding(.top, 3)
        case .sending(let text):
            Text("“\(text)”").font(.system(size: 10)).foregroundStyle(Theme.secondary)
        case .sent(let message), .failed(let message, _):
            Text(message).font(.system(size: 10)).foregroundStyle(Theme.secondary).help(message)
        default:
            Text("Your words go to the tab as its next prompt").font(.system(size: 10)).foregroundStyle(Theme.secondary)
        }
    }

    @ViewBuilder private var actions: some View {
        switch conversation.phase {
        case .listening, .hearing:
            TextLink(title: "Done", color: Theme.text) { conversation.finishNow() }
            TextLink(title: "Cancel") { conversation.cancel() }
        case .transcribing, .sending:
            TextLink(title: "Cancel") { conversation.cancel() }
        case .failed(_, let openWhispr) where openWhispr:
            TextLink(title: "Open OpenWhispr", color: Theme.text) { Transcriber.openOpenWhispr() }
        default:
            EmptyView()
        }
    }
}

/// The microphone level while listening.
struct LevelBar: View {
    let level: Float
    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.hex(0x3E414C))
                Capsule().fill(Theme.listening).frame(width: geometry.size.width * CGFloat(min(1, sqrt(level * 12))))
            }
        }
        .animation(.linear(duration: 0.1), value: level)
    }
}
