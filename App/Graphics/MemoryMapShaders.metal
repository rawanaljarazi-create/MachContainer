#include <metal_stdlib>
using namespace metal;

struct SegmentBlockInstance {
    float2 origin;   // normalized [0..1] x, y
    float2 size;     // normalized [0..1] width, height
    float4 color;    // linear RGBA
    float flags;     // bit 0 = JIT RX active, bit 1 = executable
    float _pad0;
    float _pad1;
    float _pad2;
};

struct MapUniforms {
    float2 viewportSize;
    float time;
    float _pad;
};

struct MapVertexOut {
    float4 position [[position]];
    float2 localUV;
    float4 color;
    float flags;
    float time;
};

vertex MapVertexOut memoryMapVertex(
    uint vertexID                             [[vertex_id]],
    uint instanceID                           [[instance_id]],
    const device SegmentBlockInstance *blocks [[buffer(0)]],
    constant MapUniforms &u                   [[buffer(1)]]
) {
    const float2 corners[6] = {
        float2(0.0, 0.0), float2(1.0, 0.0), float2(0.0, 1.0),
        float2(0.0, 1.0), float2(1.0, 0.0), float2(1.0, 1.0)
    };

    SegmentBlockInstance blk = blocks[instanceID];
    float2 uv = corners[vertexID];
    float2 normPos = blk.origin + uv * blk.size;

    // Convert top-left normalized [0..1] to Metal NDC [-1..1]
    float2 ndc = float2(normPos.x * 2.0 - 1.0, 1.0 - normPos.y * 2.0);

    MapVertexOut out;
    out.position = float4(ndc, 0.0, 1.0);
    out.localUV = uv;
    out.color = blk.color;
    out.flags = blk.flags;
    out.time = u.time;
    return out;
}

fragment float4 memoryMapFragment(MapVertexOut in [[stage_in]]) {
    float2 uv = in.localUV;

    // Crisp 1-pixel inner border & subtle top specular sheen
    float borderX = min(uv.x, 1.0 - uv.x);
    float borderY = min(uv.y, 1.0 - uv.y);
    float edge = smoothstep(0.0, 0.04, min(borderX, borderY));

    float3 col = in.color.rgb;
    // Vertical gradient for depth
    col *= mix(0.82, 1.15, 1.0 - uv.y);

    // Subtle animated scanline shimmer for active StikJIT RX pages
    bool isJIT = (in.flags >= 0.5 && fmod(in.flags, 2.0) >= 0.5);
    if (isJIT) {
        float wave = 0.5 + 0.5 * sin(uv.x * 18.0 - in.time * 4.5);
        col += float3(0.28, 0.14, 0.02) * wave * 0.55;
    }

    // Bright edge rim
    col = mix(col * 1.45, col, edge);
    return float4(col, in.color.a);
}
