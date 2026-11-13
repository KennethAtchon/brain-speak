import AppKit
import SwiftUI

/// `BrainSpeak --snapshot out.png` renders the popover with the design mock's sample data at 2x,
/// so the layout can be diffed against docs/design/mock.png without a live session.
@MainActor
enum Snapshot {
    static func render(to url: URL) {
        let player = Player()
        let store = Store(player: player)
        store.fixture = true
        let now = Date().timeIntervalSince1970
        let home = NSHomeDirectory()
        func session(_ id: String, _ agent: String, _ folder: String, _ title: String?, busy: Bool = false, quiet: Bool = false, spoke: Double = 0, skipped: Int = 0) -> Session {
            var state: [String: Any] = ["session_id": id, "agent": agent, "cwd": "\(home)/code/\(folder)", "tty": "ttys00\(id.count)", "seen_at": now]
            if let title { state["title"] = title }
            if busy { state["status"] = "busy" }
            if quiet { state["quiet"] = true }
            if spoke > 0 { state["last_spoken_at"] = now - spoke }
            if skipped > 0 { state["skipped"] = (0..<skipped).map { _ in ["text": "skipped", "at": now] } }
            return Session(file: URL(fileURLWithPath: "/dev/null"), state: state)
        }
        let tabs = [
            session("a", "Claude", "marketing-studio", nil, busy: true),
            session("bb", "Claude", "azelify", "typography v4"),
            session("ccc", "Codex", "music-video", nil, spoke: 300),
            session("dddd", "OpenCode", "ui-experiments", nil, quiet: true, spoke: 300, skipped: 1),
        ]
        store.tabs = tabs.map { Tab(id: $0.id, session: $0, members: [$0], live: true) }
        store.closed = (0..<6).map { session("closed\($0)", "Claude", "old", nil) }
        func utterance(_ id: String, _ text: String, _ agent: String, _ folder: String, title: String = "", ago: Double, duration: Double, tty: String = "") -> Utterance {
            Utterance(["id": id, "text": text, "wav": "/dev/null", "session_id": id == "now" ? "bb" : id, "agent": agent, "title": title,
                       "cwd": "\(home)/code/\(folder)", "tty": tty, "created_at": now - ago, "duration": duration])!
        }
        store.recent = [
            utterance("r1", "Notes are saved in marketing studio under docs research.", "Claude", "marketing-studio", ago: 120, duration: 22),
            utterance("r2", "The render finished, stills at 0:04 and 0:31 look right.", "Codex", "music-video", ago: 540, duration: 22),
            utterance("r3", "Stress test three passes now; indexing dropped to 4 seconds.", "OpenCode", "azelify", ago: 1260, duration: 22),
        ]
        player.current = utterance("now", "Slice 7b is in. The canvas outline now follows the selected child, and the preview test passes.",
                                   "Claude", "azelify", title: "typography v4 slice 7b", ago: 12, duration: 38)
        player.status = .playing
        player.startedAt = Date(timeIntervalSince1970: now - 12)
        player.duration = 38
        player.position = 14
        player.bars = (0..<64).map { index in
            let x = Double(index)
            return Float(0.25 + 0.75 * abs(sin(x * 0.9) * cos(x * 0.37 + 1.3)) * (index % 7 == 3 ? 1 : 0.72))
        }
        store.voice = "af_heart"
        store.speed = 1.1
        let view = PopoverView(store: store, player: player)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.cgImage else { fputs("snapshot: render failed\n", stderr); return }
        let rep = NSBitmapImageRep(cgImage: image)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        print("snapshot: \(image.width)x\(image.height) → \(url.path)")
    }
}
