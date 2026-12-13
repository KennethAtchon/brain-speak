import AppKit
import SwiftUI

// Small building blocks shared by the popover's sections.

struct AgentBadge: View {
    let agent: String
    var size: CGFloat = 33
    var light = false  // the now-playing card uses a light tile, list rows a dark one
    var body: some View {
        let (symbol, tint, fill): (String, Color, Color) = switch agent {
        case "Claude": ("asterisk", Theme.hex(0xE3693E), light ? Theme.hex(0xF6E7E1) : Theme.hex(0x3B3E48))
        case "Codex": ("circle.hexagongrid", Theme.text, Theme.hex(0x3B3E48))
        case "OpenCode": ("chevron.left.forwardslash.chevron.right", Theme.text, Theme.hex(0x3B3E48))
        case "Gemini": ("sparkle", light ? Theme.hex(0x3D6FD9) : Theme.hex(0x7BA7F7), light ? Theme.hex(0xE4ECFC) : Theme.hex(0x3B3E48))
        default: ("terminal", Theme.text, Theme.hex(0x3B3E48))
        }
        if agent == "OpenCode", let icon = OpenCodeApp.icon {
            // OpenCode's own icon, from the installed app (nothing of theirs is bundled here)
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: size * 1.12, height: size * 1.12).frame(width: size, height: size)
        } else {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(fill)
                .overlay(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).stroke(Color.white.opacity(light ? 0 : 0.1), lineWidth: 0.75))
                .overlay(Image(systemName: symbol).font(.system(size: size * (agent == "Claude" ? 0.56 : 0.46), weight: agent == "Claude" ? .bold : .regular)).foregroundStyle(tint))
                .frame(width: size, height: size)
        }
    }
}

struct Chip: View {
    let label: String
    let style: Theme.Chip
    var body: some View {
        Text(label)
            .font(.system(size: 9.5))
            .foregroundStyle(style.text)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .frame(height: 17)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(style.fill))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(style.border, lineWidth: 0.75))
    }
}

/// "3 skipped ▶": the unheard skipped updates of one tab, played oldest first on a click.
struct SkippedChip: View {
    let count: Int
    let play: () -> Void
    var body: some View {
        Button(action: play) {
            HStack(spacing: 4) {
                Image(systemName: "play.fill").font(.system(size: 6.5, weight: .bold))
                Text("\(count) skipped").font(.system(size: 9.5, weight: .medium))
            }
            .foregroundStyle(Theme.skipped.text)
            .padding(.horizontal, 7)
            .frame(height: 17)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.skipped.fill))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Theme.skipped.border, lineWidth: 0.75))
        }
        .buttonStyle(.plain)
        .help("Play what this tab said while another update was playing")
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

/// A small square icon button (jump to tab, resume, expand).
struct IconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @Environment(\.isEnabled) var enabled
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(Theme.text.opacity(enabled ? 1 : 0.35))
                .frame(width: 19, height: 19)
                .background(RoundedRectangle(cornerRadius: 5).fill(Theme.control))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Theme.controlBorder, lineWidth: 0.75))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

struct TextLink: View {
    let title: String
    var color = Theme.secondary
    let action: () -> Void
    var body: some View {
        Button(action: action) { Text(title).font(.system(size: 10)).foregroundStyle(color) }
            .buttonStyle(.plain)
    }
}

struct SectionLabel: View {
    let title: String
    var detail = ""
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.text)
            if !detail.isEmpty { Text(detail).font(.system(size: 10)).foregroundStyle(Theme.secondary) }
        }
        .frame(height: 18)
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

/// Seeks once, where the drag ends: every seek restarts the audio output, and a stream of them during a drag
/// made Bluetooth headphones reconfigure over and over, cutting out every app's sound.
struct Scrubber: View {
    let progress: Double
    let seek: (Double) -> Void
    @State private var dragged: Double?
    var body: some View {
        GeometryReader { geometry in
            let fraction = { (value: DragGesture.Value) in min(max(Double(value.location.x / geometry.size.width), 0), 1) }
            let x = geometry.size.width * CGFloat(min(max(dragged ?? progress, 0), 1))
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.hex(0x5A5D6A)).frame(height: 3)
                Capsule().fill(Theme.hex(0xD9DCE6)).frame(width: max(3, x), height: 3)
                Circle().fill(Theme.hex(0xF4F5F9)).frame(width: 9.5, height: 9.5).offset(x: x - 4.75)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in dragged = fraction(value) }
                .onEnded { value in seek(fraction(value)); dragged = nil })
        }
    }
}

struct Hairline: View {
    var body: some View { Rectangle().fill(Theme.hairline).frame(height: 1) }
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

func speedLabel(_ value: Double) -> String {
    let text = String(format: "%.2f", value).replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
    return (text.hasSuffix(".") ? text + "0" : text) + "×"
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
