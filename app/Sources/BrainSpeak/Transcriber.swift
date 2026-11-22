import AppKit
import Foundation

/// Speech to text through OpenWhispr's local transcription server: sherpa-onnx running the model picked in
/// OpenWhispr (for example Cohere Transcribe or Parakeet), over the WebSocket protocol OpenWhispr itself uses: one binary
/// message [int32 sample rate][int32 byte count][float32 16 kHz samples], one JSON reply, then "Done".
/// OpenWhispr owns the model and keeps it warm; Brain Speak borrows the server.
enum Transcriber {
    enum Failure: Error { case notRunning, failed(String) }

    static let openWhisprID = "com.gizmolabs.openwhispr"
    private static let timeoutSeconds: UInt64 = 30
    // What speech models write for a cough, a breath or silence, and fillers that say nothing.
    private static let noise: Set<String> = ["you", "thank you", "thanks for watching", "thank you for watching", "bye",
                                            "um", "uh", "hmm", "mm", "mhm", "ah", "er", "blank audio"]

    static func transcribe(_ samples: [Float]) async throws -> String {
        guard let port = serverPort() else { throw Failure.notRunning }
        var message = Data(capacity: 8 + samples.count * 4)
        withUnsafeBytes(of: Int32(Listener.sampleRate).littleEndian) { message.append(contentsOf: $0) }
        withUnsafeBytes(of: Int32(samples.count * 4).littleEndian) { message.append(contentsOf: $0) }
        samples.withUnsafeBytes { message.append(contentsOf: $0) }
        let socket = URLSession.shared.webSocketTask(with: URL(string: "ws://127.0.0.1:\(port)")!)
        socket.resume()
        defer { socket.cancel(with: .normalClosure, reason: nil) }
        let reply: URLSessionWebSocketTask.Message
        do {
            try await socket.send(.data(message))
            reply = try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message.self) { group in
                group.addTask { try await socket.receive() }
                group.addTask {
                    try await Task.sleep(nanoseconds: timeoutSeconds * 1_000_000_000)
                    throw Failure.failed("OpenWhispr did not answer in \(timeoutSeconds) s")
                }
                defer { group.cancelAll() }
                return try await group.next()!
            }
            try? await socket.send(.string("Done"))
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.failed(error.localizedDescription)
        }
        let body: Data = switch reply {
        case .string(let text): Data(text.utf8)
        case .data(let data): data
        @unknown default: Data()
        }
        return ((try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["text"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The transcript as a prompt, or nil when it is only noise or filler. Control characters are removed and
    /// a leading "/", "!", "#" or "@" is dropped, since Claude Code reads those as commands, not words.
    static func meaningful(_ text: String) -> String? {
        let line = String(text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "/!#@")))
        let words = line.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }.joined(separator: " ")
        guard !words.isEmpty, !noise.contains(words), !words.split(separator: " ").allSatisfy({ noise.contains(String($0)) }) else { return nil }
        return String(line.prefix(2000))
    }

    /// The port of OpenWhispr's running transcription server (its --port=), nil when it is not running.
    static func serverPort() -> Int? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axo", "command="]
        let pipe = Pipe()
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { return nil }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard let line = output.split(separator: "\n").first(where: { $0.contains("sherpa-onnx-ws") }) else { return nil }
        guard let range = line.range(of: #"--port=\d+"#, options: .regularExpression) else { return 6006 }
        return Int(line[range].dropFirst("--port=".count))
    }

    static func openOpenWhispr() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: openWhisprID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}
