import CoreAudio
import CoreMediaIO
import Darwin
import Foundation

/// Whether microphone / camera are in use – only the "busy" flags, never any audio or video.
/// No microphone or camera permission is needed for these property queries.
enum MediaDevices {
    struct Sample: Sendable, Equatable {
        var microphoneInUse = false
        var cameraInUse = false
        /// Bundle IDs of processes currently recording from an input device (empty if unknown).
        var inputClientBundleIDs: [String] = []
    }

    /// Samples microphone and camera state. Cost: a few CoreAudio/CoreMediaIO property reads.
    static func sample() -> Sample {
        var sample = Sample()
        if isAnyInputDeviceRunning() {
            // An input-capable device is running somewhere. Combined input/output devices
            // (headsets) also report "running" during playback, so confirm with the per-process
            // input flag when the system offers it.
            if let clients = audioInputClients() {
                sample.microphoneInUse = !clients.isEmpty
                sample.inputClientBundleIDs = clients.compactMap { $0 }
            } else {
                sample.microphoneInUse = true
            }
        }
        sample.cameraInUse = isAnyCameraRunning()
        return sample
    }

    // MARK: CoreAudio

    private static let systemObject = AudioObjectID(kAudioObjectSystemObject)

    /// Any device with input streams that some process is running.
    static func isAnyInputDeviceRunning() -> Bool {
        let devices: [AudioObjectID] = audioArray(systemObject, kAudioHardwarePropertyDevices)
        for device in devices where hasInputStreams(device) {
            if audioUInt32(device, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1 {
                return true
            }
        }
        return false
    }

    private static func hasInputStreams(_ device: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size)
        return status == noErr && size > 0
    }

    /// Bundle IDs (nil entries for processes without one) of processes recording from an input
    /// device, excluding this process. nil when the process list is not available.
    static func audioInputClients() -> [String?]? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(systemObject, &address, 0, nil, &size) == noErr else { return nil }
        let processes: [AudioObjectID] = audioArray(systemObject, kAudioHardwarePropertyProcessObjectList)
        let ownPID = getpid()
        var clients: [String?] = []
        for process in processes where audioUInt32(process, kAudioProcessPropertyIsRunningInput) == 1 {
            if let pid = audioInt32(process, kAudioProcessPropertyPID), pid == ownPID { continue }
            clients.append(audioString(process, kAudioProcessPropertyBundleID))
        }
        return clients
    }

    private static func audioArray(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        let status = ids.withUnsafeMutableBytes { buffer in
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, buffer.baseAddress!)
        }
        guard status == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func audioUInt32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    private static func audioInt32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Int32? {
        audioUInt32(object, selector).map { Int32(bitPattern: $0) }
    }

    private static func audioString(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<CFString?>.size)
        var result: String?
        withUnsafeTemporaryAllocation(of: Unmanaged<CFString>?.self, capacity: 1) { buffer in
            buffer[0] = nil
            let status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, buffer.baseAddress!)
            if status == noErr, let unmanaged = buffer[0] {
                result = unmanaged.takeRetainedValue() as String
            }
        }
        return result?.isEmpty == false ? result : nil
    }

    // MARK: CoreMediaIO

    /// Any camera that some process is running.
    static func isAnyCameraRunning() -> Bool {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return false }
        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        let status = devices.withUnsafeMutableBytes { buffer in
            CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, buffer.baseAddress!)
        }
        guard status == noErr else { return false }

        for device in devices.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size) {
            var runningAddress = CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard)
            )
            var running: UInt32 = 0
            var runningUsed: UInt32 = 0
            let result = CMIOObjectGetPropertyData(
                device, &runningAddress, 0, nil, UInt32(MemoryLayout<UInt32>.size), &runningUsed, &running
            )
            if result == noErr && running != 0 { return true }
        }
        return false
    }
}
