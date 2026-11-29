import Testing
import Foundation
import CoreGraphics
@testable import CaptureStudio

/// "Past the crop: Background" — in a cover layout the zoomed screen layers
/// are clipped to the crop as the zoom maps it, so zooming out shrinks the
/// cropped picture instead of bringing the cropped-away recording back.
@Suite struct ZoomClipToCropTests {
    private let canvas = CGSize(width: 1080, height: 1920)   // 9:16 crop of 16:9

    private func layout(clip: Bool, frame: CGRect? = nil, fit: CGRect? = nil) -> CompositorLayout {
        var l = CompositorLayout(canvas: canvas, sourceSize: CGSize(width: 3840, height: 2160),
                                 screenCrop: CGRect(x: 1380, y: 0, width: 1215, height: 2160),
                                 screenTrackID: 1)
        l.clipToCrop = clip
        l.screenFrame = frame
        l.screenFit = fit
        return l
    }

    private func zoom(_ scale: CGFloat) -> CanvasZoom {
        let c = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
        return CanvasZoom(scale: scale, focus: c, target: c)
    }

    @Test func offKeepsOnlyTheFramingWindow() {
        #expect(StudioCompositor.screenClip(layout: layout(clip: false), zoom: zoom(0.6)) == nil)
        let frame = CGRect(x: 100, y: 200, width: 800, height: 1200)
        #expect(StudioCompositor.screenClip(layout: layout(clip: false, frame: frame),
                                            zoom: zoom(0.6)) == frame)
    }

    @Test func belowOneClipsToTheShrunkCrop() {
        let clip = StudioCompositor.screenClip(layout: layout(clip: true), zoom: zoom(0.5))
        #expect(clip == CGRect(x: 270, y: 480, width: 540, height: 960))
    }

    @Test func identityAndAtOrAboveOneCoverTheCanvas() {
        let l = layout(clip: true)
        #expect(StudioCompositor.screenClip(layout: l, zoom: .identity) == nil)
        let clip = StudioCompositor.screenClip(layout: l, zoom: zoom(2))
        #expect(clip?.contains(CGRect(origin: .zero, size: canvas)) == true)
    }

    @Test func continuousThroughOne() {
        let l = layout(clip: true)
        let a = StudioCompositor.screenClip(layout: l, zoom: zoom(1.001))!
        let b = StudioCompositor.screenClip(layout: l, zoom: zoom(0.999))!
        #expect(abs(a.width - b.width) < 3 && abs(a.minX - b.minX) < 2)
        #expect(abs(b.width - canvas.width) < 2)
    }

    @Test func intersectsTheFramingWindow() {
        let frame = CGRect(x: 0, y: 0, width: 540, height: 1920)
        let clip = StudioCompositor.screenClip(layout: layout(clip: true, frame: frame),
                                               zoom: zoom(0.5))
        #expect(clip == CGRect(x: 270, y: 480, width: 270, height: 960))
        let apart = CGRect(x: 0, y: 0, width: 100, height: 100)
        #expect(StudioCompositor.screenClip(layout: layout(clip: true, frame: apart),
                                            zoom: zoom(0.5)) == .zero)
    }

    @Test func fitLayoutsIgnoreIt() {
        let fit = CGRect(x: 0, y: 656, width: 1080, height: 608)
        #expect(StudioCompositor.screenClip(layout: layout(clip: true, fit: fit),
                                            zoom: zoom(0.5)) == nil)
    }

    @Test func editStateRoundTripsAndDefaultsOff() throws {
        let legacy = try JSONDecoder().decode(EditState.self, from: Data("{}".utf8))
        #expect(legacy.zoomClipsToCrop == false)
        var e = EditState()
        e.zoomClipsToCrop = true
        let back = try JSONDecoder().decode(EditState.self, from: JSONEncoder().encode(e))
        #expect(back.zoomClipsToCrop)
    }
}
