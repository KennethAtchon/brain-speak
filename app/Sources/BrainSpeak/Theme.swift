import SwiftUI

/// Colours measured from the design mock (docs/design/mock.png); the popover is always dark.
enum Theme {
    static func hex(_ value: UInt32, _ alpha: Double = 1) -> Color {
        Color(.sRGB, red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255, opacity: alpha)
    }
    static let background = hex(0x24273A)
    static let card = hex(0x2B2E3A)
    static let cardBorder = Color.white.opacity(0.08)
    static let hairline = Color.white.opacity(0.09)
    static let rowHover = hex(0x464955)
    static let control = hex(0x353845)
    static let controlBorder = Color.white.opacity(0.13)
    static let text = hex(0xF3F4F8)
    static let secondary = hex(0xA9ACB8)
    static let tertiary = hex(0x7D808C)
    static let accent = hex(0x7983CC)
    static let iconTop = hex(0x8D93D8)
    static let iconBottom = hex(0x5F65B8)
    static let waveUnplayed = hex(0x575A68)
    static let live = hex(0x5AC980)

    struct Chip { let fill: Color; let border: Color; let text: Color }
    static let speaking = Chip(fill: hex(0x2F403D), border: hex(0x4E8B70), text: hex(0xA8EBC9))
    static let working = Chip(fill: hex(0x43372A), border: hex(0x8A6A36), text: hex(0xEDB862))
    static let idle = Chip(fill: hex(0x3A3D47), border: hex(0x5B5E69), text: hex(0xD6D8DE))
    static let muted = Chip(fill: hex(0x30323B), border: hex(0x4A4D58), text: hex(0x9A9DA8))
    static let skipped = Chip(fill: hex(0x48302D), border: hex(0xA45F4F), text: hex(0xF4A592))
    static let skippedTint = hex(0xF4A592)
    static let listening = hex(0x8FB8F5)
}
