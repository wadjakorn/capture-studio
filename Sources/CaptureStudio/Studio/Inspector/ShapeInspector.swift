import SwiftUI

/// Shape overlay inspector — contextual panel shown when a shape block is
/// selected on the canvas or timeline.
struct ShapeInspector: View {
    @ObservedObject var model: StudioModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let block = model.selectedShapeBlock {
                header(block)
                Divider()
                typeSection(block)
                Divider()
                styleSection(block)
            } else {
                inspectorHeading("Shape", "square.on.circle")
                inspectorEmptyState("Select a shape on the canvas or timeline to adjust its type and style.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func header(_ block: ShapeBlock) -> some View {
        HStack(spacing: 6) {
            Text("Shape \(inspectorClock(block.begin)) – \(inspectorClock(block.end))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer()
            Button { model.sendShapeBackward(block.id) } label: {
                Image(systemName: "arrow.down.square")
            }
            .help("Send backward")

            Button { model.bringShapeForward(block.id) } label: {
                Image(systemName: "arrow.up.square")
            }
            .help("Bring forward")

            Button(role: .destructive) { model.removeShapeBlock(block.id) } label: {
                Image(systemName: "trash")
            }
            .help("Delete this shape block")
        }
    }

    private func typeSection(_ block: ShapeBlock) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            inspectorHeading("Type", "square.on.circle")
            Picker("Type", selection: Binding(
                get: { block.kind },
                set: { model.setShapeKind($0) }
            )) {
                ForEach(ShapeKind.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    private func styleSection(_ block: ShapeBlock) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            inspectorHeading("Style", "paintbrush")

            if block.kind == .blur {
                Picker("Blur style", selection: Binding(
                    get: { block.blurStyle },
                    set: { model.setShapeBlurStyle($0) }
                )) {
                    ForEach(ShapeBlurStyle.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                let pct = Int(((block.blurStrength / 0.2) * 100).rounded())
                shapeSlider("Strength", readout: "\(pct)%",
                            value: Binding(get: { block.blurStrength },
                                           set: { model.setShapeBlurStrength($0) }),
                            range: 0.005...0.2)
            } else {
                let fillPct = Int((block.fillOpacity * 100).rounded())
                shapeSlider("Fill opacity",
                            readout: block.fillOpacity <= 0 ? "Off" : "\(max(1, fillPct))%",
                            value: Binding(get: { block.fillOpacity },
                                           set: { model.setShapeFillOpacity($0) }),
                            range: 0...1)
                if block.fillOpacity > 0 {
                    inspectorColorRow("Fill color", hex: block.fillHex) {
                        model.setShapeFillHex($0)
                    }
                }

                let outlinePx = Int((block.strokeWidth * canvasHeight).rounded())
                shapeSlider("Outline",
                            readout: block.strokeWidth <= 0 ? "Off" : "\(max(1, outlinePx)) px",
                            value: Binding(get: { block.strokeWidth },
                                           set: { model.setShapeStrokeWidth($0) }),
                            range: 0...0.1)
                if block.strokeWidth > 0 {
                    inspectorColorRow("Outline color", hex: block.strokeHex) {
                        model.setShapeStrokeHex($0)
                    }
                }

                if block.kind == .rectangle {
                    let radiusPct = Int(((block.cornerRadius / 0.5) * 100).rounded())
                    shapeSlider("Corner radius",
                                readout: "\(radiusPct)%",
                                value: Binding(get: { block.cornerRadius },
                                               set: { model.setShapeCornerRadius($0) }),
                                range: 0...0.5)
                }
            }
        }
    }

    private var canvasHeight: Double {
        let h = model.renderSize.height
        return h > 0 ? Double(h) : 1080
    }

    private func shapeSlider(_ title: String, readout: String,
                             value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        inspectorSlider(title, readout: readout, value: value, range: range) { editing in
            if !editing { model.commitShapeEdit() }
        }
    }
}
