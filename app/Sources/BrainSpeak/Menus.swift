import AppKit
import SwiftUI

struct MenuItem {
    let title: String
    var detail = ""  // a quieter second part, e.g. "male, English" after "Ryan"
    var checked = false
    var header = false
    var separatorBefore = false
    var shortcut = ""  // a key shown with ⌃⌥, e.g. "p"
    var swatches: [Color] = []  // a theme's colours, shown as dots
    let action: () -> Void
}

/// Remembers where its button is, so the dropdown opens under it (or above it, near the bottom of the screen).
@MainActor
final class MenuAnchor {
    var frame: CGRect = .zero  // in the popover's SwiftUI global space
}

/// A custom-drawn label that opens Brain Speak's own dropdown on click (custom so it renders in snapshots too).
struct MenuButton<Label: View>: View {
    let items: () -> [MenuItem]
    @ViewBuilder let label: () -> Label
    @State private var anchor = MenuAnchor()
    var body: some View {
        Button(action: { Dropdown.shared.show(items(), under: anchor.frame) }, label: label)
            .buttonStyle(.plain)
            .background(GeometryReader { proxy in
                Color.clear
                    .onAppear { anchor.frame = proxy.frame(in: .global) }
                    .onChange(of: proxy.frame(in: .global)) { _, frame in anchor.frame = frame }
            })
    }
}

/// The open dropdown: a borderless panel in the popover's colours, at most `maxHeight` tall (it scrolls past that),
/// opened on the checked row. Click a row, or use ↑ ↓ and Return; Escape or a click anywhere else closes it.
@MainActor
final class Dropdown: ObservableObject {
    static let shared = Dropdown()
    init() {}
    static let maxHeight: CGFloat = 264
    static let rowHeight: CGFloat = 24
    static let headerHeight: CGFloat = 22
    static let separatorHeight: CGFloat = 9
    static let inset: CGFloat = 5

    @Published var highlighted: Int?
    var items: [MenuItem] = []
    private var panel: NSPanel?
    private var monitors: [Any] = []
    private var popoverBehavior: NSPopover.Behavior?
    private var lastAnchor: CGRect = .zero

    private var popover: NSPopover? { (NSApp.delegate as? AppDelegate)?.popover }

    /// Open another list where the last one was (the gear menu's Theme row opens the theme list).
    func reopen(_ items: [MenuItem]) { show(items, under: lastAnchor) }

    func show(_ items: [MenuItem], under anchor: CGRect) {
        close()
        lastAnchor = anchor
        guard !items.isEmpty, let host = (NSApp.delegate as? AppDelegate)?.hosting.view, let window = host.window else { return }
        self.items = items
        highlighted = items.firstIndex { $0.checked && !$0.header }
        let width = Self.width(for: items, atLeast: anchor.width)
        let height = min(Self.contentHeight(items), Self.maxHeight)
        // the hosting view is flipped, like SwiftUI's global space, so the button's frame converts as is
        let button = window.convertToScreen(host.convert(anchor, to: nil))
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? .infinite
        // a button in the lower part of the popover (the footer) opens upward, over the popover, rather than off its edge
        let lower = anchor.midY > host.bounds.height * 0.6
        var origin = CGPoint(x: button.minX, y: lower ? button.maxY + 4 : button.minY - 4 - height)
        if origin.y < screen.minY { origin.y = button.maxY + 4 }
        if origin.y + height > screen.maxY { origin.y = button.minY - 4 - height }
        origin.x = min(max(origin.x, screen.minX + 4), screen.maxX - width - 4)
        let panel = NSPanel(contentRect: CGRect(origin: origin, size: CGSize(width: width, height: height)),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = NSHostingView(rootView: DropdownView(dropdown: self, width: width, height: height))
        // the popover would close on a click in another window, this one included, while the dropdown is open
        if let popover { popoverBehavior = popover.behavior; popover.behavior = .applicationDefined }
        window.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        self.panel = panel
        watch()
    }

    func choose(_ index: Int) {
        guard items.indices.contains(index), !items[index].header else { return }
        let action = items[index].action
        close()
        action()
    }

    func close() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        panel = nil
        if let behavior = popoverBehavior { popover?.behavior = behavior }
        popoverBehavior = nil
        highlighted = nil
    }

    private func watch() {
        let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            let key: UInt16? = event.type == .keyDown ? event.keyCode : nil
            let window = event.window.map(ObjectIdentifier.init)
            let consumed = MainActor.assumeIsolated { self?.handle(key: key, in: window) ?? false }
            return consumed ? nil : event
        }
        // a click in another app closes the dropdown and, as it would have without one, the popover
        let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.close()
                self?.popover?.performClose(nil)
            }
        }
        monitors = [local, global].compactMap { $0 }
    }

    /// A click elsewhere in the popover closes the dropdown and still counts; true when the event was the dropdown's.
    private func handle(key: UInt16?, in window: ObjectIdentifier?) -> Bool {
        guard let panel else { return false }
        if let key { return self.key(key) }
        if window != ObjectIdentifier(panel) { close() }
        return false
    }

    /// ↑ ↓ move between rows, Return chooses, Escape closes; true when the key was the dropdown's.
    private func key(_ code: UInt16) -> Bool {
        let rows = items.indices.filter { !items[$0].header }
        switch code {
        case 53: close()
        case 36, 76: if let highlighted { choose(highlighted) }
        case 125, 126:
            let at = highlighted.flatMap { rows.firstIndex(of: $0) }
            let next = code == 125 ? (at.map { min($0 + 1, rows.count - 1) } ?? 0) : (at.map { max($0 - 1, 0) } ?? rows.count - 1)
            if rows.indices.contains(next) { highlighted = rows[next] }
        default: return false
        }
        return true
    }

    static func contentHeight(_ items: [MenuItem]) -> CGFloat {
        items.enumerated().reduce(inset * 2) { total, entry in
            let (index, item) = entry
            let gap = (item.separatorBefore || item.header) && index > 0 ? separatorHeight : 0
            return total + gap + (item.header ? headerHeight : rowHeight)
        }
    }

    static func width(for items: [MenuItem], atLeast minimum: CGFloat) -> CGFloat {
        func measure(_ text: String, _ size: CGFloat) -> CGFloat { (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size)]).width }
        let widest = items.map { item -> CGFloat in
            if item.header { return measure(item.title.uppercased(), 9.5) * 1.12 + 20 }  // semibold and tracked
            let detail: CGFloat = item.detail.isEmpty ? 0 : measure(item.detail, 10) + 8
            let shortcut: CGFloat = (item.shortcut.isEmpty ? 0 : 40) + (item.swatches.isEmpty ? 0 : CGFloat(item.swatches.count) * 11 + 6)
            let title: CGFloat = measure(item.title, 11.5)
            return title + detail + shortcut + 42
        }.max() ?? 0
        let wanted: CGFloat = widest + inset * 2
        return min(max(wanted, minimum, 120), 300)
    }
}

struct DropdownView: View {
    @ObservedObject var dropdown: Dropdown
    let width: CGFloat
    let height: CGFloat
    var scrolls = true  // a snapshot draws the rows as they sit (ImageRenderer cannot draw a scroll view)

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 10, style: .continuous) }
    private var overflowing: Bool { Dropdown.contentHeight(dropdown.items) > height }

    var body: some View {
        content
            .frame(width: width, height: height, alignment: .top)
        .background(shape.fill(Theme.card))
        .overlay(shape.stroke(Theme.controlBorder, lineWidth: 0.75))
        .clipShape(shape)
    }

    @ViewBuilder private var content: some View {
        if scrolls {
            ScrollViewReader { scroller in
                ScrollView(.vertical, showsIndicators: overflowing) { rows }
                    .onAppear { if let checked = dropdown.highlighted { scroller.scrollTo(checked, anchor: .center) } }
                    .onChange(of: dropdown.highlighted) { _, index in if let index { scroller.scrollTo(index) } }
            }
        } else {
            rows
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(dropdown.items.enumerated()), id: \.offset) { index, item in entry(index, item) }
        }
        .padding(Dropdown.inset)
    }

    @ViewBuilder private func entry(_ index: Int, _ item: MenuItem) -> some View {
        if (item.separatorBefore || item.header) && index > 0 {
            Rectangle().fill(Theme.hairline).frame(height: 1).padding(.vertical, 4).padding(.horizontal, 4)
        }
        if item.header { header(item.title) } else { row(item, index).id(index) }
    }

    private func header(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 9.5, weight: .semibold))
            .tracking(0.4)
            .foregroundStyle(Theme.tertiary)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(height: Dropdown.headerHeight - 3, alignment: .bottomLeading)
            .padding(.bottom, 3)
    }

    private func row(_ item: MenuItem, _ index: Int) -> some View {
        let lit = dropdown.highlighted == index
        return HStack(spacing: 0) {
            Image(systemName: "checkmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Theme.accent)
                .opacity(item.checked ? 1 : 0)
                .frame(width: 18, alignment: .leading)
            Text(item.title).font(.system(size: 11.5)).foregroundStyle(Theme.text).lineLimit(1)
            if !item.detail.isEmpty {
                Text(item.detail).font(.system(size: 10)).foregroundStyle(Theme.secondary).lineLimit(1).padding(.leading, 7)
            }
            Spacer(minLength: 8)
            if !item.swatches.isEmpty {
                HStack(spacing: 3) {
                    ForEach(item.swatches.indices, id: \.self) { index in
                        Circle().fill(item.swatches[index]).frame(width: 8, height: 8).overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 0.5))
                    }
                }
            }
            if !item.shortcut.isEmpty {
                Text("⌃⌥\(item.shortcut.uppercased())").font(.system(size: 10).monospacedDigit()).foregroundStyle(Theme.tertiary)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: Dropdown.rowHeight)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(lit ? Theme.rowHover : .clear))
        .contentShape(Rectangle())
        .onHover { inside in if inside { dropdown.highlighted = index } }
        .onTapGesture { dropdown.choose(index) }
    }
}
