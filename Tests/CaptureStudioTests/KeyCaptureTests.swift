import Testing
import Foundation
import IOKit.hid
@testable import CaptureStudio

/// Key presses are recorded only when the user asked for it and macOS allows
/// it — and then only when a key was pressed, never which.
@Suite struct KeyCaptureTests {
    @Test func aRecordingKeepsKeysOnlyWhenTickedAndAllowed() {
        #expect(KeyCapture.mode(wanted: false, permission: .granted, cameraMain: false) == .off)
        #expect(KeyCapture.mode(wanted: false, permission: .denied, cameraMain: false) == .off)
        #expect(KeyCapture.mode(wanted: true, permission: .granted, cameraMain: false) == .on)
        for status in [PermissionStatus.denied, .notDetermined, .unknown] {
            #expect(KeyCapture.mode(wanted: true, permission: status, cameraMain: false)
                    == .noPermission)
        }
        // Camera-main recordings track no events at all.
        #expect(KeyCapture.mode(wanted: true, permission: .granted, cameraMain: true) == nil)
    }

    @Test func inputMonitoringStatusMapsFromTheSystem() {
        #expect(InputMonitoring.status(kIOHIDAccessTypeGranted) == .granted)
        #expect(InputMonitoring.status(kIOHIDAccessTypeDenied) == .denied)
        #expect(InputMonitoring.status(kIOHIDAccessTypeUnknown) == .notDetermined)
    }

    @Test func inputMonitoringAllowActionRegistersBeforeOpeningSettings() {
        #expect(InputMonitoring.allowAction(for: .granted) == .init(request: false, openSettings: false))
        #expect(InputMonitoring.allowAction(for: .notDetermined) == .init(request: true, openSettings: false))
        #expect(InputMonitoring.allowAction(for: .denied) == .init(request: true, openSettings: true))
        #expect(InputMonitoring.allowAction(for: .unknown) == .init(request: true, openSettings: true))
    }

    @Test func keyLinesHoldNoKeyCode() throws {
        // The tracker observes keys only when asked to…
        #expect(!EventTracker.observesKeys(recordKeys: false))
        #expect(EventTracker.observesKeys(recordKeys: true))
        // …and what it writes for a key press is the time and the modifiers.
        let line = EventTracker.keyLine(x: 10, y: 20, mods: ["cmd"])
        #expect(line.keyCode == nil && line.e == .key)
        let text = String(decoding: try EventsCodec.encodeLines([line]), as: UTF8.self)
        #expect(!text.contains("keyCode"))
        #expect(text.contains("\"mods\""))
        // Clips from earlier versions (with key codes) still read.
        let old = Data(#"{"t":1,"e":"key","x":0,"y":0,"keyCode":12,"mods":["shift"]}"#.utf8 + [0x0A])
        #expect(try EventsCodec.decodeLines(old).first?.keyCode == 12)
    }

    @Test func theProjectSaysWhatWasDoneAboutKeys() throws {
        let display = DisplayInfo(displayID: 1, pixelWidth: 100, pixelHeight: 100, pointWidth: 100,
                                  pointHeight: 100, scaleFactor: 1, originX: 0, originY: 0)
        func meta(_ keys: String?) -> ProjectMeta {
            ProjectMeta(app: AppInfo(version: "t", macOSVersion: "t"), display: display, tracks: [],
                        recordedAt: Date(timeIntervalSince1970: 0), keyCapture: keys)
        }
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        for keys in ["off", "noPermission", "on"] {
            let back = try decoder.decode(ProjectMeta.self, from: encoder.encode(meta(keys)))
            #expect(back.keyCapture == keys)
        }
        // Not written when unknown; a file without it (or with an odd value) reads.
        let plain = try encoder.encode(meta(nil))
        #expect(!String(decoding: plain, as: UTF8.self).contains("keyCapture"))
        #expect(try decoder.decode(ProjectMeta.self, from: plain).keyCapture == nil)
        let odd = String(decoding: try encoder.encode(meta("on")), as: UTF8.self)
            .replacingOccurrences(of: "\"on\"", with: "7")
        #expect(try decoder.decode(ProjectMeta.self, from: Data(odd.utf8)).keyCapture == nil)
    }

    @Test func theEditorKnowsWhyAClipHasNoTyping() {
        #expect(KeyData.of(meta: "on", hasKeyEvents: true) == .recorded)
        #expect(KeyData.of(meta: nil, hasKeyEvents: true) == .recorded)      // an older clip
        #expect(KeyData.of(meta: "off", hasKeyEvents: false) == .off)
        #expect(KeyData.of(meta: "noPermission", hasKeyEvents: false) == .noPermission)
        #expect(KeyData.of(meta: "on", hasKeyEvents: false) == .recorded)    // on, nothing typed
        #expect(KeyData.of(meta: nil, hasKeyEvents: false) == .none)
        #expect(KeyData.of(meta: "someday", hasKeyEvents: false) == .none)

        #expect(ZoomInspector.keyNote(.recorded) == nil)
        #expect(ZoomInspector.keyNote(.off)?.contains("tick Record key presses") == true)
        #expect(ZoomInspector.keyNote(.noPermission)?.contains("Input Monitoring") == true)
        #expect(ZoomInspector.keyNote(.none) != nil)
        #expect(ZoomInspector.sources(.recorded) == "clicks and typing")
        #expect(ZoomInspector.sources(.recorded, or: true) == "clicks or typing")
        #expect(ZoomInspector.sources(.off) == "clicks")
    }
}
