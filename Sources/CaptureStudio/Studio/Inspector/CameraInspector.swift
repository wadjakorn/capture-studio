import SwiftUI

/// Camera layout, moves, and appearance inspector — the "Camera" rail tab.
struct CameraInspector: View {
    @ObservedObject var model: StudioModel

    /// The layout the picker edits: the selected block's when one is selected,
    /// the home layout when no layout blocks exist, or the playhead's active
    /// layout (read-only) when layout blocks exist but none is selected.
    private var layoutBinding: Binding<CameraLayout> {
        Binding(
            get: {
                if let block = model.selectedLayoutBlock { return block.layout }
                return model.layoutBlocks.isEmpty ? model.cameraHomeLayout : model.layoutAtPlayhead
            },
            set: { newValue in
                if let id = model.selectedLayoutBlockID { model.setLayoutBlockLayout(id, newValue) }
                else if model.layoutBlocks.isEmpty { model.setHomeLayout(newValue) }
            })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !model.hasCameraTrack {
                inspectorHeading("Camera", "video")
                inspectorEmptyState("No camera was recorded in this clip.")
            } else {
                layoutSection
                Divider()
                movesSection
                Divider()
                lookSection
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 1. Layout

    private var layoutSection: some View {
        let isBlock = model.selectedLayoutBlockID != nil
        let canEditLayout = isBlock || model.layoutBlocks.isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            inspectorHeading(isBlock ? "Layout (this block)" : (model.layoutBlocks.isEmpty ? "Layout (default)" : "Layout"),
                             "rectangle.on.rectangle")

            Picker("Layout", selection: layoutBinding) {
                ForEach(CameraLayout.allCases, id: \.self) { layout in
                    Label(layout.label, systemImage: layout.symbol).tag(layout)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .disabled(!canEditLayout)
            .help(isBlock
                  ? "Frame layout for the selected layout block"
                  : (model.layoutBlocks.isEmpty
                     ? "Default frame layout for this clip"
                     : "Select a layout block on the timeline to change its layout"))

            if !canEditLayout {
                inspectorNote("Select a layout block on the timeline to change its layout.")
            }

            HStack(spacing: 8) {
                Button { model.addLayoutBlock() } label: {
                    Label("Add layout block", systemImage: "rectangle.stack.badge.plus")
                }
                .disabled(!model.canAddLayoutBlock)
                .help("Add a layout block at the playhead")

                if let id = model.selectedLayoutBlockID {
                    Button(role: .destructive) {
                        model.removeLayoutBlock(id)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .help("Delete the selected layout block")
                }
            }

            if !model.canAddLayoutBlock {
                inspectorNote("Timeline is full — delete or shorten a layout block to add another.")
            }
        }
    }

    // MARK: - 2. Camera moves

    private var movesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            inspectorHeading("Camera moves", "arrow.up.and.down.and.arrow.left.and.right")

            HStack(spacing: 8) {
                Button { model.addBlock() } label: {
                    Label("Add move at playhead", systemImage: "plus.rectangle")
                }
                .disabled(!model.layoutAtPlayhead.cameraFloats)
                .help("Add a camera move block at the playhead")

                if let id = model.selectedBlockID {
                    Button(role: .destructive) {
                        model.removeBlock(id)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .help("Delete the selected camera move block")
                }
            }

            if !model.layoutAtPlayhead.cameraFloats {
                inspectorNote("Only available when the camera floats at the playhead.")
            }
        }
    }

    // MARK: - 3. Camera look

    private var lookSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            inspectorHeading("Camera look", "video")

            styleSlider("Zoom",
                        readout: String(format: "%.1f×", model.cameraZoom),
                        value: Binding(get: { model.cameraZoom },
                                       set: { model.setCameraZoom($0) }),
                        range: 1.0...4.0, model: model)

            Picker("Shape", selection: Binding(
                get: { model.cameraShape },
                set: { model.setCameraShape($0) }
            )) {
                ForEach(CameraShape.allCases, id: \.self) { shape in
                    Text(shape.displayName).tag(shape)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack(spacing: 8) {
                Button {
                    model.rotateCamera()
                } label: {
                    Label("Rotate", systemImage: "rotate.right")
                }
                .help("Rotate camera 90° clockwise")
                if model.cameraRotation != 0 {
                    Text("\(model.cameraRotation)°")
                        .font(.caption).monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            if model.cameraShape == .rectangle {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Aspect").font(.caption).foregroundStyle(.secondary)
                    Picker("Aspect", selection: Binding(
                        get: { model.cameraAspect },
                        set: { model.setCameraAspect($0) }
                    )) {
                        ForEach(CameraAspect.allCases, id: \.self) { a in
                            Text(a.displayName).tag(a)
                        }
                    }
                    .labelsHidden()
                }

                let cornerPct = Int((model.cameraCornerRadius * 100).rounded())
                styleSlider("Corner radius",
                            readout: "\(cornerPct)%",
                            value: Binding(get: { model.cameraCornerRadius },
                                           set: { model.setCameraCornerRadius($0) }),
                            range: 0...1, model: model)
            }

            let borderPct = Int(((model.cameraBorderWidth / 0.1) * 100).rounded())
            styleSlider("Border",
                        readout: model.cameraBorderWidth <= 0 ? "Off" : "\(max(1, borderPct))%",
                        value: Binding(get: { model.cameraBorderWidth },
                                       set: { model.setCameraBorderWidth($0) }),
                        range: 0...0.1, model: model)

            if model.cameraBorderWidth > 0 {
                inspectorColorRow("Border color", hex: model.cameraBorderHex) {
                    model.setCameraBorderHex($0)
                }
            }

            inspectorToggleRow("Drop shadow", isOn: Binding(
                get: { model.cameraShadow },
                set: { model.setCameraShadow($0) }
            ))

            if model.cameraShadow {
                let shadowPct = Int((model.cameraShadowRadius * 100).rounded())
                styleSlider("Strength",
                            readout: "\(shadowPct)%",
                            value: Binding(get: { model.cameraShadowRadius },
                                           set: { model.setCameraShadowRadius($0) }),
                            range: 0...1, model: model)
            }
        }
    }
}
