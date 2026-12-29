// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import CoreVideo
import Metal
import QuartzCore
import KeelCore

public enum PreviewMode: UInt32, Sendable {
    case after, before, split, sideBySide, crop
}

/// Rysuje klatkę źródłową i ustabilizowaną prosto na ekran.
public final class PreviewRenderer {
    private struct Uniforms {
        var before = SIMD4<Float>()
        var after = SIMD4<Float>()
        var beforeCell = SIMD4<Float>()
        var afterCell = SIMD4<Float>()
        var range = SIMD4<Float>()
        var matrix = SIMD4<Float>()
        var divider: Float = 0
        var background: Float = 0
        var line: Float = 1
        var mode: UInt32 = 0
        var outlineCount: UInt32 = 0
        var pad = (UInt32(0), UInt32(0), UInt32(0))
    }

    public static let pixelFormat = MTLPixelFormat.bgr10a2Unorm
    public let device: MTLDevice
    private let queue: MTLCommandQueue
    private let state: MTLRenderPipelineState
    private let cache: CVMetalTextureCache

    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw EngineError.noGPU }
        let library = try device.makeLibrary(source: PreviewShader.source, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "previewVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "previewFragment")
        descriptor.colorAttachments[0].pixelFormat = Self.pixelFormat
        state = try device.makeRenderPipelineState(descriptor: descriptor)
        var created: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &created) == kCVReturnSuccess, let created else {
            throw EngineError.noGPU
        }
        (self.device, self.queue, cache) = (device, queue, created)
    }

    /// Położenie obrazów w widoku: `before` i `after` to całe obrazy, `cells` to części widoku, w których są widoczne.
    public struct Layout {
        public var before = CGRect.zero, after = CGRect.zero
        public var cells = (before: CGRect.zero, after: CGRect.zero)
    }

    /// `magnification` to piksele widoku na piksel obrazu, nil dopasowuje obraz do widoku;
    /// `focus` to punkt obrazu (0...1) pokazywany na środku powiększenia.
    public static func layout(_ mode: PreviewMode, view: CGSize, image: CGSize, gap: Double, magnification: Double? = nil,
                              focus: CGPoint = CGPoint(x: 0.5, y: 0.5)) -> Layout {
        let columns = mode == .sideBySide ? 2.0 : 1.0
        let cell = CGSize(width: max((Double(view.width) - gap * (columns - 1)) / columns, 1), height: max(Double(view.height), 1))
        let fit = min(cell.width / image.width, cell.height / image.height)
        let scale = magnification ?? fit
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        func start(_ room: Double, _ length: Double, _ focus: Double) -> Double {
            length <= room ? (room - length) / 2 : min(max(room / 2 - focus * length, room - length), 0)
        }
        var rect = CGRect(origin: CGPoint(x: start(cell.width, size.width, focus.x), y: start(cell.height, size.height, focus.y)), size: size)
        // Przy dopasowaniu oba obrazy stoją obok siebie na środku, a nie na środkach swoich połówek.
        if columns == 2, magnification == nil { rect.origin.x = cell.width - size.width }
        var layout = Layout()
        (layout.before, layout.cells.before) = (rect, CGRect(origin: .zero, size: cell))
        (layout.after, layout.cells.after) = (rect, CGRect(origin: .zero, size: cell))
        if columns == 2 {
            layout.after.origin.x = cell.width + gap + (magnification == nil ? 0 : rect.minX)
            layout.cells.after.origin.x = cell.width + gap
        }
        return layout
    }

    /// Kolory liczy system według oznaczeń klatki; bez oznaczeń przyjmowany jest Rec.709.
    public static func colorSpace(of image: CVPixelBuffer) -> CGColorSpace? {
        CVBufferCopyAttachments(image, .shouldPropagate).flatMap { CVImageBufferCreateColorSpaceFromAttachments($0)?.takeRetainedValue() }
            ?? CGColorSpace(name: CGColorSpace.itur_709)
    }

    public func draw(_ image: CVPixelBuffer, frame: Int, plan: StabilizationPlan, mode: PreviewMode, divider: Double,
                     magnification: Double?, focus: CGPoint, background: Double, pixelsPerPoint: Double, to drawable: CAMetalDrawable) throws {
        guard let commands = queue.makeCommandBuffer() else { throw EngineError.renderFailed }
        let warp = plan.warp(frame), tenBit = image.isTenBit
        var uniforms = WarpUniforms(plan: plan, warp: warp, outWidth: plan.width, outHeight: plan.height, tenBit: tenBit)
        let size = CGSize(width: drawable.texture.width, height: drawable.texture.height)
        let layout = Self.layout(mode, view: size, image: CGSize(width: plan.width, height: plan.height), gap: 8 * pixelsPerPoint,
                                 magnification: magnification, focus: focus)
        func vector(_ r: CGRect) -> SIMD4<Float> { SIMD4(Float(r.minX), Float(r.minY), Float(r.width), Float(r.height)) }
        var view = Uniforms()
        (view.before, view.after) = (vector(layout.before), vector(layout.after))
        (view.beforeCell, view.afterCell) = (vector(layout.cells.before), vector(layout.cells.after))
        // Zakres wideo: 64-940 / 64-960 dla 10 bitów (w górnych bitach próbki 16-bitowej), 16-235 / 16-240 dla 8 bitów.
        view.range = tenBit ? SIMD4(65535 / 64 / 876, 64 / 876, 65535 / 64 / 896, 512 / 896)
            : SIMD4(255 / 219, 16 / 219, 255 / 224, 128 / 224)
        let matrix = CVBufferCopyAttachment(image, kCVImageBufferYCbCrMatrixKey, nil) as? String
        view.matrix = matrix == kCVImageBufferYCbCrMatrix_ITU_R_2020 as String ? SIMD4(1.4746, 0.16455, 0.57135, 1.8814)
            : SIMD4(1.5748, 0.18732, 0.46812, 1.8556)
        view.divider = Float(size.width * divider)
        view.background = Float(background)
        view.line = Float(0.75 * pixelsPerPoint)
        view.mode = mode.rawValue
        var outline = mode == .crop ? plan.outline(frame: frame).map { SIMD2<Float>(Float($0.x), Float($0.y)) } : []
        view.outlineCount = UInt32(outline.count)
        if outline.isEmpty { outline = [SIMD2()] }
        let rows = WarpUniforms.rows(warp), table = plan.projection.angles.map(Float.init)

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        let luma = try image.plane(0, cache, .shaderRead), chroma = try image.plane(1, cache, .shaderRead)
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { throw EngineError.renderFailed }
        encoder.setRenderPipelineState(state)
        encoder.setFragmentTexture(luma.1, index: 0)
        encoder.setFragmentTexture(chroma.1, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<WarpUniforms>.stride, index: 0)
        encoder.setFragmentBytes(table, length: table.count * 4, index: 1)
        encoder.setFragmentBytes(rows, length: rows.count * 16, index: 2)
        encoder.setFragmentBytes(&view, length: MemoryLayout<Uniforms>.stride, index: 3)
        encoder.setFragmentBytes(outline, length: outline.count * 8, index: 4)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        let keep = (luma.0, chroma.0, image)
        commands.addCompletedHandler { _ in withExtendedLifetime(keep) {} }
        commands.present(drawable)
        commands.commit()
    }
}
