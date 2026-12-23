#include <metal_stdlib>
using namespace metal;

struct ColorUniforms {
    float kr;
    float kb;
    float lumaOffset;
    float lumaScale;
    float chromaOffset;
    float chromaScale;
};

struct PaneUniforms {
    float4 frame;
    float4 source;
    float2 paneSize;
    float cornerRadius;
    float mirror;
    ColorUniforms color;
    float turns;
    float feather;
    ColorUniforms target;
    float opacity;
};

struct BlitUniforms {
    float4 rect;
    float2 uv[4];
};

struct PaneVertex {
    float4 position [[position]];
    float2 uv;
    float2 local;
};

struct BlitVertex {
    float4 position [[position]];
    float2 uv;
};

static float2 corner(uint vertexID) {
    return float2(float(vertexID & 1), float(vertexID >> 1));
}

static float4 clipPosition(float2 point) {
    return float4(point.x * 2.0 - 1.0, 1.0 - point.y * 2.0, 0.0, 1.0);
}

/// Where a place of the upright picture is in the buffer.
static float2 turned(float2 upright, float turns) {
    int count = int(turns + 0.5);
    if (count == 1) {
        return float2(upright.y, 1.0 - upright.x);
    } else if (count == 2) {
        return float2(1.0 - upright.x, 1.0 - upright.y);
    } else if (count == 3) {
        return float2(1.0 - upright.y, upright.x);
    }
    return upright;
}

vertex PaneVertex paneVertex(uint vertexID [[vertex_id]], constant PaneUniforms &uniforms [[buffer(0)]]) {
    float2 c = corner(vertexID);
    PaneVertex out;
    out.position = clipPosition(uniforms.frame.xy + c * uniforms.frame.zw);
    float u = uniforms.mirror > 0.5 ? 1.0 - c.x : c.x;
    float2 upright = uniforms.source.xy + float2(u, c.y) * uniforms.source.zw;
    out.uv = turned(upright, uniforms.turns);
    out.local = c;
    return out;
}

/// Coverage of the pane at this pixel: 1 inside, 0 outside the rounded shape, a ramp on a soft edge.
static float paneAlpha(PaneVertex in, constant PaneUniforms &uniforms) {
    if (uniforms.cornerRadius <= 0.0 && uniforms.feather <= 0.0) {
        return 1.0;
    }
    float2 p = (in.local - 0.5) * uniforms.paneSize;
    float2 q = abs(p) - uniforms.paneSize * 0.5 + uniforms.cornerRadius;
    float distance = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - uniforms.cornerRadius;
    if (uniforms.feather > 0.0) {
        float t = saturate(-distance / uniforms.feather);
        return t * t * (3.0 - 2.0 * t);
    }
    return saturate(0.5 - distance);
}

/// The colour of a luma and a chroma sample as they come from the planes.
static float3 rgb(float luma, float2 chroma, ColorUniforms color) {
    float y = (luma - color.lumaOffset) / color.lumaScale;
    float2 c = (chroma - color.chromaOffset) / color.chromaScale;
    float kg = 1.0 - color.kr - color.kb;
    float r = y + 2.0 * (1.0 - color.kr) * c.y;
    float b = y + 2.0 * (1.0 - color.kb) * c.x;
    float g = (y - color.kr * r - color.kb * b) / kg;
    return saturate(float3(r, g, b));
}

fragment float4 paneFragment(PaneVertex in [[stage_in]],
                             constant PaneUniforms &uniforms [[buffer(0)]],
                             texture2d<float> luma [[texture(0)]],
                             texture2d<float> chroma [[texture(1)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float3 color = rgb(luma.sample(s, in.uv).r, chroma.sample(s, in.uv).rg, uniforms.color);
    return float4(color, paneAlpha(in, uniforms) * uniforms.opacity);
}

vertex BlitVertex blitVertex(uint vertexID [[vertex_id]], constant BlitUniforms &uniforms [[buffer(0)]]) {
    float2 c = corner(vertexID);
    BlitVertex out;
    out.position = clipPosition(uniforms.rect.xy + c * uniforms.rect.zw);
    out.uv = uniforms.uv[vertexID];
    return out;
}

fragment float4 blitFragment(BlitVertex in [[stage_in]], texture2d<float> canvas [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    return float4(canvas.sample(s, in.uv).rgb, 1.0);
}

// A recorded frame is composed straight into the planes of the output: blending is linear, so blending luma and
// chroma is the same as blending the colours they stand for, and no full-size RGB canvas is needed.

fragment float4 paneLumaFragment(PaneVertex in [[stage_in]],
                                 constant PaneUniforms &uniforms [[buffer(0)]],
                                 texture2d<float> luma [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float y = (luma.sample(s, in.uv).r - uniforms.color.lumaOffset) / uniforms.color.lumaScale;
    return float4(uniforms.target.lumaOffset + y * uniforms.target.lumaScale, 0.0, 0.0, paneAlpha(in, uniforms));
}

fragment float4 paneChromaFragment(PaneVertex in [[stage_in]],
                                   constant PaneUniforms &uniforms [[buffer(0)]],
                                   texture2d<float> chroma [[texture(1)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 c = (chroma.sample(s, in.uv).rg - uniforms.color.chromaOffset) / uniforms.color.chromaScale;
    return float4(uniforms.target.chromaOffset + c * uniforms.target.chromaScale, 0.0, paneAlpha(in, uniforms));
}
