import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Top app-bar chrome: filename, undo/redo, presets + preview/speed
/// placeholders, a Reveal-in-Finder button for the master files, and the real
/// export control (kept live so Stop is reachable mid-export).
struct StudioAppBar: View {
    @ObservedObject var model: StudioModel
    @AppStorage("exportQuality") private var exportQuality: ExportQuality = .balanced
    @AppStorage("exportCodec") private var exportCodec: ExportCodec = .h264
    @AppStorage(ExportNotifyMode.storageKey) private var exportNotify: ExportNotifyMode = .default

    var body: some View {
        HStack(spacing: 12) {
            Text(model.bundle.url.deletingPathExtension().lastPathComponent)
                .font(.headline)
                .lineLimit(1)

            Spacer(minLength: 12)

            HStack(spacing: 4) {
                Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(!model.canUndo).help("Undo")
                Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .disabled(!model.canRedo).help("Redo")
            }

            Button("Presets") { }.comingSoon()

            HStack(spacing: 4) {
                Button { } label: { Image(systemName: "play.circle") }
                    .comingSoon()
                Text("1×").font(.caption.monospacedDigit()).comingSoon()
            }

            Button { DashboardLauncher.show() } label: {
                Image(systemName: "square.grid.2x2")
            }
            .help("Projects")

            Button { model.revealMastersInFinder() } label: {
                Image(systemName: "folder")
            }
            .help("Reveal master files in Finder")

            exportControls
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    // MARK: - Export

    @ViewBuilder
    private var exportControls: some View {
        switch model.exportState {
        case .exporting(let progress):
            ProgressView(value: progress)
                .frame(width: 120)
            Text("\(Int(progress * 100))%")
                .font(.caption.monospacedDigit())
            Button { model.cancelExport() } label: {
                Image(systemName: "stop.fill")
            }
            .tint(.red)
            .help("Stop export")
        case .done(let url):
            if let size = Self.fileSize(url) {
                Text(size)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Button("Show Export") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
                model.dismissExportResult()
            }
            .tint(.green)
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon")
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(1)
            Button("OK") { model.dismissExportResult() }
        case .idle:
            Menu("Export") {
                ForEach(ExportPreset.allCases) { preset in
                    Button(preset.rawValue) { runExport(preset) }
                }
                Divider()
                Picker("Quality", selection: $exportQuality) {
                    ForEach(ExportQuality.allCases) { q in
                        Text(q == .balanced ? "\(q.title) (recommended)" : q.title).tag(q)
                    }
                }
                Toggle("HEVC (smaller, less compatible)", isOn: Binding(
                    get: { exportCodec == .hevc },
                    set: { exportCodec = $0 ? .hevc : .h264 }
                ))
                Picker("Notify When Done", selection: $exportNotify) {
                    ForEach(ExportNotifyMode.allCases) { Text($0.title).tag($0) }
                }
            }
            .menuStyle(.button)
            .fixedSize()
        }
    }

    private func runExport(_ preset: ExportPreset) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = model.bundle.url
            .deletingPathExtension().lastPathComponent + ".mp4"
        panel.canCreateDirectories = true
        let exportDir = ProjectBundle.defaultRecordingsDirectory()
            .appendingPathComponent("export", isDirectory: true)
        try? FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)
        panel.directoryURL = exportDir
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.export(preset: preset, quality: exportQuality, codec: exportCodec, to: url)
    }

    private static func fileSize(_ url: URL) -> String? {
        guard let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
