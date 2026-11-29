import AppKit
import CoreAudio
import Darwin

/// What other apps are doing with audio right now. Recording (a call, dictation into OpenWhispr) holds
/// speech; recording or playing (a video in the browser) stops Brain Speak listening for a voice reply,
/// since the microphone would take that sound for the user's words. System daemons that keep audio open
/// all the time, such as the "Hey Siri" listener, do not count, and neither does Brain Speak itself.
/// The answer is re-read only when CoreAudio reports a change (and every 10 s regardless): reading every
/// process each second kept coreaudiod about 4% of a core busier by itself.
enum AudioApps {
    static func recording() -> Bool { refresh(); return !recordingPids.isEmpty }

    /// The name of an app playing sound ("Zen"), nil when none is.
    static func playing() -> String? {
        refresh()
        return playingPids.lazy.compactMap { NSRunningApplication(processIdentifier: $0)?.localizedName ?? "another app" }.first
    }

    nonisolated(unsafe) private static var recordingPids: [pid_t] = []
    nonisolated(unsafe) private static var playingPids: [pid_t] = []
    nonisolated(unsafe) private static var changed = true
    nonisolated(unsafe) private static var scannedAt = Date.distantPast
    nonisolated(unsafe) private static var watched: Set<AudioObjectID> = []

    private static func refresh() {
        guard changed || Date().timeIntervalSince(scannedAt) > 10 else { return }
        (changed, scannedAt) = (false, Date())
        let objects = processObjects()
        for object in [AudioObjectID(kAudioObjectSystemObject)] + objects where !watched.contains(object) {
            watched.insert(object)
            let selectors = object == AudioObjectID(kAudioObjectSystemObject) ? [kAudioHardwarePropertyProcessObjectList]
                : [kAudioProcessPropertyIsRunningInput, kAudioProcessPropertyIsRunningOutput]
            for selector in selectors {
                var query = address(selector)
                AudioObjectAddPropertyListenerBlock(object, &query, DispatchQueue.main) { _, _ in changed = true }
            }
        }
        recordingPids = apps(objects, kAudioProcessPropertyIsRunningInput)
        playingPids = apps(objects, kAudioProcessPropertyIsRunningOutput)
    }

    private static func apps(_ objects: [AudioObjectID], _ activity: AudioObjectPropertySelector) -> [pid_t] {
        objects.compactMap { object in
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

    /// The microphone a voice reply listens with: nil for the default one, or the Mac's own when the default is a
    /// Bluetooth headset's (listening on it switches the headset to its call profile, and every app's sound to
    /// telephone quality, for as long as Brain Speak listens).
    static func listeningMicrophone() -> String? {
        var query = address(kAudioHardwarePropertyDefaultInputDevice)
        var current = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &query, 0, nil, &size, &current) == noErr,
              [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE].contains(uint32(current, kAudioDevicePropertyTransportType))
        else { return nil }
        let builtIn = objects(kAudioHardwarePropertyDevices).first { device in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
            var bytes: UInt32 = 0
            return uint32(device, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBuiltIn
                && AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &bytes) == noErr && bytes > 0
        }
        guard let builtIn else { return nil }
        var uidQuery = address(kAudioDevicePropertyDeviceUID)
        var uid: Unmanaged<CFString>?
        var uidSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(builtIn, &uidQuery, 0, nil, &uidSize, &uid) == noErr, let uid else { return nil }
        return uid.takeRetainedValue() as String
    }

    private static func processObjects() -> [AudioObjectID] { objects(kAudioHardwarePropertyProcessObjectList) }

    private static func objects(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var query = address(selector)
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
