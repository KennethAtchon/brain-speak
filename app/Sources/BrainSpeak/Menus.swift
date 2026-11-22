import AppKit
import SwiftUI

struct MenuItem {
    let title: String
    var checked = false
    var header = false
    var separatorBefore = false
    var shortcut = ""  // a key shown with ⌃⌥, e.g. "p"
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
            if item.header || item.separatorBefore, index > 0 { menu.addItem(.separator()) }
            if item.header {
                menu.addItem(NSMenuItem.sectionHeader(title: item.title))
                continue
            }
            let entry = NSMenuItem(title: item.title, action: #selector(run(_:)), keyEquivalent: item.shortcut)
            entry.keyEquivalentModifierMask = [.control, .option]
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
