import Testing
import Foundation
import CoreGraphics
@testable import CaptureStudio

struct ElementCaptureTests {
    @Test func modeMatrix() {
        #expect(ElementCapture.mode(wanted: true, permission: .granted, cameraMain: true) == nil)
        #expect(ElementCapture.mode(wanted: false, permission: .granted, cameraMain: false) == .off)
        #expect(ElementCapture.mode(wanted: true, permission: .granted, cameraMain: false) == .on)
        #expect(ElementCapture.mode(wanted: true, permission: .denied, cameraMain: false) == .noPermission)
        #expect(ElementCapture.mode(wanted: true, permission: .notDetermined, cameraMain: false) == .noPermission)
    }

    @Test func permissionStatusAndAllowAction() {
        #expect(AccessibilityPermission.status(trusted: true, requested: false) == .granted)
        #expect(AccessibilityPermission.status(trusted: true, requested: true) == .granted)
        #expect(AccessibilityPermission.status(trusted: false, requested: false) == .notDetermined)
        #expect(AccessibilityPermission.status(trusted: false, requested: true) == .denied)

        #expect(AccessibilityPermission.allowAction(for: .granted) == .init(request: false, openSettings: false))
        #expect(AccessibilityPermission.allowAction(for: .notDetermined) == .init(request: true, openSettings: false))
        #expect(AccessibilityPermission.allowAction(for: .denied) == .init(request: true, openSettings: true))
        #expect(AccessibilityPermission.allowAction(for: .unknown) == .init(request: true, openSettings: true))
    }

    @Test func elementDataDerivation() {
        #expect(ElementData.of(meta: nil, hasElementEvents: true) == .recorded)
        #expect(ElementData.of(meta: "on", hasElementEvents: false) == .recorded)
        #expect(ElementData.of(meta: "off", hasElementEvents: false) == .off)
        #expect(ElementData.of(meta: "noPermission", hasElementEvents: false) == .noPermission)
        #expect(ElementData.of(meta: nil, hasElementEvents: false) == .none)
    }

    @Test func elementsCodecRoundTripAndPrivacySchema() throws {
        let lines = [
            ElementLine(t: 1.25, k: .click, role: "AXButton", x: 100, y: 200, w: 120, h: 32),
            ElementLine(t: 2.0, k: .focus, role: "AXTextArea", x: 50, y: 80, w: 900, h: 600),
            ElementLine(t: 2.4, k: .caret, role: "AXTextArea", x: 112, y: 120, w: 1, h: 18),
        ]
        let data = try ElementsCodec.encodeLines(lines)
        let text = String(data: data, encoding: .utf8)!
        // Schema contains ONLY geometry + role keys — zero text/title/label/value fields.
        for forbidden in ["title", "label", "value", "text", "description", "pid"] {
            #expect(!text.contains("\"\(forbidden)\""))
        }
        let decoded = ElementsCodec.decodeLines(data)
        #expect(decoded == lines)

        // Tolerant decode skips malformed lines.
        let mixed = Data((text + "{broken json\n\n").utf8)
        #expect(ElementsCodec.decodeLines(mixed) == lines)
    }

    @Test func secureFieldsAlwaysRejectedAndZeroWidthCaretsAccepted() {
        let captured = CGRect(x: 0, y: 0, width: 1440, height: 900)
        // Secure password fields are rejected by role AND subrole for click, focus, and caret.
        #expect(ElementFilter.acceptClick(role: "AXSecureTextField", subrole: nil,
                                          frame: CGRect(x: 100, y: 100, width: 200, height: 30),
                                          captured: captured) == nil)
        #expect(ElementFilter.acceptFocus(role: "AXTextField", subrole: "AXSecureTextField",
                                          frame: CGRect(x: 100, y: 100, width: 200, height: 30),
                                          captured: captured) == nil)
        #expect(ElementFilter.acceptCaret(role: "AXTextField", subrole: "AXSecureTextField",
                                          frame: CGRect(x: 120, y: 105, width: 0, height: 18),
                                          captured: captured) == nil)

        // Native macOS text carets report width == 0 → MUST be accepted with width = max(w, 1).
        let caret = ElementFilter.acceptCaret(role: "AXTextArea", subrole: nil,
                                              frame: CGRect(x: 320, y: 400, width: 0, height: 18),
                                              captured: captured)
        #expect(caret == CGRect(x: 320, y: 400, width: 1, height: 18))

        // Out-of-bounds or zero-height caret is rejected.
        #expect(ElementFilter.acceptCaret(role: "AXTextArea", subrole: nil,
                                          frame: CGRect(x: 320, y: 400, width: 0, height: 0),
                                          captured: captured) == nil)
        #expect(ElementFilter.acceptCaret(role: "AXTextArea", subrole: nil,
                                          frame: CGRect(x: -50, y: 400, width: 0, height: 18),
                                          captured: captured) == nil)

        // Oversized clicked container (>=85%) is rejected; normal button accepted.
        #expect(ElementFilter.acceptClick(role: "AXGroup", subrole: nil,
                                          frame: CGRect(x: 0, y: 0, width: 1400, height: 850),
                                          captured: captured) == nil)
        #expect(ElementFilter.acceptClick(role: "AXButton", subrole: nil,
                                          frame: CGRect(x: 200, y: 300, width: 140, height: 36),
                                          captured: captured) != nil)
    }

    @Test func elementLogDeadbandAndRelativeTimestamps() {
        var log = ElementLog()
        log.noteFocus(hostTime: 100.0, role: "AXTextArea", frame: CGRect(x: 10, y: 20, width: 500, height: 400))
        // Sub-2pt jitter is dropped.
        log.noteFocus(hostTime: 100.2, role: "AXTextArea", frame: CGRect(x: 11, y: 21, width: 500, height: 400))
        // >= 2pt move is kept.
        log.noteCaret(hostTime: 100.4, role: "AXTextArea", frame: CGRect(x: 50, y: 60, width: 1, height: 16))
        log.noteCaret(hostTime: 100.6, role: "AXTextArea", frame: CGRect(x: 51, y: 60, width: 1, height: 16))
        log.noteCaret(hostTime: 100.8, role: "AXTextArea", frame: CGRect(x: 58, y: 60, width: 1, height: 16))
        log.noteClick(hostTime: 101.0, role: "AXButton", frame: CGRect(x: 300, y: 300, width: 100, height: 32))

        let lines = log.lines(anchorHostTime: 100.0)
        #expect(lines.count == 4)
        #expect(lines.map(\.k) == [.focus, .caret, .caret, .click])
        #expect(abs(lines[3].t - 1.0) < 1e-6)
    }

    @Test func projectMetaElementCaptureRoundTrip() throws {
        let meta = ProjectMeta(
            app: AppInfo(version: "1.0", macOSVersion: "15.0"),
            display: DisplayInfo.synthetic(width: 1920, height: 1080),
            tracks: [],
            recordedAt: Date(timeIntervalSince1970: 1_700_000_000),
            mainSource: "display",
            keyCapture: "off",
            elementCapture: "on"
        )
        let data = try JSONEncoder().encode(meta)
        let back = try JSONDecoder().decode(ProjectMeta.self, from: data)
        #expect(back.elementCapture == "on")
        #expect(back.keyCapture == "off")
    }

    @Test func clickFilterRejectsWindowAndLargeContainerRoles() {
        let captured = CGRect(x: 0, y: 0, width: 1352, height: 878)
        // Whole-window fallback clicks (e.g. Electron) must never pass as clicked controls.
        #expect(ElementFilter.acceptClick(role: "AXWindow", subrole: nil,
                                          frame: CGRect(x: 200, y: 120, width: 763, height: 584),
                                          captured: captured) == nil)
        #expect(ElementFilter.acceptClick(role: "AXScrollArea", subrole: nil,
                                          frame: CGRect(x: 100, y: 100, width: 300, height: 400),
                                          captured: captured) == nil)
        // Large AXList / full-width AXGroup toolbar strip rejected, small icon AXGroup accepted.
        #expect(ElementFilter.acceptClick(role: "AXList", subrole: nil,
                                          frame: CGRect(x: 200, y: 200, width: 687, height: 348),
                                          captured: captured) == nil)
        #expect(ElementFilter.acceptClick(role: "AXGroup", subrole: nil,
                                          frame: CGRect(x: 0, y: 0, width: 1352, height: 32),
                                          captured: captured) == nil)
        #expect(ElementFilter.acceptClick(role: "AXGroup", subrole: nil,
                                          frame: CGRect(x: 400, y: 300, width: 24, height: 24),
                                          captured: captured) != nil)
        #expect(ElementFilter.acceptClick(role: "AXButton", subrole: nil,
                                          frame: CGRect(x: 350, y: 137, width: 80, height: 28),
                                          captured: captured) != nil)
    }
}
