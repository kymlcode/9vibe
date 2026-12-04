// The login animation's pictures. Everything but the text and the logos sits on a grid of `cell` points, so the background is computed
// once per cell into a small texture (`heroField`) and enlarged (`heroGrid`). Cell coordinates count from the bottom left.
#include <metal_stdlib>
using namespace metal;

constant int agentCount = 8, beatCount = 6, rippleCount = 4, sparkCount = 28;

struct Field {
    float2 center, vignette, pointer;
    float fadeY, halfW, halfH, light, beat, beatProgress, flash, pointerAlpha, dockY, busY, pipsY, unused;
    float4 bg, ink, accent;
};

struct Quad {
    float2 center, size, viewport;      // points, y up
    float scale, cell;                  // pixels per point, points per cell
    float light, reveal, act, press, halfCells, logo;
    float4 surface, ink, accent;        // accent: of a tile, its agent's colour
};

static float bayer4(float2 cell) {
    constexpr float table[16] = { 0.5, 8.5, 2.5, 10.5, 12.5, 4.5, 14.5, 6.5, 3.5, 11.5, 1.5, 9.5, 15.5, 7.5, 13.5, 5.5 };
    int2 m = int2(cell) & 3;
    return table[m.x + m.y * 4] / 16.0;
}

static float3 over(float3 dst, float3 src, float a) { return mix(dst, src, saturate(a)); }

static float pixelBox(float2 p, float h, float c) {
    float2 a = abs(p);
    return max(max(a.x, a.y) - h, (a.x + a.y) - (2.0 * h - c));
}

vertex float4 heroWholeTarget(uint id [[vertex_id]]) {
    return float4(id == 1 ? 3 : -1, id == 2 ? 3 : -1, 0, 1);
}

/// One pixel per cell; row 0 of the texture is the bottom row of the screen.
fragment float4 heroField(float4 position [[position]], constant Field &u [[buffer(0)]], constant float4 *agents [[buffer(1)]],
                          constant float4 *colors [[buffer(2)]], constant float4 *ripples [[buffer(3)]], constant float4 *sparks [[buffer(4)]]) {
    float2 cell = floor(position.xy);
    float2 q = cell - u.center;
    float b = bayer4(cell);
    float3 col = u.bg.rgb, ink = u.ink.rgb, accent = u.accent.rgb;
    bool inStage = b <= saturate((cell.y - (u.fadeY - 5.0)) / 12.0);
    float fromPointer = length(cell - u.pointer);

    if (inStage) {
        // A warm, dithered glow behind the picture and the text.
        float2 aq = (cell - mix(u.center, u.vignette, 0.45)) / float2(u.halfW * 0.9, u.halfH * 0.72);
        if (exp(-dot(aq, aq) * 1.45) * mix(0.24, 0.15, u.light) * (1.0 + u.flash * 0.6) > b) col = over(col, accent, mix(0.18, 0.12, u.light));
        // The finger's.
        if (u.pointerAlpha > 0.01 && exp(-pow(fromPointer / 11.0, 2.0)) * u.pointerAlpha * 0.52 > b) col = over(col, accent, mix(0.25, 0.17, u.light));

        // One dot every six cells.
        float2 g = q + 3.0;
        g = g - 6.0 * floor(g / 6.0) - 3.0;
        if (abs(g.x) < 0.1 && abs(g.y) < 0.1) {
            float2 r = q / float2(u.halfW * 1.15, u.halfH * 1.1);
            float radial = exp(-dot(r, r));
            float boost = u.pointerAlpha * exp(-pow(fromPointer / 13.0, 2.0)) * 0.52;
            col = over(col, boost > 0.18 ? accent : ink, mix(0.11, 0.14, u.light) * (0.25 + 0.75 * radial) + u.flash * 0.1 * radial + boost);
        }

        // The line above the agents, what connects them to it, and what they send up.
        if (abs(cell.y - u.busY) < 0.5 && cell.x >= agents[0].x && cell.x <= agents[agentCount - 1].x && (int(cell.x) & 1) == 0) {
            col = over(col, ink, mix(0.12, 0.14, u.light));
        }
        for (int i = 0; i < agentCount; i++) {
            float dx = abs(cell.x - agents[i].x);
            if (dx > 1.5) continue;
            float act = agents[i].y, packet = agents[i].z;
            float3 color = colors[i].rgb;
            if (dx < 0.5 && cell.y >= u.dockY && cell.y <= u.busY) col = over(col, mix(ink, color, act), mix(0.13, 0.16, u.light) + 0.45 * act);
            if (dx < 0.6 && abs(cell.y - u.busY) < 0.6) col = over(col, mix(ink, color, act), mix(0.24, 0.25, u.light) + 0.55 * act);
            if (packet >= 0.0 && dx < 0.6) {
                float behind = floor(mix(u.dockY, u.busY + 1.0, packet) + 0.5) - cell.y;
                if (abs(behind) <= 0.6) col = mix(color, float3(1.0), 0.35 * (1.0 - u.light));
                else if (behind > 0.6 && behind <= 4.0) col = over(col, color, 0.85 * (1.0 - behind / 4.5));
            }
        }
    }

    // Which of the six scenes is on.
    if (cell.y >= u.fadeY - 1.0 && abs(cell.y - u.pipsY) <= 0.6) {
        float cursor = floor(u.center.x - (10.0 + float(beatCount - 1) * 6.0) * 0.5);
        for (int k = 0; k < beatCount; k++) {
            bool on = abs(u.beat - float(k)) < 0.5;
            float w = on ? 10.0 : 3.0;
            if (cell.x >= cursor && cell.x < cursor + w) {
                if (!on) col = over(col, ink, mix(0.18, 0.16, u.light));
                else col = (cell.x - cursor + 0.5) / w <= u.beatProgress ? accent : over(col, ink, mix(0.22, 0.18, u.light));
            }
            cursor += w + 3.0;
        }
    }

    if (inStage) {
        for (int k = 0; k < rippleCount; k++) {
            float4 r = ripples[k];      // x, y, progress, largest radius
            if (r.z < 0.0) continue;
            float radius = floor(mix(2.0, r.w, 1.0 - pow(1.0 - r.z, 2.4)) + 0.5);
            if (abs(abs(cell.x - r.x) + abs(cell.y - r.y) - radius) < 0.6 && (1.0 - r.z) * smoothstep(0.0, 0.08, r.z) * 1.1 > b) {
                col = over(col, accent, mix(0.62, 0.52, u.light));
            }
        }
        for (int k = 0; k < sparkCount; k++) {
            float4 s = sparks[k];       // x, y, alpha, colour
            if (s.z <= 0.01) continue;
            float2 d = abs(cell - s.xy);
            if (max(d.x, d.y) < 0.55) col = over(col, colors[int(s.w + 0.5)].rgb, s.z);
        }
    }
    return float4(col, 1.0);
}

fragment float4 heroGrid(float4 position [[position]], texture2d<float> cells [[texture(0)]], constant float2 &u [[buffer(0)]]) {   // target height, pixels per cell
    uint2 cell = uint2(floor(float2(position.x, u.x - position.y) / u.y));
    return cells.read(min(cell, uint2(cells.get_width() - 1, cells.get_height() - 1)));
}

struct QuadPoint {
    float4 position [[position]];
    float2 p;       // points from the centre, y up
    float2 uv;      // y up
};

vertex QuadPoint heroQuad(uint id [[vertex_id]], constant Quad &u [[buffer(0)]]) {
    float2 corner = float2(id & 1, id >> 1);
    QuadPoint out;
    out.uv = corner;
    out.p = (corner - 0.5) * u.size;
    out.position = float4((u.center + out.p) / u.viewport * 2.0 - 1.0, 0, 1);
    return out;
}

static float screenBayer(float4 position, constant Quad &u) {
    return bayer4(floor(float2(position.x, u.viewport.y * u.scale - position.y) / (u.scale * u.cell)));
}

constexpr sampler nearestClamp(coord::normalized, filter::nearest, address::clamp_to_edge);
constexpr sampler linearClamp(coord::normalized, filter::linear, address::clamp_to_edge);

/// The pixel picture in its frame.
fragment float4 heroVignette(QuadPoint in [[stage_in]], constant Quad &u [[buffer(0)]], texture2d<float> picture [[texture(0)]]) {
    float2 cell = floor(in.p / u.cell + 0.5), a = abs(cell);
    float hw = floor(u.size.x / (2.0 * u.cell)), hh = floor(u.size.y / (2.0 * u.cell));
    if (a.x > hw || a.y > hh || a.x + a.y > hw + hh - 2.0) discard_fragment();
    float3 col = u.surface.rgb;
    if (a.x >= hw - 0.5 || a.y >= hh - 0.5 || a.x + a.y >= hw + hh - 2.5) {
        bool corner = a.x >= hw - 3.5 && a.y >= hh - 3.5;
        col = mix(col, corner ? u.accent.rgb : u.ink.rgb, corner ? 0.85 : mix(0.18, 0.16, u.light));
    } else {
        if (cell.y >= hh - 1.5) col = mix(col, float3(1.0), mix(0.05, 0.55, u.light));
        float4 sprite = picture.sample(nearestClamp, float2(in.uv.x, 1.0 - in.uv.y));
        if (sprite.a > 0.5 && saturate(u.reveal * 1.35 - in.uv.x * 0.35) > screenBayer(in.position, u)) col = sprite.rgb;
    }
    return float4(col, 1.0);
}

fragment float4 heroText(QuadPoint in [[stage_in]], texture2d<float> text [[texture(0)]]) {
    return text.sample(linearClamp, float2(in.uv.x, 1.0 - in.uv.y));
}

/// The key of an agent, with its logo.
fragment float4 heroTile(QuadPoint in [[stage_in]], constant Quad &u [[buffer(0)]], texture2d<float> logos [[texture(0)]]) {
    float2 cell = floor(in.p / u.cell + 0.5);
    float shift = u.press > 0.5 ? 1.0 : (u.act > 0.55 ? -1.0 : 0.0);
    float2 q = cell + float2(0.0, shift);
    float h = u.halfCells, d = pixelBox(q, h, 2.0);
    if (d > 0.0) {
        if (u.press < 0.5 && pixelBox(cell + float2(0.0, 1.0), h, 2.0) <= 0.0) return float4(0, 0, 0, mix(0.45, 0.14, u.light));
        if (exp(-d / 3.2) * (1.0 - smoothstep(0.3, h * 0.85, d)) * u.act * mix(0.65, 0.48, u.light) <= screenBayer(in.position, u)) discard_fragment();
        float a = mix(0.46, 0.30, u.light);
        return float4(u.accent.rgb * a * a, a);
    }
    float3 col = u.surface.rgb;
    if (q.y >= h - 1.5 && abs(q.x) <= h - 2.5) col = mix(col, float3(1.0), mix(0.08, 0.65, u.light));
    if (q.y <= -h + 1.5 && abs(q.x) <= h - 2.5) col = mix(col, float3(0.0), mix(0.25, 0.06, u.light));
    if (d > -1.05) col = mix(col, mix(u.ink.rgb, u.accent.rgb, u.act), 0.18 + 0.76 * u.act);
    float2 uv = (in.p + float2(0.0, shift * u.cell)) / ((h * 2.0 - 3.5) * u.cell) + 0.5;
    if (all(uv >= 0.0) && all(uv <= 1.0)) {
        // A strip of eight logos, one row for each theme.
        float4 logo = logos.read(uint2(uint(u.logo) * 24 + min(uint(uv.x * 24.0), 23u), (u.light > 0.5 ? 24 : 0) + min(uint((1.0 - uv.y) * 24.0), 23u)));
        if (logo.a > 0.5) col = mix(col, mix(u.ink.rgb, logo.rgb, u.act), mix(0.72, 1.0, u.act));
    }
    return float4(col, 1.0);
}
