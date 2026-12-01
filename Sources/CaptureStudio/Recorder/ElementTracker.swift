import Foundation
import AppKit
import ApplicationServices
import CoreGraphics
import os

/// Pure geometry & privacy rules for Accessibility samples. Unit-tested.
enum ElementFilter {
    /// Editable text roles whose focus rect is logged for typing/caret framing.
    static let editableRoles: Set<String> = [
        "AXTextField", "AXTextArea", "AXComboBox", "AXWebArea",
    ]
    /// Secure password field role/subrole: ALWAYS skipped so neither field nor
    /// caret X-positions ever leak password length.
    static let secureRole = "AXSecureTextField"
    /// A clicked element covering at least this fraction of the captured area is
    /// a whole container/canvas, not a specific control worth framing.
    static let maxClickCoverage = 0.85
    /// Top-level window / pane container roles returned when clicking inside
    /// non-AX-granular apps (e.g. Electron/custom canvases) — never single
    /// controls to lean toward or zoom out to.
    static let ignoredClickRoles: Set<String> = [
        "AXWindow", "AXApplication", "AXScrollArea", "AXSplitGroup",
        "AXWebArea", "AXSheet", "AXDrawer",
    ]
    /// Generic layout container roles: accepted only when small enough to be a
    /// real control (e.g. an icon button wrapped in AXGroup), not a whole pane
    /// or full-width toolbar strip.
    static let containerClickRoles: Set<String> = [
        "AXGroup", "AXList", "AXOutline", "AXTable",
    ]
    static let maxContainerClickCoverage = 0.15
    static let maxContainerClickSide = 0.75

    static func isSecure(role: String?, subrole: String?) -> Bool {
        role == secureRole || subrole == secureRole
    }

    static func isUsableClickRole(_ role: String?, rect: CGRect, in bounds: CGRect) -> Bool {
        guard bounds.width > 0, bounds.height > 0 else { return false }
        let coverage = Double(rect.width * rect.height) / Double(bounds.width * bounds.height)
        guard coverage < maxClickCoverage else { return false }
        if let role {
            if ignoredClickRoles.contains(role) { return false }
            if containerClickRoles.contains(role) {
                let wFrac = Double(rect.width / bounds.width)
                let hFrac = Double(rect.height / bounds.height)
                if coverage >= maxContainerClickCoverage
                    || wFrac >= maxContainerClickSide
                    || hFrac >= maxContainerClickSide {
                    return false
                }
            }
        }
        return true
    }

    static func acceptClick(role: String?, subrole: String?, frame: CGRect,
                            captured: CGRect) -> CGRect? {
        guard !isSecure(role: role, subrole: subrole),
              frame.width > 0, frame.height > 0,
              captured.width > 0, captured.height > 0,
              frame.intersects(captured) else { return nil }
        guard isUsableClickRole(role, rect: frame, in: captured) else { return nil }
        return frame
    }

    static func acceptFocus(role: String?, subrole: String?, frame: CGRect,
                            captured: CGRect) -> CGRect? {
        guard !isSecure(role: role, subrole: subrole),
              let role, editableRoles.contains(role),
              frame.width > 0, frame.height > 0,
              frame.intersects(captured) else { return nil }
        return frame
    }

    /// Native AppKit / TextKit / WebKit text carets report `width == 0`, which
    /// fails `CGRect.intersects`. Validate by `height > 0` + midpoint inside
    /// `captured`, and store `width = max(frame.width, 1)`.
    static func acceptCaret(role: String?, subrole: String?, frame: CGRect,
                            captured: CGRect) -> CGRect? {
        guard !isSecure(role: role, subrole: subrole),
              frame.height > 0,
              captured.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return nil }
        return CGRect(x: frame.minX, y: frame.minY,
                      width: max(frame.width, 1), height: frame.height)
    }
}

/// Deduplicates repeated focus/caret samples (2 pt deadband) while keeping
/// every clicked control. Pure — unit-tested.
struct ElementLog {
    static let moveDeadband = 2.0

    struct Entry: Equatable {
        var hostTime: Double
        var line: ElementLine
    }

    private(set) var entries: [Entry] = []
    private var lastFocus: ElementLine?
    private var lastCaret: ElementLine?

    mutating func noteClick(hostTime: Double, role: String?, frame: CGRect) {
        let line = ElementLine(t: 0, k: .click, role: role,
                               x: Double(frame.minX), y: Double(frame.minY),
                               w: Double(frame.width), h: Double(frame.height))
        entries.append(Entry(hostTime: hostTime, line: line))
    }

    mutating func noteFocus(hostTime: Double, role: String?, frame: CGRect) {
        let line = ElementLine(t: 0, k: .focus, role: role,
                               x: Double(frame.minX), y: Double(frame.minY),
                               w: Double(frame.width), h: Double(frame.height))
        if let prev = lastFocus, Self.sameGeometry(prev, line) { return }
        lastFocus = line
        entries.append(Entry(hostTime: hostTime, line: line))
    }

    mutating func noteCaret(hostTime: Double, role: String?, frame: CGRect) {
        let line = ElementLine(t: 0, k: .caret, role: role,
                               x: Double(frame.minX), y: Double(frame.minY),
                               w: Double(frame.width), h: Double(frame.height))
        if let prev = lastCaret, Self.sameGeometry(prev, line) { return }
        lastCaret = line
        entries.append(Entry(hostTime: hostTime, line: line))
    }

    func lines(anchorHostTime: Double) -> [ElementLine] {
        entries.map {
            var line = $0.line
            line.t = (($0.hostTime - anchorHostTime) * 10_000).rounded() / 10_000
            return line
        }
    }

    private static func sameGeometry(_ a: ElementLine, _ b: ElementLine) -> Bool {
        a.role == b.role
            && abs(a.x - b.x) < moveDeadband
            && abs(a.y - b.y) < moveDeadband
            && abs(a.w - b.w) < moveDeadband
            && abs(a.h - b.h) < moveDeadband
    }
}

/// Optional Accessibility geometry collector during a display recording.
/// Records ONLY AX role strings and global screen-point rectangles of clicked
/// controls, focused text fields, and text carets — never text, titles, labels,
/// values, or secure fields.
///
/// All AX IPC runs on a dedicated `.utility` serial queue with a strict 0.1 s
/// messaging timeout on every handle (`systemWide` AND per-app/per-element) and
/// a busy-drop lock, so a slow or hung app can never stall recording or the
/// 60 Hz pointer sampler.
///
/// Never query our own process from that queue: an AX request whose target is
/// this process is served in-process on the calling thread, i.e. AppKit and
/// SwiftUI accessibility code would run off the main thread and corrupt memory
/// (crashes when clicking the menu-bar item or a HUD while recording). Clicks
/// on our own windows and focus while we are frontmost are handled on the main
/// thread instead (or skipped when that window is not recorded content).
@MainActor
final class ElementTracker {
    private struct PendingClick {
        var hostTime: Double
        var pointer: CGPoint
    }

    private struct State {
        var log = ElementLog()
        var busy = false
        var pendingClick: PendingClick?
        var generation = 0
    }

    private nonisolated static let messagingTimeout: Float = 0.1

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: "dev.wadjakorn.capture-studio.element-tracker",
                                      qos: .utility)
    private var timer: Timer?
    private var monitors: [Any] = []
    private var captured = CGRect.zero
    private var primaryScreenHeight = 0.0
    private(set) var isTracking = false

    func start(captured: CGRect) {
        guard !isTracking else { return }
        isTracking = true
        self.captured = captured
        primaryScreenHeight = Double(NSScreen.screens.first?.frame.height ?? 0)
        state.withLock {
            $0.log = ElementLog()
            $0.busy = false
            $0.pendingClick = nil
            $0.generation += 1
        }

        // 5 Hz focus & caret polling (works even when "Record key presses" is off).
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sampleFocusAndCaret() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let handler: (NSEvent) -> Void = { [weak self] _ in
            Task { @MainActor in self?.sampleClick() }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { event in
            handler(event)
            return event
        }) {
            monitors.append(local)
        }
        sampleFocusAndCaret()
    }

    func stopAndWrite(to url: URL, screenAnchorHostTime: Double) throws {
        guard isTracking else { return }
        let log = halt()
        let lines = log.lines(anchorHostTime: screenAnchorHostTime)
        guard !lines.isEmpty else { return }
        try ElementsCodec.encodeLines(lines).write(to: url, options: .atomic)
    }

    func cancel() {
        _ = halt()
    }

    private func halt() -> ElementLog {
        isTracking = false
        timer?.invalidate()
        timer = nil
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        return state.withLock { s in
            let log = s.log
            s.log = ElementLog()
            s.busy = false
            s.pendingClick = nil
            s.generation += 1
            return log
        }
    }

    private func contentWindowIDs() -> Set<Int> {
        Set(CaptureContentWindows.shared.snapshot
            .filter { $0.isVisible }
            .flatMap { [$0.windowNumber] + $0.sheetNumbers })
    }

    private func sampleClick() {
        guard isTracking else { return }
        let hostTime = EventTracker.nowHostTime()
        let mouse = NSEvent.mouseLocation
        let pointer = CGPoint(x: Double(mouse.x), y: primaryScreenHeight - Double(mouse.y))
        let topWinNum = NSWindow.windowNumber(at: mouse, belowWindowWithWindowNumber: 0)
        let ownPID = ProcessInfo.processInfo.processIdentifier

        // A click on one of our own windows: query in-process on the main
        // thread, and only when that window is recorded content.
        if Self.ownerPID(ofWindow: topWinNum) == ownPID {
            guard contentWindowIDs().contains(topWinNum) else { return }
            let hit = Self.queryClickedElement(at: pointer, captured: captured,
                                               ownPID: ownPID, allowOwn: true)
            if let hit {
                state.withLock { $0.log.noteClick(hostTime: hostTime, role: hit.role, frame: hit.frame) }
            }
            return
        }

        let pending = PendingClick(hostTime: hostTime, pointer: pointer)

        let generation: Int? = state.withLock { s in
            if s.busy {
                // Never drop a click while a 5 Hz focus poll is in flight:
                // latch the latest click to run as soon as the poll completes.
                s.pendingClick = pending
                return nil
            }
            s.busy = true
            return s.generation
        }
        guard let generation else { return }
        runClick(pending, generation: generation)
    }

    private func runClick(_ click: PendingClick, generation: Int) {
        let captured = self.captured
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let state = self.state
        let queue = self.queue

        queue.async {
            Self.drainClick(click, generation: generation, captured: captured,
                            ownPID: ownPID, state: state)
        }
    }

    private nonisolated static func drainClick(
        _ first: PendingClick, generation: Int, captured: CGRect,
        ownPID: Int32, state: OSAllocatedUnfairLock<State>
    ) {
        var current: PendingClick? = first
        while let click = current {
            // Background queue: never our own process (see the type comment).
            let hit = Self.queryClickedElement(at: click.pointer, captured: captured,
                                               ownPID: ownPID, allowOwn: false)
            current = state.withLock { s in
                guard s.generation == generation else { return nil }
                if let hit {
                    s.log.noteClick(hostTime: click.hostTime, role: hit.role, frame: hit.frame)
                }
                if let next = s.pendingClick {
                    s.pendingClick = nil
                    return next
                }
                s.busy = false
                return nil
            }
        }
    }

    private func sampleFocusAndCaret() {
        guard isTracking else { return }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        // We are frontmost: the focused element is ours. Query it in-process on
        // the main thread, and only when the key window is recorded content.
        if NSApp.isActive {
            let keyWinNum = NSApp.keyWindow?.windowNumber ?? 0
            guard contentWindowIDs().contains(keyWinNum) else { return }
            let hostTime = EventTracker.nowHostTime()
            let result = Self.queryFocusAndCaret(captured: captured, ownPID: ownPID,
                                                 allowOwn: true)
            state.withLock { s in
                if let focus = result.focus {
                    s.log.noteFocus(hostTime: hostTime, role: focus.role, frame: focus.frame)
                }
                if let caret = result.caret {
                    s.log.noteCaret(hostTime: hostTime, role: caret.role, frame: caret.frame)
                }
            }
            return
        }
        let generation: Int? = state.withLock { s in
            guard !s.busy else { return nil }
            s.busy = true
            return s.generation
        }
        guard let generation else { return }
        let hostTime = EventTracker.nowHostTime()
        let captured = self.captured
        let state = self.state

        queue.async {
            // Background queue: never our own process (see the type comment).
            let result = Self.queryFocusAndCaret(captured: captured, ownPID: ownPID,
                                                 allowOwn: false)
            let pending: PendingClick? = state.withLock { s in
                guard s.generation == generation else { return nil }
                if let focus = result.focus {
                    s.log.noteFocus(hostTime: hostTime, role: focus.role, frame: focus.frame)
                }
                if let caret = result.caret {
                    s.log.noteCaret(hostTime: hostTime, role: caret.role, frame: caret.frame)
                }
                if let next = s.pendingClick {
                    s.pendingClick = nil
                    return next
                }
                s.busy = false
                return nil
            }
            if let pending {
                Self.drainClick(pending, generation: generation, captured: captured,
                                ownPID: ownPID, state: state)
            }
        }
    }

    /// Owner process of a window, by window number (0 / unknown → nil).
    /// CoreGraphics, safe off the main thread.
    nonisolated static func ownerPID(ofWindow number: Int) -> pid_t? {
        guard number > 0,
              let info = CGWindowListCopyWindowInfo([.optionIncludingWindow],
                                                    CGWindowID(number)) as? [[String: Any]],
              let pid = info.first?[kCGWindowOwnerPID as String] as? Int
        else { return nil }
        return pid_t(pid)
    }

    // MARK: - AX queries (strict 0.1 s timeout per handle)

    private nonisolated static func queryClickedElement(
        at point: CGPoint, captured: CGRect, ownPID: Int32, allowOwn: Bool
    ) -> (role: String?, frame: CGRect)? {
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, messagingTimeout)

        var rawEl: AXUIElement?
        let err = AXUIElementCopyElementAtPosition(sys, Float(point.x), Float(point.y), &rawEl)
        guard err == .success, let el = rawEl else { return nil }
        AXUIElementSetMessagingTimeout(el, messagingTimeout)

        var pid: pid_t = 0
        if AXUIElementGetPid(el, &pid) == .success, pid == ownPID, !allowOwn { return nil }

        let role = copyString(el, kAXRoleAttribute)
        let subrole = copyString(el, kAXSubroleAttribute)
        guard !ElementFilter.isSecure(role: role, subrole: subrole) else { return nil }
        guard let frame = copyFrame(el),
              let accepted = ElementFilter.acceptClick(role: role, subrole: subrole,
                                                       frame: frame, captured: captured)
        else { return nil }
        return (role, accepted)
    }

    private nonisolated static func queryFocusAndCaret(
        captured: CGRect, ownPID: Int32, allowOwn: Bool
    ) -> (focus: (role: String?, frame: CGRect)?, caret: (role: String?, frame: CGRect)?) {
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, messagingTimeout)

        var appRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            sys, kAXFocusedApplicationAttribute as CFString, &appRef) == .success,
              let appObj = appRef,
              CFGetTypeID(appObj) == AXUIElementGetTypeID() else { return (nil, nil) }
        let app = appObj as! AXUIElement
        AXUIElementSetMessagingTimeout(app, messagingTimeout)

        var pid: pid_t = 0
        if AXUIElementGetPid(app, &pid) == .success, pid == ownPID, !allowOwn { return (nil, nil) }

        var elRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            app, kAXFocusedUIElementAttribute as CFString, &elRef) == .success,
              let elObj = elRef,
              CFGetTypeID(elObj) == AXUIElementGetTypeID() else { return (nil, nil) }
        let el = elObj as! AXUIElement
        AXUIElementSetMessagingTimeout(el, messagingTimeout)

        let role = copyString(el, kAXRoleAttribute)
        let subrole = copyString(el, kAXSubroleAttribute)
        guard !ElementFilter.isSecure(role: role, subrole: subrole) else { return (nil, nil) }

        var focusOut: (String?, CGRect)?
        if let frame = copyFrame(el),
           let accepted = ElementFilter.acceptFocus(role: role, subrole: subrole,
                                                    frame: frame, captured: captured) {
            focusOut = (role, accepted)
        }

        var caretOut: (String?, CGRect)?
        var rangeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(
            el, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
           let rangeVal = rangeRef,
           CFGetTypeID(rangeVal) == AXValueGetTypeID() {
            var cfRange = CFRange(location: 0, length: 0)
            // Only treat a collapsed insertion point (length == 0) as a text
            // caret — never a multi-line Cmd+A / drag text selection box.
            if AXValueGetValue(rangeVal as! AXValue, .cfRange, &cfRange),
               cfRange.length == 0 {
                var boundsRef: CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(
                    el, kAXBoundsForRangeParameterizedAttribute as CFString,
                    rangeVal, &boundsRef) == .success,
                   let boundsVal = boundsRef,
                   CFGetTypeID(boundsVal) == AXValueGetTypeID() {
                    var rect = CGRect.zero
                    if AXValueGetValue(boundsVal as! AXValue, .cgRect, &rect),
                       let accepted = ElementFilter.acceptCaret(role: role, subrole: subrole,
                                                                frame: rect, captured: captured) {
                        caretOut = (role, accepted)
                    }
                }
            }
        }
        return (focusOut, caretOut)
    }

    private nonisolated static func copyString(_ el: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    private nonisolated static func copyFrame(_ el: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let pVal = posRef, let sVal = sizeRef,
              CFGetTypeID(pVal) == AXValueGetTypeID(),
              CFGetTypeID(sVal) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        var s = CGSize.zero
        guard AXValueGetValue(pVal as! AXValue, .cgPoint, &p),
              AXValueGetValue(sVal as! AXValue, .cgSize, &s) else { return nil }
        return CGRect(origin: p, size: s)
    }
}
