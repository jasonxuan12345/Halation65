#include <metal_stdlib>
using namespace metal;

// Full payload checksum (all 35,937 nodes), not a generation-tag-only test.
kernel void m0LutChecksum(texture3d<half, access::read> lut [[texture(0)]],
    device uint *partial [[buffer(0)]], uint lane [[thread_position_in_grid]]) {
    uint sum = 0;
    for (uint i = lane; i < 35937; i += 256) {
        ushort4 v = as_type<ushort4>(lut.read(uint3(i % 33, (i / 33) % 33, i / 1089)));
        uint rg = uint(v.x) | (uint(v.y) << 16);
        uint ba = uint(v.z) | (uint(v.w) << 16);
        uint h = (rg ^ ((ba << 13) | (ba >> 19)) ^ (i * 0x9e3779b9u)) * 0x85ebca6bu;
        sum += h ^ (h >> 16);
    }
    partial[lane] = sum;
}
