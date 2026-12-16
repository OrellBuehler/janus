@testable import JanusKit
import Testing

struct StillCanvasTests {
    private let photo = Canvas(width: 3024, height: 4032)
    private let portrait = 1080.0 / 1920.0

    @Test func fullPaneKeepsEveryPixelOfItsPhoto() {
        let layout = LayoutState.preset(.sideBySide, canvasAspect: portrait)
        let size = StillCanvas.canvas(layout: layout, aspect: portrait, sources: [.back: photo, .front: photo])
        #expect(size.width == 2268)
        #expect(abs(size.aspect - portrait) < 0.001)
    }

    @Test func pictureInPictureFollowsTheLargePane() {
        let layout = LayoutState.preset(.pip, canvasAspect: portrait)
        let size = StillCanvas.canvas(layout: layout, aspect: portrait, sources: [.back: photo, .front: photo])
        #expect(size.width == 2268)
        #expect(size.height == 4032)
    }

    @Test func aZoomedPaneCannotMakeTheCanvasBiggerThanTheMainPhoto() {
        var layout = LayoutState.preset(.pip, canvasAspect: portrait)
        layout.zoomCrop(paneAt: 1, scale: 2)
        let size = StillCanvas.canvas(layout: layout, aspect: portrait, sources: [.back: photo, .front: photo])
        #expect(size.width == 2268)
    }

    @Test func aMissingPhotoIsSkipped() {
        let layout = LayoutState.preset(.pip, canvasAspect: portrait)
        let size = StillCanvas.canvas(layout: layout, aspect: portrait, sources: [.back: photo])
        #expect(size.width == 2268)
    }

    @Test func hugePhotosAreLimited() {
        let layout = LayoutState.preset(.sideBySide, canvasAspect: portrait)
        let big = Canvas(width: 6048, height: 8064)
        let size = StillCanvas.canvas(layout: layout, aspect: portrait, sources: [.back: big, .front: big])
        #expect(max(size.width, size.height) == StillCanvas.maxLongSide)
        #expect(abs(size.aspect - portrait) < 0.001)
    }

    @Test func landscapeCanvasesWork() {
        let layout = LayoutState.preset(.topBottom, canvasAspect: 16.0 / 9.0)
        let wide = Canvas(width: 4032, height: 3024)
        let size = StillCanvas.canvas(layout: layout, aspect: 16.0 / 9.0, sources: [.back: wide, .front: wide])
        #expect(abs(size.aspect - 16.0 / 9.0) < 0.001)
        #expect(size.width <= 4032)
    }
}
