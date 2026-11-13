import AppKit
import SwiftUI

/// Menu-bar app: a waveform icon that opens the popover. It also plays what the engine hands over.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let player = Player()
    lazy var store = Store(player: player)
    var status: NSStatusItem!
    let popover = NSPopover()
    var hosting: NSHostingController<PopoverView>!
    var timers: [Timer] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.autosaveName = "BrainSpeak"
        status.button?.target = self
        status.button?.action = #selector(toggle)
        hosting = NSHostingController(rootView: PopoverView(store: store, player: player))
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting
        popover.behavior = .transient
        popover.appearance = NSAppearance(named: .darkAqua)
        store.refresh()
        store.loadVoices()
        player.heartbeat()
        updateIcon()
        timers = [
            Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.player.tick(); self?.updateIcon() }
            },
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.player.heartbeat()
                    if self?.popover.isShown == true { self?.store.refresh() }
                }
            },
        ]
        timers.forEach { RunLoop.main.add($0, forMode: .common) }
    }

    func updateIcon() {
        let symbol = switch player.status {
        case .playing: "waveform"
        case .paused: "pause.circle"
        default: "waveform"
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Brain Speak")
        if status.button?.image?.name() != symbol {
            image?.setName(symbol)
            status.button?.image = image
        }
    }

    @objc func toggle() {
        if popover.isShown { popover.performClose(nil); return }
        guard let button = status.button else { return }
        store.refresh()
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !popover.isShown { toggle() }
        return true
    }
}

let arguments = CommandLine.arguments
if let index = arguments.firstIndex(of: "--snapshot"), index + 1 < arguments.count {
    MainActor.assumeIsolated { Snapshot.render(to: URL(fileURLWithPath: arguments[index + 1])) }
    exit(0)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.run()
