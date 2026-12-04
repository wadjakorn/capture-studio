import Foundation
import Testing
@testable import CaptureStudio

@Suite struct ExportNotifyPolicyTests {
    @Test func offNeverNotifies() {
        #expect(!ExportNotifyPolicy.shouldNotify(mode: .off, editorVisible: false))
        #expect(!ExportNotifyPolicy.shouldNotify(mode: .off, editorVisible: true))
    }

    @Test func backgroundNotifiesOnlyWhenEditorHidden() {
        #expect(ExportNotifyPolicy.shouldNotify(mode: .background, editorVisible: false))
        #expect(!ExportNotifyPolicy.shouldNotify(mode: .background, editorVisible: true))
    }

    @Test func alwaysNotifies() {
        #expect(ExportNotifyPolicy.shouldNotify(mode: .always, editorVisible: false))
        #expect(ExportNotifyPolicy.shouldNotify(mode: .always, editorVisible: true))
    }

    @Test func defaultModeIsBackground() {
        #expect(ExportNotifyMode.default == .background)
        #expect(ExportNotifyMode(rawValue: "background") == .background)
        #expect(ExportNotifyMode(rawValue: "bogus") == nil)
    }

    @Test func doneContentNamesProjectAndFile() {
        let text = ExportNotifyPolicy.content(
            for: .done(URL(fileURLWithPath: "/tmp/export/Demo.mp4")), projectName: "Demo")
        #expect(text.title == "Export finished")
        #expect(text.body == "Demo → Demo.mp4")
    }

    @Test func failedContentCarriesMessage() {
        let text = ExportNotifyPolicy.content(for: .failed("Disk full"), projectName: "Demo")
        #expect(text.title == "Export failed")
        #expect(text.body == "Demo: Disk full")
    }
}
