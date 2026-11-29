import Foundation
import AppKit
import CoreGraphics
import os

/// One on-screen window as the window server lists it. Frame in global screen
/// points, top-left origin.
struct WindowCandidate: Equatable, Sendable {
    var id: Int
    var pid: Int32
    var layer: Int
    var alpha: Double
    var frame: CGRect
}

/// Which window the pointer is over. Pure — unit-tested.
enum ActiveWindow {
    /// Smaller than this (points, either side) is not a window worth framing.
    static let minSide = 50.0
    /// Highest window layer tracked in the scene log: ordinary windows (0)
    /// through floating panels (3) and modal panels/sheets (8). Excludes menu
    /// bar, Dock, status items, popups, and overlays.
    static let maxSceneLayer = 8
    /// Cap tracked windows per sample so pathological workspaces cannot bloat
    /// `windows.jsonl`.
    static let maxTrackedWindows = 24

    /// `candidates` front to back. The first ordinary (layer 0), visible window
    /// of a useful size that contains `pointer` and touches the captured
    /// rectangle. One of our own windows counts only when it is a registered
    /// content window — the rest is recording chrome and is not in the video.
    static func pick(_ candidates: [WindowCandidate], pointer: CGPoint, captured: CGRect,
                     ownPID: Int32, contentIDs: Set<Int>) -> WindowCandidate? {
        for c in candidates {
            guard c.layer == 0, c.alpha > 0,
                  Double(c.frame.width) >= minSide, Double(c.frame.height) >= minSide,
                  c.frame.contains(pointer) else { continue }
            if c.pid == ownPID && !contentIDs.contains(c.id) { continue }
            // The topmost window under the pointer decides; one outside the
            // captured area is "no window" rather than a look further down.
            return c.frame.intersects(captured) ? c : nil
        }
        return nil
    }

    /// Every visible ordinary/panel window (`0...maxSceneLayer`) of useful size
    /// touching `captured`, front to back, capped at `maxTrackedWindows`.
    static func visibleWindows(_ candidates: [WindowCandidate], captured: CGRect,
                               ownPID: Int32, contentIDs: Set<Int>) -> [WindowCandidate] {
        var out: [WindowCandidate] = []
        var seen: Set<Int> = []
        for c in candidates {
            let visible = c.frame.intersection(captured)
            guard c.id > 0, c.layer >= 0, c.layer <= maxSceneLayer, c.alpha > 0,
                  !visible.isNull,
                  Double(visible.width) >= minSide, Double(visible.height) >= minSide else { continue }
            if c.pid == ownPID && !contentIDs.contains(c.id) { continue }
            guard seen.insert(c.id).inserted else { continue }
            out.append(c)
            if out.count >= maxTrackedWindows { break }
        }
        return out
    }
}

/// Diffs the full visible window scene into compact appear/move/disappear/order
/// events. Pure — unit-tested.
struct WindowSceneLog {
    /// Edge/size delta (points) below which a window counts as stationary.
    static let moveDeadband = 2.0

    struct Entry: Equatable {
        var hostTime: Double
        var event: SceneWindowEvent
    }

    private struct Tracked {
        var frame: CGRect
        var layer: Int
    }

    private var active: [Int: Tracked] = [:]
    private var order: [Int] = []
    private(set) var entries: [Entry] = []

    mutating func note(hostTime: Double, windows: [WindowCandidate]) {
        let newOrder = windows.map(\.id)
        let newSet = Set(newOrder)

        // 1. Disappearances.
        for id in order where !newSet.contains(id) {
            active.removeValue(forKey: id)
            entries.append(Entry(hostTime: hostTime, event: .disappear(t: 0, wid: id)))
        }
        var expectedOrder = order.filter { newSet.contains($0) }

        // 2. Appearances and geometry/layer updates.
        for (z, w) in windows.enumerated() {
            if let prev = active[w.id] {
                let moved = abs(Double(prev.frame.minX - w.frame.minX)) >= Self.moveDeadband
                    || abs(Double(prev.frame.minY - w.frame.minY)) >= Self.moveDeadband
                    || abs(Double(prev.frame.width - w.frame.width)) >= Self.moveDeadband
                    || abs(Double(prev.frame.height - w.frame.height)) >= Self.moveDeadband
                if moved || prev.layer != w.layer {
                    active[w.id] = Tracked(frame: w.frame, layer: w.layer)
                    entries.append(Entry(
                        hostTime: hostTime,
                        event: .move(t: 0, wid: w.id,
                                     x: Double(w.frame.minX), y: Double(w.frame.minY),
                                     w: Double(w.frame.width), h: Double(w.frame.height),
                                     layer: w.layer)))
                }
            } else {
                active[w.id] = Tracked(frame: w.frame, layer: w.layer)
                entries.append(Entry(
                    hostTime: hostTime,
                    event: .appear(t: 0, wid: w.id, z: z,
                                   x: Double(w.frame.minX), y: Double(w.frame.minY),
                                   w: Double(w.frame.width), h: Double(w.frame.height),
                                   layer: w.layer)))
                let idx = min(z, expectedOrder.count)
                expectedOrder.insert(w.id, at: idx)
            }
        }

        // 3. Emit one compact z-order line only when surviving/appeared windows
        //    do not already match `newOrder`.
        if expectedOrder != newOrder {
            entries.append(Entry(hostTime: hostTime, event: .order(t: 0, order: newOrder)))
        }
        order = newOrder
    }

    func events(anchorHostTime: Double) -> [SceneWindowEvent] {
        entries.map {
            var ev = $0.event
            ev.t = (($0.hostTime - anchorHostTime) * 10_000).rounded() / 10_000
            return ev
        }
    }
}

/// Keeps a line only when the window or its frame changed. Pure — unit-tested.
struct WindowLog {
    struct Entry: Equatable {
        var hostTime: Double
        var line: WindowLine // t filled in at write time
    }

    private(set) var entries: [Entry] = []

    mutating func note(hostTime: Double, window: WindowCandidate?) {
        let line = window.map {
            WindowLine(t: 0, id: $0.id, x: Double($0.frame.minX), y: Double($0.frame.minY),
                       w: Double($0.frame.width), h: Double($0.frame.height))
        } ?? .none(t: 0)
        if let last = entries.last?.line, last.id == line.id,
           abs(last.x - line.x) < 1, abs(last.y - line.y) < 1,
           abs(last.w - line.w) < 1, abs(last.h - line.h) < 1 { return }
        entries.append(Entry(hostTime: hostTime, line: line))
    }

    /// Lines with `t` relative to `anchorHostTime`.
    func lines(anchorHostTime: Double) -> [WindowLine] {
        entries.map {
            var line = $0.line
            line.t = (($0.hostTime - anchorHostTime) * 10_000).rounded() / 10_000
            return line
        }
    }
}

/// Records which window the pointer is over during a recording (10 Hz, plus
/// shortly after every mouse-down), for the editor's follow camera. Only window
/// number, layer, alpha, owner pid and bounds are read — never a title. Needs
/// no permission beyond Screen Recording. Best-effort: any failure is "no
/// window data", never a failed recording.
///
/// The window-list call runs on a background queue so the main thread — and
/// the 60 Hz pointer sampler on it — never waits for the window server.
@MainActor
final class WindowTracker {
    private struct State {
        var log = WindowLog()
        var sceneLog = WindowSceneLog()
        var lastSceneHostTime = -Double.infinity
        var pendingScene = false
        var busy = false
        var generation = 0
    }

    /// Minimum interval between routine scene-log diffs. `0` diffs on every
    /// 10 Hz timer tick using the already-fetched `CGWindowListCopyWindowInfo`
    /// array (zero extra WindowServer IPC, zero extra bytes when stationary
    /// thanks to `WindowSceneLog.moveDeadband`, and 2× tighter tracking during
    /// window drags).
    private nonisolated static let sceneInterval = 0.0

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: "dev.wadjakorn.capture-studio.window-tracker",
                                      qos: .utility)
    private var timer: Timer?
    private var monitors: [Any] = []
    private var captured = CGRect.zero
    private var primaryScreenHeight = 0.0
    private(set) var isTracking = false

    /// `captured`: the recorded rectangle in global screen points, top-left
    /// origin (`DisplayInfo` origin + point size).
    func start(captured: CGRect) {
        guard !isTracking else { return }
        isTracking = true
        self.captured = captured
        primaryScreenHeight = Double(NSScreen.screens.first?.frame.height ?? 0)
        state.withLock {
            $0.log = WindowLog()
            $0.sceneLog = WindowSceneLog()
            $0.lastSceneHostTime = -Double.infinity
            $0.pendingScene = false
            $0.busy = false
            $0.generation += 1
        }

        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample(forceScene: false) }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        // A click usually changes what is in front; look again once it has.
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let handler: (NSEvent) -> Void = { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                MainActor.assumeIsolated { self?.sample(forceScene: true) }
            }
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
        sample(forceScene: true)
    }

    /// Stops tracking and writes windows.jsonl. Nothing is written when
    /// nothing was seen.
    func stopAndWrite(to url: URL, screenAnchorHostTime: Double) throws {
        guard isTracking else { return }
        let (log, sceneLog) = halt()
        let lines = log.lines(anchorHostTime: screenAnchorHostTime)
        let scene = sceneLog.events(anchorHostTime: screenAnchorHostTime)
        guard !lines.isEmpty || !scene.isEmpty else { return }
        try WindowsCodec.encodeAll(pointer: lines, scene: scene).write(to: url, options: .atomic)
    }

    func cancel() {
        _ = halt()
    }

    private func halt() -> (WindowLog, WindowSceneLog) {
        isTracking = false
        timer?.invalidate()
        timer = nil
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        // A sample still in flight belongs to the old generation and is dropped.
        return state.withLock { s in
            let logs = (s.log, s.sceneLog)
            s.log = WindowLog()
            s.sceneLog = WindowSceneLog()
            s.lastSceneHostTime = -Double.infinity
            s.pendingScene = false
            s.generation += 1
            return logs
        }
    }

    private func sample(forceScene: Bool) {
        guard isTracking else { return }
        let hostTime = EventTracker.nowHostTime()
        let ticket: (generation: Int, captureScene: Bool)? = state.withLock { s in
            if forceScene { s.pendingScene = true }
            guard !s.busy else { return nil }
            s.busy = true
            let captureScene = s.pendingScene || (hostTime - s.lastSceneHostTime >= Self.sceneInterval)
            if captureScene { s.pendingScene = false }
            return (s.generation, captureScene)
        }
        guard let ticket else { return }

        let mouse = NSEvent.mouseLocation
        let pointer = CGPoint(x: Double(mouse.x), y: primaryScreenHeight - Double(mouse.y))
        let captured = self.captured
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let contentIDs = Set(CaptureContentWindows.shared.snapshot
            .filter { $0.isVisible }
            .flatMap { [$0.windowNumber] + $0.sheetNumbers })
        let state = self.state

        queue.async {
            let candidates = Self.onScreenWindows()
            let window = ActiveWindow.pick(candidates, pointer: pointer,
                                           captured: captured, ownPID: ownPID,
                                           contentIDs: contentIDs)
            let visible = ticket.captureScene
                ? ActiveWindow.visibleWindows(candidates, captured: captured,
                                              ownPID: ownPID, contentIDs: contentIDs)
                : nil
            state.withLock { s in
                guard s.generation == ticket.generation else { return }
                s.busy = false
                s.log.note(hostTime: hostTime, window: window)
                if let visible {
                    s.sceneLog.note(hostTime: hostTime, windows: visible)
                    s.lastSceneHostTime = hostTime
                }
            }
        }
    }

    /// On-screen windows front to back. Reads geometry and ownership only.
    private nonisolated static func onScreenWindows() -> [WindowCandidate] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        return list.compactMap { info in
            guard let id = info[kCGWindowNumber as String] as? Int,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return nil }
            let alpha = info[kCGWindowAlpha as String] as? Double ?? 1
            return WindowCandidate(id: id, pid: pid, layer: layer, alpha: alpha, frame: frame)
        }
    }
}
