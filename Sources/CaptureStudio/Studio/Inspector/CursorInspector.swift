import SwiftUI

/// Pointer visibility and click-ring inspector — the "Cursor" rail tab.
struct CursorInspector: View {
    @ObservedObject var model: StudioModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !model.hasCursorData {
                inspectorHeading("Pointer", "cursorarrow")
                inspectorEmptyState("No pointer data in this recording (recorded from a camera, not a display).")
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    inspectorHeading("Pointer", "cursorarrow")

                    inspectorToggleRow("Show pointer", systemImage: "cursorarrow",
                                       isOn: Binding(get: { model.showCursor },
                                                     set: { model.setShowCursor($0) }))
                    .help("Show the recorded pointer on the video")

                    inspectorToggleRow("Highlight clicks (ring)", systemImage: "cursorarrow.click",
                                       isOn: Binding(get: { model.clickFeedback },
                                                     set: { model.setClickFeedback($0) }))
                    .disabled(!model.hasClickData)
                    .help(model.hasClickData
                          ? "Show a ring around each recorded click"
                          : "No clicks were recorded in this clip")

                    if !model.hasClickData {
                        inspectorNote("No clicks were recorded in this clip.")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
