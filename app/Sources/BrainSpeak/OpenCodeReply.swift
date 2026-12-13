import AppKit
import Darwin
import Foundation

/// OpenCode's managed service accepts a prompt for a session even when no terminal UI is attached.
enum OpenCodeReply {
    private static let timeoutSeconds = 10.0

    private struct Prompt: Encodable { let text: String }
    private struct Receipt: Decodable {
        struct Item: Decodable { let id: String }
        let data: Item
    }

    static func submit(_ text: String, to sessionId: String, in directory: String) async -> Bool {
        let state = Files.read(Files.sessionFile(sessionId))
        guard sessionId.hasPrefix("ses_"), sessionId.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }),
              state["agent"] as? String == "OpenCode", let pid = state["pid"] as? Int32,
              let executable = localExecutable(pid), !directory.isEmpty else { return false }
        let payload = String(decoding: (try? JSONEncoder().encode(Prompt(text: text))) ?? Data(), as: UTF8.self)
        guard !payload.isEmpty else { return false }
        return await withCheckedContinuation { completion in
            DispatchQueue.global(qos: .userInitiated).async {
                completion.resume(returning: request(executable, sessionId: sessionId, directory: directory, payload: payload))
            }
        }
    }

    private static func localExecutable(_ pid: Int32) -> URL? {
        guard pid > 1 else { return nil }
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
        let url = URL(fileURLWithPath: String(cString: path))
        return ["opencode", "opencode.exe"].contains(url.lastPathComponent) ? url : nil
    }

    private static func request(_ executable: URL, sessionId: String, directory: String, payload: String) -> Bool {
        let process = Process()
        let output = Pipe()
        process.executableURL = executable
        process.currentDirectoryURL = URL(fileURLWithPath: directory, isDirectory: true)
        process.arguments = ["api", "POST", "/api/session/\(sessionId)/prompt", "--data", payload]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch {
            NSLog("Brain Speak: could not launch the local OpenCode API client")
            return false
        }
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSeconds, execute: deadline)
        defer { deadline.cancel() }
        let response = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let receipt = try? JSONDecoder().decode(Receipt.self, from: response) else {
            NSLog("Brain Speak: local OpenCode API did not confirm the voice reply")
            return false
        }
        return !receipt.data.id.isEmpty
    }
}

/// The OpenCode desktop app, where sessions are tabs inside one window rather than terminal tabs.
enum OpenCodeApp {
    static let bundleId = "ai.opencode.desktop"
    static var url: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) }
    static var installed: Bool { url != nil }
    static var running: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).isEmpty }
    /// The app's own icon, read from the installed app, for the agent badge.
    @MainActor static let icon: NSImage? = url.map { NSWorkspace.shared.icon(forFile: $0.path) }

    /// Bring OpenCode forward on a project. Its deep links open a project (opencode://open-project?directory=…),
    /// not one session, so this is as close to "show this tab" as OpenCode allows.
    static func open(project directory: String) {
        var link = URLComponents()
        link.scheme = "opencode"
        link.host = "open-project"
        if !directory.isEmpty { link.queryItems = [URLQueryItem(name: "directory", value: directory)] }
        if !directory.isEmpty, let target = link.url {
            NSWorkspace.shared.open(target)
        } else if let url {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}
