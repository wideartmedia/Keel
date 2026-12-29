// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import CoreVideo
import Metal
import KeelCore

public enum EngineError: Error, CustomStringConvertible {
    case noGPU
    case renderFailed
    case exportFailed(Failure)
    case noSpace(needed: Int64)
    case cannotReplaceSource
    case folderNotWritable

    public enum Failure: Equatable, Sendable {
        case emptyRange, start, decoding, writing, frame, audio
        /// Komunikat systemu, w jego języku.
        case system(String)
    }

    /// Opis dla narzędzi i logów; interfejs ma własne tłumaczenia.
    public var description: String {
        switch self {
        case .noGPU: return "No Metal-compatible GPU was found."
        case .renderFailed: return "The GPU could not process a frame."
        case .exportFailed(let why): return "Export failed: \(why)"
        case .folderNotWritable: return "The selected folder is not writable."
        case .cannotReplaceSource: return "The result cannot replace the original recording."
        case .noSpace(let needed): return "Not enough disk space. About \(needed / 1_000_000_000 + 1) GB is needed."
        }
    }
}

/// Parametry przekształcenia w układzie pamięci wspólnym z shaderem.
struct WarpUniforms {
    var k: SIMD4<Float>
    var sourceCenter: SIMD2<Float>
    var sourceSize: SIMD2<Float>
    var outputCenter: SIMD2<Float>
    var focal: Float
    var outputScale: Float
    var maxRadius: Float
    var maxAngle: Float
    var rowMargin: Float
    var stretch: Float
    var rowKnots: UInt32
    var tableSize: UInt32
    var tenBit: UInt32
    var gain: Float = 1
    var origin = SIMD2<UInt32>()

    init(plan: StabilizationPlan, warp: FrameWarp, outWidth: Int, outHeight: Int, tenBit: Bool) {
        // Mniejsza rozdzielczość lub zoom < 1 pomniejszają środek kadru.
        let ratio = Double(plan.width) / Double(outWidth)
        let lens = plan.lens
        k = SIMD4(lens.k.map(Float.init))
        sourceCenter = SIMD2(Float(lens.center.x), Float(lens.center.y))
        sourceSize = SIMD2(Float(plan.width), Float(plan.height))
        outputCenter = SIMD2(Float(outWidth - 1) / 2, Float(outHeight - 1) / 2)
        focal = Float(lens.focal)
        outputScale = Float(ratio / (lens.focal * warp.zoom))
        maxRadius = Float(plan.projection.maxRadius)
        maxAngle = Float(lens.maxAngle)
        rowMargin = Float(StabilizationPlan.rowMargin)
        stretch = Float(min(max(ratio / warp.zoom, 1), 2))
        rowKnots = UInt32(warp.rows.count)
        tableSize = UInt32(OutputProjection.tableSize)
        self.tenBit = tenBit ? 1 : 0
    }

    /// Sąsiednie węzły muszą leżeć na tej samej półkuli, bo shader interpoluje je liniowo.
    static func rows(_ warp: FrameWarp) -> [SIMD4<Float>] {
        var rows = warp.rows.map { SIMD4<Float>(Float($0.x), Float($0.y), Float($0.z), Float($0.w)) }
        for i in 1..<rows.count where (rows[i] * rows[i - 1]).sum() < 0 { rows[i] = -rows[i] }
        return rows
    }
}

extension CVPixelBuffer {
    var isTenBit: Bool {
        let format = CVPixelBufferGetPixelFormatType(self)
        return format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange || format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
    }

    func plane(_ index: Int, _ cache: CVMetalTextureCache, _ usage: MTLTextureUsage) throws -> (CVMetalTexture, MTLTexture) {
        let format: MTLPixelFormat = index == 0 ? (isTenBit ? .r16Unorm : .r8Unorm) : (isTenBit ? .rg16Unorm : .rg8Unorm)
        var wrapped: CVMetalTexture?
        let attributes = [kCVMetalTextureUsage as String: usage.rawValue] as CFDictionary
        guard CVMetalTextureCacheCreateTextureFromImage(
            nil, cache, self, attributes, format, CVPixelBufferGetWidthOfPlane(self, index),
            CVPixelBufferGetHeightOfPlane(self, index), index, &wrapped) == kCVReturnSuccess,
            let wrapped, let result = CVMetalTextureGetTexture(wrapped) else { throw EngineError.renderFailed }
        return (wrapped, result)
    }
}

/// Przekształcenie klatki na GPU. Luma i chroma są liczone osobno w natywnym YCbCr, bez konwersji koloru.
public final class WarpRenderer {
    public let device: MTLDevice
    private let queue: MTLCommandQueue
    private let luma: MTLComputePipelineState
    private let chroma: MTLComputePipelineState
    private let kernel: MTLBuffer
    private var cache: CVMetalTextureCache

    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw EngineError.noGPU }
        let library = try device.makeLibrary(source: WarpShader.source, options: nil)
        guard let lumaFunction = library.makeFunction(name: "warpLuma"),
              let chromaFunction = library.makeFunction(name: "warpChroma") else { throw EngineError.noGPU }
        luma = try device.makeComputePipelineState(function: lumaFunction)
        chroma = try device.makeComputePipelineState(function: chromaFunction)
        let weights = (0...3 * 256 + 1).map { i -> Float in
            let x = Double(i) / 256 * .pi
            return x >= 3 * .pi ? 0 : x < 1e-9 ? 1 : Float(sin(x) / x * sin(x / 3) / (x / 3))
        }
        var created: CVMetalTextureCache?
        guard let buffer = device.makeBuffer(bytes: weights, length: weights.count * 4),
              CVMetalTextureCacheCreate(nil, nil, device, nil, &created) == kCVReturnSuccess, let created else {
            throw EngineError.noGPU
        }
        (self.device, self.queue, kernel, cache) = (device, queue, buffer, created)
    }

    /// Zleca przekształcenie i od razu wraca; wynik jest gotowy po zakończeniu zwróconego bufora poleceń.
    /// `half` zapisuje wynik w lewej (0) albo prawej (1) połowie obrazu docelowego.
    public func render(_ source: CVPixelBuffer, to target: CVPixelBuffer, warp: FrameWarp, plan: StabilizationPlan, half: Int? = nil) throws
        -> MTLCommandBuffer {
        guard CVPixelBufferGetWidth(source) == plan.width, CVPixelBufferGetHeight(source) == plan.height else {
            throw EngineError.renderFailed
        }
        let outWidth = CVPixelBufferGetWidth(target) / (half == nil ? 1 : 2), outHeight = CVPixelBufferGetHeight(target)
        var uniforms = WarpUniforms(plan: plan, warp: warp, outWidth: outWidth, outHeight: outHeight, tenBit: target.isTenBit)
        if source.isTenBit, !target.isTenBit { uniforms.gain = 65535 / 64 / 4 / 255 }
        uniforms.origin = SIMD2(UInt32((half ?? 0) * outWidth), 0)
        let rows = WarpUniforms.rows(warp)
        let table = plan.projection.angles.map(Float.init)

        guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else {
            throw EngineError.renderFailed
        }
        var held: [CVMetalTexture] = []
        for (plane, state) in [luma, chroma].enumerated() {
            let input = try source.plane(plane, cache, .shaderRead)
            let output = try target.plane(plane, cache, .shaderWrite)
            held += [input.0, output.0]
            encoder.setComputePipelineState(state)
            encoder.setTexture(input.1, index: 0)
            encoder.setTexture(output.1, index: 1)
            encoder.setBytes(&uniforms, length: MemoryLayout<WarpUniforms>.stride, index: 0)
            encoder.setBytes(table, length: table.count * 4, index: 1)
            encoder.setBytes(rows, length: rows.count * 16, index: 2)
            encoder.setBuffer(kernel, offset: 0, index: 3)
            let w = state.threadExecutionWidth, h = state.maxTotalThreadsPerThreadgroup / w
            encoder.dispatchThreads(MTLSize(width: outWidth >> plane, height: outHeight >> plane, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        }
        encoder.endEncoding()
        // Tekstury i bufory pikseli muszą przeżyć wykonanie poleceń.
        let keep = (held, source, target)
        commands.addCompletedHandler { _ in withExtendedLifetime(keep) {} }
        commands.commit()
        return commands
    }

    public func flush() { CVMetalTextureCacheFlush(cache, 0) }
}
