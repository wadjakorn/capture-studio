import Testing
import Foundation
import AVFoundation
import CoreVideo
@testable import CaptureStudio

@Suite struct ExportEncodingTests {
    @Test func bitrateScalesWithPixelsAndClamps() {
        let hd = ExportEncoding.videoBitrate(size: CGSize(width: 1920, height: 1080), fps: 60,
                                             quality: .balanced, codec: .h264)
        #expect(hd == Int((1920.0 * 1080 * 60 * 0.035).rounded()))
        let tiny = ExportEncoding.videoBitrate(size: CGSize(width: 320, height: 240), fps: 30,
                                               quality: .small, codec: .hevc)
        #expect(tiny == ExportEncoding.minBitrate)
        let huge = ExportEncoding.videoBitrate(size: CGSize(width: 7680, height: 4320), fps: 60,
                                               quality: .high, codec: .h264)
        #expect(huge == ExportEncoding.maxBitrate)
    }

    @Test func qualityAndCodecOrdering() {
        let size = CGSize(width: 1920, height: 1080)
        func rate(_ q: ExportQuality, _ c: ExportCodec) -> Int {
            ExportEncoding.videoBitrate(size: size, fps: 60, quality: q, codec: c)
        }
        #expect(rate(.high, .h264) > rate(.balanced, .h264))
        #expect(rate(.balanced, .h264) > rate(.small, .h264))
        for q in ExportQuality.allCases { #expect(rate(q, .hevc) < rate(q, .h264)) }
    }

    @Test func outputSizeCapsLongSideWithoutUpscale() {
        // Same as the old 1080p session preset: 2560×1662 → 1920×1248.
        #expect(ExportEncoding.outputSize(source: CGSize(width: 2560, height: 1662), preset: .hd1080)
                == CGSize(width: 1920, height: 1246))
        #expect(ExportEncoding.outputSize(source: CGSize(width: 3840, height: 1080), preset: .hd1080)
                == CGSize(width: 1920, height: 540))
        // Portrait: long side is the height.
        #expect(ExportEncoding.outputSize(source: CGSize(width: 1170, height: 2532), preset: .hd1080)
                == CGSize(width: 886, height: 1920))
        // Smaller than the cap: untouched (no upscale).
        #expect(ExportEncoding.outputSize(source: CGSize(width: 1280, height: 720), preset: .uhd4K)
                == CGSize(width: 1280, height: 720))
        // Source: even-aligned only.
        #expect(ExportEncoding.outputSize(source: CGSize(width: 1083, height: 611), preset: .source)
                == CGSize(width: 1082, height: 610))
    }

    @Test func videoSettingsPerCodec() {
        let size = CGSize(width: 1280, height: 720)
        let h264 = ExportEncoding.videoSettings(size: size, fps: 60, quality: .balanced, codec: .h264)
        #expect(h264[AVVideoCodecKey] as? AVVideoCodecType == .h264)
        #expect(h264[AVVideoWidthKey] as? Int == 1280)
        let comp = h264[AVVideoCompressionPropertiesKey] as? [String: Any]
        #expect(comp?[AVVideoMaxKeyFrameIntervalKey] as? Int == 240)
        #expect(comp?[AVVideoProfileLevelKey] as? String == AVVideoProfileLevelH264HighAutoLevel)
        let color = h264[AVVideoColorPropertiesKey] as? [String: String]
        #expect(color?[AVVideoYCbCrMatrixKey] == AVVideoYCbCrMatrix_ITU_R_709_2)
        let hevc = ExportEncoding.videoSettings(size: size, fps: 60, quality: .balanced, codec: .hevc)
        #expect(hevc[AVVideoCodecKey] as? AVVideoCodecType == .hevc)
        let hevcComp = hevc[AVVideoCompressionPropertiesKey] as? [String: Any]
        #expect(hevcComp?[AVVideoH264EntropyModeKey] == nil)
    }
}

/// End-to-end: synthesize a short clip, run it through the real Exporter.
@Suite(.serialized) struct ExporterPipelineTests {
    static let sourceSize = CGSize(width: 640, height: 360)
    static let frames = 30
    static let fps: Int32 = 30

    /// Writes `frames` BGRA frames (+ optional silent stereo audio) to a .mov.
    static func makeClip(audio: Bool, frames: Int = frames) async throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("export-src-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(sourceSize.width), AVVideoHeightKey: Int(sourceSize.height),
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vIn, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(sourceSize.width),
            kCVPixelBufferHeightKey as String: Int(sourceSize.height),
        ])
        writer.add(vIn)
        var aIn: AVAssetWriterInput?
        if audio {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
            ])
            writer.add(a)
            aIn = a
        }
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        // Interleave audio with video: the writer stops accepting one input
        // while the other falls too far behind.
        let sampleRate = 48_000
        let perFrame = sampleRate / Int(fps)
        for i in 0..<frames {
            if let aIn {
                while !aIn.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
                aIn.append(try silence(frames: perFrame, at: i * perFrame, rate: sampleRate))
            }
            while !vIn.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
            let buffer = pb!
            CVPixelBufferLockBaseAddress(buffer, [])
            let base = CVPixelBufferGetBaseAddress(buffer)!
            memset(base, Int32(i * 8 % 255), CVPixelBufferGetDataSize(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps))
        }
        vIn.markAsFinished()
        aIn?.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
        return url
    }

    static func silence(frames: Int, at offset: Int, rate: Int) throws -> CMSampleBuffer {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Float64(rate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil,
                                       magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                       formatDescriptionOut: &format)
        let bytes = frames * 4
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes,
                                           blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                           dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag,
                                           blockBufferOut: &block)
        CMBlockBufferFillDataBytes(with: 0, blockBuffer: block!, offsetIntoDestination: 0, dataLength: bytes)
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block!, formatDescription: format!, sampleCount: frames,
            presentationTimeStamp: CMTime(value: CMTimeValue(offset), timescale: CMTimeScale(rate)),
            packetDescriptions: nil, sampleBufferOut: &sample)
        return sample!
    }

    /// Composition over the clip, like StudioModel builds (screen track + audio).
    static func composition(of url: URL) async throws -> (AVMutableComposition, CMPersistentTrackID) {
        let asset = AVURLAsset(url: url)
        let comp = AVMutableComposition()
        let duration = try await asset.load(.duration)
        let range = CMTimeRange(start: .zero, duration: duration)
        let v = try await asset.loadTracks(withMediaType: .video)[0]
        let cv = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
        try cv.insertTimeRange(range, of: v, at: .zero)
        for a in try await asset.loadTracks(withMediaType: .audio) {
            let ca = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
            try ca.insertTimeRange(range, of: a, at: .zero)
        }
        return (comp, cv.trackID)
    }

    static func studioVideoComposition(trackID: CMPersistentTrackID, canvas: CGSize,
                                       duration: CMTime) -> AVMutableVideoComposition {
        let layout = CompositorLayout(canvas: canvas, sourceSize: sourceSize,
                                      screenCrop: nil, screenTrackID: trackID, cameraTrackID: nil)
        let vc = AVMutableVideoComposition()
        vc.customVideoCompositorClass = StudioCompositor.self
        vc.renderSize = canvas
        vc.frameDuration = CMTime(value: 1, timescale: fps)
        vc.instructions = [StudioCompositionInstruction(
            timeRange: CMTimeRange(start: .zero, duration: duration), layout: layout)]
        return vc
    }

    static func outURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("export-out-\(UUID().uuidString).mp4")
    }

    @Test func exportsThroughStudioCompositorAtDownscaledSize() async throws {
        let src = try await Self.makeClip(audio: true)
        defer { try? FileManager.default.removeItem(at: src) }
        let (comp, trackID) = try await Self.composition(of: src)
        let canvas = CGSize(width: 320, height: 180)
        let vc = Self.studioVideoComposition(trackID: trackID, canvas: canvas, duration: comp.duration)
        let out = Self.outURL()
        defer { try? FileManager.default.removeItem(at: out) }

        _ = try await Exporter.export(composition: comp, videoComposition: vc, audioMix: nil,
                                      timeRange: CMTimeRange(start: .zero, duration: comp.duration),
                                      fps: Double(Self.fps), quality: .balanced, codec: .h264,
                                      to: out) { _ in }

        let result = AVURLAsset(url: out)
        let video = try await result.loadTracks(withMediaType: .video)
        #expect(video.count == 1)
        #expect(try await video[0].load(.naturalSize) == canvas)
        #expect(try await result.loadTracks(withMediaType: .audio).count == 1)
        let duration = try await result.load(.duration).seconds
        #expect(abs(duration - 1.0) < 2.0 / Double(Self.fps))
    }

    @Test func exportsWithoutAudioOrComposition() async throws {
        let src = try await Self.makeClip(audio: false)
        defer { try? FileManager.default.removeItem(at: src) }
        let (comp, _) = try await Self.composition(of: src)
        let out = Self.outURL()
        defer { try? FileManager.default.removeItem(at: out) }

        _ = try await Exporter.export(composition: comp, videoComposition: nil, audioMix: nil,
                                      timeRange: CMTimeRange(start: .zero, duration: comp.duration),
                                      fps: Double(Self.fps), quality: .small, codec: .hevc,
                                      to: out) { _ in }

        let result = AVURLAsset(url: out)
        let video = try await result.loadTracks(withMediaType: .video)
        #expect(try await video[0].load(.naturalSize) == Self.sourceSize)
        #expect(try await result.loadTracks(withMediaType: .audio).isEmpty)
    }

    @Test func cancelThrowsCancellationAndLeavesNoFile() async throws {
        let src = try await Self.makeClip(audio: true, frames: 600)
        defer { try? FileManager.default.removeItem(at: src) }
        let (comp, trackID) = try await Self.composition(of: src)
        let vc = Self.studioVideoComposition(trackID: trackID, canvas: Self.sourceSize,
                                             duration: comp.duration)
        let out = Self.outURL()
        defer { try? FileManager.default.removeItem(at: out) }

        let started = AsyncStream<Void>.makeStream()
        let task = Task {
            try await Exporter.export(composition: comp, videoComposition: vc, audioMix: nil,
                                      timeRange: CMTimeRange(start: .zero, duration: comp.duration),
                                      fps: Double(Self.fps), quality: .balanced, codec: .h264,
                                      to: out) { p in if p > 0.05 { started.continuation.yield() } }
        }
        for await _ in started.stream { break }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }
}

@Suite struct ExportRangeClampTests {
    /// Cut boundaries snap to 1/600 s in the composition, so a range computed in
    /// seconds can overshoot by a tick; that made the reader fail with -11841.
    @Test func overshootIsTrimmedToDuration() {
        let range = CMTimeRange(start: .zero, end: CMTime(value: 13551, timescale: 600))
        let clamped = ExportEncoding.clamp(range, toDuration: CMTime(value: 13550, timescale: 600))
        #expect(clamped.end == CMTime(value: 13550, timescale: 600))
        #expect(clamped.start == .zero)
    }

    @Test func fittingRangeIsUnchanged() {
        let range = CMTimeRange(start: .zero, end: CMTime(value: 600, timescale: 600))
        let clamped = ExportEncoding.clamp(range, toDuration: CMTime(value: 1200, timescale: 600))
        #expect(clamped == range)
    }
}
