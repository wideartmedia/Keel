// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

#pragma once

// Te same równania co w shaderach Metal: obiektyw, rolling shutter i Lanczos w jednym przebiegu, osobno dla lumy i chrominancji.
static const char *const shaderSource = R"(
cbuffer Warp : register(b0) {
    float4 k;
    float2 sourceCenter, sourceSize;
    float2 outputCenter;
    float focal, outputScale;                       // piksele wyniku -> promień w jednostkach ogniskowej
    float maxRadius, maxAngle, rowMargin, stretch;  // stretch > 1, gdy obraz jest pomniejszany
    uint rowKnots, tableSize, tenBit;
    float gain;
    uint2 origin, size;
};
cbuffer Shrink : register(b1) {
    uint2 smallSize;
    float2 ratio;
    float4 shrinkRange, shrinkMatrix;
};
cbuffer View : register(b2) {
    float4 before, after, beforeCell, afterCell;    // x, y, szerokość, wysokość w pikselach widoku
    float4 range;                                   // skala i przesunięcie lumy, skala i przesunięcie chrominancji
    float4 colors;                                  // Cr->R, Cb->G, Cr->G, Cb->B
    float divider, background, thickness;
    uint mode, outlineCount;
    uint3 unused;
};
Texture2D<float4> luma : register(t0);
Texture2D<float4> chroma : register(t1);
StructuredBuffer<float> angles : register(t2);
StructuredBuffer<float4> turns : register(t3);
StructuredBuffer<float> weights : register(t4);
StructuredBuffer<float2> outline : register(t5);
SamplerState smooth : register(s0);
RWTexture2D<unorm float> lumaOut : register(u0);
RWTexture2D<unorm float2> chromaOut : register(u1);
RWTexture2D<unorm float4> colorOut : register(u2);

static const int kernelSteps = 256;

float2 locate(float2 p) {
    float2 d = (p - outputCenter) * outputScale;
    float r = length(d);
    float t = min(r / maxRadius, 1.0) * float(tableSize - 1);
    uint i = min(uint(t), tableSize - 2);
    float theta = lerp(angles[i], angles[i + 1], t - float(i));
    float2 side = r > 1e-6 ? d / max(r, 1e-6) * sin(theta) : float2(0, 0);
    float3 ray = float3(side, cos(theta));
    float row = 0.5;
    float2 hit = sourceCenter;
    [unroll] for (int n = 0; n < 3; ++n) {
        float s = clamp((row + rowMargin) / (1 + 2 * rowMargin), 0.0, 1.0) * float(rowKnots - 1);
        uint j = min(uint(s), rowKnots - 2);
        float4 q = normalize(lerp(turns[j], turns[j + 1], s - float(j)));
        float3 c = 2 * cross(q.xyz, ray);
        float3 v = ray + q.w * c + cross(q.xyz, c);
        float l = length(v.xy);
        float a = min(atan2(l, v.z), maxAngle), a2 = a * a;
        float rd = a * (1 + a2 * (k.x + a2 * (k.y + a2 * (k.z + a2 * k.w))));
        hit = sourceCenter + (l > 1e-7 ? v.xy / max(l, 1e-7) : float2(0, 0)) * (focal * rd);
        row = (hit.y + 0.5) / sourceSize.y;
    }
    return hit;
}

float weight(float distance) {
    float at = min(abs(distance) / stretch, 3.0) * kernelSteps;
    int i = min(int(at), 3 * kernelSteps - 1);
    return lerp(weights[i], weights[i + 1], at - float(i));
}

float2 resample(Texture2D<float4> image, float2 p, int2 limit) {
    int reach = int(ceil(3 * stretch)), taps = min(2 * reach, 12);
    int2 base = int2(floor(p));
    float2 f = p - float2(base);
    float2 sum = 0, low = 1, high = 0;
    float total = 0;
    [loop] for (int j = 0; j < taps; ++j) {
        int dy = j - reach + 1;
        float wy = weight(float(dy) - f.y);
        [loop] for (int i = 0; i < taps; ++i) {
            int dx = i - reach + 1;
            float w = wy * weight(float(dx) - f.x);
            float2 v = image.Load(int3(clamp(base + int2(dx, dy), int2(0, 0), limit), 0)).rg;
            sum += v * w;
            total += w;
            if ((dx == 0 || dx == 1) && (dy == 0 || dy == 1)) { low = min(low, v); high = max(high, v); }
        }
    }
    sum /= total;
    // Ograniczenie do zakresu czterech najbliższych pikseli usuwa obwódki Lanczosa, a zbocza zostają ostre.
    return lerp(sum, clamp(sum, low, high), 0.85);
}

float2 quantize(float2 v) {
    v = saturate(v);
    return tenBit ? round(v * (65535.0 / 64.0)) * (64.0 / 65535.0) : v;
}

[numthreads(8, 8, 1)] void warpLuma(uint3 id : SV_DispatchThreadID) {
    if (any(id.xy >= size)) return;
    lumaOut[id.xy + origin] = quantize(resample(luma, locate(float2(id.xy)), int2(sourceSize) - 1) * gain).r;
}

// Próbki chrominancji 4:2:0 leżą w poziomie na parzystych pikselach, w pionie między wierszami.
[numthreads(8, 8, 1)] void warpChroma(uint3 id : SV_DispatchThreadID) {
    if (any(id.xy >= size / 2)) return;
    float2 p = locate(float2(2 * id.x, 2 * id.y + 0.5));
    chromaOut[id.xy + origin / 2] = quantize(resample(chroma, float2(p.x / 2, (p.y - 0.5) / 2), int2(sourceSize) / 2 - 1) * gain);
}

// Średnia z obszaru, który pokrywa piksel wyniku.
float3 average(uint2 id) {
    uint width, height;
    luma.GetDimensions(width, height);
    int2 n = int2(clamp(ceil(ratio), 1.0, 12.0));
    float3 sum = 0;
    [loop] for (int j = 0; j < n.y; ++j) {
        [loop] for (int i = 0; i < n.x; ++i) {
            float2 at = (float2(id) + (float2(i, j) + 0.5) / float2(n)) * ratio / float2(width, height);
            sum += float3(luma.SampleLevel(smooth, at, 0).r, chroma.SampleLevel(smooth, at, 0).rg);
        }
    }
    return sum / float(n.x * n.y);
}

float3 convert(float3 yuv, float4 scale, float4 m) {
    float y = yuv.x * scale.x - scale.y;
    float2 c = yuv.yz * scale.z - scale.w;
    return saturate(float3(y + m.x * c.y, y - m.y * c.x - m.z * c.y, y + m.w * c.x));
}

[numthreads(8, 8, 1)] void shrinkLuma(uint3 id : SV_DispatchThreadID) {
    if (any(id.xy >= smallSize)) return;
    lumaOut[id.xy] = saturate(average(id.xy).x * shrinkRange.x - shrinkRange.y);
}

[numthreads(8, 8, 1)] void shrinkColor(uint3 id : SV_DispatchThreadID) {
    if (any(id.xy >= smallSize)) return;
    colorOut[id.xy] = float4(convert(average(id.xy), shrinkRange, shrinkMatrix).bgr, 1);
}

// Kolejność zgodna z ruchem wskazówek zegara, bo odwrotną Direct3D uznaje za tył i pomija.
float4 viewVertex(uint id : SV_VertexID) : SV_Position {
    return float4(id == 2 ? 3 : -1, id == 1 ? 3 : -1, 0, 1);
}

float3 colorAt(float2 p, float footprint) {
    float3 sum = 0;
    [unroll] for (int j = -1; j <= 1; ++j) {
        [unroll] for (int i = -1; i <= 1; ++i) {
            float2 at = (p + 0.5 + float2(i, j) * footprint / 3) / sourceSize;
            sum += float3(luma.SampleLevel(smooth, at, 0).r, chroma.SampleLevel(smooth, at, 0).rg);
        }
    }
    return convert(sum / 9, range, colors);
}

bool inside(float2 p, float4 box) { return all(p >= box.xy) && all(p < box.xy + box.zw); }

float4 viewPixel(float4 position : SV_Position) : SV_Target {
    // Tryby: 0 po, 1 przed, 2 podział, 3 obok siebie, 4 kadrowanie.
    float2 p = position.xy;
    bool original = mode == 1 || mode == 4 || (mode == 2 && p.x < divider) || (mode == 3 && inside(p, beforeCell));
    float4 box = after, cell = afterCell;
    if (original) { box = before; cell = beforeCell; }
    if (mode == 2 && abs(p.x - divider) < thickness && inside(p, box)) return float4(0.92, 0.92, 0.92, 1);
    if (!inside(p, box) || !inside(p, cell)) return float4(background, background, background, 1);
    float scale = sourceSize.x / box.z;
    float2 at = (p - box.xy) * scale - 0.5;
    if (!original) return float4(colorAt(locate(at), scale * outputScale * focal), 1);
    float3 color = colorAt(at, scale);
    if (mode != 4 || outlineCount < 3) return float4(color, 1);
    // Obrys wyniku na klatce źródłowej: parzystość przecięć mówi, czy piksel jest w środku.
    bool within = false;
    float nearest = 1e9;
    [loop] for (uint i = 0; i < outlineCount; ++i) {
        uint j = i == 0 ? outlineCount - 1 : i - 1;
        float2 a = box.xy + outline[i] * box.zw, b = box.xy + outline[j] * box.zw, e = b - a;
        if ((a.y > p.y) != (b.y > p.y) && p.x < e.x * (p.y - a.y) / (abs(e.y) < 1e-6 ? 1e-6 : e.y) + a.x) within = !within;
        nearest = min(nearest, distance(p, a + saturate(dot(p - a, e) / max(dot(e, e), 1e-6)) * e));
    }
    if (nearest < thickness) return float4(0.92, 0.92, 0.92, 1);
    return float4(within ? color : color * 0.32, 1);
}
)";
