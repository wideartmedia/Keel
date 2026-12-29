// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import KeelCore
import KeelNative

/// Dane jednej klatki w układzie, którego oczekuje shader.
struct WarpParameters {
    private var constants = KNWarp()
    private let table: [Float]
    private var rows: [Float] = []

    /// `half` zapisuje wynik w lewej (0) albo prawej (1) połowie obrazu docelowego.
    init(_ plan: StabilizationPlan, frame: Int, width: Int, height: Int, sourceTenBit: Bool, tenBit: Bool, half: Int = 0) {
        let warp = plan.warp(frame), lens = plan.lens
        // Mniejsza rozdzielczość lub zoom < 1 pomniejszają środek kadru.
        let ratio = Double(plan.width) / Double(width)
        constants.k = (Float(lens.k[0]), Float(lens.k[1]), Float(lens.k[2]), Float(lens.k[3]))
        constants.source_center = (Float(lens.center.x), Float(lens.center.y))
        constants.source_size = (Float(plan.width), Float(plan.height))
        constants.output_center = (Float(width - 1) / 2, Float(height - 1) / 2)
        constants.focal = Float(lens.focal)
        constants.output_scale = Float(ratio / (lens.focal * warp.zoom))
        constants.max_radius = Float(plan.projection.maxRadius)
        constants.max_angle = Float(lens.maxAngle)
        constants.row_margin = Float(StabilizationPlan.rowMargin)
        constants.stretch = Float(min(max(ratio / warp.zoom, 1), 2))
        constants.row_knots = UInt32(warp.rows.count)
        constants.table_size = UInt32(OutputProjection.tableSize)
        constants.ten_bit = tenBit ? 1 : 0
        // 10 bitów leży w górnej części próbki 16-bitowej, więc ma trochę inną skalę niż 8 bitów.
        constants.gain = sourceTenBit == tenBit ? 1 : sourceTenBit ? 65535 / 64 / 4 / 255 : 255 * 4 * 64 / 65535
        constants.origin = (UInt32(half * width), 0)
        constants.size = (UInt32(width), UInt32(height))
        table = plan.projection.angles.map(Float.init)
        // Sąsiednie węzły muszą leżeć na tej samej półkuli, bo shader interpoluje je liniowo.
        var previous = SIMD4<Float>()
        for q in warp.rows {
            var row = SIMD4<Float>(Float(q.x), Float(q.y), Float(q.z), Float(q.w))
            if (row * previous).sum() < 0 { row = -row }
            rows += [row.x, row.y, row.z, row.w]
            previous = row
        }
    }

    func use<T>(_ body: (UnsafePointer<KNWarpSet>) throws -> T) rethrows -> T {
        try table.withUnsafeBufferPointer { table in
            try rows.withUnsafeBufferPointer { rows in
                var set = KNWarpSet(constants: constants, table: table.baseAddress, rows: rows.baseAddress)
                return try body(&set)
            }
        }
    }
}
