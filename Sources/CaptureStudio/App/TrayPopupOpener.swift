import AppKit

/// Opens (and closes) the MenuBarExtra popup programmatically. SwiftUI has no API for this,
/// so we click the status item's button. This is the ONLY file that knows the
/// private AppKit hierarchy (`NSStatusBarWindow` → `NSStatusBarButton`); keep
/// it that way.
///
/// Unverified: Mac spike S0.3 must confirm `performClick` on that button opens
/// the `.window`-style popup (idle and while recording, with and without other
/// app windows). If it doesn't, the fallback is replacing MenuBarExtra with our
/// own `NSStatusItem` + `NSPopover`, which we can open directly.
@MainActor
enum TrayPopupOpener {
    /// Whether `open()` can succeed right now: the popup is already up or the
    /// status bar button can be located. Lets callers keep their own window
    /// on screen instead of leaving the user with nothing.
    static func canOpen() -> Bool {
        isPopupOpen() || statusItemButton() != nil
    }

    /// Returns false (and logs) when the status button can't be found; callers
    /// should check `canOpen()` first when failing would strand the user.
    @discardableResult
    static func open() -> Bool {
        // performClick toggles: if the popup is already up, a click would close
        // it. Best-effort detection by SwiftUI's private window class name
        // (unverified, S0.3); if the name differs this just never matches and
        // we click as before.
        if isPopupOpen() {
            Log.app.info("TrayPopupOpener: popup already open; not clicking")
            return true
        }
        guard let button = statusItemButton() else {
            Log.app.error("TrayPopupOpener: NSStatusBarButton not found; popup not opened")
            return false
        }
        button.performClick(nil)
        return true
    }

    /// Collapses the popup if it is open — used by popup actions that hand
    /// off to something else on screen (Stop, Record, Preview, Cancel). Toggles
    /// it through the status button so SwiftUI's own open/closed state stays
    /// in sync; only if that button can't be found is the window ordered out
    /// directly. No-op when the popup isn't open (e.g. hotkey path).
    static func closePopup() {
        guard let popup = popupWindow() else { return }
        if let button = statusItemButton() {
            button.performClick(nil)
        } else {
            Log.app.error("TrayPopupOpener: NSStatusBarButton not found; ordering popup out")
            popup.orderOut(nil)
        }
    }

    /// Fits the popup window to its SwiftUI content, keeping the top edge
    /// under the menu bar. SwiftUI's `.window` MenuBarExtra only raises the
    /// window's `contentMinSize` to the content's size (`maxSize` stays
    /// unbounded), so the window grows but never shrinks: after the tall idle
    /// view, the shorter armed/recording views were centred in the old height,
    /// leaving transparent gaps above and below the panel.
    static func fitPopup(toContentHeight height: CGFloat) {
        guard height > 0 else { return }
        guard let window = popupWindow() else {
            // First layout can land before the window is ordered in.
            DispatchQueue.main.async {
                guard let window = popupWindow() else { return }
                fit(window, toContentHeight: height)
            }
            return
        }
        fit(window, toContentHeight: height)
    }

    private static func fit(_ window: NSWindow, toContentHeight height: CGFloat) {
        let content = window.contentRect(forFrameRect: window.frame)
        guard abs(content.height - height) > 0.5 else { return }
        let target = NSRect(x: content.minX, y: content.maxY - height,
                            width: content.width, height: height)
        window.setFrame(window.frameRect(forContentRect: target), display: true)
    }

    /// Whether the MenuBarExtra popup is on screen (best-effort, see `open()`).
    static func isPopupOpen() -> Bool { popupWindow() != nil }

    /// The visible MenuBarExtra `.window` popup, matched by SwiftUI's private
    /// window class name.
    private static func popupWindow() -> NSWindow? {
        NSApp.windows.first {
            $0.isVisible && String(describing: type(of: $0)).contains("MenuBarExtraWindow")
        }
    }

    private static func statusItemButton() -> NSButton? {
        let statusWindows = NSApp.windows.filter {
            String(describing: type(of: $0)).contains("NSStatusBarWindow")
        }
        for window in statusWindows {
            if let button = findStatusButton(in: window.contentView) { return button }
        }
        return nil
    }

    private static func findStatusButton(in view: NSView?) -> NSButton? {
        guard let view else { return nil }
        if let button = view as? NSButton, isStatusBarButton(button) { return button }
        for subview in view.subviews {
            if let found = findStatusButton(in: subview) { return found }
        }
        return nil
    }

    private static func isStatusBarButton(_ button: NSButton) -> Bool {
        if let cls = NSClassFromString("NSStatusBarButton"), button.isKind(of: cls) { return true }
        return String(describing: type(of: button)).contains("NSStatusBarButton")
    }
}
