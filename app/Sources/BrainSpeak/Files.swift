import AVFoundation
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
    /// Brain Speak is turned off (engine: state.py). Without the app the engine would play through afplay, so quitting
    /// writes this and nothing speaks; opening the app removes it.
    static var off: URL { root.appendingPathComponent("off.json") }
    static func turnOff() { write(["at": Date().timeIntervalSince1970, "by": "app-quit"], off) }
    static func turnOn() { try? FileManager.default.removeItem(at: off) }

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
    /// After a voice reply, the tab's answer waits for the speaker instead of being skipped (engine: speech.py).
    static func awaitAnswer(from sessionId: String, seconds: Double = 300) {
        let url = sessionFile(sessionId)
        write(read(url).merging(["session_id": sessionId, "conversation_until": Date().timeIntervalSince1970 + seconds]) { $1 }, url)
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

    /// Save the user's voice reply next to the update it answered, so the back and forth can be replayed.
    /// The engine counts it against the 20 kept and prunes it like any other.
    static func saveReply(_ text: String, samples: [Float], to item: Utterance) {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let id = formatter.string(from: Date()) + "-" + UUID().uuidString.prefix(6).lowercased()
        let wav = Files.history.appendingPathComponent("\(id).wav")
        guard writeAudio(samples, to: wav) else { return }
        Files.write(["id": id, "text": text, "wav": wav.path, "session_id": item.sessionId as Any, "agent": item.agent, "title": item.title,
                     "cwd": item.cwd, "tty": item.tty, "created_at": Date().timeIntervalSince1970,
                     "duration": Double(samples.count) / Listener.sampleRate, "from_user": true],
                    Files.history.appendingPathComponent("\(id).json"))
    }

    /// 16 kHz mono float WAV; the file is finished when it is released at the end of this function.
    private static func writeAudio(_ samples: [Float], to url: URL) -> Bool {
        guard !samples.isEmpty,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Listener.sampleRate, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let file = try? AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false) else { return false }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData?[0].update(from: $0.baseAddress!, count: samples.count) }
        return (try? file.write(from: buffer)) != nil
    }
}
