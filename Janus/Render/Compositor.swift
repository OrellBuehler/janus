import CoreVideo
import JanusKit
import Metal
import QuartzCore

struct PreviewTarget: @unchecked Sendable {
    let layer: CAMetalLayer
    var quarterTurns = 0
    var fill = false
}

/// How the preview draws a camera while its back camera is exchanged, see `LensGlide`: enlarged around its middle or
/// smaller than its pane, and fading in over the picture that stands for it.
struct DrawnPicture {
    struct Under {
        var buffer: CVPixelBuffer
        var zoom: Double
        /// The section it showed, for a picture that followed a face.
        var section: Pane?
    }

    var zoom = 1.0
    var opacity = 1.0
    var under: Under?
}

struct RenderRequest: @unchecked Sendable {
    var layout: LayoutState
    var buffers: [CameraPosition: CVPixelBuffer]
    var mirrorFront = true
    var mirrorBack = false
    var turns: [CameraPosition: Int] = [:]
    /// For the preview alone: the output never shows it.
    var drawn: [CameraPosition: DrawnPicture] = [:]
    var output: CVPixelBuffer?
    var preview: PreviewTarget?
}

enum CompositorError: Error {
    case noDevice
    case noLibrary
    case noTextureCache
    case noCanvas
}

private struct ColorUniforms {
    var kr: Float
    var kb: Float
    var lumaOffset: Float
    var lumaScale: Float
    var chromaOffset: Float
    var chromaScale: Float

    init(_ coding: ColorCoding) {
        kr = Float(coding.kr)
        kb = Float(coding.kb)
        lumaOffset = Float(coding.lumaOffset)
        lumaScale = Float(coding.lumaScale)
        chromaOffset = Float(coding.chromaOffset)
        chromaScale = Float(coding.chromaScale)
    }
}

private struct PaneUniforms {
    var frame: SIMD4<Float>
    var source: SIMD4<Float>
    var paneSize: SIMD2<Float>
    var cornerRadius: Float
    var mirror: Float
    var color: ColorUniforms
    var turns: Float
    var feather: Float
    var target: ColorUniforms
    var opacity: Float
}

private struct BlitUniforms {
    var rect: SIMD4<Float>
    var uv0: SIMD2<Float>
    var uv1: SIMD2<Float>
    var uv2: SIMD2<Float>
    var uv3: SIMD2<Float>

    init(rect: LayoutRect = .full, corners: [LayoutPoint]) {
        self.rect = SIMD4(Float(rect.x), Float(rect.y), Float(rect.width), Float(rect.height))
        uv0 = SIMD2(Float(corners[0].x), Float(corners[0].y))
        uv1 = SIMD2(Float(corners[1].x), Float(corners[1].y))
        uv2 = SIMD2(Float(corners[2].x), Float(corners[2].y))
        uv3 = SIMD2(Float(corners[3].x), Float(corners[3].y))
    }
}

private enum Stage: Hashable {
    case pane
    /// A pane whose picture is smaller than itself.
    case paneSurround
    /// The small copy of a picture that shows around it then.
    case surround
    case blit
    case paneLuma
    case paneChroma
}

private struct PipelineKey: Hashable {
    var stage: Stage
    var format: MTLPixelFormat
}

/// One picture in a pane.
private struct Layer {
    /// The place and shape on the canvas.
    var pane: Pane
    var buffer: CVPixelBuffer
    /// The part of the picture it shows, before `zoom`.
    var section: Pane
    var zoom = 1.0
    var opacity = 1.0
}

/// Not thread safe: every call must come from one queue.
final class Compositor: @unchecked Sendable {
    let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let library: MTLLibrary
    private let textureCache: CVMetalTextureCache
    private var pipelines: [PipelineKey: MTLRenderPipelineState] = [:]
    /// Preview frames still on the GPU; counted from the completion handler too.
    private var previewInFlight = 0
    private let previewLock = NSLock()
    /// One less than the drawables of a layer: asking for a drawable must not block the capture queue.
    private static let maxPreviewInFlight = 2
    /// The canvas as the preview shows it, at the size it has on screen.
    private var previewTexture: MTLTexture?
    private var surroundTexture: MTLTexture?
    /// Small enough to be a strong blur when drawn over a whole pane.
    private static let surroundWidth = 32
    private(set) var canvas = Canvas(width: 0, height: 0)
    private(set) var range = DynamicRange.sdr

    init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) throws {
        guard let device, let commandQueue = device.makeCommandQueue() else { throw CompositorError.noDevice }
        self.device = device
        self.commandQueue = commandQueue
        guard let library = try? device.makeDefaultLibrary(bundle: Bundle(for: Compositor.self)) else {
            throw CompositorError.noLibrary
        }
        self.library = library
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        guard let cache else { throw CompositorError.noTextureCache }
        textureCache = cache
    }

    static func drawableFormat(for range: DynamicRange) -> MTLPixelFormat {
        range == .hlg ? .bgr10a2Unorm : .bgra8Unorm
    }

    func configure(canvas: Canvas, range: DynamicRange) {
        guard canvas != self.canvas || range != self.range else { return }
        self.canvas = canvas
        self.range = range
        CVMetalTextureCacheFlush(textureCache, 0)
        // Compile now, not inside the first frame and the first recorded frame.
        let isHLG = range == .hlg
        _ = pipeline(.pane, format: Compositor.drawableFormat(for: range))
        _ = pipeline(.paneSurround, format: Compositor.drawableFormat(for: range))
        _ = pipeline(.surround, format: Compositor.drawableFormat(for: range))
        _ = pipeline(.blit, format: Compositor.drawableFormat(for: range))
        _ = pipeline(.paneLuma, format: isHLG ? .r16Unorm : .r8Unorm)
        _ = pipeline(.paneChroma, format: isHLG ? .rg16Unorm : .rg8Unorm)
    }

    /// Renders the output and the preview of a request, each only when asked for. The result and `completion`
    /// (true when the GPU finished the frame) speak for the output, or for the preview when there is no output.
    /// `completion` only runs when the result is true.
    @discardableResult
    func render(_ request: RenderRequest, wait: Bool = false, completion: (@Sendable (Bool) -> Void)? = nil) -> Bool {
        guard canvas.width > 0, canvas.height > 0 else { return false }
        guard let output = request.output else {
            return request.preview.map { renderPreview(request, target: $0, completion: completion) } ?? false
        }
        // The recorded frame goes first and on its own: the preview can neither delay nor fail it.
        let rendered = renderOutput(request, into: output, wait: wait, completion: completion)
        if let preview = request.preview {
            renderPreview(request, target: preview, completion: nil)
        }
        return rendered
    }

    private func renderOutput(
        _ request: RenderRequest,
        into output: CVPixelBuffer,
        wait: Bool,
        completion: (@Sendable (Bool) -> Void)?
    ) -> Bool {
        guard let outputRange = PixelBuffers.range(of: output), let commandBuffer = commandQueue.makeCommandBuffer()
        else { return false }
        var retained: [CVMetalTexture] = []
        let coding = ColorCoding(range: outputRange)
        for (plane, stage) in [(0, Stage.paneLuma), (1, Stage.paneChroma)] {
            let offset = plane == 0 ? coding.lumaOffset : coding.chromaOffset
            guard
                let target = texture(from: output, plane: plane, range: outputRange, retained: &retained),
                compose(
                    request,
                    into: target,
                    stage: stage,
                    coding: coding,
                    clear: MTLClearColor(red: offset, green: offset, blue: 0, alpha: 1),
                    commandBuffer: commandBuffer,
                    retained: &retained
                )
            else { return false }
        }
        let keep = Retained(
            cache: textureCache,
            textures: retained,
            buffers: Array(request.buffers.values) + [output]
        )
        commandBuffer.addCompletedHandler { finished in
            let succeeded = finished.status == .completed
            if !succeeded {
                Diagnostics.shared.count("gpu.failed")
            }
            keep.release()
            completion?(succeeded)
        }
        commandBuffer.commit()
        if wait {
            commandBuffer.waitUntilCompleted()
        }
        return true
    }

    /// A preview frame is skipped when the GPU or the screen is behind, so the capture queue never piles up work.
    @discardableResult
    private func renderPreview(
        _ request: RenderRequest,
        target: PreviewTarget,
        completion: (@Sendable (Bool) -> Void)?
    ) -> Bool {
        let admitted = previewLock.withLock { () -> Bool in
            guard previewInFlight < Compositor.maxPreviewInFlight else { return false }
            previewInFlight += 1
            return true
        }
        guard admitted else { return false }
        var committed = false
        defer {
            if !committed {
                previewLock.withLock { previewInFlight -= 1 }
            }
        }
        guard let small = previewCanvasTexture(for: target), let commandBuffer = commandQueue.makeCommandBuffer()
        else { return false }
        var retained: [CVMetalTexture] = []
        guard composePreview(request, into: small, commandBuffer: commandBuffer, retained: &retained)
        else { return false }

        let asked = CACurrentMediaTime()
        let drawable = target.layer.nextDrawable()
        if CACurrentMediaTime() - asked > 0.008 {
            Diagnostics.shared.count("preview.slowDrawable")
        }
        if let drawable {
            let mapping = ViewMapping(
                viewWidth: Double(drawable.texture.width),
                viewHeight: Double(drawable.texture.height),
                canvas: canvas,
                quarterTurns: target.quarterTurns,
                fill: target.fill
            )
            if let state = pipeline(.blit, format: drawable.texture.pixelFormat) {
                let uniforms = BlitUniforms(rect: mapping.displayRect, corners: mapping.canvasCorners)
                draw(small, into: drawable.texture, state: state, uniforms: uniforms, commandBuffer: commandBuffer)
            }
            commandBuffer.present(drawable)
        }

        let under = request.drawn.values.compactMap(\.under?.buffer)
        let buffers = Array(request.buffers.values) + under
        let keep = Retained(cache: textureCache, textures: retained, buffers: buffers)
        commandBuffer.addCompletedHandler { [weak self] finished in
            let succeeded = finished.status == .completed
            if !succeeded {
                Diagnostics.shared.count("gpu.failed")
            }
            keep.release()
            if let self {
                previewLock.withLock { self.previewInFlight -= 1 }
            }
            completion?(succeeded)
        }
        committed = true
        commandBuffer.commit()
        return true
    }

    private func composePreview(
        _ request: RenderRequest,
        into target: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        retained: inout [CVMetalTexture]
    ) -> Bool {
        compose(
            request,
            into: target,
            stage: .pane,
            coding: ColorCoding(range: range),
            clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1),
            drawn: request.drawn,
            commandBuffer: commandBuffer,
            retained: &retained
        )
    }

    /// The preview of a request in a texture of the caller's instead of on a screen, for tests.
    func composePreview(_ request: RenderRequest, into target: MTLTexture) -> Bool {
        var retained: [CVMetalTexture] = []
        guard let commandBuffer = commandQueue.makeCommandBuffer(),
              composePreview(request, into: target, commandBuffer: commandBuffer, retained: &retained)
        else { return false }
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        return commandBuffer.status == .completed
    }

    /// Draws the panes into one target: the RGB preview canvas, or one plane of a biplanar output.
    private func compose(
        _ request: RenderRequest,
        into target: MTLTexture,
        stage: Stage,
        coding: ColorCoding,
        clear: MTLClearColor,
        drawn: [CameraPosition: DrawnPicture] = [:],
        commandBuffer: MTLCommandBuffer,
        retained: inout [CVMetalTexture]
    ) -> Bool {
        let pictures = layers(of: request, drawn: drawn)
        // Before the pass into `target` begins: one cannot be encoded inside another.
        let smaller = pictures.first { reachesPast($0, request: request) }
        let surround = smaller.flatMap { layer in
            smallCopy(of: layer.buffer, commandBuffer: commandBuffer, retained: &retained)
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = clear
        pass.colorAttachments[0].storeAction = .store
        guard
            let state = pipeline(stage, format: target.pixelFormat),
            let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass)
        else { return false }
        let surrounded = surround == nil ? nil : pipeline(.paneSurround, format: target.pixelFormat)
        for layer in pictures {
            let buffer = layer.buffer
            let pane = layer.pane
            guard
                let bufferRange = PixelBuffers.range(of: buffer),
                let luma = texture(from: buffer, plane: 0, range: bufferRange, retained: &retained),
                let chroma = texture(from: buffer, plane: 1, range: bufferRange, retained: &retained)
            else { continue }
            let turns = quarterTurns(of: pane.camera, in: request)
            let source = sourceRect(of: layer, turns: turns)
            let paneWidth = pane.frame.width * Double(target.width)
            let paneHeight = pane.frame.height * Double(target.height)
            var uniforms = PaneUniforms(
                frame: SIMD4(
                    Float(pane.frame.x),
                    Float(pane.frame.y),
                    Float(pane.frame.width),
                    Float(pane.frame.height)
                ),
                source: SIMD4(Float(source.x), Float(source.y), Float(source.width), Float(source.height)),
                paneSize: SIMD2(Float(paneWidth), Float(paneHeight)),
                cornerRadius: Float(pane.radius(width: paneWidth, height: paneHeight)),
                mirror: (pane.camera == .front ? request.mirrorFront : request.mirrorBack) ? 1 : 0,
                color: ColorUniforms(ColorCoding(range: bufferRange)),
                turns: Float(turns),
                feather: Float(pane.featherWidth(width: paneWidth, height: paneHeight)),
                target: ColorUniforms(coding),
                opacity: Float(layer.opacity)
            )
            if let surrounded, reachesPast(layer, request: request) {
                encoder.setRenderPipelineState(surrounded)
                encoder.setFragmentTexture(surround, index: 2)
            } else {
                encoder.setRenderPipelineState(state)
            }
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<PaneUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PaneUniforms>.stride, index: 0)
            encoder.setFragmentTexture(luma, index: 0)
            encoder.setFragmentTexture(chroma, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        encoder.endEncoding()
        return true
    }

    /// The pictures of all panes, bottom first.
    private func layers(of request: RenderRequest, drawn: [CameraPosition: DrawnPicture]) -> [Layer] {
        request.layout.sortedPanes.flatMap { pane -> [Layer] in
            let drawing = drawn[pane.camera]
            var layers: [Layer] = []
            if let under = drawing?.under {
                layers.append(Layer(pane: pane, buffer: under.buffer, section: under.section ?? pane, zoom: under.zoom))
            }
            if let buffer = request.buffers[pane.camera] {
                let zoom = drawing?.zoom ?? 1
                let opacity = drawing?.opacity ?? 1
                layers.append(Layer(pane: pane, buffer: buffer, section: pane, zoom: zoom, opacity: opacity))
            }
            return layers
        }
    }

    private func quarterTurns(of camera: CameraPosition, in request: RenderRequest) -> Int {
        ((request.turns[camera] ?? 0) % 4 + 4) % 4
    }

    /// The part of the upright picture a layer shows.
    private func sourceRect(of layer: Layer, turns: Int) -> LayoutRect {
        let width = Double(CVPixelBufferGetWidth(layer.buffer))
        let bufferAspect = width / Double(max(CVPixelBufferGetHeight(layer.buffer), 1))
        let sourceAspect = turns % 2 == 0 ? bufferAspect : 1 / bufferAspect
        let source = layer.section.sourceRect(canvasAspect: canvas.aspect, sourceAspect: sourceAspect)
        guard layer.zoom != 1 else { return source }
        // Around the middle, as a lens does it; a followed face stays in the middle of its section.
        let center = layer.section.followsFace == true ? source.center : .center
        return source.zoomed(by: layer.zoom, around: center)
    }

    /// Whether a layer shows more than its picture has.
    private func reachesPast(_ layer: Layer, request: RenderRequest) -> Bool {
        guard layer.zoom < 0.999 else { return false }
        let source = sourceRect(of: layer, turns: quarterTurns(of: layer.pane.camera, in: request))
        let first = LayoutPoint(x: source.x, y: source.y)
        let last = LayoutPoint(x: source.maxX, y: source.maxY)
        return !LayoutRect.full.contains(first, margin: 0.001) || !LayoutRect.full.contains(last, margin: 0.001)
    }

    /// A small, darkened copy of a picture as its buffer lies. Drawn large around the picture, mirrored, it is a strong
    /// blur of its edge.
    private func smallCopy(
        of buffer: CVPixelBuffer,
        commandBuffer: MTLCommandBuffer,
        retained: inout [CVMetalTexture]
    ) -> MTLTexture? {
        guard
            let bufferRange = PixelBuffers.range(of: buffer),
            let luma = texture(from: buffer, plane: 0, range: bufferRange, retained: &retained),
            let chroma = texture(from: buffer, plane: 1, range: bufferRange, retained: &retained)
        else { return nil }
        let height = max(Compositor.surroundWidth * luma.height / max(luma.width, 1), 1)
        let format = Compositor.drawableFormat(for: range)
        if surroundTexture?.height != height || surroundTexture?.pixelFormat != format {
            surroundTexture = canvasTexture(width: Compositor.surroundWidth, height: height, format: format)
        }
        guard let small = surroundTexture, let state = pipeline(.surround, format: format) else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = small
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        // The whole buffer as it lies.
        let mapping = ViewMapping(viewWidth: 1, viewHeight: 1, canvas: canvas)
        var uniforms = BlitUniforms(corners: mapping.canvasCorners)
        var color = ColorUniforms(ColorCoding(range: bufferRange))
        encoder.setRenderPipelineState(state)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<BlitUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&color, length: MemoryLayout<ColorUniforms>.stride, index: 0)
        encoder.setFragmentTexture(luma, index: 0)
        encoder.setFragmentTexture(chroma, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        return small
    }

    private func canvasTexture(width: Int, height: Int, format: MTLPixelFormat) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        return device.makeTexture(descriptor: descriptor)
    }

    private func previewCanvasTexture(for preview: PreviewTarget) -> MTLTexture? {
        let size = preview.layer.drawableSize
        guard size.width >= 1, size.height >= 1 else { return nil }
        let mapping = ViewMapping(
            viewWidth: Double(size.width),
            viewHeight: Double(size.height),
            canvas: canvas,
            quarterTurns: preview.quarterTurns,
            fill: preview.fill
        )
        // Pixels the canvas covers on the drawable per canvas pixel; never magnify past the real canvas.
        let shownWidth = Double(mapping.quarterTurns % 2 == 0 ? canvas.width : canvas.height)
        let scale = min(1, mapping.displayRect.width * Double(size.width) / shownWidth)
        let width = max(Int((Double(canvas.width) * scale).rounded()), 1)
        let height = max(Int((Double(canvas.height) * scale).rounded()), 1)
        let format = Compositor.drawableFormat(for: range)
        if let previewTexture, previewTexture.width == width, previewTexture.height == height,
           previewTexture.pixelFormat == format
        {
            return previewTexture
        }
        previewTexture = canvasTexture(width: width, height: height, format: format)
        return previewTexture
    }

    private func draw(
        _ source: MTLTexture,
        into target: MTLTexture,
        state: MTLRenderPipelineState,
        uniforms: BlitUniforms,
        commandBuffer: MTLCommandBuffer
    ) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        var uniforms = uniforms
        encoder.setRenderPipelineState(state)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<BlitUniforms>.stride, index: 0)
        encoder.setFragmentTexture(source, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
    }

    private func texture(
        from buffer: CVPixelBuffer,
        plane: Int,
        range: DynamicRange,
        retained: inout [CVMetalTexture]
    ) -> MTLTexture? {
        let format: MTLPixelFormat = switch (range, plane) {
        case (.sdr, 0): .r8Unorm
        case (.sdr, _): .rg8Unorm
        case (.hlg, 0): .r16Unorm
        case (.hlg, _): .rg16Unorm
        }
        var texture: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            textureCache,
            buffer,
            nil,
            format,
            CVPixelBufferGetWidthOfPlane(buffer, plane),
            CVPixelBufferGetHeightOfPlane(buffer, plane),
            plane,
            &texture
        )
        guard let texture else { return nil }
        retained.append(texture)
        return CVMetalTextureGetTexture(texture)
    }

    private func pipeline(_ stage: Stage, format: MTLPixelFormat) -> MTLRenderPipelineState? {
        let key = PipelineKey(stage: stage, format: format)
        if let state = pipelines[key] {
            return state
        }
        let descriptor = MTLRenderPipelineDescriptor()
        switch stage {
        case .pane:
            descriptor.vertexFunction = library.makeFunction(name: "paneVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "paneFragment")
        case .paneSurround:
            descriptor.vertexFunction = library.makeFunction(name: "paneVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "paneSurroundFragment")
        case .surround:
            descriptor.vertexFunction = library.makeFunction(name: "blitVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "surroundFragment")
        case .blit:
            descriptor.vertexFunction = library.makeFunction(name: "blitVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "blitFragment")
        case .paneLuma:
            descriptor.vertexFunction = library.makeFunction(name: "paneVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "paneLumaFragment")
        case .paneChroma:
            descriptor.vertexFunction = library.makeFunction(name: "paneVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "paneChromaFragment")
        }
        let attachment = descriptor.colorAttachments[0]
        attachment?.pixelFormat = format
        if stage != .blit, stage != .surround {
            attachment?.isBlendingEnabled = true
            attachment?.sourceRGBBlendFactor = .sourceAlpha
            attachment?.destinationRGBBlendFactor = .oneMinusSourceAlpha
            attachment?.sourceAlphaBlendFactor = .one
            attachment?.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        guard let state = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        pipelines[key] = state
        return state
    }
}

/// Keeps what the GPU reads alive until it is done; the textures need their cache to outlive them.
private final class Retained: @unchecked Sendable {
    private let cache: CVMetalTextureCache
    private var textures: [CVMetalTexture]
    private var buffers: [CVPixelBuffer]

    init(cache: CVMetalTextureCache, textures: [CVMetalTexture], buffers: [CVPixelBuffer]) {
        self.cache = cache
        self.textures = textures
        self.buffers = buffers
    }

    func release() {
        textures.removeAll()
        buffers.removeAll()
    }
}
