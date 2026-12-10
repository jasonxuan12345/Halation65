# Halation65：iOS 视频信号（10-bit HLG 默认底座 / Apple Log 专业分档）对齐松下 S9 V-Log 管线技术规范 (V2.1)

> **版本修订说明 (V2.1 — 专家评审修订版)**：
> 1. **最低机型基线与统一 16:9 4K 底座**：限定支持 **iPhone 13 (A15) 及之后的所有机型**，彻底废除 `8-bit SDR (.b 档)` 历史兼容包袱。全管线（录像 + 同源拍照）统一运行于 **10-bit BT.2020 `3840×2160 (4K 16:9)`**（拍照的 `3:2` / `65:24` / `16:9` 画幅由下游 `cropRectUV` 无形变裁剪实现，详见配套拍照规范文档）。
> 2. **双轨硬件分档架构**：
>    - **Tier-A（全系默认底座：`10-bit BT.2100 HLG`）**：覆盖 iPhone 13+ 前后置所有镜头，支持 `4K / 1080p @ 24/30/60fps`。即使是支持 Apple Log 的 Pro 机型，日常也默认运行在此档位，以兼顾全焦段多摄无缝切换。
>    - **Tier-S（Pro 专业开关：`10-bit Apple Log`）**：当硬件探测当前设备/镜头支持 Apple Log 时，向专业用户开放此开关（支持 `4K / 1080p @ 24/30/60fps`）。
> 3. **V2.1 核心修正与增强**：
>    - **[P0 修正]** 修复 HLG 逆 OOTF 中灰偏亮 +0.6 档的数学 Bug，将中灰锚定增益常数由 `2.16f` 修正为 **`1.4275f`**，并补充真机色卡静态标定建议。
>    - **[P1 增强]** 在 `BT.2020 -> V-Gamut` 转换后引入轻量级 **ACES Reference Gamut Compression (RGC)**，消除高饱和蓝紫光/霓虹灯硬裁切导致的色相断层。
>    - **[P2 规范]** 补充 `x420` Video Range 精确归一化函数，以及 `applyNegotiatedFormat` 中关闭 HDR 后的 `activeColorSpace` 运行时断言。

---

## 一、 硬件支持矩阵与分档规范（Hardware Tier Matrix）

| 档位代号 | 硬件信号格式 | 默认启用策略 | 机型与镜头覆盖范围 | 支持分辨率与帧率档位 | 核心优势 |
|:---|:---|:---|:---|:---|:---|
| **原生直通档**<br>(`Standard`) | 系统默认 HDR/SDR | 用户选择「标准原色」时强制启用 | iPhone 13+ 全系前后镜头 | 4K / 1080p (24/30/60fps)<br>拍照走 `AVCapturePhotoOutput` | 开启系统 `automaticallyAdjustsVideoHDREnabled = true`，100% iPhone 原生相机观感，Bypass 自定义 LUT |
| **Tier-A (默认)**<br>(`.a` 档) | **10-bit HLG**<br>(`BT.2100 / BT.2020`)<br>`x420` Bi-Planar | **挂载 LUT 时的全系默认档位**（含 Pro 机型默认态） | iPhone 13 及之后所有数字版与 Pro 版（**前置 + 超广角 + 主摄 + 长焦全覆盖**） | · 录像与同源拍照统一底座：<br>`4K (3840×2160) / 1080p @ 24/30/60fps` | 全镜头 100% 兼容、支持多摄平滑变焦、拍照/录像零黑屏无缝切换 |
| **Tier-S (专业)**<br>(`.s` 档) | **10-bit Apple Log**<br>(`AWG / BT.2020`)<br>`x420` / `p422` | 探测支持时展示「Pro Apple Log」开关，由专业用户手动开启 | iPhone 15 Pro / 16 Pro 及后续 Pro 系列（按单颗物理镜头实际 `formats` 动态探测） | · 录像与同源拍照统一底座：<br>`4K (3840×2160) / 1080p @ 24/30/60fps` | 硬件 ISP 原生零锐化、零局部色调映射（LTM），物理级等同松下 S9 V-Log 原始底座 |

---

## 二、 镜头级硬件能力探测与动态档位切换（Swift 实现）

由于同一台 iPhone 的不同摄像头（如单物理镜头 vs `builtInTripleCamera` 虚拟三摄、前置 vs 后置）对 `Apple Log` 和 `60fps` 的支持能力不同，必须在每次切换镜头、分辨率或帧率时执行 **镜头级能力探测（Per-Lens Probing）**，并在配置硬件格式时严格遵守 **HDR 关闭与色域设置顺序**：

```swift
import AVFoundation

/// 视频管线信号输入档位（对应传入 Metal Shader 的 inputMode）
enum VideoSignalTier: Int32 {
    case tierS_AppleLog10Bit = 0  // .s 档：10-bit Apple Log (BT.2020)
    case tierA_HLG10Bit      = 1  // .a 档：10-bit HLG (BT.2020) —— 全系默认
}

/// 用户期望的拍摄规格配置（统一 16:9 底座）
struct CaptureSpecRequest {
    var width: Int32          // 3840 (4K) 或 1920 (1080p)
    var height: Int32         // 2160 或 1080
    var fps: Double           // 24.0, 30.0, 或 60.0
    var userPrefersAppleLog: Bool // 专业用户是否打开了 Apple Log 开关
}

final class CameraTierNegotiator {
    
    /// 探测当前摄像头是否支持 Apple Log（用于决定 UI 上是否显示/点亮 Apple Log 专业开关）
    static func deviceSupportsAppleLog(_ device: AVCaptureDevice, width: Int32 = 3840, height: Int32 = 2160, fps: Double = 30.0) -> Bool {
        if #available(iOS 17.0, *) {
            return findMatchingFormat(for: device, width: width, height: height, fps: fps, requireAppleLog: true) != nil
        }
        return false
    }
    
    /// 核心协商函数：切换镜头/分辨率/帧率时调用，返回最佳硬件 Format 与实际生效的 Shader 档位
    static func negotiateFormatAndTier(
        for device: AVCaptureDevice,
        request: CaptureSpecRequest
    ) -> (format: AVCaptureDevice.Format, activeTier: VideoSignalTier)? {
        
        // 1. 若专业用户开启了 Apple Log，优先在当前镜头探测匹配的 Apple Log 10-bit 格式
        if request.userPrefersAppleLog, #available(iOS 17.0, *) {
            if let logFormat = findMatchingFormat(
                for: device,
                width: request.width,
                height: request.height,
                fps: request.fps,
                requireAppleLog: true
            ) {
                return (logFormat, .tierS_AppleLog10Bit)
            }
            // 若当前镜头不支持 Apple Log，自动无感降级至 Tier-A (10-bit HLG)
        }
        
        // 2. 默认底座 (Tier-A)：筛选当前镜头的 10-bit HLG (BT.2100) 格式
        if let hlgFormat = findMatchingFormat(
            for: device,
            width: request.width,
            height: request.height,
            fps: request.fps,
            requireAppleLog: false
        ) {
            return (hlgFormat, .tierA_HLG10Bit)
        }
        
        return nil
    }
    
    private static func findMatchingFormat(
        for device: AVCaptureDevice,
        width: Int32,
        height: Int32,
        fps: Double,
        requireAppleLog: Bool
    ) -> AVCaptureDevice.Format? {
        return device.formats.first { format in
            // 1. 检查分辨率
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            guard dims.width == width && dims.height == height else { return false }
            
            // 2. 检查 10-bit 像素格式 ('x420' / 'p420' / 'p422')
            let subType = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            let is10Bit = (subType == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
                           subType == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange ||
                           subType == kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange)
            guard is10Bit else { return false }
            
            // 3. 检查目标帧率 (24 / 30 / 60 fps)
            let supportsFPS = format.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= fps && fps <= $0.maxFrameRate
            }
            guard supportsFPS && !format.isVideoBinned else { return false }
            
            // 4. 检查色彩空间 (Apple Log vs HLG BT.2100)
            if #available(iOS 17.0, *), requireAppleLog {
                return format.supportedColorSpaces.contains(.appleLog)
            } else {
                return format.supportedColorSpaces.contains(.HLG_BT2100)
            }
        }
    }
    
    /// 应用协商结果到硬件设备（严格遵循 iOS 17/18 配置顺序并附带色域断言）
    static func applyNegotiatedFormat(
        device: AVCaptureDevice,
        format: AVCaptureDevice.Format,
        activeTier: VideoSignalTier,
        fps: Double
    ) throws {
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        
        // Step 1: 设置 activeFormat
        device.activeFormat = format
        
        // Step 2: 必须先关闭计算 HDR 多帧融合，强制传感器退回单帧纯净输出，杜绝苹果局部 LTM 提亮暗部
        device.automaticallyAdjustsVideoHDREnabled = false
        if device.activeFormat.isVideoHDRSupported {
            device.isVideoHDREnabled = false
        }
        
        // Step 3: 最后设置 activeColorSpace，并校验防止系统静默回退至 .P3_D65
        let targetColorSpace: AVCaptureColorSpace
        if #available(iOS 17.0, *), activeTier == .tierS_AppleLog10Bit {
            targetColorSpace = .appleLog
        } else {
            targetColorSpace = .HLG_BT2100
        }
        device.activeColorSpace = targetColorSpace
        
        assert(
            device.activeColorSpace == targetColorSpace,
            "[Halation65] 严重异常：activeColorSpace 未生效，期望 \(targetColorSpace.rawValue)，实际回退至 \(device.activeColorSpace.rawValue)"
        )
        
        // Step 4: 锁定帧率
        let frameDuration = CMTimeMake(value: 1, timescale: Int32(fps))
        device.activeVideoMinFrameDuration = frameDuration
        device.activeVideoMaxFrameDuration = frameDuration
    }
}
```

---

## 三、 Tier-A (`10-bit HLG`) 与 Tier-S (`10-bit Apple Log`) 物理差异与对齐表

| 物理维度 | 松下 S9 V-Log 标准 (目标基准) | **Tier-S (`.s` 档：10-bit Apple Log)** | **Tier-A (`.a` 档：10-bit HLG 默认底座)** | Tier-A 对齐至 Tier-S 与松下 S9 的精确数学动作 |
|:---|:---|:---|:---|:---|
| **位深与色域** | 10-bit **Panasonic V-Gamut** | 10-bit **ITU-R BT.2020** | 10-bit **ITU-R BT.2020** | 两档共用 `BT.2020 -> V-Gamut` $3\times3$ 矩阵 + 轻量级 ACES RGC 软压缩 |
| **Video Range 还原** | Full Range `[0.0, 1.0]` | `x420` Video Range | `x420` Video Range | YUV 转 RGB 前必须先将 Y `[64/1023, 940/1023]` 与 CbCr `[64/1023, 960/1023]` 归一化至 Full Range |
| **0% 纯黑编码值** | **`0.1250`** (12.5% IRE) | `0.0928` | `0.0000` | 解码回 `0.0` 线性光后，经 `LinearToVLog` 统一落于 **`0.1250`** |
| **18% 中灰 (`L=0.18`)** | **`0.4233`** (42.3% IRE) | `0.3835` | `0.5000` (含 $\gamma=1.2$ OOTF) | HLG 逆 OETF 得 $E=1/12$，经 **逆系统伽马 $Y_s^{-1/6}$ + `1.4275f` 标定**（$0.18 / (1/12)^{5/6}$），精确落于线性 `0.18`，进 V-Log 后同为 **`0.4233`** |
| **ISP 边缘锐化** | **0（纯光学微反差）** | **0（硬件原生无锐化）** | 有苹果 ISP 边缘锐化 | 仅在 `Tier-A (HLG)` 开启轻量 `Desharp` 柔化高频毛刺，`Tier-S` 直接跳过 |
| **ISP 饱和度偏置** | **1.00x（原色）** | **1.00x（原色）** | 约 **`1.08x`**（苹果轻度增艳） | 仅在 `Tier-A (HLG)` 线性空间执行 `0.92x` 保亮度退饱和，`Tier-S` 保持 `1.00x` |

> **工程标定提示（关于 iPhone 13~16 硬件 HLG 系统伽马 $\gamma$）**：
> 真实 iPhone 13~16 的 ISP 在常规照度下等效系统伽马约为 `1.12 ~ 1.20`，极暗夜景下偏向 `1.05 ~ 1.10`。**切勿按环境照度做实时连续 $\gamma$ 拟合**（易在明暗过渡时产生“色彩呼吸感”）。建议在 iPhone 15 Pro 上用 ColorChecker 24 色卡 + 灰阶卡同场景实拍 Apple Log 与 HLG，标定一组静态指数（通常在 `-0.12 ~ -0.16`）及对应增益常数 `gain = 0.18 / pow(1.0/12.0, 1.0 + exp)` 即可覆盖 95% 场景。

---

## 四、 修订版 Metal Shader 实现（含 Video Range 归一化、中灰修正与 ACES RGC）

```metal
#include <metal_stdlib>
using namespace metal;

// 仅保留纯 10-bit 双档位
constant int TIER_S_APPLE_LOG_10BIT = 0; // 专业档：10-bit Apple Log
constant int TIER_A_HLG_10BIT       = 1; // 默认档：10-bit HLG (iPhone 13+ 全系全镜头)

// ----------------------------------------------------------------------------
// 0. 10-bit x420 Video Range -> Full Range BT.2020 RGB 精确还原
// ----------------------------------------------------------------------------
inline float3 ycbcr_10bit_video_range_to_bt2020_rgb(float yRaw, float2 cbcrRaw) {
    // 420YpCbCr10BiPlanarVideoRange: Y in [64/1023, 940/1023], CbCr in [64/1023, 960/1023]
    const float yMin    = 64.0f  / 1023.0f;
    const float yScale  = 1023.0f / (940.0f - 64.0f);  // 1023 / 876
    const float cMid    = 512.0f / 1023.0f;
    const float cScale  = 1023.0f / (960.0f - 64.0f);  // 1023 / 896

    float Y  = clamp((yRaw - yMin) * yScale, 0.0f, 1.0f);
    float Cb = (cbcrRaw.x - cMid) * cScale;
    float Cr = (cbcrRaw.y - cMid) * cScale;

    // ITU-R BT.2020 NCL 转换矩阵
    float R = Y + 1.47460f * Cr;
    float G = Y - 0.16455f * Cb - 0.57135f * Cr;
    float B = Y + 1.88140f * Cb;
    return clamp(float3(R, G, B), 0.0f, 1.0f);
}

// ----------------------------------------------------------------------------
// 1. Tier-S (10-bit Apple Log) 逆向解码 -> Scene-Linear BT.2020
// ----------------------------------------------------------------------------
inline float apple_log_to_linear_1d(float R) {
    const float R0    = -0.05641088f;
    const float c     =  47.28711236f;
    const float beta  =  0.00964052f;
    const float gamma =  0.08550479f;
    const float delta =  0.69336945f;
    const float Pt    =  0.20886129f;

    if (R >= Pt) {
        return exp2((R - delta) / gamma) - beta;
    } else if (R >= 0.0f) {
        return sqrt(R / c) + R0;
    } else {
        return R0;
    }
}

inline float3 decode_tier_s_apple_log(float3 logRGB) {
    return max(float3(
        apple_log_to_linear_1d(logRGB.r),
        apple_log_to_linear_1d(logRGB.g),
        apple_log_to_linear_1d(logRGB.b)
    ), 0.0f);
}

// ----------------------------------------------------------------------------
// 2. Tier-A (10-bit HLG 默认档) 逆向解码 -> 对齐至与 Tier-S 等价的 Scene-Linear BT.2020
// ----------------------------------------------------------------------------
inline float hlg_inverse_oetf_1d(float E_prime) {
    const float a = 0.17883277f;
    const float b = 0.28466892f;
    const float c = 0.55991073f;
    E_prime = max(E_prime, 0.0f);
    return (E_prime <= 0.5f)
        ? ((E_prime * E_prime) / 3.0f)
        : ((exp((E_prime - c) / a) + b) / 12.0f);
}

inline float3 decode_tier_a_hlg_to_aligned_linear_bt2020(float3 hlgRGB) {
    // 2.1 逆 OETF 还原相对场景信号 E (0.0 ~ 1.0)
    float3 E = float3(
        hlg_inverse_oetf_1d(hlgRGB.r),
        hlg_inverse_oetf_1d(hlgRGB.g),
        hlg_inverse_oetf_1d(hlgRGB.b)
    );
    
    // 2.2 [P0 已修正] 逆系统伽马 (Inverse OOTF, gamma = 1.2) + 18% 中灰精准锚定：
    // E_prime=0.5 -> E=1/12 -> E^(5/6) = 0.126090 -> gain = 0.18 / 0.126090 = 1.427546f
    // 注：后续可根据 ColorChecker 24 色卡实拍微调静态指数 (-0.12 ~ -0.16) 及对应增益
    const float invGammaExp = -0.1666667f;
    const float midGrayGain =  1.427546f;
    
    float Y_s = max(dot(E, float3(0.2627f, 0.6780f, 0.0593f)), 1e-6f);
    float invOOTF = pow(Y_s, invGammaExp);
    float3 sceneLinear = E * invOOTF * midGrayGain;
    
    // 2.3 高光顶部延展 (针对 HLG 接近 1.0 时的余量对齐 Apple Log 宽容度)
    float Y_lin = max(dot(sceneLinear, float3(0.2627f, 0.6780f, 0.0593f)), 1e-5f);
    const float knee = 1.20f;
    if (Y_lin > knee) {
        float excess = Y_lin - knee;
        float Y_expanded = knee + excess * (1.0f + 0.35f * excess);
        sceneLinear *= (Y_expanded / Y_lin);
    }
    
    // 2.4 退除 HLG 模式下苹果 ISP 默认多加的 8% 饱和度，对齐 Apple Log 原生色度
    float Y_final = dot(sceneLinear, float3(0.2627f, 0.6780f, 0.0593f));
    return max(mix(float3(Y_final), sceneLinear, 0.92f), 0.0f);
}

// ----------------------------------------------------------------------------
// 3. [P1 新增] 轻量级 ACES Reference Gamut Compression (RGC) 边界软压缩
// ----------------------------------------------------------------------------
inline float3 apply_lightweight_aces_rgc(float3 rgb) {
    float achromatic = max(max(rgb.r, rgb.g), rgb.b);
    if (achromatic <= 1e-6f) {
        return max(rgb, 0.0f);
    }
    
    // 计算各通道相对无色差基准的色度距离 d_c = (A - c) / A
    // 当通道为负值时，d_c > 1.0；在阈值 th=0.85 以上执行平滑双曲压缩至 [0.85, 0.999]
    const float th  = 0.85f;
    const float lim = 0.999f;
    const float s   = lim - th; // 0.149f
    
    float3 d = (achromatic - rgb) / achromatic;
    float3 excess = max(d - th, 0.0f);
    // 平滑双曲压缩：d_compressed = th + s * (excess / (excess + s))
    float3 dCompressed = select(d, th + s * (excess / (excess + s)), d > th);
    
    float3 compressedRGB = achromatic * (1.0f - dCompressed);
    return max(compressedRGB, 0.0f); // 最终兜底，杜绝 log10 NaN
}

// ----------------------------------------------------------------------------
// 4. 公共后端：Linear BT.2020 -> Panasonic V-Gamut (含 RGC) -> V-Log -> 原生松下 LUT
// ----------------------------------------------------------------------------
inline float3 linear_bt2020_to_panasonic_vgamut(float3 rgb2020) {
    float3 vgamut;
    vgamut.r =  0.905658f * rgb2020.r + 0.068077f * rgb2020.g + 0.026265f * rgb2020.b;
    vgamut.g = -0.018093f * rgb2020.r + 1.041955f * rgb2020.g - 0.023862f * rgb2020.b;
    vgamut.b = -0.005012f * rgb2020.r - 0.051962f * rgb2020.g + 1.056974f * rgb2020.b;
    
    // 引入轻量级 ACES RGC 软压缩，根治高饱和蓝紫光/霓虹灯负值硬裁切引起的色相断层
    return apply_lightweight_aces_rgc(vgamut);
}

inline float linear_to_panasonic_vlog_1d(float x) {
    const float cut1 = 0.01f;
    const float b    = 0.00873f;
    const float c    = 0.241514f;
    const float d    = 0.598206f;
    return (x < cut1) ? (5.6f * x + 0.125f) : (c * log10(x + b) + d);
}

inline float3 encode_linear_vgamut_to_vlog(float3 linearVGamut) {
    return clamp(float3(
        linear_to_panasonic_vlog_1d(linearVGamut.r),
        linear_to_panasonic_vlog_1d(linearVGamut.g),
        linear_to_panasonic_vlog_1d(linearVGamut.b)
    ), 0.0f, 1.0f);
}

// ----------------------------------------------------------------------------
// 5. 统一主渲染入口（Tier-A 与 Tier-S 无缝同源）
// ----------------------------------------------------------------------------
float3 render_s9_realtime_lut_pipeline(
    float3 inputSignal,              // 已完成 Video Range 归一化的 10-bit HLG (或 Apple Log)
    int    activeTier,               // 0: TIER_S_APPLE_LOG_10BIT, 1: TIER_A_HLG_10BIT
    float  linearExposureMakeUpGain, // 硬件高光保护欠曝回补增益 (默认 1.0)
    texture3d<half> nativeLumixCubeLUT
) {
    // Step 1: 将 Tier-S 或 Tier-A 统一还原为物理对齐的 Scene-Linear BT.2020
    float3 sceneLinear2020 = (activeTier == TIER_S_APPLE_LOG_10BIT)
        ? decode_tier_s_apple_log(inputSignal)
        : decode_tier_a_hlg_to_aligned_linear_bt2020(inputSignal);

    // Step 2: 乘回曝光保护增益 + 线性空间光学红晕 (Halation)
    sceneLinear2020 *= linearExposureMakeUpGain;
    // sceneLinear2020 = apply_linear_halation(sceneLinear2020, ...);

    // Step 3: 转换为松下原生 V-Gamut (含 ACES RGC) + V-Log 并直查原生 .cube 3D LUT
    float3 linearVGamut = linear_bt2020_to_panasonic_vgamut(sceneLinear2020);
    float3 vlogRGB      = encode_linear_vgamut_to_vlog(linearVGamut);

    constexpr sampler lutSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float3 finalColor = float3(nativeLumixCubeLUT.sample(lutSampler, vlogRGB).rgb);

    return clamp(finalColor, 0.0f, 1.0f);
}
```
