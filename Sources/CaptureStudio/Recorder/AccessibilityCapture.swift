import Foundation
import AppKit
import ApplicationServices

/// Whether a recording keeps Accessibility element geometry (clicked controls,
/// focused text fields, text cursor position), written to `meta.json`. Only AX
/// role names and screen rectangles are ever stored — never text, titles,
/// labels, values, or secure fields.
enum ElementCapture: String, Codable, Equatable, Sendable {
    /// The user did not ask for it: Accessibility is never queried.
    case off
    /// Asked for, but Accessibility is not allowed: nothing is recorded.
    case noPermission
    case on

    /// What a recording does about Accessibility elements. nil for camera-main
    /// recordings, which track no screen events. Pure — unit-tested.
    static func mode(wanted: Bool, permission: PermissionStatus, cameraMain: Bool) -> ElementCapture? {
        if cameraMain { return nil }
        guard wanted else { return .off }
        return permission == .granted ? .on : .noPermission
    }
}

/// Optional Accessibility permission helper. Gates both "Record key presses"
/// (the global `.keyDown` NSEvent monitor needs Accessibility trust, not Input
/// Monitoring) and "Record clicked controls & text cursor". Requested ONLY when
/// the user opts in via a recorder popup toggle or its Allow button; never
/// prompted during arming or recording, and never blocks recording from starting.
enum AccessibilityPermission {
    /// Pure mapping from trust state + whether we have asked once (AX has no
    /// separate not-determined API). Unit-tested.
    static func status(trusted: Bool, requested: Bool) -> PermissionStatus {
        if trusted { return .granted }
        return requested ? .denied : .notDetermined
    }

    static func status() -> PermissionStatus {
        status(trusted: AXIsProcessTrusted(), requested: AppSettings.accessibilityRequested)
    }

    /// What clicking "Allow…" should do for a given status. Pure — unit-tested.
    /// Always request when not granted so macOS prompts or lists the app; also
    /// open System Settings once a decision exists, since the prompt is then a
    /// no-op.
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

    /// Shows the system Accessibility prompt (and registers the app in System
    /// Settings → Privacy & Security → Accessibility). Uses the raw string key
    /// rather than `kAXTrustedCheckOptionPrompt` for Swift 6 CLT strict-concurrency
    /// safety.
    @discardableResult
    static func request() -> Bool {
        AppSettings.accessibilityRequested = true
        let opts = ["AXTrustedCheckOptionPrompt" as CFString: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    /// Requests access first when not granted so macOS lists the app under
    /// Accessibility, then opens System Settings → Privacy & Security → Accessibility.
    static func openSettings() {
        if status() != .granted { _ = request() }
        if let url = URL(string:
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// What a clip holds about Accessibility element geometry, as the editor sees it.
enum ElementData: Equatable {
    case recorded
    case off
    case noPermission
    case none

    /// Pure — unit-tested.
    static func of(meta elementCapture: String?, hasElementEvents: Bool) -> ElementData {
        if hasElementEvents { return .recorded }
        switch elementCapture.flatMap(ElementCapture.init(rawValue:)) {
        case .off: return .off
        case .noPermission: return .noPermission
        case .on: return .recorded
        case nil: return .none
        }
    }
}
