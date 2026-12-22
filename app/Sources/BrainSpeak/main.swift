import AppKit
import Carbon
import SwiftUI

/// Menu-bar app: a waveform icon (with the count of unheard skipped updates) that opens the popover.
/// It also plays what the engine hands over.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let player = Player()
    let conversation = Conversation()
    lazy var store = Store(player: player, conversation: conversation)
    var status: NSStatusItem!
    let popover = NSPopover()
    var hosting: NSHostingController<PopoverView>!
    var timers: [Timer] = []
    private var iconSymbol = ""
    private var poweringOff = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        Files.turnOn()  // opening the app turns Brain Speak back on
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.poweringOff = true }
        }
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.autosaveName = "BrainSpeak"
        status.button?.target = self
        status.button?.action = #selector(toggle)
        status.button?.imagePosition = .imageLeading
        hosting = NSHostingController(rootView: PopoverView(store: store, player: player))
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting
        popover.behavior = .transient
        popover.appearance = NSAppearance(named: .darkAqua)
        conversation.busyChanged = { [weak self] busy in
            guard let self else { return }
            player.listening = busy
            if !busy, conversation.phase != .idle { player.userSpoke() }  // a reply was heard (not a silent window)
        }
        player.liveUpdateFinished = { [weak self] item in self?.conversation.updateFinished(item) }
        store.refresh()
        player.heartbeat()
        registerShortcuts()
        updateIcon()
        timers = [
            Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.player.tick(); self?.updateIcon() }
            },
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.everySecond() }
            },
        ]
        timers.forEach { RunLoop.main.add($0, forMode: .common) }
    }

    func everySecond() {
        player.heartbeat()
        let recording = AudioApps.recording()
        if recording || (conversation.busy && AudioApps.playing() != nil) { conversation.audioTaken() }
        let micInUse = store.holdForMic && recording
        if micInUse != player.micInUse { player.micInUse = micInUse }
        if popover.isShown { store.refresh() } else { store.tick() }
    }

    func registerShortcuts() {
        Hotkeys.shared.register([
            .init(keyCode: kVK_ANSI_P, key: "P") { [weak self] in self?.player.togglePause() },
            .init(keyCode: kVK_ANSI_Period, key: ".") { [weak self] in
                if self?.conversation.busy == true { self?.conversation.cancel() } else { self?.player.stop() }
            },
            .init(keyCode: kVK_ANSI_R, key: "R") { [weak self] in self?.store.replayLatest() },
            .init(keyCode: kVK_ANSI_S, key: "S") { [weak self] in self?.store.playUnheard() },
            .init(keyCode: kVK_ANSI_V, key: "V") { [weak self] in self?.store.replyByVoice() },
        ])
    }

    func updateIcon() {
        guard let button = status.button else { return }
        let symbol = conversation.busy ? "mic.fill" : player.status == .playing ? "waveform" : (player.paused ? "pause.circle" : "waveform")
        // Compared with a stored name: NSImage.setName fails for a second image of the same name, so reading the
        // name back made this replace the icon (and redraw the menu bar) ten times a second.
        if iconSymbol != symbol {
            iconSymbol = symbol
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Brain Speak")
        }
        let unheard = store.unheard.count
        let title = unheard > 0 ? " \(unheard)" : ""
        if button.title != title {
            button.title = title
            button.toolTip = unheard > 0 ? "Brain Speak: \(unheard) skipped update\(unheard == 1 ? "" : "s") not heard yet" : "Brain Speak"
        }
    }

    @objc func toggle() {
        if popover.isShown { popover.performClose(nil); return }
        guard let button = status.button else { return }
        store.refresh()
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    /// Quitting turns Brain Speak off, so the engine stops what it is playing and waiting instead of carrying on through
    /// afplay. Logging out or shutting down leaves it on: the app starts again at login.
    func applicationWillTerminate(_ notification: Notification) {
        guard !poweringOff else { return }
        Files.turnOff()
        player.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !popover.isShown { toggle() }
        return true
    }
}

let arguments = CommandLine.arguments
if let index = arguments.firstIndex(of: "--theme"), index + 1 < arguments.count { MainActor.assumeIsolated { _ = Theme.use(arguments[index + 1]) } }
if arguments.contains("--self-test") { exit(SelfTest.run()) }
if arguments.contains("--list-tabs") { exit(MainActor.assumeIsolated { SelfTest.listTabs() }) }
if arguments.contains("--listen-test") { exit(MainActor.assumeIsolated { SelfTest.listen() }) }
if let index = arguments.firstIndex(of: "--check-tab"), index + 1 < arguments.count { exit(SelfTest.checkTab(arguments[index + 1])) }
if let index = arguments.firstIndex(of: "--snapshot-menu"), index + 1 < arguments.count {
    MainActor.assumeIsolated { Snapshot.renderMenus(to: URL(fileURLWithPath: arguments[index + 1])) }
    exit(0)
}
if let index = arguments.firstIndex(of: "--snapshot"), index + 1 < arguments.count {
    let page: Store.Page = arguments.contains("agents") ? .agents : .recent
    let layout = Layout.allCases.first { arguments.contains($0.rawValue) } ?? .classic
    MainActor.assumeIsolated { Snapshot.render(to: URL(fileURLWithPath: arguments[index + 1]), page: page, layout: layout.rawValue, live: arguments.contains("live")) }
    exit(0)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.run()
