import SwiftUI

/// The popover's colours, from the theme the user picks (settings.json "theme"): Brain Speak's own, measured from the
/// design mock (docs/design/mock.png), or one of OpenCode's themes (ThemePalettes.swift, imported by
/// scripts/import-opencode-themes.py). The popover is always dark, so each theme gives its dark colours.
enum Theme {
    static var palette = Palette.brainSpeak
    static var id = "brainspeak"

    /// Brain Speak's own first, then OpenCode's.
    static let all: [(id: String, name: String, palette: Palette)] = [("brainspeak", "Brain Speak", Palette.brainSpeak)] + Palette.imported

    /// Switch to a theme by id; an unknown one falls back to Brain Speak's own. True when it changed.
    @discardableResult static func use(_ wanted: String) -> Bool {
        let found = all.first { $0.id == wanted } ?? all[0]
        guard found.id != id else { return false }
        id = found.id
        palette = found.palette
        return true
    }

    static func hex(_ value: UInt32, _ alpha: Double = 1) -> Color {
        Color(.sRGB, red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255, opacity: alpha)
    }
    static var background: Color { palette.background }
    static var card: Color { palette.card }
    static var cardBorder: Color { palette.cardBorder }
    static var hairline: Color { palette.hairline }
    static var rowHover: Color { palette.rowHover }
    static var control: Color { palette.control }
    static var controlBorder: Color { palette.controlBorder }
    static var text: Color { palette.text }
    static var secondary: Color { palette.secondary }
    static var tertiary: Color { palette.tertiary }
    static var accent: Color { palette.accent }
    static var iconTop: Color { palette.iconTop }
    static var iconBottom: Color { palette.iconBottom }
    static var waveUnplayed: Color { palette.waveUnplayed }
    static var live: Color { palette.live }
    static var listening: Color { palette.listening }
    static var skippedTint: Color { palette.skippedTint }

    struct Chip { let fill: Color; let border: Color; let text: Color }
    static var speaking: Chip { palette.speaking }
    static var working: Chip { palette.working }
    static var idle: Chip { palette.idle }
    static var muted: Chip { palette.muted }
    static var skipped: Chip { palette.skipped }
}

/// One theme's colours.
struct Palette {
    let background, card, cardBorder, hairline, rowHover, control, controlBorder: Color
    let text, secondary, tertiary, accent, iconTop, iconBottom, waveUnplayed, live, listening, skippedTint: Color
    let speaking, working, idle, muted, skipped: Theme.Chip

    /// Three swatches for the theme menu: its background, panel and accent.
    let swatches: [Color]

    init(background: Color, card: Color, cardBorder: Color, hairline: Color, rowHover: Color, control: Color, controlBorder: Color,
         text: Color, secondary: Color, tertiary: Color, accent: Color, iconTop: Color, iconBottom: Color, waveUnplayed: Color,
         live: Color, listening: Color, skippedTint: Color, speaking: Theme.Chip, working: Theme.Chip, idle: Theme.Chip,
         muted: Theme.Chip, skipped: Theme.Chip) {
        (self.background, self.card, self.cardBorder, self.hairline, self.rowHover, self.control, self.controlBorder) =
            (background, card, cardBorder, hairline, rowHover, control, controlBorder)
        (self.text, self.secondary, self.tertiary, self.accent, self.iconTop, self.iconBottom, self.waveUnplayed) =
            (text, secondary, tertiary, accent, iconTop, iconBottom, waveUnplayed)
        (self.live, self.listening, self.skippedTint) = (live, listening, skippedTint)
        (self.speaking, self.working, self.idle, self.muted, self.skipped) = (speaking, working, idle, muted, skipped)
        swatches = [background, card, accent]
    }

    /// An imported theme, every colour as 0xRRGGBB.
    init(_ background: UInt32, card: UInt32, cardBorder: UInt32, hairline: UInt32, rowHover: UInt32, control: UInt32, controlBorder: UInt32,
         text: UInt32, secondary: UInt32, tertiary: UInt32, accent: UInt32, iconTop: UInt32, iconBottom: UInt32, waveUnplayed: UInt32,
         live: UInt32, listening: UInt32, skippedTint: UInt32, speaking: Theme.Chip, working: Theme.Chip, idle: Theme.Chip,
         muted: Theme.Chip, skipped: Theme.Chip) {
        let c = { (value: UInt32) in Theme.hex(value) }
        self.init(background: c(background), card: c(card), cardBorder: c(cardBorder), hairline: c(hairline), rowHover: c(rowHover),
                  control: c(control), controlBorder: c(controlBorder), text: c(text), secondary: c(secondary), tertiary: c(tertiary),
                  accent: c(accent), iconTop: c(iconTop), iconBottom: c(iconBottom), waveUnplayed: c(waveUnplayed), live: c(live),
                  listening: c(listening), skippedTint: c(skippedTint), speaking: speaking, working: working, idle: idle, muted: muted, skipped: skipped)
    }

    static func chip(_ fill: UInt32, _ border: UInt32, _ text: UInt32) -> Theme.Chip {
        Theme.Chip(fill: Theme.hex(fill), border: Theme.hex(border), text: Theme.hex(text))
    }

    /// Brain Speak's own colours, as they were before themes.
    static let brainSpeak = Palette(
        background: Theme.hex(0x24273A), card: Theme.hex(0x2B2E3A), cardBorder: Color.white.opacity(0.08), hairline: Color.white.opacity(0.09),
        rowHover: Theme.hex(0x464955), control: Theme.hex(0x353845), controlBorder: Color.white.opacity(0.13), text: Theme.hex(0xF3F4F8),
        secondary: Theme.hex(0xA9ACB8), tertiary: Theme.hex(0x7D808C), accent: Theme.hex(0x7983CC), iconTop: Theme.hex(0x8D93D8),
        iconBottom: Theme.hex(0x5F65B8), waveUnplayed: Theme.hex(0x575A68), live: Theme.hex(0x5AC980), listening: Theme.hex(0x8FB8F5),
        skippedTint: Theme.hex(0xF4A592),
        speaking: chip(0x2F403D, 0x4E8B70, 0xA8EBC9), working: chip(0x43372A, 0x8A6A36, 0xEDB862), idle: chip(0x3A3D47, 0x5B5E69, 0xD6D8DE),
        muted: chip(0x30323B, 0x4A4D58, 0x9A9DA8), skipped: chip(0x48302D, 0xA45F4F, 0xF4A592))
}
