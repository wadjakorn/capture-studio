import Foundation
import AVFoundation
import CoreGraphics
import VideoToolbox

/// Output resolution choice in the Export menu.
enum ExportPreset: String, CaseIterable, Identifiable {
    case hd1080 = "1080p"
    case uhd4K = "4K"
    case source = "Source"

    var id: String { rawValue }

    /// Cap on the long side of a non-reframed export; nil = source size.
    /// Matches what AVAssetExportPreset1920x1080 / 3840x2160 produced before
    /// (a 2560×1662 capture exported as 1920×1248), so resolution is unchanged.
    var maxLongSide: CGFloat? {
        switch self {
        case .hd1080: return 1920
        case .uhd4K: return 3840
        case .source: return nil
        }
    }
}

enum ExportQuality: String, CaseIterable, Identifiable {
    case high, balanced, small

    var id: String { rawValue }

    var title: String {
        switch self {
        case .high: return "High"
        case .balanced: return "Balanced"
        case .small: return "Small"
        }
    }
}

enum ExportCodec: String, CaseIterable, Identifiable {
    case h264, hevc

    var id: String { rawValue }

    var avCodec: AVVideoCodecType {
        switch self {
        case .h264: return .h264
        case .hevc: return .hevc
        }
    }
}

/// Pure encoding policy for `Exporter`: output size, bitrate, writer settings.
enum ExportEncoding {
    static let minBitrate = 1_500_000
    static let maxBitrate = 60_000_000
    static let audioBitrate = 128_000
    /// Seconds between keyframes. Screen content gains little from more.
    static let keyFrameIntervalSeconds = 4.0

    /// Bits per pixel per frame.
    static func bitsPerPixel(quality: ExportQuality, codec: ExportCodec) -> Double {
        switch (quality, codec) {
        case (.high, .h264): return 0.08
        case (.balanced, .h264): return 0.035
        case (.small, .h264): return 0.02
        case (.high, .hevc): return 0.055
        case (.balanced, .hevc): return 0.024
        case (.small, .hevc): return 0.014
        }
    }

    static func videoBitrate(size: CGSize, fps: Double,
                             quality: ExportQuality, codec: ExportCodec) -> Int {
        let raw = Double(size.width * size.height) * fps * bitsPerPixel(quality: quality, codec: codec)
        return min(maxBitrate, max(minBitrate, Int(raw.rounded())))
    }

    /// Size of a non-reframed export: the source with its long side capped by
    /// the preset, never upscaled, even dimensions.
    static func outputSize(source: CGSize, preset: ExportPreset) -> CGSize {
        guard source.width > 0, source.height > 0 else { return source }
        var scale: CGFloat = 1
        if let cap = preset.maxLongSide {
            scale = min(1, cap / max(source.width, source.height))
        }
        return evenSize(CGSize(width: source.width * scale, height: source.height * scale))
    }

    /// Rounds down to even pixels (4:2:0 encoders require it), minimum 2. The
    /// small epsilon keeps float noise (1919.9999) from dropping a whole step.
    static func evenSize(_ size: CGSize) -> CGSize {
        func even(_ v: CGFloat) -> CGFloat { max(2, (v / 2 + 1e-3).rounded(.down) * 2) }
        return CGSize(width: even(size.width), height: even(size.height))
    }

    /// Export `range` trimmed to `[0, duration]` trimmed to `[0, duration]`; unchanged when it already fits.
    static func clamp(_ range: CMTimeRange, toDuration duration: CMTime) -> CMTimeRange {
        guard duration.isValid, duration.isNumeric, duration > .zero else { return range }
        return range.intersection(CMTimeRange(start: .zero, duration: duration))
    }

    static func videoSettings(size: CGSize, fps: Double,
                              quality: ExportQuality, codec: ExportCodec) -> [String: Any] {
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: videoBitrate(size: size, fps: fps,
                                                   quality: quality, codec: codec),
            AVVideoExpectedSourceFrameRateKey: Int(fps.rounded()),
            AVVideoMaxKeyFrameIntervalKey: Int((fps * keyFrameIntervalSeconds).rounded()),
            AVVideoAllowFrameReorderingKey: true,
        ]
        switch codec {
        case .h264:
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
            compression[AVVideoH264EntropyModeKey] = AVVideoH264EntropyModeCABAC
        case .hevc:
            compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main_AutoLevel as String
        }
        return [
            AVVideoCodecKey: codec.avCodec,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            // Tag BT.709 like the old export session did; the compositor renders
            // device RGB, the writer converts to 4:2:0 with this matrix.
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: compression,
        ]
    }

    /// Decoded audio handed from the mix output to the AAC encoder.
    static let readerAudioSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: 48_000,
        AVNumberOfChannelsKey: 2,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
    ]

    static let writerAudioSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: 48_000,
        AVNumberOfChannelsKey: 2,
        AVEncoderBitRateKey: audioBitrate,
    ]
}
