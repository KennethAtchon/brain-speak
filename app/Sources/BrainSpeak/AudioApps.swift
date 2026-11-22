import AppKit
import CoreAudio
import Darwin

/// What other apps are doing with audio right now. Recording (a call, dictation into OpenWhispr) holds
/// speech; recording or playing (a video in the browser) stops Brain Speak listening for a voice reply,
/// since the microphone would take that sound for the user's words. System daemons that keep audio open
/// all the time, such as the "Hey Siri" listener, do not count, and neither does Brain Speak itself.
enum AudioApps {
    static func recording() -> Bool { !apps(kAudioProcessPropertyIsRunningInput).isEmpty }

    /// The name of an app playing sound ("Zen"), nil when none is.
    static func playing() -> String? {
        apps(kAudioProcessPropertyIsRunningOutput).lazy.compactMap { NSRunningApplication(processIdentifier: $0)?.localizedName ?? "another app" }.first
    }

    private static func apps(_ activity: AudioObjectPropertySelector) -> [pid_t] {
        processObjects().compactMap { object in
            guard uint32(object, activity) != 0 else { return nil }
            let pid = pid_t(bitPattern: uint32(object, kAudioProcessPropertyPID))
            guard pid > 0, pid != getpid() else { return nil }
            let path = executablePath(pid)
            return path.isEmpty || path.hasPrefix("/usr/") || path.hasPrefix("/System/Library/") || path.hasPrefix("/Library/Apple/") ? nil : pid
        }
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func processObjects() -> [AudioObjectID] {
        var query = address(kAudioHardwarePropertyProcessObjectList)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &query, 0, nil, &size) == noErr, size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &query, 0, nil, &size, &objects) == noErr else { return [] }
        return objects
    }

    private static func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
        var query = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &query, 0, nil, &size, &value) == noErr ? value : 0
    }

    private static func executablePath(_ pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return "" }
        return String(cString: buffer)
    }
}
