#pragma once

constexpr uint kM0QuadTileWidth = 16;
constexpr uint kM0QuadTilePixels = kM0QuadTileWidth * kM0QuadTileWidth;

inline uint m0QuadTileIndex(uint2 local) {
    return local.y * kM0QuadTileWidth + local.x;
}

template <typename T>
inline T m0AverageQuad(threadgroup const T* tile, uint topLeft) {
    return (tile[topLeft] + tile[topLeft + 1] +
            tile[topLeft + kM0QuadTileWidth] + tile[topLeft + kM0QuadTileWidth + 1]) * T(0.25h);
}
