import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Reframe (aspect ratio, reposition, framing window) + background inspector —
/// the "Frame" rail tab. Follows the four clarity rules:
/// order = order of the work; hide what doesn't apply; plain names + readouts;
/// no "Soon" placeholder clutter.
struct FrameInspector: View {
    @ObservedObject var model: StudioModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                inspectorHeading("Aspect ratio", "aspectratio")
                Menu {
                    ForEach(CropAspect.allCases, id: \.self) { aspect in
                        Button {
                            model.setCropAspect(aspect)
                        } label: {
                            if model.cropAspect == aspect {
                                Label(aspect.displayName, systemImage: "checkmark")
                            } else {
                                Text(aspect.displayName)
                            }
                        }
                    }
                } label: {
                    Label(model.cropAspect.displayName, systemImage: "aspectratio")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .menuStyle(.button)
                .help("Output frame aspect ratio")
            }

            if model.cropPannable || model.cropAspect == .nineBySixteenTemplate {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    inspectorHeading("Reposition", "hand.draw")

                    if model.cropPannable {
                        inspectorToggleRow("Pan video", systemImage: "hand.draw",
                                           isOn: Binding(get: { model.panVideoMode },
                                                         set: { model.setPanVideoMode($0) }))
                        .help("Drag the canvas to reposition the reframed video")

                        if model.panVideoMode {
                            if !model.cropCanPanNow {
                                inspectorNote("Zoom in above 1.0× to pan this aspect ratio.")
                            } else if !model.zoomBlocks.isEmpty {
                                inspectorNote("Drag the video to reposition it. Auto zoom resumes when Pan video is off.")
                            } else {
                                inspectorNote("Drag the video on the canvas to reposition it.")
                            }
                        }

                        let mag = 1.0 / max(0.2, model.cropZoom)
                        inspectorSlider("Crop zoom",
                                        readout: String(format: "%.1f×", mag),
                                        value: Binding(
                                            get: { 1.0 / max(0.2, model.cropZoom) },
                                            set: { model.setCropZoom(1.0 / max(1.0, $0)) }
                                        ),
                                        range: 1.0...5.0) { editing in
                            if !editing { model.commitCropEdit() }
                        }
                        .help("Zoom into the reframed crop — drag the video to pan")
                    }

                    if model.cropAspect == .nineBySixteenTemplate {
                        inspectorToggleRow("Safe-area guide", systemImage: "rectangle.dashed",
                                           isOn: Binding(get: { model.templateGuideVisible },
                                                         set: { model.templateGuideVisible = $0 }))
                        .help("Show 9:16 reels safe-area guide")
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                inspectorHeading("Framing window", "inset.filled.rectangle")
                inspectorToggleRow("Mask video to a window", systemImage: "inset.filled.rectangle",
                                   isOn: Binding(get: { model.frameEnabled },
                                                 set: { model.setFrameEnabled($0) }))
                .help("Mask the main video to a static rectangle it pans behind")

                if model.frameEnabled {
                    inspectorToggleRow("Show resize handles", systemImage: "slider.horizontal.below.rectangle",
                                       isOn: Binding(get: { model.frameEditMode },
                                                     set: { model.frameEditMode = $0 }))
                    .help("Show framing window resize handles on the canvas")

                    Button { model.resetFrame() } label: {
                        Label("Reset to full center", systemImage: "arrow.uturn.backward")
                    }
                    .help("Reset framing window to full center")
                }
            }

            if model.showsCanvasBackground {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    inspectorHeading("Background", "photo.artframe")
                    backgroundControls
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var backgroundControls: some View {
        Menu {
            Button { model.setCanvasBackground(.black) } label: {
                if model.canvasBackground == .black {
                    Label("Black", systemImage: "checkmark")
                } else { Text("Black") }
            }
            Button { model.setCanvasBackground(.blur) } label: {
                if model.canvasBackground == .blur {
                    Label("Blur", systemImage: "checkmark")
                } else { Text("Blur") }
            }
            Button { pickBackgroundImage() } label: {
                if model.canvasBackground == .image {
                    Label("Photo…", systemImage: "checkmark")
                } else { Text("Photo…") }
            }
        } label: {
            Label(model.canvasBackground.displayName, systemImage: "photo.artframe")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .menuStyle(.button)
        .help("Background fill shown behind the video")

        if model.canvasBackground == .blur {
            let pct = Int(((model.canvasBackgroundBlur / 0.2) * 100).rounded())
            inspectorSlider("Blur amount",
                            readout: "\(pct)%",
                            value: Binding(get: { model.canvasBackgroundBlur },
                                           set: { model.setCanvasBackgroundBlur($0) }),
                            range: 0...0.2) { editing in
                if !editing { model.commitCanvasBackgroundBlur() }
            }
            .help("Background blur strength")
        }

        if model.canvasBackground == .image {
            Button(role: .destructive) { model.deleteBackgroundImage() } label: {
                Label("Remove photo", systemImage: "trash")
            }
        }
    }

    private func pickBackgroundImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            model.uploadBackgroundImage(from: url)
        }
    }
}
