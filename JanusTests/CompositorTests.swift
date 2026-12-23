import CoreVideo
@testable import Janus
import JanusKit
import Metal
import XCTest

final class CompositorTests: XCTestCase {
    private let canvas = Canvas(width: 360, height: 640)

    private func render(
        _ layout: LayoutState,
        range: DynamicRange,
        buffers: [CameraPosition: CVPixelBuffer],
        turns: [CameraPosition: Int] = [:],
        mirrorFront: Bool = false,
        mirrorBack: Bool = false
    ) throws -> CVPixelBuffer {
        let compositor = try Compositor()
        compositor.configure(canvas: canvas, range: range)
        let output = try XCTUnwrap(PixelBuffers.make(width: canvas.width, height: canvas.height, range: range))
        var request = RenderRequest(layout: layout, buffers: buffers)
        request.turns = turns
        request.mirrorFront = mirrorFront
        request.mirrorBack = mirrorBack
        request.output = output
        XCTAssertTrue(compositor.render(request, wait: true))
        return output
    }

    /// The preview of a request, read back from the GPU as the colour at a normalised position.
    private func preview(_ request: RenderRequest) throws -> (Double, Double) -> RGB {
        let compositor = try Compositor()
        compositor.configure(canvas: canvas, range: .sdr)
        let (width, height) = (canvas.width, canvas.height)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        let texture = try XCTUnwrap(compositor.device.makeTexture(descriptor: descriptor))
        XCTAssertTrue(compositor.composePreview(request, into: texture))

        // The simulator wants the rows of a copy from a texture aligned.
        let rowBytes = (width * 4 + 255) / 256 * 256
        let length = rowBytes * height
        let pixels = try XCTUnwrap(compositor.device.makeBuffer(length: length, options: .storageModeShared))
        let commands = try XCTUnwrap(compositor.device.makeCommandQueue()?.makeCommandBuffer())
        let blit = try XCTUnwrap(commands.makeBlitCommandEncoder())
        blit.copy(
            from: texture,
            sourceSlice: 0,
            sourceLevel: 0,
            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: width, height: height, depth: 1),
            to: pixels,
            destinationOffset: 0,
            destinationBytesPerRow: rowBytes,
            destinationBytesPerImage: length
        )
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        return { x, y in
            let column = min(Int(x * Double(width)), width - 1)
            let row = min(Int(y * Double(height)), height - 1)
            let offset = row * rowBytes + column * 4
            let bgra = pixels.contents().advanced(by: offset).assumingMemoryBound(to: UInt8.self)
            let (red, green, blue) = (Double(bgra[2]), Double(bgra[1]), Double(bgra[0]))
            return RGB(red: red / 255, green: green / 255, blue: blue / 255)
        }
    }

    private func solids(_ range: DynamicRange) throws -> [CameraPosition: CVPixelBuffer] {
        try [
            .back: TestBuffers.solid(width: 320, height: 180, range: range, color: .backColor),
            .front: TestBuffers.solid(width: 320, height: 180, range: range, color: .frontColor),
        ]
    }

    private func checkPiP(_ range: DynamicRange) throws {
        var layout = LayoutState.preset(.pip, canvasAspect: canvas.aspect)
        layout.panes[1].cornerRadius = 0
        let output = try render(layout, range: range, buffers: solids(range))
        let pip = layout.panes[1].frame
        try assertColor(TestBuffers.color(in: output, x: 0.25, y: 0.25), .backColor)
        try assertColor(TestBuffers.color(in: output, x: pip.center.x, y: pip.center.y), .frontColor)
        try assertColor(TestBuffers.color(in: output, x: pip.x - 0.05, y: pip.center.y), .backColor)
    }

    func testPiPInSDR() throws {
        try checkPiP(.sdr)
    }

    func testPiPInHLG() throws {
        try checkPiP(.hlg)
    }

    func testRoundedCornerShowsThePaneBehind() throws {
        var layout = LayoutState.preset(.pip, canvasAspect: canvas.aspect)
        layout.panes[1].cornerRadius = 0.3
        let output = try render(layout, range: .sdr, buffers: solids(.sdr))
        let pip = layout.panes[1].frame
        try assertColor(TestBuffers.color(in: output, x: pip.x + 0.004, y: pip.y + 0.003), .backColor)
        try assertColor(TestBuffers.color(in: output, x: pip.center.x, y: pip.center.y), .frontColor)
    }

    func testASoftEdgeBlendsBothPictures() throws {
        for range in DynamicRange.allCases {
            var layout = LayoutState.preset(.pip, canvasAspect: canvas.aspect)
            layout.setPiPStyle(PiPStyle(roundness: 0, feather: 1))
            let output = try render(layout, range: range, buffers: solids(range))
            let pip = layout.panes[1].frame
            let width = layout.panes[1].featherWidth(
                width: pip.width * Double(canvas.width),
                height: pip.height * Double(canvas.height)
            )
            // Half way through the ramp both pictures count the same.
            let x = pip.x + width / 2 / Double(canvas.width)
            let middle = RGB(red: 0.55, green: 0.45, blue: 0.5)
            try assertColor(TestBuffers.color(in: output, x: x, y: pip.center.y), middle, accuracy: 0.08)
        }
    }

    func testAPictureDrawnSmallerThanItsPaneHasItsDarkenedSurroundInThePreviewOnly() throws {
        var request = try RenderRequest(layout: .single(.back), buffers: solids(.sdr))
        request.turns = [.back: 1]
        request.drawn = [.back: DrawnPicture(zoom: 0.5)]
        let color = try preview(request)
        let back = RGB.backColor
        let darker = RGB(red: back.red * 0.65, green: back.green * 0.65, blue: back.blue * 0.65)
        assertColor(color(0.5, 0.5), .backColor)
        for (x, y) in [(0.02, 0.02), (0.5, 0.05), (0.95, 0.5), (0.98, 0.98)] {
            assertColor(color(x, y), darker)
        }
        // Half way through the band at the edge of the picture, which starts a quarter into the pane.
        let edge = color(0.2575, 0.5)
        XCTAssertGreaterThan(edge.blue, darker.blue + 0.05)
        XCTAssertLessThan(edge.blue, back.blue - 0.05)
        assertColor(color(0.3, 0.5), .backColor)

        let output = try XCTUnwrap(PixelBuffers.make(width: canvas.width, height: canvas.height, range: .sdr))
        request.output = output
        let compositor = try Compositor()
        compositor.configure(canvas: canvas, range: .sdr)
        XCTAssertTrue(compositor.render(request, wait: true))
        try assertColor(TestBuffers.color(in: output, x: 0.02, y: 0.02), .backColor)
    }

    func testAPictureFadesInOverTheOneThatStoodForIt() throws {
        let buffers = try solids(.sdr)
        var request = try RenderRequest(layout: .single(.back), buffers: buffers)
        let stood = try XCTUnwrap(buffers[.front])
        request.drawn = [.back: DrawnPicture(opacity: 0.5, under: DrawnPicture.Under(buffer: stood, zoom: 1))]
        let color = try preview(request)
        assertColor(color(0.5, 0.5), RGB(red: 0.55, green: 0.45, blue: 0.5), accuracy: 0.08)
    }

    func testSplitLayoutsTileTheCanvas() throws {
        let side = try render(.preset(.sideBySide), range: .sdr, buffers: solids(.sdr))
        try assertColor(TestBuffers.color(in: side, x: 0.25, y: 0.5), .backColor)
        try assertColor(TestBuffers.color(in: side, x: 0.75, y: 0.5), .frontColor)
        var stacked = LayoutState.preset(.topBottom)
        stacked.setDivider(0.3)
        let top = try render(stacked, range: .sdr, buffers: solids(.sdr))
        try assertColor(TestBuffers.color(in: top, x: 0.5, y: 0.15), .backColor)
        try assertColor(TestBuffers.color(in: top, x: 0.5, y: 0.4), .frontColor)
    }

    func testSwapExchangesTheCameras() throws {
        var layout = LayoutState.preset(.sideBySide)
        layout.swap()
        let output = try render(layout, range: .sdr, buffers: solids(.sdr))
        try assertColor(TestBuffers.color(in: output, x: 0.25, y: 0.5), .frontColor)
        try assertColor(TestBuffers.color(in: output, x: 0.75, y: 0.5), .backColor)
    }

    func testQuarterTurnPutsTheBufferLeftSideOnTop() throws {
        let buffer = try TestBuffers.halves(width: 320, height: 180, range: .sdr, left: .backColor, right: .frontColor)
        let output = try render(.single(.back), range: .sdr, buffers: [.back: buffer], turns: [.back: 1])
        try assertColor(TestBuffers.color(in: output, x: 0.5, y: 0.2), .backColor)
        try assertColor(TestBuffers.color(in: output, x: 0.5, y: 0.8), .frontColor)
    }

    func testMirrorFlipsOnlyTheFrontCamera() throws {
        let halves = try TestBuffers.halves(width: 180, height: 320, range: .sdr, left: .backColor, right: .frontColor)
        let plain = try render(.single(.front), range: .sdr, buffers: [.front: halves])
        try assertColor(TestBuffers.color(in: plain, x: 0.2, y: 0.5), .backColor)
        let mirrored = try render(.single(.front), range: .sdr, buffers: [.front: halves], mirrorFront: true)
        try assertColor(TestBuffers.color(in: mirrored, x: 0.2, y: 0.5), .frontColor)
        let back = try render(.single(.back), range: .sdr, buffers: [.back: halves], mirrorFront: true)
        try assertColor(TestBuffers.color(in: back, x: 0.2, y: 0.5), .backColor)
        let both = try render(.single(.back), range: .sdr, buffers: [.back: halves], mirrorBack: true)
        try assertColor(TestBuffers.color(in: both, x: 0.2, y: 0.5), .frontColor)
    }

    /// A tap has to reach the place of the sensor's picture that the shader draws under the finger.
    func testATappedPlaceIsWhereTheShaderTakesThePictureFrom() throws {
        var layout = LayoutState.single(.back)
        layout.panes[0].frame = LayoutRect(x: 0.1, y: 0.2, width: 0.7, height: 0.6)
        layout.panes[0].cropZoom = 1.3
        layout.panes[0].cropCenter = LayoutPoint(x: 0.45, y: 0.55)
        for stacked in [false, true] {
            let buffer = try TestBuffers.halves(
                width: 320,
                height: 180,
                range: .sdr,
                left: .backColor,
                right: .frontColor,
                stacked: stacked
            )
            for turns in 0 ..< 4 {
                for mirrored in [false, true] {
                    let output = try render(
                        layout,
                        range: .sdr,
                        buffers: [.back: buffer],
                        turns: [.back: turns],
                        mirrorBack: mirrored
                    )
                    try checkPlaces(layout.panes[0], in: output, stacked: stacked, mirrored: mirrored, turns: turns)
                }
            }
        }
    }

    private func checkPlaces(
        _ pane: Pane,
        in output: CVPixelBuffer,
        stacked: Bool,
        mirrored: Bool,
        turns: Int
    ) throws {
        var seen: Set<Bool> = []
        for step in 0 ..< 25 {
            let point = LayoutPoint(
                x: pane.frame.x + pane.frame.width * (0.1 + 0.2 * Double(step % 5)),
                y: pane.frame.y + pane.frame.height * (0.1 + 0.2 * Double(step / 5))
            )
            let place = pane.sensorPoint(
                canvas: point,
                canvasAspect: canvas.aspect,
                sourceAspect: turns % 2 == 0 ? 320.0 / 180 : 180.0 / 320,
                mirrored: mirrored,
                turns: turns
            )
            let across = stacked ? place.y : place.x
            // The edge between the colours is blurred by the scaling.
            guard abs(across - 0.5) > 0.04 else { continue }
            let isFirst = across < 0.5
            seen.insert(isFirst)
            try assertColor(
                TestBuffers.color(in: output, x: point.x, y: point.y),
                isFirst ? .backColor : .frontColor
            )
        }
        XCTAssertEqual(seen.count, 2)
    }

    func testMissingCameraLeavesItsPaneBlack() throws {
        let buffers = try [CameraPosition.back: TestBuffers.solid(
            width: 320,
            height: 180,
            range: .sdr,
            color: .backColor
        )]
        let output = try render(.preset(.sideBySide), range: .sdr, buffers: buffers)
        try assertColor(TestBuffers.color(in: output, x: 0.75, y: 0.5), .black)
    }

    func testSyntheticPatternIsReadable() throws {
        let buffer = try XCTUnwrap(PixelBuffers.make(width: 360, height: 640, range: .hlg))
        SyntheticPattern.fill(buffer, camera: .front, frame: 3)
        let output = try render(.single(.front), range: .hlg, buffers: [.front: buffer])
        let color = try TestBuffers.color(in: output, x: 0.9, y: 0.5)
        XCTAssertGreaterThan(color.red, color.blue)
    }

    func testDemoPicturesLieLikeASensorAndFollowTheExposure() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertNil(DemoPictures(directory: folder))
        // Core Image counts from the bottom: red above blue.
        let frame = CGRect(x: 0, y: 0, width: 90, height: 160)
        let red = CIImage(color: CIColor(red: 0.8, green: 0.1, blue: 0.1))
            .cropped(to: CGRect(x: 0, y: 80, width: 90, height: 80))
        let picture = red.composited(over: CIImage(color: CIColor(red: 0.1, green: 0.1, blue: 0.8)).cropped(to: frame))
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        for name in ["back.jpg", "front.jpg"] {
            let url = folder.appendingPathComponent(name)
            try CIContext().writeJPEGRepresentation(of: picture, to: url, colorSpace: space)
        }
        let demo = try XCTUnwrap(DemoPictures(directory: folder))
        func color(y: Double, bias: Double = 0) throws -> RGB {
            let buffer = demo.buffer(camera: .back, width: 640, height: 360, turns: 1, range: .sdr, bias: bias)
            let output = try render(.single(.back), range: .sdr, buffers: [.back: XCTUnwrap(buffer)], turns: [.back: 1])
            return try TestBuffers.color(in: output, x: 0.5, y: y)
        }
        let top = try color(y: 0.1)
        let bottom = try color(y: 0.9)
        XCTAssertGreaterThan(top.red, top.blue + 0.3)
        XCTAssertGreaterThan(bottom.blue, bottom.red + 0.3)
        XCTAssertLessThan(try color(y: 0.1, bias: -1).red, top.red - 0.1)
    }
}
