#ifndef H65_SDR_DISPLAY_FINISH_H
#define H65_SDR_DISPLAY_FINISH_H

// Display-referred RGB signal, already encoded by the LUT ODT. The SDR
// CAMetalLayer and 1-1-1 video carry the SAME signal; neither needs another
// sRGB decode / gamma-2.4 encode. Keep monitor dimming, dither and crop outside.
static inline half3 finishSDRSignal(half3 color) {
    color = clamp(color, half3(0.0h), half3(32.0h));
    half peak = max3(color.r, color.g, color.b);
    half knee = 0.85h;
    half span = 1.0h - knee;
    half compressed = min(peak, knee) + span * tanh(max(peak - knee, 0.0h) / span);
    return clamp(color * (compressed / max(peak, 1e-4h)), half3(0.0h), half3(1.0h));
}
#endif
