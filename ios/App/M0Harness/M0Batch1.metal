#include <metal_stdlib>
using namespace metal;

struct ProbeVertex { float4 position [[position]]; float2 uv; };
vertex ProbeVertex m0Vertex(uint index [[vertex_id]]) {
    float2 p = float2((index << 1) & 2, index & 2);
    return {float4(p * 2.0 - 1.0, 0, 1), float2(p.x, 1.0 - p.y)};
}

constant bool tenBit [[function_constant(0)]];
constant bool stripes [[function_constant(1)]];
constant bool bt2020 [[function_constant(2)]];
constant bool topLeft [[function_constant(3)]];

float3 tetra(texture3d<half, access::read> lut, float3 rgb) {
    float3 p = saturate(rgb) * 32.0;
    uint3 lo = min(uint3(p), uint3(31));
    float3 f = p - float3(lo);
    float a = f.r, b = f.g, c = f.b;
    uint3 da = uint3(1,0,0), db = uint3(0,1,0), dc = uint3(0,0,1);
    bool swap = a < b;
    float t = a; uint3 d = da;
    a = select(a,b,swap); da = select(da,db,swap);
    b = select(b,t,swap); db = select(db,d,swap);
    swap = b < c; t = b; d = db;
    b = select(b,c,swap); db = select(db,dc,swap);
    c = select(c,t,swap); dc = select(dc,d,swap);
    swap = a < b; t = a; d = da;
    a = select(a,b,swap); da = select(da,db,swap);
    b = select(b,t,swap); db = select(db,d,swap);
    float3 v0 = float3(lut.read(lo).rgb);
    float3 v1 = float3(lut.read(lo+da).rgb);
    float3 v2 = float3(lut.read(lo+da+db).rgb);
    float3 v3 = float3(lut.read(lo+uint3(1)).rgb);
    return v0 + a*(v1-v0) + b*(v2-v1) + c*(v3-v2);
}

fragment float4 m0Fragment(ProbeVertex in [[stage_in]], texture2d<float> y [[texture(0)]],
    texture2d<float> uv [[texture(1)]], texture3d<half, access::read> lut [[texture(2)]]) {
    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    // Landscape sensor -> portrait. No capture-output rotation or pixel-buffer copy.
    float2 pos = float2(in.uv.y, 1.0-in.uv.x);
    // Stripe proof must not manufacture intermediate codes through linear filtering.
    uint2 pixel = min(uint2(pos*float2(y.get_width(),y.get_height())),
                      uint2(y.get_width()-1,y.get_height()-1));
    float luma = stripes ? y.read(pixel).r : y.sample(linearSampler, pos).r;
    float yFull = saturate(tenBit ? luma*(65535.0/56064.0)-(4096.0/56064.0)
                                : luma*(255.0/219.0)-(16.0/219.0));
    if (stripes) return float4(float3(fract(yFull * 64.0)),1);
    float2 offset = topLeft ? float2(-0.25/uv.get_width(), -0.25/uv.get_height()) : float2(0);
    float2 chroma = uv.sample(linearSampler, pos+offset).rg;
    chroma = tenBit ? chroma*(65535.0/57344.0)-(32768.0/57344.0)
                    : chroma*(255.0/224.0)-(128.0/224.0);
    float3 rgb = bt2020 ? float3(yFull+1.4746*chroma.y,
        yFull-0.164553*chroma.x-0.571353*chroma.y, yFull+1.8814*chroma.x)
        : float3(yFull+1.5748*chroma.y, yFull-0.187324*chroma.x-0.468124*chroma.y,
                 yFull+1.8556*chroma.x);
    return float4(tetra(lut,rgb),1);
}

// Full payload checksum (all 35,937 nodes), not a generation-tag-only test.
kernel void m0LutChecksum(texture3d<half, access::read> lut [[texture(0)]],
    device uint *partial [[buffer(0)]], uint lane [[thread_position_in_grid]]) {
    uint sum = 0;
    for (uint i = lane; i < 35937; i += 256) {
        ushort4 v = as_type<ushort4>(lut.read(uint3(i%33,(i/33)%33,i/1089)));
        uint rg = uint(v.x) | (uint(v.y)<<16);
        uint ba = uint(v.z) | (uint(v.w)<<16);
        uint h = (rg ^ ((ba<<13)|(ba>>19)) ^ (i*0x9e3779b9u))*0x85ebca6bu;
        sum += h ^ (h>>16);
    }
    partial[lane] = sum;
}
