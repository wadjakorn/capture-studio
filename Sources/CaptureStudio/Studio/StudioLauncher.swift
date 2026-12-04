import AppKit
import SwiftUI

/// Whether a bundle may be opened in Studio. Plain (non-actor) type so the
/// rule is unit-testable without the launcher's AppKit glue.
enum StudioOpenEligibility: Equatable {
    case ok
    /// The session is still writing this bundle (arming through finishing).
    case recordingInProgress
    /// The bundle directory is gone (moved, renamed, or deleted since it was
    /// listed/recent).
    case missing
    /// No meta.json — an aborted or crashed recording that can never load.
    case notFinalized

    /// Active-recording is checked first: a bundle mid-recording also lacks
    /// meta.json, and "in progress" is the more accurate answer. Missing comes
    /// before not-finalized: a vanished bundle also lacks meta.json, but
    /// "incomplete" would be the wrong explanation. Paths are compared
    /// standardized so a trailing slash or `..` can't slip past.
    static func evaluate(url: URL, activeRecording: URL?) -> StudioOpenEligibility {
        if let activeRecording,
           activeRecording.standardizedFileURL.path == url.standardizedFileURL.path {
            return .recordingInProgress
        }
        var isDirectory: ObjCBool = false
        if !FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            || !isDirectory.boolValue {
            return .missing
        }
        if !ProjectBundle(url: url).isFinalized { return .notFinalized }
        return .ok
    }
}

/// Remembers when each app window (Studio, Dashboard) last became key, so a
/// Dock-click restore can bring the most recently used one to the front.
/// Minimized windows drop out of `NSApp.orderedWindows`, so stacking order
/// alone can't tell.
@MainActor
enum WindowRecency {
    private static var counter: UInt64 = 0
    private static var stamps: [ObjectIdentifier: UInt64] = [:]

    private static var observers: [ObjectIdentifier: [NSObjectProtocol]] = [:]

    static func track(_ window: NSWindow) {
        let id = ObjectIdentifier(window)
        guard observers[id] == nil else { return }
        if window.isKeyWindow { bump(id) }
        let center = NotificationCenter.default
        observers[id] = [
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window,
                               queue: .main) { _ in
                MainActor.assumeIsolated { bump(id) }
            },
            center.addObserver(forName: NSWindow.willCloseNotification, object: window,
                               queue: .main) { _ in
                MainActor.assumeIsolated { forget(id) }
            },
        ]
    }

    private static func forget(_ id: ObjectIdentifier) {
        stamps[id] = nil
        for token in observers.removeValue(forKey: id) ?? [] {
            NotificationCenter.default.removeObserver(token)
        }
    }

    /// 0 for a window that has never been key.
    static func lastUsed(_ window: NSWindow) -> UInt64 { stamps[ObjectIdentifier(window)] ?? 0 }

    private static func bump(_ id: ObjectIdentifier) {
        counter += 1
        stamps[id] = counter
    }
}

enum StudioWindowPlacement {
    /// Key and frontmost, activating the app.
    case front
    /// Ordered just below the frontmost visible Studio window, without
    /// activating — used when a recording finishes while the user is editing.
    case behindCurrent
}

/// Opens Studio windows imperatively. A SwiftUI WindowGroup + openWindow
/// can't be triggered from the menubar popup reliably — the popup's view
/// is torn down when it closes, so onChange never fires.
@MainActor
enum StudioLauncher {
    private static var controllers: [NSWindowController] = []

    /// True when a Studio window is actually on screen right now. Not
    /// `NSApp.keyWindow` (it's the popup when Stop is pressed) and not plain
    /// `isVisible` (true even on another Space, which would hide a new window
    /// behind something the user can't see).
    static var hasVisibleStudioWindow: Bool { frontmostVisibleStudioWindow != nil }

    private static var frontmostVisibleStudioWindow: NSWindow? {
        let visible = controllers.compactMap(\.window).filter {
            $0.isOnActiveSpace && $0.occlusionState.contains(.visible) && !$0.isMiniaturized
        }
        // orderedWindows is front-to-back; prefer the topmost qualifying one.
        return NSApp.orderedWindows.first(where: { w in visible.contains(where: { $0 === w }) }) ?? visible.first
    }

    /// True when any Studio window is open and not minimized, regardless of
    /// Space or occlusion. Used for Dock reopen: a Studio window covered by
    /// another app or on another Space still counts, because AppKit brings it
    /// forward on the Dock click (unlike `hasVisibleStudioWindow`, which is
    /// about what the user can see right now).
    static var hasOpenStudioWindow: Bool {
        controllers.contains { ($0.window?.isVisible ?? false) && $0.window?.isMiniaturized == false }
    }

    /// True when at least one Studio window is minimized to the Dock — a Dock
    /// click should bring it back rather than open the Dashboard.
    static var hasMiniaturizedStudioWindow: Bool {
        controllers.contains { $0.window?.isMiniaturized == true }
    }

    /// Dock click: restores every minimized Studio window plus the Dashboard
    /// if it is minimized too. Least recently used come back first so the
    /// most recently used ends up frontmost and key. No-op when none is
    /// minimized.
    static func restoreMiniaturizedWindows() {
        var minimized = controllers.compactMap(\.window).filter(\.isMiniaturized)
        if let dashboard = DashboardLauncher.miniaturizedWindow { minimized.insert(dashboard, at: 0) }
        let ordered = ReopenAction.restoreOrder(minimized, lastUsed: WindowRecency.lastUsed)
        guard let mostRecent = ordered.last else { return }
        for window in ordered { window.deminiaturize(nil) }
        mostRecent.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Whether a Studio window currently holds this bundle.
    static func isOpen(_ url: URL) -> Bool { controller(for: url) != nil }

    /// Whether the user can see this project's editor right now: app active,
    /// its Studio window is the main window and not minimized.
    static func isEditorVisible(_ url: URL) -> Bool {
        guard NSApp.isActive, let window = controller(for: url)?.window else { return false }
        return window.isMainWindow && !window.isMiniaturized && window.isVisible
    }

    /// Whether a Studio window identifier (the standardized path it was opened
    /// with) names this bundle. Both sides go through `ProjectLibrary.identity`
    /// so symlinked spellings match — used by `isOpen` AND re-focus, so they
    /// can never disagree.
    nonisolated static func windowIdentifier(_ raw: String, matches url: URL) -> Bool {
        ProjectLibrary.identity(of: URL(fileURLWithPath: raw)) == ProjectLibrary.identity(of: url)
    }

    private static func controller(for url: URL) -> NSWindowController? {
        controllers.first {
            guard let raw = $0.window?.identifier?.rawValue else { return false }
            return windowIdentifier(raw, matches: url)
        }
    }

    /// Shared "Open…" flow (menu popup, Dashboard): pick a .capturestudio package.
    static func promptAndOpen() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = ProjectBundle.defaultRecordingsDirectory()
        panel.allowedContentTypes = [.package]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url,
              url.pathExtension == ProjectBundle.pathExtension else { return }
        open(bundleURL: url)
    }

    static func open(bundleURL: URL, placement: StudioWindowPlacement = .front) {
        Log.studio.info("StudioLauncher.open: \(bundleURL.lastPathComponent, privacy: .public)")
        // Every entry point (Open…, Finder/Dock, Recent, toast, auto-open) funnels
        // through here, so this one check covers them all. Runs before re-focus
        // and before noteOpened: a refused open must not become a recent entry.
        let eligibility = StudioOpenEligibility.evaluate(
            url: bundleURL, activeRecording: RecordingSession.shared?.activeBundleURL)
        guard eligibility == .ok else {
            Log.studio.info("StudioLauncher.open refused: \(String(describing: eligibility), privacy: .public)")
            showRefusal(eligibility)
            return
        }
        // Window identifier = standardized path; lookups compare resolved
        // identities, so trailing slashes, `..` or symlinks can't fool them.
        let windowID = bundleURL.standardizedFileURL.path
        // Re-focus an already-open window for the same bundle.
        if let existing = controller(for: bundleURL) {
            RecentProjectsStore.shared.noteOpened(bundleURL)
            // Behind-current must not steal focus from the window being edited.
            guard placement == .front else { return }
            if existing.window?.isMiniaturized == true { existing.window?.deminiaturize(nil) }
            existing.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hosting = NSHostingController(rootView: StudioView(bundleURL: bundleURL))
        let window = NSWindow(contentViewController: hosting)
        window.identifier = NSUserInterfaceItemIdentifier(windowID)
        window.title = bundleURL.deletingPathExtension().lastPathComponent
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 1000, height: 680))
        window.center()
        window.isReleasedWhenClosed = false

        RecentProjectsStore.shared.noteOpened(bundleURL)

        let controller = NSWindowController(window: window)
        // Dock tile so the window can be minimized/restored; ref-counted so
        // other windows (Dashboard) can share it. Cold launch stays dockless.
        DockPresence.shared.retain()
        controllers.append(controller)
        // Studio is content: let it into the recording (everything else the
        // app shows stays excluded).
        CaptureContentWindows.shared.register(window)
        WindowRecency.track(window)

        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { _ in
            Task { @MainActor in
                CaptureContentWindows.shared.unregister(window)
                controllers.removeAll { $0.window === window }
                DockPresence.shared.release()
            }
        }

        // Resolve the anchor before this window joins the visible set.
        let anchor = placement == .behindCurrent ? frontmostVisibleStudioWindow : nil
        if let anchor, anchor !== window {
            // showWindow would make it key; order in below the anchor instead.
            window.order(.below, relativeTo: anchor.windowNumber)
        } else {
            controller.showWindow(nil)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        Log.studio.info("StudioLauncher: window shown, visible=\(window.isVisible)")
    }

    /// Explains a refused open. The app may be accessory-only with no windows,
    /// so activate first or the alert lands behind the frontmost app.
    private static func showRefusal(_ eligibility: StudioOpenEligibility) {
        let alert = NSAlert()
        switch eligibility {
        case .recordingInProgress: alert.messageText = "This recording is still in progress."
        case .missing: alert.messageText = "This project can't be found. It may have been moved or deleted."
        case .notFinalized: alert.messageText = "This recording is incomplete and can't be opened."
        case .ok: return
        }
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
