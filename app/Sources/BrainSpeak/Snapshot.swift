import AppKit
import SwiftUI

/// `BrainSpeak --snapshot out.png [agents] [deck|mixer|spotlight] [--theme id]` renders the popover with sample data at 2x (the Recent page,
/// or the Agents page with the Gemini tab and the closed list open), so the layout can be checked without a live session.
/// With `live` it draws the sessions and updates there are now instead, without opening the popover over the user's work.
@MainActor
enum Snapshot {
    static func render(to url: URL, page: Store.Page, layout: String = "classic", live: Bool = false) {
        let player = Player()
        let store = Store(player: player, conversation: Conversation())
        if live {
            store.refresh()
            store.fixture = true  // drawn flat, and nothing is read or written from here on
            store.page = page
            store.layout = layout
            return draw(PopoverView(store: store, player: player), to: url)
        }
        store.fixture = true
        store.page = page
        store.layout = layout
        store.theme = Theme.id
        let now = Date().timeIntervalSince1970
        let home = NSHomeDirectory()
        func session(_ id: String, _ agent: String, _ folder: String, _ title: String?, busy: Bool = false, quiet: Bool = false, spoke: Double = 0,
                     app: String? = nil) -> Session {
            var state: [String: Any] = ["session_id": id, "agent": agent, "cwd": "\(home)/code/\(folder)", "tty": app == nil ? "ttys00\(id.count)" : "",
                                        "seen_at": now - Double(id.count) * 60, "quiet": quiet, "status": busy ? "busy" : ""]
            if let title { state["title"] = title }
            if spoke > 0 { state["last_spoken_at"] = now - spoke }
            return Session(file: URL(fileURLWithPath: "/dev/null"), state: state, host: app.map { HostApp(pid: 0, name: $0, bundleId: "") })
        }
        let sessions = [
            session("a", "Claude", "marketing-studio", nil, busy: true, spoke: 120, app: "Claude"),
            session("bb", "Claude", "azelify", "typography v4", spoke: 12),
            session("ccc", "Codex", "music-video", nil, spoke: 300, app: "ChatGPT"),
            session("dddd", "OpenCode", "ui-experiments", nil, quiet: true, spoke: 900),
            session("eeeee", "Gemini", "azelify", "Video Editor Overhaul", busy: true, spoke: 60),
        ]
        store.tabs = sessions.map { Tab(id: $0.id, session: $0, members: [$0]) }
        store.tabs[2].helpersWorking = 1  // idle itself, working through a subagent
        store.tabs[4].helpersWorking = 4
        store.closed = [
            session("6f1c2a9e-0000-4000-8000-00000000c1a5", "Claude", "backend", "remove the legacy writer", spoke: 7200),
            session("019a0000-0000-7000-8000-000000000000", "Codex", "brain-speak", nil, spoke: 20000),
        ]
        store.history = sampleHistory(now: now, home: home)
        if page == .agents {
            store.expanded = ["eeeee"]
            store.showClosed = true
        }
        player.current = store.history.first { $0.id == "r1" }
        player.status = .playing
        player.startedAt = Date(timeIntervalSince1970: now - 12)
        player.duration = 14
        player.position = 6
        player.bars = (0..<64).map { index in
            let x = Double(index)
            return Float(0.25 + 0.75 * abs(sin(x * 0.9) * cos(x * 0.37 + 1.3)) * (index % 7 == 3 ? 1 : 0.72))
        }
        store.voice = "af_heart"
        store.speed = 1.1
        draw(PopoverView(store: store, player: player), to: url)
    }

    private static func draw(_ view: some View, to url: URL) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.cgImage else { fputs("snapshot: render failed\n", stderr); return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
        print("snapshot: \(image.width)x\(image.height) → \(url.path)")
    }

    /// `BrainSpeak --snapshot-menu out.png`: the dropdowns side by side with sample data (the gear menu, the Qwen voice
    /// list and the long Kokoro list, which scrolls), so their look can be checked without opening them.
    static func renderMenus(to url: URL) {
        let store = Store(player: Player(), conversation: Conversation())
        store.fixture = true
        store.theme = Theme.id
        store.engine = "qwen"
        store.qwenVoices = ["ryan", "aiden", "vivian", "serena", "ono_anna", "uncle_fu", "eric", "dylan", "sohee"]
        store.qwenLabels = ["ryan": "Ryan · male, English", "aiden": "Aiden · male, American English", "vivian": "Vivian · female, bright",
                            "serena": "Serena · female, warm", "ono_anna": "Ono Anna · female, Japanese", "uncle_fu": "Uncle Fu · male, low",
                            "eric": "Eric · male, lively", "dylan": "Dylan · male, young", "sohee": "Sohee · female, Korean"]
        store.installed = ["kokoro": true, "qwen": true]
        let qwen = voiceMenu(store: store)
        let settings = settingsMenu(store: store, player: Player())
        store.engine = "kokoro"
        store.voices = ["af_alloy", "af_aoede", "af_bella", "af_heart", "af_jessica", "af_kore", "af_nicole", "af_nova", "af_river", "af_sarah",
                        "af_sky", "am_adam", "am_echo", "am_eric", "am_fenrir", "am_liam", "am_michael", "am_onyx", "am_puck",
                        "bf_alice", "bf_emma", "bf_isabella", "bf_lily", "bm_daniel", "bm_fable", "bm_george", "bm_lewis"]
        let kokoro = voiceMenu(store: store)
        store.theme = Theme.id
        let themes = themeMenu(store: store)
        func panel(_ items: [MenuItem]) -> some View {
            let dropdown = Dropdown()
            dropdown.items = items
            dropdown.highlighted = items.firstIndex { $0.checked && !$0.header }
            return DropdownView(dropdown: dropdown, width: Dropdown.width(for: items, atLeast: 146),
                                height: min(Dropdown.contentHeight(items), Dropdown.maxHeight), scrolls: false)
        }
        let sheet = HStack(alignment: .top, spacing: 18) { panel(settings); panel(qwen); panel(kokoro); panel(themes) }
            .padding(18)
            .background(Theme.background)
        draw(sheet, to: url)
    }

    /// Two unheard skipped updates and seven spoken ones across the sample tabs.
    private static func sampleHistory(now: Double, home: String) -> [Utterance] {
        func utterance(_ id: String, _ text: String, _ session: String, _ agent: String, _ folder: String, ago: Double, duration: Double, skipped: String? = nil,
                       subagent: String? = nil) -> Utterance {
            var json: [String: Any] = ["id": id, "text": text, "wav": "/dev/null", "session_id": session, "agent": agent,
                                       "cwd": "\(home)/code/\(folder)", "tty": "", "created_at": now - ago, "duration": duration]
            if let skipped { json["skipped"] = skipped }
            if let subagent { json["subagent"] = subagent }
            return Utterance(json)!
        }
        return [
            utterance("s1", "Fixed my scraper; now pulling this month's top Shorts across a dozen searches.", "a", "Claude", "marketing-studio", ago: 40, duration: 9, skipped: "busy"),
            utterance("s2", "The render finished. Stills at 0:04 and 0:31 look right.", "ccc", "Codex", "music-video", ago: 95, duration: 7, skipped: "microphone"),
            utterance("r1", "Slice 7b is in and the preview test passes.", "bb", "Claude", "azelify", ago: 12, duration: 14),
            utterance("r2", "Notes are saved in marketing studio under docs research.", "a", "Claude", "marketing-studio", ago: 120, duration: 22, subagent: "Explore"),
            utterance("r3", "Stress test three passes now; indexing dropped to four seconds.", "dddd", "OpenCode", "ui-experiments", ago: 900, duration: 12),
            utterance("r7", "The new plan is written; the rig runs in a third of the time.", "eeeee", "Gemini", "azelify", ago: 60, duration: 8),
            utterance("r4", "The new writer is live in local dev and the old one is deleted.", "6f1c2a9e-0000-4000-8000-00000000c1a5", "Claude", "backend", ago: 7200, duration: 16),
            utterance("r5", "Pushed the branch; the PR description lists the three open questions.", "bb", "Claude", "azelify", ago: 9000, duration: 11),
            utterance("r6", "Downloads resumed; two of five files are done.", "ccc", "Codex", "music-video", ago: 12000, duration: 6),
        ].sorted { $0.createdAt > $1.createdAt }
    }
}
