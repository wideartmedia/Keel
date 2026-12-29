// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

/// Kod Metal kompilowany przy starcie; dzięki temu pakiet nie wymaga osobnego pliku metallib.
enum WarpShader {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float4 k;
        float2 sourceCenter;
        float2 sourceSize;
        float2 outputCenter;
        float focal;
        float outputScale;      // piksele wyniku -> promień w jednostkach ogniskowej
        float maxRadius;
        float maxAngle;
        float rowMargin;
        float stretch;          // >1, gdy obraz jest pomniejszany: szersze jądro usuwa aliasing
        uint rowKnots;
        uint tableSize;
        uint tenBit;
        float gain;             // 10 bitów w próbce 16-bitowej i 8 bitów mają trochę inną skalę
        uint2 origin;           // lewy górny róg wyniku w obrazie docelowym
    };

    constant int kernelSteps = 256;

    static float2 locate(float2 p, constant Uniforms &u, constant float *table, constant float4 *rows) {
        float2 d = (p - u.outputCenter) * u.outputScale;
        float r = length(d);
        float t = min(r / u.maxRadius, 1.0f) * float(u.tableSize - 1);
        uint i = min(uint(t), u.tableSize - 2);
        float theta = mix(table[i], table[i + 1], t - float(i));
        float2 side = r > 1e-6f ? d / r * sin(theta) : float2(0);
        float3 ray = float3(side, cos(theta));
        float row = 0.5f;
        float2 hit = u.sourceCenter;
        for (int n = 0; n < 3; ++n) {
            float s = clamp((row + u.rowMargin) / (1 + 2 * u.rowMargin), 0.0f, 1.0f) * float(u.rowKnots - 1);
            uint j = min(uint(s), u.rowKnots - 2);
            float4 q = normalize(mix(rows[j], rows[j + 1], s - float(j)));
            float3 c = 2 * cross(q.xyz, ray);
            float3 v = ray + q.w * c + cross(q.xyz, c);
            float l = length(v.xy);
            float a = min(atan2(l, v.z), u.maxAngle), a2 = a * a;
            float rd = a * (1 + a2 * (u.k.x + a2 * (u.k.y + a2 * (u.k.z + a2 * u.k.w))));
            hit = u.sourceCenter + (l > 1e-7f ? v.xy / l : float2(0)) * (u.focal * rd);
            row = (hit.y + 0.5f) / u.sourceSize.y;
        }
        return hit;
    }

    static float4 resample(texture2d<float, access::read> image, float2 p, float stretch, constant float *kern) {
        int2 limit = int2(image.get_width(), image.get_height()) - 1;
        int reach = int(ceil(3 * stretch));
        int2 base = int2(floor(p));
        float2 f = p - float2(base);
        float wx[12], wy[12];
        float sx = 0, sy = 0;
        int taps = min(2 * reach, 12);
        for (int i = 0; i < taps; ++i) {
            float o = float(i - reach + 1);
            float ax = min(abs(o - f.x) / stretch, 3.0f) * kernelSteps, ay = min(abs(o - f.y) / stretch, 3.0f) * kernelSteps;
            int ix = min(int(ax), 3 * kernelSteps - 1), iy = min(int(ay), 3 * kernelSteps - 1);
            wx[i] = mix(kern[ix], kern[ix + 1], ax - float(ix));
            wy[i] = mix(kern[iy], kern[iy + 1], ay - float(iy));
            sx += wx[i]; sy += wy[i];
        }
        float4 sum = 0, low = 1, high = 0;
        for (int j = 0; j < taps; ++j) {
            float4 line = 0;
            int y = clamp(base.y + j - reach + 1, 0, limit.y);
            for (int i = 0; i < taps; ++i) {
                float4 v = image.read(uint2(clamp(base.x + i - reach + 1, 0, limit.x), y));
                line += v * wx[i];
                if ((i == reach - 1 || i == reach) && (j == reach - 1 || j == reach)) { low = min(low, v); high = max(high, v); }
            }
            sum += line * wy[j];
        }
        sum /= sx * sy;
        // Ograniczenie do zakresu czterech najbliższych pikseli usuwa obwódki Lanczosa, a zbocza zostają ostre.
        return mix(sum, clamp(sum, low, high), 0.85f);
    }

    static float4 quantize(float4 v, uint tenBit) {
        v = saturate(v);
        return tenBit ? round(v * (65535.0f / 64.0f)) * (64.0f / 65535.0f) : v;
    }

    kernel void warpLuma(texture2d<float, access::read> source [[texture(0)]],
                         texture2d<float, access::write> target [[texture(1)]],
                         constant Uniforms &u [[buffer(0)]], constant float *table [[buffer(1)]],
                         constant float4 *rows [[buffer(2)]], constant float *kern [[buffer(3)]],
                         uint2 id [[thread_position_in_grid]]) {
        target.write(quantize(resample(source, locate(float2(id), u, table, rows), u.stretch, kern) * u.gain, u.tenBit), id + u.origin);
    }

    // Próbki chrominancji 4:2:0 leżą w poziomie na parzystych pikselach, w pionie między wierszami.
    kernel void warpChroma(texture2d<float, access::read> source [[texture(0)]],
                           texture2d<float, access::write> target [[texture(1)]],
                           constant Uniforms &u [[buffer(0)]], constant float *table [[buffer(1)]],
                           constant float4 *rows [[buffer(2)]], constant float *kern [[buffer(3)]],
                           uint2 id [[thread_position_in_grid]]) {
        float2 p = locate(float2(2 * id.x, 2 * id.y + 0.5f), u, table, rows);
        target.write(quantize(resample(source, float2(p.x / 2, (p.y - 0.5f) / 2), u.stretch, kern) * u.gain, u.tenBit), id + u.origin / 2);
    }
    """
}
