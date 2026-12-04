import AppKit
import UserNotifications

/// When to post a system notification as an export ends. Raw values are
/// persisted (`@AppStorage("exportNotify")`).
enum ExportNotifyMode: String, CaseIterable, Identifiable, Sendable {
    case off
    /// Only when the user can't see the editor: app inactive, or the project's
    /// Studio window minimized / not the main window.
    case background
    case always

    static let `default`: ExportNotifyMode = .background
    static let storageKey = "exportNotify"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "Off"
        case .background: "When in background"
        case .always: "Always"
        }
    }

    static var current: ExportNotifyMode {
        UserDefaults.standard.string(forKey: storageKey).flatMap(Self.init(rawValue:)) ?? .default
    }
}

/// How an export ended, as far as the notification cares. Cancel is not an
/// outcome: the user stopped it and is looking at the editor.
enum ExportOutcome: Equatable, Sendable {
    case done(URL)
    case failed(String)
}

/// Pure rules for the export-finished notification. Non-isolated so tests call it directly.
enum ExportNotifyPolicy {
    static func shouldNotify(mode: ExportNotifyMode, editorVisible: Bool) -> Bool {
        switch mode {
        case .off: false
        case .background: !editorVisible
        case .always: true
        }
    }

    /// Title + body for `outcome` in the project named `projectName`.
    static func content(for outcome: ExportOutcome, projectName: String) -> (title: String, body: String) {
        switch outcome {
        case .done(let url):
            ("Export finished", "\(projectName) → \(url.lastPathComponent)")
        case .failed(let message):
            ("Export failed", "\(projectName): \(message)")
        }
    }
}

/// Posts "Export finished / failed" system notifications and handles their
/// actions: body click opens the project's Studio window; Show in Finder / Open
/// act on the exported file. Inert outside a `.app` bundle: the
/// notification center traps when the process has no bundle (`swift run`, tests).
@MainActor
final class ExportNotifier: NSObject {
    static let shared = ExportNotifier()

    nonisolated private static let doneCategory = "EXPORT_DONE"
    nonisolated private static let failedCategory = "EXPORT_FAILED"
    nonisolated private static let revealAction = "REVEAL"
    nonisolated private static let openAction = "OPEN"
    nonisolated private static let fileKey = "file"
    nonisolated private static let bundleKey = "bundle"

    private var isAvailable: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    /// Call once at launch: sets the delegate (so clicks that relaunch or wake
    /// the app are handled) and registers the action categories.
    func install() {
        guard isAvailable else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let reveal = UNNotificationAction(identifier: Self.revealAction, title: "Show in Finder")
        let open = UNNotificationAction(identifier: Self.openAction, title: "Open", options: [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.doneCategory, actions: [reveal, open],
                                   intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.failedCategory, actions: [],
                                   intentIdentifiers: []),
        ])
    }

    /// Ask for permission lazily, when an export starts with notifications on.
    /// A no-op prompt-wise once the user has answered.
    func requestAuthorizationIfNeeded() {
        guard isAvailable, ExportNotifyMode.current != .off else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
            if let error {
                Log.studio.error("Export notification authorization failed: \(error.localizedDescription, privacy: .public)")
            } else if !granted {
                Log.studio.info("Export notifications not authorized")
            }
        }
    }

    func exportFinished(_ outcome: ExportOutcome, bundleURL: URL) {
        guard isAvailable else { return }
        let visible = StudioLauncher.isEditorVisible(bundleURL)
        guard ExportNotifyPolicy.shouldNotify(mode: .current, editorVisible: visible) else { return }

        let projectName = bundleURL.deletingPathExtension().lastPathComponent
        let text = ExportNotifyPolicy.content(for: outcome, projectName: projectName)
        let content = UNMutableNotificationContent()
        content.title = text.title
        content.body = text.body
        content.sound = .default
        var info: [String: String] = [Self.bundleKey: bundleURL.path]
        switch outcome {
        case .done(let url):
            content.categoryIdentifier = Self.doneCategory
            info[Self.fileKey] = url.path
        case .failed:
            content.categoryIdentifier = Self.failedCategory
        }
        content.userInfo = info

        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                Log.studio.error("Export notification not posted: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    fileprivate func handle(action: String, file: String?, bundle: String?) {
        switch action {
        case Self.revealAction:
            if let file { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file)]) }
        case Self.openAction:
            if let file { NSWorkspace.shared.open(URL(fileURLWithPath: file)) }
        case UNNotificationDefaultActionIdentifier:
            // Body click (done or failed): bring that project's Studio window up.
            if let bundle { StudioLauncher.open(bundleURL: URL(fileURLWithPath: bundle)) }
        default:
            break
        }
    }
}

extension ExportNotifier: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // Posting already applied the mode; show it even if the app turned active meanwhile.
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = response.actionIdentifier
        let info = response.notification.request.content.userInfo
        let file = info[Self.fileKey] as? String
        let bundle = info[Self.bundleKey] as? String
        Task { @MainActor in
            ExportNotifier.shared.handle(action: action, file: file, bundle: bundle)
            completionHandler()
        }
    }
}
