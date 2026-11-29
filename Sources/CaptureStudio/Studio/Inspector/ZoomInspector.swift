import SwiftUI

/// Zoom blocks, top to bottom in the order of the work: make blocks, then for
/// the selected one — what it shows, how close, how it moves, what happens at
/// the picture's edge — and finally "use this everywhere".
///
/// Rules of the panel: a control that does not apply is not shown; one that
/// applies but cannot work yet is shown disabled with the reason, and the way
/// out, right next to it.
struct ZoomInspector: View {
    @ObservedObject var model: StudioModel
    /// Blocks exist: confirm before auto zoom replaces them all.
    @State private var confirmReplaceAll = false
    /// The last auto zoom found no clicks or typing in range.
    @State private var autoZoomFoundNothing = false
    /// The zoom blocks changed while the video was analysed; nothing was replaced.
    @State private var autoZoomSkipped = false
    /// Popover choosing which settings to copy to all blocks.
    @State private var showApplyAllPopover = false
    @State private var applyShow = true
    @State private var applyZoom = true
    @State private var applyMotion = true
    @State private var applyEdge = true

    private func runAutoZoom(_ scope: AutoZoomScope) {
        autoZoomFoundNothing = false
        autoZoomSkipped = false
        Task {
            let outcome = await model.runAutoZoom(scope: scope)
            autoZoomFoundNothing = outcome == .nothingFound
            autoZoomSkipped = outcome == .editedMeanwhile
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            create
            Divider()
            if let block = model.selectedZoomBlock {
                blockHeader(block)
                showSection
                storySection
                zoomSection(block)
                motionSection
                edgeSection
                Divider()
                Button { showApplyAllPopover = true } label: {
                    Label("Apply to all blocks…", systemImage: "square.on.square")
                }
                .help("Choose which settings from this block to copy to every zoom block.")
                .popover(isPresented: $showApplyAllPopover, arrowEdge: .bottom) {
                    applyToAllPopover(block)
                }
            } else {
                inspectorEmptyState(emptyPrompt)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: model.selectedZoomBlockID) { _, _ in
            autoZoomFoundNothing = false
            autoZoomSkipped = false
        }
    }

    /// What Auto zoom has to work from in this clip.
    static func sources(_ keys: KeyData, hasCaretTyping: Bool = false, or: Bool = false) -> String {
        (keys == .recorded || hasCaretTyping)
            ? (or ? "clicks or typing" : "clicks and typing") : "clicks"
    }

    /// Why this clip has no typing to zoom on, and the way out — nil when it has.
    static func keyNote(_ keys: KeyData, hasCaretTyping: Bool = false) -> String? {
        // Keep the `.noPermission` Input Monitoring warning visible even if
        // Accessibility caret typing exists, since the user explicitly asked to
        // record key presses.
        if hasCaretTyping && keys != .noPermission { return nil }
        switch keys {
        case .recorded:
            return nil
        case .off:
            return "Key presses were not recorded for this clip, so Auto zoom works from clicks alone. To zoom on typing too, tick Record key presses before recording."
        case .noPermission:
            return "Key presses could not be recorded for this clip: Input Monitoring was not allowed. Auto zoom works from clicks alone. Allow it from the recorder's Record key presses row, then record again."
        case .none:
            return "This clip has no key presses recorded, so Auto zoom works from clicks alone. To zoom on typing too, tick Record key presses before recording."
        }
    }

    private var emptyPrompt: String {
        if !model.hasCursorData { return "Zoom needs pointer data from a screen recording." }
        if model.zoomBlocks.isEmpty {
            return "Press Auto zoom to make zoom blocks from your \(Self.sources(model.keyData, hasCaretTyping: model.hasElementTyping)), or add one at the playhead."
        }
        return "Select a zoom block on the timeline to adjust it."
    }

    // MARK: - Create

    private var create: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    if model.zoomBlocks.isEmpty { runAutoZoom(.all) } else { confirmReplaceAll = true }
                } label: {
                    Label("Auto zoom", systemImage: "wand.and.stars")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canAutoZoom || model.autoZoomAnalysisProgress != nil)
                .help(model.canAutoZoom
                      ? "Make zoom blocks from the \(Self.sources(model.keyData, hasCaretTyping: model.hasElementTyping)) in this recording"
                      : "Zoom needs pointer data from a screen recording")
                .confirmationDialog("Replace \(model.zoomBlocks.count) zoom blocks?",
                                    isPresented: $confirmReplaceAll, titleVisibility: .visible) {
                    Button("Replace all") { runAutoZoom(.all) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Auto zoom makes new blocks for the whole recording. To redo one block only, select it and use its Redo button.")
                }

                Button { model.addZoomBlock() } label: {
                    Label("Add block", systemImage: "plus")
                }
                .disabled(!model.hasCursorData)
                .help(model.hasCursorData
                      ? "Add a zoom block at the playhead"
                      : "Zoom needs pointer data from a screen recording")
            }
            if let progress = model.autoZoomAnalysisProgress {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        ProgressView(value: progress)
                        Button("Cancel") { model.cancelAutoZoomAnalysis() }
                            .controlSize(.small)
                    }
                    Text("Analysing video… \(Int((progress * 100).rounded()))%")
                        .font(.caption2).foregroundStyle(.tertiary)
                }
                .help("Looking at what changes on screen, once per project.")
            }
            if autoZoomSkipped {
                note("The zoom blocks changed while the video was analysed, so nothing was replaced. Press Auto zoom again.")
            }
            if autoZoomFoundNothing {
                note("Nothing to zoom on here — no \(Self.sources(model.keyData, hasCaretTyping: model.hasElementTyping, or: true)) in range, or the range is too short.")
            }
            // Only where Auto zoom applies (a screen recording with pointer data).
            if model.hasCursorData,
               let why = Self.keyNote(model.keyData, hasCaretTyping: model.hasElementTyping) {
                note(why)
            }
            if model.holdsKeyCodes {
                note("This project file holds which keys were pressed while recording (it was made with an earlier version). Anyone you send the project to gets them; exported videos do not contain them.")
            }
        }
    }

    // MARK: - Block

    /// Where the block came from: what Auto zoom saw there, or the user.
    /// nil when the project does not say (blocks from before this was kept).
    static func origin(_ made: ZoomMade?) -> String? {
        guard let made else { return nil }
        if made.byHand { return "Added by hand" }
        var parts: [String] = []
        if made.clicks > 0 { parts.append(made.clicks == 1 ? "1 click" : "\(made.clicks) clicks") }
        if made.drags > 0 { parts.append(made.drags == 1 ? "1 drag" : "\(made.drags) drags") }
        if made.typing { parts.append("typing") }
        guard !parts.isEmpty else { return "Made by Auto zoom" }
        let list = parts.count > 1
            ? parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1]
            : parts[0]
        return "Made by Auto zoom from \(list)"
    }

    /// One line per stretch of the block: what the picture stays with, and how close.
    static func phaseLine(_ p: ZoomPhase) -> String {
        let what: String
        switch p.kind {
        case .window: what = "On the window"
        case .both: what = "Window and pointer"
        case .pointer: what = "With the pointer"
        case .holdWindow: what = "On the window (pointer elsewhere)"
        case .caret: what = "Following the text cursor"
        case .typing: what = "On the text field (typing)"
        case .field: what = "On the last text field"
        case .spot: what = "Fixed spot"
        }
        return "\(clock(p.begin)) – \(clock(p.end))   \(what) · \(formatScale(p.scale))"
    }

    /// Two decimals below 1× (so 0.75× does not round to 0.8×), one at ≥ 1×.
    static func formatScale(_ s: Double) -> String {
        s < 1 - 1e-4 ? String(format: "%.2f×", s) : String(format: "%.1f×", s)
    }

    /// Snap the fixed zoom slider cleanly to 1.0× within ±0.03.
    static func snapFixedScale(_ v: Double) -> Double {
        abs(v - 1.0) <= 0.03 ? 1.0 : v
    }

    /// The clicks whose opened content the picture leans toward, by time —
    /// each second once, the first few only.
    static func leanLine(_ times: [Double]) -> String? {
        var clocks: [String] = []
        for t in times.sorted() where clocks.last != clock(t) { clocks.append(clock(t)) }
        guard !clocks.isEmpty else { return nil }
        let shown = clocks.prefix(4).joined(separator: ", ")
        let more = clocks.count > 4 ? " and \(clocks.count - 4) more" : ""
        return "Leans toward what a click opened at \(shown)\(more)."
    }

    /// Times at which the block zoomed out for something that appeared.
    static func appearanceLine(_ times: [Double]) -> String? {
        var clocks: [String] = []
        for t in times.sorted() where clocks.last != clock(t) { clocks.append(clock(t)) }
        guard !clocks.isEmpty else { return nil }
        let shown = clocks.prefix(4).joined(separator: ", ")
        let more = clocks.count > 4 ? " and \(clocks.count - 4) more" : ""
        return "Made room for something that appeared at \(shown)\(more)."
    }

    /// What this block actually does — so "what is it following?" has an answer
    /// without playing it.
    @ViewBuilder
    private var storySection: some View {
        if let story = model.selectedZoomStory, !story.phases.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                heading("In this block", "list.bullet")
                ForEach(Array(story.phases.enumerated()), id: \.offset) { _, phase in
                    Text(Self.phaseLine(phase))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let leans = Self.leanLine(story.leans) { note(leans) }
                if let apps = Self.appearanceLine(story.appearances) { note(apps) }
            }
        }
    }

    private func blockHeader(_ block: ZoomBlock) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            blockTitle(block)
            if let origin = Self.origin(block.made) { note(origin) }
        }
    }

    private func blockTitle(_ block: ZoomBlock) -> some View {
        HStack(spacing: 6) {
            Text("Block \(Self.clock(block.begin)) – \(Self.clock(block.end))")
                .font(.headline.monospacedDigit())
            Spacer(minLength: 4)
            Button("Redo") { runAutoZoom(.block(block.id)) }
                .disabled(!model.canAutoZoom || model.autoZoomAnalysisProgress != nil)
                .help("Run Auto zoom on this stretch only, keeping this block's settings")
            Button { model.splitZoomBlockAtPlayhead() } label: {
                Image(systemName: "square.split.2x1")
            }
            .disabled(!model.canSplitSelectedZoomAtPlayhead)
            .help("Split this block at the playhead, so each part can have its own settings")
            Button(role: .destructive) { model.removeZoomBlock(block.id) } label: {
                Image(systemName: "trash")
            }
            .help("Delete this zoom block")
        }
        .buttonStyle(.borderless)
    }

    // MARK: - 1 Show

    private var showSection: some View {
        let follows = model.selectedZoomFollows
        let ticks = model.selectedZoomShowTicks
        let show = model.selectedZoomBlock?.effectiveShow
        return VStack(alignment: .leading, spacing: 4) {
            heading("Show", "eye")
            Picker("Show", selection: Binding(get: { follows },
                                              set: { model.setZoomFollows($0) })) {
                Text("Follow").tag(true)
                Text("A fixed spot").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if follows {
                showTick("Text field", "character.cursor.ibeam", \.field, ticks)
                showTick("Window", "macwindow", \.window, ticks)
                    .disabled(!model.hasWindowData)
                showTick("Pointer", "cursorarrow", \.pointer, ticks)
                if ticks.window && ticks.pointer {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("When the pointer leaves the window:")
                            .font(.caption).foregroundStyle(.secondary)
                        Picker("When the pointer leaves the window",
                               selection: Binding(get: { model.selectedZoomKeepsBoth },
                                                  set: { model.setZoomKeepsBoth($0) })) {
                            Text("Follow it if it stays out").tag(false)
                            Text("Keep both in the picture").tag(true)
                        }
                        .pickerStyle(.radioGroup)
                        .labelsHidden()
                    }
                    .padding(.leading, 20)
                }
                note(showHelp(ticks, keepsBoth: model.selectedZoomKeepsBoth))
                if ticks.field, let typingNote = Self.keyNote(model.keyData,
                                                              hasCaretTyping: model.hasElementTyping) {
                    note(typingNote)
                } else if model.selectedZoomFieldHasNoTyping {
                    note("No typing in this block, so it follows the pointer.")
                }
                if (show == .window || show == .both) && model.hasWindowData,
                   let block = model.selectedZoomBlock {
                    windowPickerRow(block)
                }
            } else {
                note("Holds one framing. Drag the target on the canvas to place it. Split a block to hold only part of it.")
            }
        }
    }

    /// One Show checkbox. The only ticked one cannot be unticked.
    @ViewBuilder
    private func showTick(_ title: String, _ symbol: String,
                          _ key: WritableKeyPath<ZoomShowTicks, Bool>,
                          _ ticks: ZoomShowTicks) -> some View {
        let only = ticks[keyPath: key] && ticks.onlyOne
        Toggle(isOn: Binding(get: { ticks[keyPath: key] }, set: { on in
            var t = ticks
            t[keyPath: key] = on
            model.setZoomShowTicks(t)
        })) {
            Label(title, systemImage: symbol)
        }
        .toggleStyle(.checkbox)
        .disabled(only)
        .help(only ? "Keep at least one ticked" : "")
    }

    @ViewBuilder
    private func windowPickerRow(_ block: ZoomBlock) -> some View {
        let pickedIDs = block.effectiveWindowIDs
        let pickedCount = pickedIDs.count
        let underPointer = model.windowUnderPointerAtPlayhead
        let pointerAlreadyPicked = underPointer.map { pickedIDs.contains($0) } ?? false
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("Windows:")
                    .font(.caption).foregroundStyle(.secondary)
                Text(pickedCount == 0
                     ? "Chosen for you"
                     : (pickedCount == 1 ? "1 picked" : "\(pickedCount) picked"))
                    .font(.caption.weight(.medium))
                Spacer(minLength: 4)
                if model.isPickingZoomWindow {
                    Button("Done") { model.finishPickingZoomWindow() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    Button("Cancel") { model.cancelPickingZoomWindow() }
                        .controlSize(.small)
                } else {
                    Button(pickedCount > 0 ? "Edit on canvas…" : "Pick on canvas…") {
                        model.beginPickingZoomWindow()
                    }
                    .controlSize(.small)
                    if pickedCount > 0 {
                        Button("Clear") { model.pickZoomWindow(nil) }
                            .controlSize(.small)
                    }
                }
            }
            if !model.isPickingZoomWindow {
                Button {
                    model.useWindowUnderPointerForSelectedZoom()
                } label: {
                    Label(pickedCount > 0 && !pointerAlreadyPicked
                          ? "Add window under pointer here"
                          : "Use window under pointer here",
                          systemImage: pickedCount > 0 && !pointerAlreadyPicked
                          ? "plus.rectangle.on.rectangle" : "cursorarrow.click")
                }
                .controlSize(.small)
                .disabled(underPointer == nil || pointerAlreadyPicked)
            }
            if pickedCount > 0 && model.selectedZoomStory?.pickedWindowMissing == true {
                Text(pickedCount == 1
                     ? "That window is not on screen in this block — using the automatic choice."
                     : "None of those windows are on screen in this block — using the automatic choice.")
                    .font(.caption2).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 2)
    }

    /// What the ticked combination does, in one or two sentences.
    private func showHelp(_ t: ZoomShowTicks, keepsBoth: Bool) -> String {
        var parts: [String] = []
        if !model.hasWindowData {
            parts.append("This recording has no window data (it was made with an earlier version), so there is no window to stay with.")
        }
        switch (t.window, t.pointer) {
        case (true, true):
            parts.append(keepsBoth
                ? "Keeps the window and the pointer in the picture, zooming out when the pointer leaves the window."
                : "Stays with the window you are working in. A short trip outside it zooms out to show both; a longer one follows the pointer.")
        case (true, false):
            parts.append("Stays on the window you spend the most time in during this block. The pointer may leave the picture.")
        case (false, true):
            parts.append("Follows the pointer wherever it goes.")
        case (false, false):
            parts.append("Stays on the text field: the one being typed in, and the last one between bursts of typing.")
        }
        if t.field && (t.window || t.pointer) {
            parts.append("While you type, it holds on the text field.")
        }
        return parts.joined(separator: " ")
    }

    /// The ticked combination, short (for "Apply to all blocks").
    static func showSummary(_ t: ZoomShowTicks, keepsBoth: Bool) -> String {
        var names: [String] = []
        if t.field { names.append("Text field") }
        if t.window { names.append("Window") }
        if t.pointer { names.append(t.window && keepsBoth ? "Pointer (keep both)" : "Pointer") }
        return names.joined(separator: " + ")
    }

    // MARK: - 2 Zoom

    @ViewBuilder
    private func zoomSection(_ block: ZoomBlock) -> some View {
        let spot = !model.selectedZoomFollows
        // A range needs something to fit: window data, scene windows, or an analysed video.
        let nothingToFit = !model.hasWindowData && !model.hasSceneWindowData && !model.hasContentAnalysis
        let ranged = !spot && block.auto != nil
        VStack(alignment: .leading, spacing: 6) {
            heading("Zoom", "arrow.up.left.and.arrow.down.right")
            if !spot {
                Picker("Zoom", selection: Binding(get: { ranged },
                                                  set: { model.setZoomRangeEnabled($0) })) {
                    Text("One level").tag(false)
                    Text("A range").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .disabled(nothingToFit && !ranged)
            }
            if ranged, let auto = block.auto {
                HStack {
                    Text("Changes by itself between")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Self.formatScale(auto.min)) – \(Self.formatScale(auto.max))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                RangeSlider(
                    lower: Binding(get: { auto.min }, set: { v in
                        var a = auto
                        a.min = v
                        model.setZoomAuto(a)
                    }),
                    upper: Binding(get: { auto.max }, set: { v in
                        var a = auto
                        a.max = v
                        model.setZoomAuto(a)
                    }),
                    bounds: ZoomAutoScale.scaleLimits,
                    lowerLabel: "Least zoom", upperLabel: "Most zoom",
                    onEditingChanged: { editing in if !editing { model.commitZoomEdit() } })
                inspectorToggleRow("Make room for menus and pop-ups",
                                   isOn: Binding(get: { auto.fitReveals && model.hasContentAnalysis },
                                                 set: { on in
                                                     var a = auto
                                                     a.fitReveals = on
                                                     model.setZoomAuto(a)
                                                     model.commitZoomEdit()
                                                 }))
                    .disabled(!model.hasContentAnalysis)
                if !model.hasContentAnalysis {
                    analyseRow("Needs the video analysed for what clicks open.")
                }
                let windowOnly = model.selectedZoomBlock?.effectiveShow == .window
                inspectorToggleRow("Make room for things that appear",
                                   isOn: Binding(get: { auto.fitAppearances && model.hasSceneWindowData && !windowOnly },
                                                 set: { on in
                                                     var a = auto
                                                     a.fitAppearances = on
                                                     model.setZoomAuto(a)
                                                     model.commitZoomEdit()
                                                 }))
                    .disabled(!model.hasSceneWindowData || windowOnly)
                if !model.hasSceneWindowData {
                    note("Needs a recording made with this version (records visible windows).")
                } else if windowOnly {
                    note("Turned off while Show is set to The window.")
                }
                if nothingToFit {
                    note("Nothing to fit the zoom to yet in this recording, so it stays at one level.")
                }
            } else {
                HStack {
                    Spacer()
                    Text(Self.formatScale(model.selectedZoomScale))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(get: { model.selectedZoomScale },
                                   set: { model.setZoomScale(Self.snapFixedScale($0)) }),
                    in: ZoomBlock.minScale...ZoomBlock.maxScale,
                    onEditingChanged: { editing in if !editing { model.commitZoomEdit() } }
                )
                if !spot && nothingToFit {
                    analyseRow("A range needs something to fit the zoom to: window data, or the video analysed.")
                }
            }
            if spot {
                Button { model.centerManualTargetOnCursor() } label: {
                    Label("Centre on the pointer here", systemImage: "cursorarrow")
                }
                .disabled(!model.hasCursorData)
            }
        }
    }

    /// A reason plus the way out: analyse the video (or why that is not possible).
    private func analyseRow(_ reason: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            note(reason)
            if model.autoZoomAnalysisProgress != nil {
                note("Analysing…")
            } else if model.analysisFailed || !model.canAutoZoom {
                note("The video could not be read, so this is not available.")
            } else {
                Button("Analyse video") { Task { await model.analyseVideoForZoom() } }
                    .controlSize(.small)
                    .help("Looks at what changes on screen, once per project. Nothing is replaced; blocks that follow may re-frame toward what clicks open.")
            }
        }
    }

    // MARK: - 3 Motion

    private var motionSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            heading("Motion", "hand.draw")
            Slider(
                value: Binding(get: { model.selectedZoomSensitivity },
                               set: { model.setZoomSensitivity($0) }),
                in: 0...1,
                label: { Text("Motion") },
                minimumValueLabel: { Text("Calm").font(.caption2).foregroundStyle(.secondary) },
                maximumValueLabel: { Text("Snappy").font(.caption2).foregroundStyle(.secondary) },
                onEditingChanged: { editing in if !editing { model.commitZoomEdit() } }
            )
            .labelsHidden()
            note(!model.selectedZoomFollows
                 ? "How quickly the picture zooms and moves to this spot."
                 : "Calm holds the picture longer and glides; snappy stays close to the pointer.")
        }
    }

    // MARK: - 4 Edge

    private var edgeSection: some View {
        // Holding a window means stopping at the edge; the block's own choice
        // is kept for when it shows something else.
        let held = model.selectedZoomHoldsWindow
        let centred = !held && model.selectedZoomOverflow
        return VStack(alignment: .leading, spacing: 4) {
            heading("At the picture's edge", "rectangle.dashed")
            Picker("At the picture's edge",
                   selection: Binding(get: { centred }, set: { model.setZoomOverflow($0) })) {
                Text("Stop at the edge").tag(false)
                Text("Keep centred").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(held)
            if held {
                note("The window is kept in the picture, so the picture stops at its edge.")
            } else if centred {
                note(model.selectedZoomBlock?.effectiveShow == .auto
                     ? "The pointer stays in the middle and the background shows past the edge. The picture is then not held to a window."
                     : "The pointer stays in the middle and the background shows past the edge.")
            } else {
                note("The picture never shows past its own edge.")
            }
            if model.zoomCropHidesRecording, selectedZoomShowsPastCrop(centred: centred) {
                outsideCropPicker
            }
        }
    }

    /// Whether the selected block can show past the crop: it zooms out below 1×
    /// (one level, or the bottom of its range) or keeps the pointer centred.
    private func selectedZoomShowsPastCrop(centred: Bool) -> Bool {
        guard let block = model.selectedZoomBlock else { return false }
        let lowest = !model.selectedZoomFollows
            ? model.selectedZoomScale
            : (block.auto?.min ?? model.selectedZoomScale)
        return centred || lowest < 1 - 1e-4
    }

    /// Project-wide: what fills in around the crop when a zoom shows past it.
    private var outsideCropPicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Past the crop (all blocks)")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.top, 4)
            Picker("Past the crop",
                   selection: Binding(get: { model.zoomClipsToCrop },
                                      set: { model.setZoomClipsToCrop($0) })) {
                Text("Recording").tag(false)
                Text("Background").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            note(model.zoomClipsToCrop
                 ? "Zooming out shrinks the cropped picture, with the background around it."
                 : "Zooming out brings back the parts of the recording the crop hides.")
        }
    }

    // MARK: - Apply to all blocks popover

    private func selectedApplyFields(for block: ZoomBlock) -> ZoomApplyFields {
        let spot = !model.selectedZoomFollows
        let held = model.selectedZoomHoldsWindow
        var fields: ZoomApplyFields = []
        if !spot, applyShow { fields.insert(.show) }
        if applyZoom {
            if !spot, block.auto != nil {
                fields.insert(.zoom)
            } else {
                fields.insert([.zoom, .scale])
            }
        }
        if applyMotion { fields.insert(.motion) }
        if !held, applyEdge { fields.insert(.edge) }
        return fields
    }

    private func applyToAllPopover(_ block: ZoomBlock) -> some View {
        let spot = !model.selectedZoomFollows
        let shows = block.effectiveShow
        let held = model.selectedZoomHoldsWindow
        let ranged = !spot && block.auto != nil
        let zoomDetail: String = {
            if ranged, let auto = block.auto {
                return "\(Self.formatScale(auto.min)) – \(Self.formatScale(auto.max))"
            }
            return "\(Self.formatScale(model.selectedZoomScale)) (one level)"
        }()
        let fields = selectedApplyFields(for: block)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Apply to all blocks")
                    .font(.headline)
                Spacer()
                Button("All") {
                    applyShow = true; applyZoom = true; applyMotion = true; applyEdge = true
                }
                .buttonStyle(.borderless)
                .controlSize(.mini)
                Button("None") {
                    applyShow = false; applyZoom = false; applyMotion = false; applyEdge = false
                }
                .buttonStyle(.borderless)
                .controlSize(.mini)
            }
            VStack(alignment: .leading, spacing: 6) {
                if !spot {
                    applyOptionRow("Show",
                                   detail: Self.showSummary(model.selectedZoomShowTicks,
                                                            keepsBoth: model.selectedZoomKeepsBoth),
                                   isOn: $applyShow)
                }
                applyOptionRow("Zoom", detail: zoomDetail, isOn: $applyZoom)
                applyOptionRow("Motion", detail: Self.motionLabel(model.selectedZoomSensitivity),
                               isOn: $applyMotion)
                if !held {
                    applyOptionRow("Edge",
                                   detail: model.selectedZoomOverflow ? "Keep centred" : "Stop at the edge",
                                   isOn: $applyEdge)
                }
            }
            Text(!spot && applyShow && (shows == .window || shows == .both)
                 ? "Updates matching defaults for new blocks. Picked windows stay per block."
                 : "Also updates matching defaults for new blocks.")
                .font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { showApplyAllPopover = false }
                    .keyboardShortcut(.cancelAction)
                Button("Apply") {
                    model.applySelectedZoomFollowSettingsToAll(fields: fields)
                    showApplyAllPopover = false
                }
                .buttonStyle(.borderedProminent)
                .disabled(fields.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 270)
    }

    private func applyOptionRow(_ title: String, detail: String,
                                isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 6) {
                Text(title)
                Spacer(minLength: 4)
                Text(detail)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .toggleStyle(.checkbox)
    }

    private static func motionLabel(_ s: Double) -> String {
        if s < 0.33 { return "Calm" }
        if s > 0.67 { return "Snappy" }
        return "Balanced"
    }

    // MARK: - Pieces

    private func heading(_ title: String, _ systemImage: String) -> some View {
        inspectorHeading(title, systemImage)
    }

    private func note(_ text: String) -> some View {
        inspectorNote(text)
    }

    /// m:ss.
    static func clock(_ t: Double) -> String {
        inspectorClock(t)
    }
}
