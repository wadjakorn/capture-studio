import Foundation
import AVFoundation

enum Exporter {
    /// Exports the composition (optionally collapsed to the kept segments when
    /// cuts are applied) to an MP4 through AVAssetReader → AVAssetWriter, so the
    /// codec and bitrate are ours to choose (AVAssetExportSession presets have
    /// no rate control and encode screen content at camera-grade bitrates).
    /// Masters are read-only inputs.
    ///
    /// - `videoComposition` decides the output pixels; its `renderSize` is the
    ///   encoded size. Without one the screen track is encoded as-is.
    /// - Cancelling the caller's Task throws `CancellationError` and removes the
    ///   partial file (see StudioModel.cancelExport).
    static func export(composition: AVAsset,
                       videoComposition: AVVideoComposition? = nil,
                       audioMix: AVAudioMix? = nil,
                       timeRange: CMTimeRange,
                       fps: Double,
                       quality: ExportQuality,
                       codec: ExportCodec,
                       to destination: URL,
                       onProgress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        // AVAssetWriter refuses to open an existing file.
        try? FileManager.default.removeItem(at: destination)
        do {
            let pipeline = try await ExportPipeline(asset: composition,
                                                    videoComposition: videoComposition,
                                                    audioMix: audioMix,
                                                    timeRange: timeRange,
                                                    fps: fps, quality: quality, codec: codec,
                                                    destination: destination,
                                                    onProgress: onProgress)
            try await pipeline.run()
            if Task.isCancelled { throw CancellationError() }
        } catch {
            // Cancel or failure — never leave a truncated file behind. AVFoundation
            // reports a cancel as its own NSError; normalize so callers can tell a
            // deliberate stop from a failure.
            try? FileManager.default.removeItem(at: destination)
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
        onProgress(1.0)
        return destination
    }
}

/// One export run. Reader/writer objects are only touched from their pump
/// queues (plus the once-only `finish`), hence `@unchecked Sendable`.
private final class ExportPipeline: @unchecked Sendable {
    private let reader: AVAssetReader
    private let writer: AVAssetWriter
    private let videoOutput: AVAssetReaderOutput
    private let videoInput: AVAssetWriterInput
    private let audioOutput: AVAssetReaderOutput?
    private let audioInput: AVAssetWriterInput?
    private let timeRange: CMTimeRange
    private let onProgress: @Sendable (Double) -> Void

    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var finished = false
    private var lastReportedPercent = -1

    init(asset: AVAsset,
         videoComposition: AVVideoComposition?,
         audioMix: AVAudioMix?,
         timeRange: CMTimeRange,
         fps: Double, quality: ExportQuality, codec: ExportCodec,
         destination: URL,
         onProgress: @escaping @Sendable (Double) -> Void) async throws {
        // Clamp to the asset's real length. Callers compute the end in seconds
        // (e.g. duration minus cuts), but `removeTimeRange` snaps every cut
        // boundary to the composition timescale, so the collapsed composition can
        // be a tick shorter. A reader range past the video composition's
        // instructions fails with AVErrorInvalidVideoComposition (-11841).
        let assetDuration = try await asset.load(.duration)
        let timeRange = ExportEncoding.clamp(timeRange, toDuration: assetDuration)
        self.timeRange = timeRange
        self.onProgress = onProgress

        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let firstVideo = videoTracks.first else {
            throw Self.error("This recording has no video track to export.")
        }

        reader = try AVAssetReader(asset: asset)
        reader.timeRange = timeRange
        writer = try AVAssetWriter(outputURL: destination, fileType: .mp4)
        // moov atom up front: plays while downloading / uploads cleanly.
        writer.shouldOptimizeForNetworkUse = true

        // Compositor renders BGRA; ask for the same so there's no extra conversion.
        let pixelSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        let outputSize: CGSize
        if let videoComposition {
            let out = AVAssetReaderVideoCompositionOutput(videoTracks: videoTracks,
                                                          videoSettings: pixelSettings)
            out.videoComposition = videoComposition
            videoOutput = out
            outputSize = videoComposition.renderSize
        } else {
            videoOutput = AVAssetReaderTrackOutput(track: firstVideo, outputSettings: pixelSettings)
            outputSize = try await firstVideo.load(.naturalSize)
        }
        videoOutput.alwaysCopiesSampleData = false
        let size = ExportEncoding.evenSize(outputSize)
        let videoSettings = ExportEncoding.videoSettings(size: size, fps: fps,
                                                         quality: quality, codec: codec)
        guard writer.canApply(outputSettings: videoSettings, forMediaType: .video) else {
            throw Self.error("The \(codec.rawValue.uppercased()) encoder rejected a \(Int(size.width))×\(Int(size.height)) export.")
        }
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        guard reader.canAdd(videoOutput), writer.canAdd(videoInput) else {
            throw Self.error("Could not set up the video export.")
        }
        reader.add(videoOutput)
        writer.add(videoInput)

        // Guard on the tracks themselves: an empty AVAssetReaderAudioMixOutput
        // raises an ObjC exception (uncatchable crash).
        if audioTracks.isEmpty {
            audioOutput = nil
            audioInput = nil
        } else {
            let out = AVAssetReaderAudioMixOutput(audioTracks: audioTracks,
                                                  audioSettings: ExportEncoding.readerAudioSettings)
            // The mix is built against the live composition; the cut copy keeps
            // the same track IDs (mutableCopy), so its parameters still match.
            out.audioMix = audioMix
            out.alwaysCopiesSampleData = false
            let input = AVAssetWriterInput(mediaType: .audio,
                                           outputSettings: ExportEncoding.writerAudioSettings)
            input.expectsMediaDataInRealTime = false
            guard reader.canAdd(out), writer.canAdd(input) else {
                throw Self.error("Could not set up the audio export.")
            }
            reader.add(out)
            writer.add(input)
            audioOutput = out
            audioInput = input
        }
    }

    func run() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                lock.lock()
                if finished {
                    // Cancelled before the continuation existed.
                    lock.unlock()
                    cont.resume(throwing: CancellationError())
                    return
                }
                continuation = cont
                lock.unlock()
                if Task.isCancelled {
                    finish(.failure(CancellationError()))
                    return
                }
                start()
            }
        } onCancel: {
            finish(.failure(CancellationError()))
        }
    }

    private func start() {
        guard reader.startReading() else {
            finish(.failure(reader.error ?? Self.error("Could not read the recording.")))
            return
        }
        guard writer.startWriting() else {
            finish(.failure(writer.error ?? Self.error("Could not write the export file.")))
            return
        }
        writer.startSession(atSourceTime: timeRange.start)

        let group = DispatchGroup()
        pump(output: videoOutput, input: videoInput, isVideo: true, group: group,
             queue: DispatchQueue(label: "capture-studio.export.video"))
        if let audioOutput, let audioInput {
            pump(output: audioOutput, input: audioInput, isVideo: false, group: group,
                 queue: DispatchQueue(label: "capture-studio.export.audio"))
        }
        group.notify(queue: DispatchQueue(label: "capture-studio.export.finish")) { [self] in
            if isFinished { return }
            if reader.status == .failed {
                finish(.failure(reader.error ?? Self.error("Reading the recording failed.")))
                return
            }
            // Clamp the file to the video's range so an audio tail can't outlast it.
            writer.endSession(atSourceTime: timeRange.end)
            writer.finishWriting { [self] in
                if writer.status == .completed {
                    finish(.success(()))
                } else {
                    finish(.failure(writer.error ?? Self.error("Finishing the export failed.")))
                }
            }
        }
    }

    /// Pulls samples while the writer input wants them. After a cancel or failure
    /// this block may never fire again — `finish` doesn't wait on the group.
    private func pump(output: AVAssetReaderOutput, input: AVAssetWriterInput,
                      isVideo: Bool, group: DispatchGroup, queue: DispatchQueue) {
        group.enter()
        var done = false
        input.requestMediaDataWhenReady(on: queue) { [self] in
            while !done && input.isReadyForMoreMediaData {
                if isFinished {
                    done = true
                    group.leave()
                    return
                }
                guard let sample = output.copyNextSampleBuffer() else {
                    input.markAsFinished()
                    done = true
                    group.leave()
                    return
                }
                if isVideo { reportProgress(sample) }
                if !input.append(sample) {
                    done = true
                    finish(.failure(writer.error ?? Self.error("Encoding failed.")))
                    group.leave()
                    return
                }
            }
        }
    }

    /// ~1 % steps (≈100 callbacks per export, not one per frame).
    private func reportProgress(_ sample: CMSampleBuffer) {
        let duration = timeRange.duration.seconds
        guard duration > 0 else { return }
        let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds - timeRange.start.seconds
        let fraction = min(1, max(0, t / duration))
        let percent = Int(fraction * 100)
        lock.lock()
        let changed = percent > lastReportedPercent
        if changed { lastReportedPercent = percent }
        lock.unlock()
        if changed { onProgress(fraction) }
    }

    private var isFinished: Bool {
        lock.lock(); defer { lock.unlock() }
        return finished
    }

    /// Once-only completion: success, first failure, or cancel — whichever lands
    /// first. Tears down the reader/writer on any non-success.
    private func finish(_ result: Result<Void, Error>) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let cont = continuation
        continuation = nil
        lock.unlock()

        if case .failure = result {
            if reader.status == .reading { reader.cancelReading() }
            if writer.status == .writing { writer.cancelWriting() }
        }
        // nil only when cancelled before `run` installed it; `run` then sees
        // `finished` and resumes itself.
        cont?.resume(with: result)
    }

    private static func error(_ message: String) -> NSError {
        NSError(domain: "CaptureStudio", code: 2,
                userInfo: [NSLocalizedDescriptionKey: message])
    }
}
