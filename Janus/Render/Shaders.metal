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

vertex PaneVertex paneVertex(uint vertexID [[vertex_id]], constant PaneUniforms &uniforms [[buffer(0)]]) {
    float2 c = corner(vertexID);
    PaneVertex out;
    out.position = clipPosition(uniforms.frame.xy + c * uniforms.frame.zw);
    float u = uniforms.mirror > 0.5 ? 1.0 - c.x : c.x;
    float2 upright = uniforms.source.xy + float2(u, c.y) * uniforms.source.zw;
    int turns = int(uniforms.turns + 0.5);
    if (turns == 1) {
        out.uv = float2(upright.y, 1.0 - upright.x);
    } else if (turns == 2) {
        out.uv = float2(1.0 - upright.x, 1.0 - upright.y);
    } else if (turns == 3) {
        out.uv = float2(1.0 - upright.y, upright.x);
    } else {
        out.uv = upright;
    }
    out.local = c;
    return out;
}

fragment float4 paneFragment(PaneVertex in [[stage_in]],
                             constant PaneUniforms &uniforms [[buffer(0)]],
                             texture2d<float> luma [[texture(0)]],
                             texture2d<float> chroma [[texture(1)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    ColorUniforms color = uniforms.color;
    float y = (luma.sample(s, in.uv).r - color.lumaOffset) / color.lumaScale;
    float2 c = (chroma.sample(s, in.uv).rg - color.chromaOffset) / color.chromaScale;
    float kg = 1.0 - color.kr - color.kb;
    float r = y + 2.0 * (1.0 - color.kr) * c.y;
    float b = y + 2.0 * (1.0 - color.kb) * c.x;
    float g = (y - color.kr * r - color.kb * b) / kg;

    float alpha = 1.0;
    if (uniforms.cornerRadius > 0.0 || uniforms.feather > 0.0) {
        float2 p = (in.local - 0.5) * uniforms.paneSize;
        float2 q = abs(p) - uniforms.paneSize * 0.5 + uniforms.cornerRadius;
        float distance = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - uniforms.cornerRadius;
        if (uniforms.feather > 0.0) {
            float t = saturate(-distance / uniforms.feather);
            alpha = t * t * (3.0 - 2.0 * t);
        } else {
            alpha = saturate(0.5 - distance);
        }
    }
    return float4(saturate(float3(r, g, b)), alpha);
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

fragment float4 lumaFragment(BlitVertex in [[stage_in]],
                             constant ColorUniforms &color [[buffer(1)]],
                             texture2d<float> canvas [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float3 rgb = saturate(canvas.sample(s, in.uv).rgb);
    float kg = 1.0 - color.kr - color.kb;
    float y = color.kr * rgb.r + kg * rgb.g + color.kb * rgb.b;
    return float4(color.lumaOffset + y * color.lumaScale, 0.0, 0.0, 1.0);
}

fragment float4 chromaFragment(BlitVertex in [[stage_in]],
                               constant ColorUniforms &color [[buffer(1)]],
                               texture2d<float> canvas [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float3 rgb = saturate(canvas.sample(s, in.uv).rgb);
    float kg = 1.0 - color.kr - color.kb;
    float y = color.kr * rgb.r + kg * rgb.g + color.kb * rgb.b;
    float cb = (rgb.b - y) / (2.0 * (1.0 - color.kb));
    float cr = (rgb.r - y) / (2.0 * (1.0 - color.kr));
    return float4(color.chromaOffset + cb * color.chromaScale, color.chromaOffset + cr * color.chromaScale, 0.0, 1.0);
}
