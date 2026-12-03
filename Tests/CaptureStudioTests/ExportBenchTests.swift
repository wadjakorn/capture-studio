import Testing
import Foundation
import AVFoundation
@testable import CaptureStudio

/// Manual benchmark, skipped unless CS_EXPORT_BENCH=<project.capturestudio>.
/// Exports the screen master at 1080p through StudioCompositor for every
/// quality × codec and prints size + bitrate. Output: CS_EXPORT_BENCH_OUT dir.
@Suite(.serialized) struct ExportBenchTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CS_EXPORT_BENCH"] != nil))
    func benchmarkRealRecording() async throws {
        let env = ProcessInfo.processInfo.environment
        let bundle = URL(fileURLWithPath: env["CS_EXPORT_BENCH"]!)
        let outDir = URL(fileURLWithPath: env["CS_EXPORT_BENCH_OUT"] ?? NSTemporaryDirectory())
        let screen = AVURLAsset(url: bundle.appendingPathComponent("screen.mp4"))
        let comp = AVMutableComposition()
        let dur = try await screen.load(.duration)
        let range = CMTimeRange(start: .zero, duration: dur)
        let v = try await screen.loadTracks(withMediaType: .video)[0]
        let cv = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
        try cv.insertTimeRange(range, of: v, at: .zero)
        let sys = bundle.appendingPathComponent("system.m4a")
        let sysAsset = AVURLAsset(url: sys)  // retained for the export's lifetime
        if env["CS_EXPORT_BENCH_NOAUDIO"] == nil, FileManager.default.fileExists(atPath: sys.path),
           let a = try await sysAsset.loadTracks(withMediaType: .audio).first {
            let ca = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
            let ar = try await a.load(.timeRange)
            try ca.insertTimeRange(CMTimeRange(start: ar.start, duration: min(dur, ar.duration)), of: a, at: .zero)
        }
        let source = try await v.load(.naturalSize)
        let canvas = ExportEncoding.outputSize(source: source, preset: .hd1080)
        let qualities = (env["CS_EXPORT_BENCH_Q"] ?? "high,balanced,small").split(separator: ",").compactMap { ExportQuality(rawValue: String($0)) }
        let codecs = (env["CS_EXPORT_BENCH_C"] ?? "h264,hevc").split(separator: ",").compactMap { ExportCodec(rawValue: String($0)) }
        for codec in codecs {
            for q in qualities {
                let layout = CompositorLayout(canvas: canvas, sourceSize: source, screenCrop: nil,
                                              screenTrackID: cv.trackID, cameraTrackID: nil)
                let vc = AVMutableVideoComposition()
                vc.customVideoCompositorClass = StudioCompositor.self
                vc.renderSize = canvas
                vc.frameDuration = CMTime(value: 1, timescale: 60)
                vc.instructions = [StudioCompositionInstruction(timeRange: range, layout: layout)]
                let out = outDir.appendingPathComponent("\(codec.rawValue)-\(q.rawValue).mp4")
                let t0 = Date()
                _ = try await Exporter.export(composition: comp, videoComposition: vc, audioMix: nil,
                                              timeRange: range, fps: 60, quality: q, codec: codec,
                                              to: out) { _ in }
                let bytes = try out.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                print("BENCH \(codec.rawValue) \(q.rawValue) \(Int(canvas.width))x\(Int(canvas.height)) "
                      + "\(bytes / 1_000_000) MB \(String(format: "%.1f", Double(bytes) * 8 / dur.seconds / 1e6)) Mbps "
                      + "\(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
            }
        }
    }
}
