import CryptoKit
import Foundation

/// The shared state folder the engine and the app both read and write (engine/brainspeak/state.py).
enum Files {
    static var root: URL {
        if let custom = ProcessInfo.processInfo.environment["BRAIN_SPEAK_HOME"] { return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Brain Speak/voice")
    }
    static var history: URL { root.appendingPathComponent("recent") }
    static var settings: URL { root.appendingPathComponent("settings.json") }
    static var control: URL { root.appendingPathComponent("control.json") }

    static func read(_ url: URL) -> [String: Any] {
        guard let data = try? Data(contentsOf: url), let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return value
    }
    static func write(_ value: [String: Any], _ url: URL) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: value).write(to: url, options: .atomic)
        } catch { NSLog("Brain Speak: cannot write %@: %@", url.path, error.localizedDescription) }
    }
    static func sessionFile(_ id: String) -> URL {
        let digest = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent("sessions/\(digest).json")
    }
}

/// Saved updates in recent/: the engine writes and prunes them; the app only marks them skipped or heard.
enum History {
    static func load() -> [Utterance] {
        let files = (try? FileManager.default.contentsOfDirectory(at: Files.history, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { Utterance(Files.read($0)) }
            .filter { FileManager.default.fileExists(atPath: $0.wav.path) }
            .sorted { $0.createdAt > $1.createdAt }
    }

    static func mark(_ ids: [String], _ values: [String: Any]) {
        for id in ids {
            let url = Files.history.appendingPathComponent("\(id).json")
            let current = Files.read(url)
            if !current.isEmpty { Files.write(current.merging(values) { $1 }, url) }
        }
    }

    static func markHeard(_ items: [Utterance]) {
        mark(items.filter(\.unheard).map(\.id), ["heard_at": Date().timeIntervalSince1970])
    }
}
