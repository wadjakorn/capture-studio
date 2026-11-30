import Foundation
import AppKit

/// Whether a recording keeps key presses, as written to `meta.json` so the
/// editor can say why a clip has no typing data. Only *when* a key was pressed
/// and its modifiers are ever kept — never which key.
enum KeyCapture: String, Codable, Equatable, Sendable {
    /// The user did not ask for it: nothing about keys is recorded.
    case off
    /// Asked for, but the permission was not allowed: nothing is recorded.
    /// (Accessibility since 0.4.3; Input Monitoring in clips made before.)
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

/// What a clip holds about key presses, as the editor sees it.
enum KeyData: Equatable {
    /// When keys were pressed is recorded: zoom can follow typing.
    case recorded
    /// The user had not ticked "Record key presses".
    case off
    /// Ticked, but the permission was not allowed at the time.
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
