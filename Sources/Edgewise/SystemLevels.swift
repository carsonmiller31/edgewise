import AppKit
import AudioToolbox
import CoreAudio

/// Output volume of the current sound output, 0...1.
enum SystemVolume {
    private static var device: AudioDeviceID? {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return status == noErr && id != kAudioObjectUnknown ? id : nil
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    /// nil when the output has no volume control (some HDMI and USB devices).
    static func get() -> Double? {
        guard let device else { return nil }
        var address = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var value = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        if isMuted(device) { return 0 }
        return Double(value)
    }

    static func set(_ value: Double) {
        guard let device else { return }
        var address = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        var v = Float32(min(max(value, 0), 1))
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
        if v > 0, isMuted(device) { setMuted(device, false) }
    }

    private static func isMuted(_ device: AudioDeviceID) -> Bool {
        var address = address(kAudioDevicePropertyMute)
        guard AudioObjectHasProperty(device, &address) else { return false }
        var muted = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &muted) == noErr && muted != 0
    }

    private static func setMuted(_ device: AudioDeviceID, _ muted: Bool) {
        var address = address(kAudioDevicePropertyMute)
        var value: UInt32 = muted ? 1 : 0
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }
}

/// Brightness of the built-in display (or an Apple display), 0...1, through the
/// private DisplayServices framework: the same call the brightness keys make.
enum SystemBrightness {
    private struct API {
        let get: @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
        let set: @convention(c) (CGDirectDisplayID, Float) -> Int32
        let canChange: @convention(c) (CGDirectDisplayID) -> Bool
        let changed: (@convention(c) (CGDirectDisplayID, Double) -> Void)?
    }

    private static let api: API? = {
        guard let h = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW),
              let get = dlsym(h, "DisplayServicesGetBrightness"),
              let set = dlsym(h, "DisplayServicesSetBrightness"),
              let can = dlsym(h, "DisplayServicesCanChangeBrightness") else { return nil }
        return API(get: unsafeBitCast(get, to: (@convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32).self),
                   set: unsafeBitCast(set, to: (@convention(c) (CGDirectDisplayID, Float) -> Int32).self),
                   canChange: unsafeBitCast(can, to: (@convention(c) (CGDirectDisplayID) -> Bool).self),
                   changed: dlsym(h, "DisplayServicesBrightnessChanged").map {
                       unsafeBitCast($0, to: (@convention(c) (CGDirectDisplayID, Double) -> Void).self)
                   })
    }()

    /// The display the gesture controls: the built-in one first.
    static var display: CGDirectDisplayID? {
        guard let api else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return nil }
        let usable = ids.prefix(Int(count)).filter { api.canChange($0) }
        return usable.first { CGDisplayIsBuiltin($0) != 0 } ?? usable.first
    }

    static func get(_ display: CGDirectDisplayID) -> Double? {
        var value: Float = 0
        guard let api, api.get(display, &value) == 0 else { return nil }
        return Double(value)
    }

    static func set(_ value: Double, on display: CGDirectDisplayID) {
        _ = api?.set(display, Float(min(max(value, 0), 1)))
    }

    /// Tells the system the brightness moved, so Control Centre and Settings catch up.
    static func commit(_ value: Double, on display: CGDirectDisplayID) {
        api?.changed?(display, value)
    }

    static func screen(for display: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display
        }
    }
}
