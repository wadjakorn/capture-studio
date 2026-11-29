import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Namespace for the two caption-related panels, each its own rail tab:
/// per-block text style (Text tab) and the shared subtitle-track style
/// (Subtitles tab). Selection routes to the matching tab via
/// `InspectorContext.resolve`.
enum CaptionsInspector {

    /// Per-block caption text inspector — add, edit wording, and style the
    /// selected text block. Style controls are hidden when no block is selected.
    struct TextSection: View {
        @ObservedObject var model: StudioModel

        var body: some View {
            VStack(alignment: .leading, spacing: 14) {
                Button { model.addTextBlock() } label: {
                    Label("Add text at playhead", systemImage: "text.badge.plus")
                }
                .buttonStyle(.borderedProminent)
                .help("Add a text block at the playhead")

                Divider()

                if let block = model.selectedTextBlock {
                    blockHeader(block)
                    wordingSection(block)
                    Divider()
                    styleSection(block)
                } else {
                    inspectorEmptyState("Select a text block on the canvas or timeline to edit its wording and style.")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        private func blockHeader(_ block: TextBlock) -> some View {
            HStack(spacing: 6) {
                Text("Block \(inspectorClock(block.begin)) – \(inspectorClock(block.end))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Button { model.sendTextBackward(block.id) } label: {
                    Image(systemName: "arrow.down.square")
                }
                .help("Send backward")

                Button { model.bringTextForward(block.id) } label: {
                    Image(systemName: "arrow.up.square")
                }
                .help("Bring forward")

                Button(role: .destructive) { model.removeTextBlock(block.id) } label: {
                    Image(systemName: "trash")
                }
                .help("Delete this text block")
            }
        }

        private func wordingSection(_ block: TextBlock) -> some View {
            VStack(alignment: .leading, spacing: 6) {
                inspectorHeading("Text", "text.cursor")
                CaptionTextEditor(
                    text: Binding(
                        get: { model.selectedTextBlock?.text ?? "" },
                        set: { if let id = model.selectedTextBlockID { model.setText($0, for: id) } }
                    ),
                    isEnabled: true,
                    focusToken: model.selectedTextBlockID,
                    onSubmit: { model.commitTextEdit() },
                    onCancel: { model.deselectAll() }
                )
                .frame(maxWidth: .infinity, minHeight: 56)
                .overlay(RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(.secondary.opacity(0.3), lineWidth: 1))
                .help("Edit caption text · Shift+Return for a new line")

                inspectorNote("Shift+Return for a new line.")
            }
        }

        private func styleSection(_ block: TextBlock) -> some View {
            VStack(alignment: .leading, spacing: 10) {
                inspectorHeading("Style", "textformat")

                Picker("Font", selection: Binding(
                    get: { block.fontName },
                    set: { model.setTextFontName($0) }
                )) {
                    ForEach(inspectorFontFamilies, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()

                Picker("Weight", selection: Binding(
                    get: { block.fontWeight },
                    set: { model.setTextWeight($0) }
                )) {
                    ForEach(TextWeight.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.menu).labelsHidden()

                Picker("Align", selection: Binding(
                    get: { block.alignment },
                    set: { model.setTextAlignment($0) }
                )) {
                    Image(systemName: "text.alignleft").tag(TextAlignmentH.leading)
                    Image(systemName: "text.aligncenter").tag(TextAlignmentH.center)
                    Image(systemName: "text.alignright").tag(TextAlignmentH.trailing)
                }
                .pickerStyle(.segmented).labelsHidden()

                textSizeRow(block)

                inspectorToggleRow("Auto-wrap lines", isOn: Binding(
                    get: { block.autoWrap },
                    set: { model.setTextAutoWrap($0) }
                ))
                if block.autoWrap {
                    let widthPct = Int((block.boxWidth * 100).rounded())
                    styleSliderText("Line width", readout: "\(widthPct)%", value: Binding(
                        get: { block.boxWidth },
                        set: { model.setTextBoxWidth($0) }
                    ), range: 0.05...1.0, model: model)
                }

                inspectorColorRow("Color", hex: block.colorHex) {
                    model.setTextColorHex($0)
                }

                inspectorToggleRow("Background box", isOn: Binding(
                    get: { block.boxEnabled },
                    set: { model.setTextBoxEnabled($0) }
                ))
                if block.boxEnabled {
                    inspectorColorRow("Box color", hex: block.boxHex) {
                        model.setTextBoxHex($0)
                    }
                    let opPct = Int((block.boxOpacity * 100).rounded())
                    styleSliderText("Box opacity", readout: "\(opPct)%", value: Binding(
                        get: { block.boxOpacity },
                        set: { model.setTextBoxOpacity($0) }
                    ), range: 0...1, model: model)
                }

                let outlinePct = Int(((block.strokeWidth / 0.2) * 100).rounded())
                styleSliderText("Outline",
                                readout: block.strokeWidth <= 0 ? "Off" : "\(max(1, outlinePct))%",
                                value: Binding(
                                    get: { block.strokeWidth },
                                    set: { model.setTextStrokeWidth($0) }
                                ), range: 0...0.2, model: model)
                if block.strokeWidth > 0 {
                    inspectorColorRow("Outline color", hex: block.strokeHex) {
                        model.setTextStrokeHex($0)
                    }
                }

                inspectorToggleRow("Shadow", isOn: Binding(
                    get: { block.shadow },
                    set: { model.setTextShadow($0) }
                ))
            }
        }

        /// Font-size control showing rendered px height, with a ±1 px stepper and
        /// slider (`fontSize` is a fraction of canvas height).
        @ViewBuilder
        private func textSizeRow(_ block: TextBlock) -> some View {
            let h = model.renderSize.height > 0 ? model.renderSize.height : 1080
            let minPx = max(1, (0.005 * h).rounded())
            let px = Int((block.fontSize * h).rounded())
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Size").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(px) px").font(.caption).monospacedDigit()
                        .foregroundStyle(.secondary)
                    Stepper("", value: Binding(
                        get: { Double(px) },
                        set: {
                            model.setTextFontSize($0 / h)
                            model.commitTextEdit(coalescing: "textFontSize:\(block.id.uuidString)")
                        }
                    ), in: minPx...(h * 0.5), step: 1)
                    .labelsHidden()
                }
                Slider(value: Binding(
                    get: { block.fontSize },
                    set: { model.setTextFontSize($0) }
                ), in: 0.005...0.2) { editing in
                    if !editing { model.commitTextEdit() }
                }
            }
        }
    }

    /// Shared subtitle-track inspector — import/replace/remove, timing sync, and
    /// shared style across all cues. Timing and style controls are hidden until a
    /// subtitle track is imported.
    struct SubtitleSection: View {
        @ObservedObject var model: StudioModel
        @State private var confirmRemoveSubtitles = false

        var body: some View {
            VStack(alignment: .leading, spacing: 14) {
                if let track = model.subtitles {
                    trackSection(track)
                    Divider()
                    timingSection(track)
                    Divider()
                    styleSection(track.style)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        inspectorHeading("Subtitles", "captions.bubble")
                        HStack(spacing: 8) {
                            Button { pickSubtitleFile() } label: {
                                Label("Import .srt file…", systemImage: "captions.bubble")
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.subtitleState != .idle)
                            .help("Import subtitles from an .srt file")

                            if model.subtitleState != .idle {
                                ProgressView().controlSize(.small)
                            }
                        }
                        inspectorEmptyState("Import an .srt subtitle file to sync timing and style all cues.")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        private func trackSection(_ track: SubtitleTrack) -> some View {
            let count = track.cues.count
            return VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    inspectorHeading("Track", "captions.bubble")
                    Spacer()
                    Text(count == 1 ? "1 cue" : "\(count) cues")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    Button { pickSubtitleFile() } label: {
                        Label("Replace…", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(model.subtitleState != .idle)
                    .help("Replace the subtitle track with another .srt file")

                    Button(role: .destructive) { confirmRemoveSubtitles = true } label: {
                        Label("Remove", systemImage: "trash")
                    }
                    .disabled(model.subtitleState != .idle)
                    .help("Remove subtitles from this project")
                    .confirmationDialog("Remove subtitles?", isPresented: $confirmRemoveSubtitles,
                                        titleVisibility: .visible) {
                        Button("Remove Subtitles", role: .destructive) { model.removeSubtitles() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("This removes the imported subtitle track from this project.")
                    }

                    if model.subtitleState != .idle {
                        ProgressView().controlSize(.small)
                    }
                }

                inspectorToggleRow("Position on canvas", isOn: Binding(
                    get: { model.subtitleSelected },
                    set: { model.selectSubtitles($0) }
                ))
                .disabled(model.subtitleState != .idle)
                .help("Drag the subtitle box on the canvas to reposition all cues")

                inspectorNote("Scrub to a subtitle, then drag the box on the canvas to reposition it.")
            }
        }

        private func timingSection(_ track: SubtitleTrack) -> some View {
            VStack(alignment: .leading, spacing: 8) {
                inspectorHeading("Timing", "clock")

                HStack(spacing: 6) {
                    Text("Offset (s)").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    TextField("", value: Binding(
                        get: { model.subtitles?.offset ?? track.offset },
                        set: { model.setSubtitleOffset($0) }
                    ), format: .number.precision(.fractionLength(2)))
                        .frame(width: 64)
                        .multilineTextAlignment(.trailing)
                        .textFieldStyle(.roundedBorder)
                    Stepper("", value: Binding(
                        get: { model.subtitles?.offset ?? track.offset },
                        set: { model.setSubtitleOffset($0) }
                    ), in: -86_400...86_400, step: 0.1)
                        .labelsHidden()
                }

                Button("Align first subtitle to playhead") {
                    model.setSubtitleOffsetFromPlayhead()
                }
                .controlSize(.small)
                .help("Shift all subtitles so the first cue starts at the current playhead")

                inspectorNote("SRT made from the raw (untrimmed) video? Nudge or align the first cue to re-sync.")
            }
            .disabled(model.subtitleState != .idle)
        }

        private func styleSection(_ style: SubtitleStyle) -> some View {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    inspectorHeading("Style", "textformat")
                    inspectorNote("Applies to all subtitles.")
                }

                Picker("Font", selection: Binding(
                    get: { style.fontName },
                    set: { model.setSubtitleFontName($0) }
                )) {
                    ForEach(inspectorFontFamilies, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()

                Picker("Weight", selection: Binding(
                    get: { style.fontWeight },
                    set: { model.setSubtitleWeight($0) }
                )) {
                    ForEach(TextWeight.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.menu).labelsHidden()

                Picker("Align", selection: Binding(
                    get: { style.alignment },
                    set: { model.setSubtitleAlignment($0) }
                )) {
                    Image(systemName: "text.alignleft").tag(TextAlignmentH.leading)
                    Image(systemName: "text.aligncenter").tag(TextAlignmentH.center)
                    Image(systemName: "text.alignright").tag(TextAlignmentH.trailing)
                }
                .pickerStyle(.segmented).labelsHidden()

                subtitleSizeRow(style)

                let widthPct = Int((style.boxWidth * 100).rounded())
                styleSliderSubtitle("Line width", readout: "\(widthPct)%", value: Binding(
                    get: { style.boxWidth },
                    set: { model.setSubtitleBoxWidth($0) }
                ), range: 0.05...1.0, model: model)

                inspectorColorRow("Color", hex: style.colorHex) {
                    model.setSubtitleColorHex($0)
                }

                inspectorToggleRow("Background box", isOn: Binding(
                    get: { style.boxEnabled },
                    set: { model.setSubtitleBoxEnabled($0) }
                ))
                if style.boxEnabled {
                    inspectorColorRow("Box color", hex: style.boxHex) {
                        model.setSubtitleBoxHex($0)
                    }
                    let opPct = Int((style.boxOpacity * 100).rounded())
                    styleSliderSubtitle("Box opacity", readout: "\(opPct)%", value: Binding(
                        get: { style.boxOpacity },
                        set: { model.setSubtitleBoxOpacity($0) }
                    ), range: 0...1, model: model)
                }

                let outlinePct = Int(((style.strokeWidth / 0.2) * 100).rounded())
                styleSliderSubtitle("Outline",
                                    readout: style.strokeWidth <= 0 ? "Off" : "\(max(1, outlinePct))%",
                                    value: Binding(
                                        get: { style.strokeWidth },
                                        set: { model.setSubtitleStrokeWidth($0) }
                                    ), range: 0...0.2, model: model)
                if style.strokeWidth > 0 {
                    inspectorColorRow("Outline color", hex: style.strokeHex) {
                        model.setSubtitleStrokeHex($0)
                    }
                }

                inspectorToggleRow("Shadow", isOn: Binding(
                    get: { style.shadow },
                    set: { model.setSubtitleShadow($0) }
                ))
            }
            .disabled(model.subtitleState != .idle)
        }

        @ViewBuilder
        private func subtitleSizeRow(_ style: SubtitleStyle) -> some View {
            let h = model.renderSize.height > 0 ? model.renderSize.height : 1080
            let px = Int((style.fontSize * h).rounded())
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Size").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(px) px").font(.caption).monospacedDigit()
                        .foregroundStyle(.secondary)
                    Stepper("", value: Binding(
                        get: { Double(px) },
                        set: {
                            model.setSubtitleFontSize($0 / h)
                            model.commitSubtitleEdit(coalescing: "subtitleFontSize")
                        }
                    ), in: max(1, (0.01 * h).rounded())...(h * 0.5), step: 1)
                    .labelsHidden()
                }
                Slider(value: Binding(
                    get: { style.fontSize },
                    set: { model.setSubtitleFontSize($0) }
                ), in: 0.01...0.2) { editing in
                    if !editing { model.commitSubtitleEdit() }
                }
            }
        }

        /// Pick a `.srt` file and apply it as the subtitle track.
        private func pickSubtitleFile() {
            let panel = NSOpenPanel()
            if let srt = UTType(filenameExtension: "srt") {
                panel.allowedContentTypes = [srt, .text]
            } else {
                panel.allowedContentTypes = [.text]
            }
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = false
            if panel.runModal() == .OK, let url = panel.url {
                model.importSubtitles(from: url)
            }
        }
    }
}
