import CoreVideo
import JanusKit
import Metal
import QuartzCore

struct PreviewTarget: @unchecked Sendable {
    let layer: CAMetalLayer
    var quarterTurns = 0
    var fill = false
}

struct RenderRequest: @unchecked Sendable {
    var layout: LayoutState
    var buffers: [CameraPosition: CVPixelBuffer]
    var mirrorFront = true
    var turns: [CameraPosition: Int] = [:]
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

    static let identity = BlitUniforms(corners: [
        LayoutPoint(x: 0, y: 0),
        LayoutPoint(x: 1, y: 0),
        LayoutPoint(x: 0, y: 1),
        LayoutPoint(x: 1, y: 1),
    ])
}

private enum Stage: Hashable {
    case pane
    case blit
    case luma
    case chroma
}

private struct PipelineKey: Hashable {
    var stage: Stage
    var format: MTLPixelFormat
}

/// Not thread safe: every call must come from one queue.
final class Compositor: @unchecked Sendable {
    let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let library: MTLLibrary
    private let textureCache: CVMetalTextureCache
    private var pipelines: [PipelineKey: MTLRenderPipelineState] = [:]
    /// Frames that only feed the preview and are still on the GPU; counted from the completion handler too.
    private var previewInFlight = 0
    private let previewLock = NSLock()
    private static let maxPreviewInFlight = 3
    private var canvasTexture: MTLTexture?
    /// Smaller stand-in for the canvas while nothing records it; sized to what the preview shows.
    private var previewTexture: MTLTexture?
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

    static func canvasFormat(for range: DynamicRange) -> MTLPixelFormat {
        range == .hlg ? .rgba16Float : .bgra8Unorm
    }

    static func drawableFormat(for range: DynamicRange) -> MTLPixelFormat {
        range == .hlg ? .bgr10a2Unorm : .bgra8Unorm
    }

    func configure(canvas: Canvas, range: DynamicRange) {
        guard canvas != self.canvas || range != self.range || canvasTexture == nil else { return }
        self.canvas = canvas
        self.range = range
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: Compositor.canvasFormat(for: range),
            width: max(canvas.width, 1),
            height: max(canvas.height, 1),
            mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        canvasTexture = device.makeTexture(descriptor: descriptor)
        CVMetalTextureCacheFlush(textureCache, 0)
        // Compile now, not inside the first frame and the first recorded frame.
        let isHLG = range == .hlg
        _ = pipeline(.pane, format: Compositor.canvasFormat(for: range))
        _ = pipeline(.blit, format: Compositor.drawableFormat(for: range))
        _ = pipeline(.luma, format: isHLG ? .r16Unorm : .r8Unorm)
        _ = pipeline(.chroma, format: isHLG ? .rg16Unorm : .rg8Unorm)
    }

    @discardableResult
    func render(_ request: RenderRequest, wait: Bool = false, completion: (@Sendable () -> Void)? = nil) -> Bool {
        // A recorded frame is bounded by its recorder; a preview-only frame is dropped when the GPU is behind,
        // so the capture queue never piles up work or waits for a drawable.
        let previewOnly = request.output == nil && !wait
        if previewOnly {
            let admitted = previewLock.withLock { () -> Bool in
                guard previewInFlight < Compositor.maxPreviewInFlight else { return false }
                previewInFlight += 1
                return true
            }
            guard admitted else { return false }
        }
        var committed = false
        defer {
            if previewOnly, !committed {
                previewLock.withLock { previewInFlight -= 1 }
            }
        }
        guard let canvasTexture, let commandBuffer = commandQueue.makeCommandBuffer() else { return false }
        var retained: [CVMetalTexture] = []

        // Only a composited recording reads the full canvas; a preview-only frame is rendered at preview size.
        var rendered = canvasTexture
        if request.output == nil, !wait, let preview = request.preview,
           let smaller = previewCanvasTexture(for: preview, canvasTexture: canvasTexture)
        {
            rendered = smaller
        }

        let compose = MTLRenderPassDescriptor()
        compose.colorAttachments[0].texture = rendered
        compose.colorAttachments[0].loadAction = .clear
        compose.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        compose.colorAttachments[0].storeAction = .store
        guard
            let panePipeline = pipeline(.pane, format: rendered.pixelFormat),
            let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: compose)
        else { return false }
        encoder.setRenderPipelineState(panePipeline)
        for pane in request.layout.sortedPanes {
            guard
                let buffer = request.buffers[pane.camera],
                let bufferRange = PixelBuffers.range(of: buffer),
                let luma = texture(from: buffer, plane: 0, range: bufferRange, retained: &retained),
                let chroma = texture(from: buffer, plane: 1, range: bufferRange, retained: &retained)
            else { continue }
            let turns = ((request.turns[pane.camera] ?? 0) % 4 + 4) % 4
            let bufferAspect = Double(CVPixelBufferGetWidth(buffer)) / Double(max(CVPixelBufferGetHeight(buffer), 1))
            let sourceAspect = turns % 2 == 0 ? bufferAspect : 1 / bufferAspect
            let source = pane.sourceRect(canvasAspect: canvas.aspect, sourceAspect: sourceAspect)
            let paneWidth = pane.frame.width * Double(rendered.width)
            let paneHeight = pane.frame.height * Double(rendered.height)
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
                mirror: pane.camera == .front && request.mirrorFront ? 1 : 0,
                color: ColorUniforms(ColorCoding(range: bufferRange)),
                turns: Float(turns),
                feather: Float(pane.featherWidth(width: paneWidth, height: paneHeight))
            )
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<PaneUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PaneUniforms>.stride, index: 0)
            encoder.setFragmentTexture(luma, index: 0)
            encoder.setFragmentTexture(chroma, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        encoder.endEncoding()

        if let output = request.output, let outputRange = PixelBuffers.range(of: output) {
            var color = ColorUniforms(ColorCoding(range: outputRange))
            for (plane, stage) in [(0, Stage.luma), (1, Stage.chroma)] {
                guard
                    let target = texture(from: output, plane: plane, range: outputRange, retained: &retained),
                    let state = pipeline(stage, format: target.pixelFormat)
                else { continue }
                draw(
                    canvasTexture,
                    into: target,
                    state: state,
                    uniforms: .identity,
                    color: &color,
                    commandBuffer: commandBuffer
                )
            }
        }

        if let preview = request.preview, let drawable = preview.layer.nextDrawable() {
            let mapping = ViewMapping(
                viewWidth: Double(drawable.texture.width),
                viewHeight: Double(drawable.texture.height),
                canvas: canvas,
                quarterTurns: preview.quarterTurns,
                fill: preview.fill
            )
            if let state = pipeline(.blit, format: drawable.texture.pixelFormat) {
                var color = ColorUniforms(ColorCoding(range: range))
                let uniforms = BlitUniforms(rect: mapping.displayRect, corners: mapping.canvasCorners)
                draw(
                    rendered,
                    into: drawable.texture,
                    state: state,
                    uniforms: uniforms,
                    color: &color,
                    commandBuffer: commandBuffer
                )
            }
            commandBuffer.present(drawable)
        }

        let keep = Retained(
            cache: textureCache,
            textures: retained,
            buffers: Array(request.buffers.values) + [request.output].compactMap(\.self)
        )
        commandBuffer.addCompletedHandler { [weak self] finished in
            if finished.status != .completed {
                Diagnostics.shared.count("gpu.failed")
            }
            keep.release()
            if previewOnly, let self {
                previewLock.withLock { self.previewInFlight -= 1 }
            }
            completion?()
        }
        committed = true
        commandBuffer.commit()
        if wait {
            commandBuffer.waitUntilCompleted()
        }
        return true
    }

    private func previewCanvasTexture(for preview: PreviewTarget, canvasTexture: MTLTexture) -> MTLTexture? {
        let size = preview.layer.drawableSize
        guard canvas.width > 0, canvas.height > 0, size.width >= 1, size.height >= 1 else { return nil }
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
        if width >= canvasTexture.width, height >= canvasTexture.height {
            return nil
        }
        let format = Compositor.canvasFormat(for: range)
        if let previewTexture, previewTexture.width == width, previewTexture.height == height,
           previewTexture.pixelFormat == format
        {
            return previewTexture
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        previewTexture = device.makeTexture(descriptor: descriptor)
        return previewTexture
    }

    private func draw(
        _ source: MTLTexture,
        into target: MTLTexture,
        state: MTLRenderPipelineState,
        uniforms: BlitUniforms,
        color: inout ColorUniforms,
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
        encoder.setFragmentBytes(&color, length: MemoryLayout<ColorUniforms>.stride, index: 1)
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
        case .blit:
            descriptor.vertexFunction = library.makeFunction(name: "blitVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "blitFragment")
        case .luma:
            descriptor.vertexFunction = library.makeFunction(name: "blitVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "lumaFragment")
        case .chroma:
            descriptor.vertexFunction = library.makeFunction(name: "blitVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "chromaFragment")
        }
        let attachment = descriptor.colorAttachments[0]
        attachment?.pixelFormat = format
        if stage == .pane {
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
