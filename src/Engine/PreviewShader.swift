// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

/// Podgląd na ekranie: te same równania co w eksporcie, prostsze próbkowanie i konwersja do RGB.
enum PreviewShader {
    static let source = WarpShader.source + """

    struct PreviewUniforms {
        float4 before;          // prostokąty obrazów w pikselach widoku: x, y, szerokość, wysokość
        float4 after;
        float4 beforeCell;      // widoczne części widoku
        float4 afterCell;
        float4 range;           // skala i przesunięcie lumy, skala i przesunięcie chrominancji
        float4 matrix;          // Cr->R, Cb->G, Cr->G, Cb->B
        float divider;
        float background;
        float line;
        uint mode;
        uint outlineCount;
        uint pad0, pad1, pad2;
    };

    enum PreviewMode : uint { showAfter = 0, showBefore = 1, split = 2, sideBySide = 3, crop = 4 };

    vertex float4 previewVertex(uint id [[vertex_id]]) {
        return float4(id == 1 ? 3 : -1, id == 2 ? 3 : -1, 0, 1);
    }

    static float3 sampleColor(texture2d<float> luma, texture2d<float> chroma, float2 p, float footprint, float2 size,
                              constant PreviewUniforms &v) {
        constexpr sampler linear(filter::linear, address::clamp_to_edge);
        float y = 0;
        float2 c = 0;
        for (int j = -1; j <= 1; ++j) for (int i = -1; i <= 1; ++i) {
            float2 at = (p + 0.5f + float2(i, j) * footprint / 3) / size;
            y += luma.sample(linear, at).r;
            c += chroma.sample(linear, at).rg;
        }
        y = y / 9 * v.range.x - v.range.y;
        c = c / 9 * v.range.z - v.range.w;
        return saturate(float3(y + v.matrix.x * c.y, y - v.matrix.y * c.x - v.matrix.z * c.y, y + v.matrix.w * c.x));
    }

    static bool inside(float2 p, float4 rect) { return all(p >= rect.xy) && all(p < rect.xy + rect.zw); }

    fragment float4 previewFragment(float4 position [[position]], texture2d<float> luma [[texture(0)]],
                                    texture2d<float> chroma [[texture(1)]], constant Uniforms &u [[buffer(0)]],
                                    constant float *table [[buffer(1)]], constant float4 *rows [[buffer(2)]],
                                    constant PreviewUniforms &v [[buffer(3)]], constant float2 *outline [[buffer(4)]]) {
        float2 p = position.xy;
        bool original = v.mode == showBefore || v.mode == crop || (v.mode == split && p.x < v.divider)
            || (v.mode == sideBySide && inside(p, v.beforeCell));
        float4 rect = original ? v.before : v.after, cell = original ? v.beforeCell : v.afterCell;
        if (v.mode == split && abs(p.x - v.divider) < v.line && inside(p, rect)) return float4(float3(0.92f), 1);
        if (!inside(p, rect) || !inside(p, cell)) return float4(float3(v.background), 1);
        float scale = u.sourceSize.x / rect.z;
        float2 at = (p - rect.xy) * scale - 0.5f;
        if (!original) {
            float footprint = scale * u.outputScale * u.focal;
            return float4(sampleColor(luma, chroma, locate(at, u, table, rows), footprint, u.sourceSize, v), 1);
        }
        float3 color = sampleColor(luma, chroma, at, scale, u.sourceSize, v);
        if (v.mode != crop || v.outlineCount < 3) return float4(color, 1);
        // Obrys wyniku na klatce źródłowej: parzystość przecięć mówi, czy piksel jest w środku.
        bool within = false;
        float nearest = 1e9f;
        for (uint i = 0, j = v.outlineCount - 1; i < v.outlineCount; j = i++) {
            float2 a = rect.xy + outline[i] * rect.zw, b = rect.xy + outline[j] * rect.zw;
            if ((a.y > p.y) != (b.y > p.y) && p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x) within = !within;
            float2 e = b - a;
            nearest = min(nearest, distance(p, a + saturate(dot(p - a, e) / max(dot(e, e), 1e-6f)) * e));
        }
        if (nearest < v.line) return float4(float3(0.92f), 1);
        return float4(within ? color : color * 0.32f, 1);
    }
    """
}
