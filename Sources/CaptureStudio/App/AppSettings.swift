import Foundation
import CoreGraphics

/// Last-used device selections, persisted so the global hotkey can start a
/// recording without opening the menubar popup.
enum AppSettings {
    private static let defaults = UserDefaults.standard

    static var lastDisplayID: CGDirectDisplayID? {
        get { (defaults.object(forKey: "lastDisplayID") as? Int).map { CGDirectDisplayID($0) } }
        set { set(newValue.map { Int($0) }, forKey: "lastDisplayID") }
    }

    static var lastCameraID: String? {
        get { defaults.string(forKey: "lastCameraID") }
        set { set(newValue, forKey: "lastCameraID") }
    }

    static var lastMicID: String? {
        get { defaults.string(forKey: "lastMicID") }
        set { set(newValue, forKey: "lastMicID") }
    }

    /// Capture system audio (SCStream) alongside the screen.
    static var recordSystemAudio: Bool {
        get { defaults.object(forKey: "recordSystemAudio") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "recordSystemAudio") }
    }

    /// Keep when keys were pressed (and their modifiers) in display recordings,
    /// so the editor can zoom on typing. Off unless the user ticks it; also
    /// what a hotkey-started recording uses.
    static var recordKeyPresses: Bool {
        get { defaults.object(forKey: "recordKeyPresses") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "recordKeyPresses") }
    }

    /// The user has made that choice (either way) at least once.
    static var recordKeyPressesChosen: Bool {
        defaults.object(forKey: "recordKeyPresses") != nil
    }

    /// Keep clicked control and text-cursor geometry (AX role + rect only,
    /// never text/titles/values) in display recordings. Off by default.
    static var recordElements: Bool {
        get { defaults.object(forKey: "recordElements") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "recordElements") }
    }

    /// Set once the app has prompted for Accessibility (AXIsProcessTrusted
    /// cannot distinguish "never asked" from "denied").
    static var accessibilityRequested: Bool {
        get { defaults.object(forKey: "accessibilityRequested") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "accessibilityRequested") }
    }

    /// Set once the app has asked for Screen Recording (preflight can't distinguish
    /// "never asked" from "denied").
    static var screenRecordingRequested: Bool {
        get { defaults.object(forKey: "screenRecordingRequested") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "screenRecordingRequested") }
    }

    /// First-run permission onboarding finished or dismissed.
    static var permissionOnboardingDone: Bool {
        get { defaults.object(forKey: "permissionOnboardingDone") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "permissionOnboardingDone") }
    }

    /// Open the Studio window automatically when a recording finishes. OFF shows
    /// a "Recording saved" toast instead, without stealing focus.
    static var openStudioAfterRecording: Bool {
        get { defaults.object(forKey: "openStudioAfterRecording") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "openStudioAfterRecording") }
    }

    /// Countdown length before recording starts; 0 disables it.
    static var countdownSeconds: Int {
        get { defaults.object(forKey: "countdownSeconds") as? Int ?? 3 }
        set { defaults.set(newValue, forKey: "countdownSeconds") }
    }

    /// Record only a sub-rectangle of the display instead of the whole screen.
    static var captureAreaEnabled: Bool {
        get { defaults.bool(forKey: "captureAreaEnabled") }
        set { defaults.set(newValue, forKey: "captureAreaEnabled") }
    }

    /// Last selected capture region, in display-local points (top-left origin
    /// within the display). nil = never selected. Stored as 4 Doubles so the
    /// global hotkey can reuse it without opening the popup.
    static var captureRegion: CGRect? {
        get {
            guard defaults.object(forKey: "captureRegionW") != nil else { return nil }
            let w = defaults.double(forKey: "captureRegionW")
            let h = defaults.double(forKey: "captureRegionH")
            guard w > 0, h > 0 else { return nil }
            return CGRect(x: defaults.double(forKey: "captureRegionX"),
                          y: defaults.double(forKey: "captureRegionY"),
                          width: w, height: h)
        }
        set {
            if let r = newValue {
                defaults.set(r.origin.x, forKey: "captureRegionX")
                defaults.set(r.origin.y, forKey: "captureRegionY")
                defaults.set(r.width, forKey: "captureRegionW")
                defaults.set(r.height, forKey: "captureRegionH")
            } else {
                for k in ["captureRegionX", "captureRegionY", "captureRegionW", "captureRegionH"] {
                    defaults.removeObject(forKey: k)
                }
                captureRegionDisplayID = nil  // region cleared → its display id too
            }
        }
    }

    /// Display the saved `captureRegion` was dragged on. Area capture derives the
    /// recorded display from the region's screen, not from the Display picker.
    /// Raw id as saved — may be stale (ids change across connect/clamshell/
    /// reboot). Read the area through `AreaTarget.current` instead.
    static var captureRegionDisplayID: CGDirectDisplayID? {
        get { (defaults.object(forKey: "captureRegionDisplayID") as? Int).map { CGDirectDisplayID($0) } }
        set {
            set(newValue.map { Int($0) }, forKey: "captureRegionDisplayID")
            // Keep the stable identity in step; an id with no UUID (not
            // connected) clears it rather than leaving another display's.
            captureRegionDisplayUUID = newValue.flatMap(DeviceDiscovery.displayUUID(for:))
        }
    }

    /// `CGDisplayCreateUUIDFromDisplayID` of `captureRegionDisplayID` when it
    /// was saved. nil for areas saved before this key existed.
    static var captureRegionDisplayUUID: String? {
        get { defaults.string(forKey: "captureRegionDisplayUUID") }
        set { set(newValue, forKey: "captureRegionDisplayUUID") }
    }

    /// The recorder's main source. Falls back to the legacy `lastDisplayID`
    /// when unset. Setting a display also writes `lastDisplayID` so legacy
    /// readers stay in sync.
    static var lastMainSource: MainSource? {
        get {
            if let kind = defaults.string(forKey: "lastMainSourceKind"),
               let id = defaults.string(forKey: "lastMainSourceID"),
               let source = MainSource(kind: kind, id: id) {
                return source
            }
            return lastDisplayID.map { .display($0) }
        }
        set {
            set(newValue?.storage.kind, forKey: "lastMainSourceKind")
            set(newValue?.storage.id, forKey: "lastMainSourceID")
            if let id = newValue?.displayID { lastDisplayID = id }
        }
    }

    private static func set(_ value: Any?, forKey key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}
