import Foundation
import AppKit
import IOKit.hid

/// Whether a recording keeps key presses, as written to `meta.json` so the
/// editor can say why a clip has no typing data. Only *when* a key was pressed
/// and its modifiers are ever kept — never which key.
enum KeyCapture: String, Codable, Equatable, Sendable {
    /// The user did not ask for it: nothing about keys is recorded.
    case off
    /// Asked for, but Input Monitoring is not allowed: nothing is recorded.
    case noPermission
    case on

    /// What a recording does about keys. nil for camera-main recordings, which
    /// track no events at all. Pure — unit-tested.
    static func mode(wanted: Bool, permission: PermissionStatus, cameraMain: Bool) -> KeyCapture? {
        if cameraMain { return nil }
        guard wanted else { return .off }
        return permission == .granted ? .on : .noPermission
    }
}

/// The Input Monitoring permission — what macOS requires before an app may
/// observe key presses made in other apps. Optional for Capture Studio: asked
/// for only when the user ticks "Record key presses", never while arming or
/// recording, and never a reason a recording cannot start.
enum InputMonitoring {
    static func status(_ access: IOHIDAccessType) -> PermissionStatus {
        switch access {
        case kIOHIDAccessTypeGranted: return .granted
        case kIOHIDAccessTypeDenied: return .denied
        default: return .notDetermined
        }
    }

    static func status() -> PermissionStatus {
        status(IOHIDCheckAccess(kIOHIDRequestTypeListenEvent))
    }

    /// What clicking "Allow…" should do for a given status. Pure — unit-tested.
    ///
    /// macOS lists an app under Input Monitoring only after it has requested
    /// access, and an earlier build, a TCC reset, or a re-signed build can
    /// leave `IOHIDCheckAccess` reporting `.denied` with nothing in the System
    /// Settings list. Always request when not granted so macOS prompts or
    /// registers the app; also open System Settings when status is not
    /// `.notDetermined`, since `IOHIDRequestAccess` is a no-op once a decision
    /// already exists.
    struct AllowAction: Equatable, Sendable {
        let request: Bool
        let openSettings: Bool
    }

    static func allowAction(for status: PermissionStatus) -> AllowAction {
        switch status {
        case .granted:
            return AllowAction(request: false, openSettings: false)
        case .notDetermined:
            return AllowAction(request: true, openSettings: false)
        case .denied, .unknown:
            return AllowAction(request: true, openSettings: true)
        }
    }

    /// Shows the system prompt the first time; later calls just report.
    /// Also makes sure macOS lists the app under Input Monitoring.
    @discardableResult
    static func request() -> Bool {
        let granted = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        if !granted { registerWithSystem() }
        return granted
    }

    /// `IOHIDRequestAccess` is a no-op once macOS holds any decision — after
    /// a Deny, a TCC reset, or a re-signed build — and then the app may be
    /// missing from System Settings → Input Monitoring, leaving the user to
    /// find it with "+". An actual attempt to listen to key events is what
    /// makes macOS (re)list the app with its switch off. The tap is never
    /// added to a run loop and is torn down at once, so no event is read.
    static func registerWithSystem() {
        _ = CGRequestListenEventAccess()
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        if let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, _, event, _ in Unmanaged.passUnretained(event) },
            userInfo: nil
        ) {
            CFMachPortInvalidate(tap)
        }
    }

    /// Requests access first when not granted (so macOS registers the app in
    /// the Input Monitoring list, matching `Permissions.openSettings`), then
    /// opens System Settings → Privacy & Security → Input Monitoring.
    static func openSettings() {
        if status() != .granted { request() }
        if let url = URL(string:
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// What a clip holds about key presses, as the editor sees it.
enum KeyData: Equatable {
    /// When keys were pressed is recorded: zoom can follow typing.
    case recorded
    /// The user had not ticked "Record key presses".
    case off
    /// Ticked, but Input Monitoring was not allowed at the time.
    case noPermission
    /// Nothing recorded and the clip does not say why (made before this was
    /// kept track of).
    case none

    /// From what `meta.json` says and whether the events hold any key line.
    /// Pure — unit-tested.
    static func of(meta keyCapture: String?, hasKeyEvents: Bool) -> KeyData {
        if hasKeyEvents { return .recorded }
        switch keyCapture.flatMap(KeyCapture.init(rawValue:)) {
        case .off: return .off
        case .noPermission: return .noPermission
        // Recording was on; nothing happened to be typed.
        case .on: return .recorded
        case nil: return .none
        }
    }
}
