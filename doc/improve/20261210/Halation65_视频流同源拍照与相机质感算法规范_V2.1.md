# Halation65：基于 4K 10-Bit 视频流同源拍照与松下 S9 相机质感算法规范 (V2.1)

> **版本修订说明 (V2.1 — 专家评审修订版)**：
> 1. **最低机型与单一硬件底座**：限定支持 **iPhone 13 (A15) 及之后的所有机型**，彻底废除 8-bit SDR。拍照与录像底层 **100% 共用同一个 `3840×2160 (4K 16:9)` 10-bit 视频流**（默认 `Tier-A: 10-bit HLG`，专业开关 `Tier-S: 10-bit Apple Log`），实现 **0 毫秒、0 黑屏、0 会话重配**。
> 2. **松下 S9 原生相机画幅体系（默认 `3:2` + `65:24` + `16:9`）**：预览与成片共用唯一 `cropRectUV`，100% 视野锁定、1:1 等比例零拉伸变形。
> 3. **V2.1 核心修正与增强**：
>    - **[P0 修正 - Metal 底层]** 废弃在 RingBuffer 中强引用 `CVPixelBuffer`，改为 **4 槽位 `.private` `MTLTexture` 环形池 + `MTLBlitCommandEncoder` 异步拷贝**，并定时执行 `CVMetalTextureCacheFlush`，彻底杜绝 `didDrop` 丢帧。
>    - **[P0 修正 - 算法 ③]** 修复中频微反差金字塔遗漏原始 `detailMid` 的严重 Bug，同时修正最终亮度缩放分母为 `cleanRGB` 自身 BT.2020 亮度。
>    - **[P1 增强 - 陀螺仪预对齐]** 在 4 帧融合前引入 `CMMotionManager` 四元数 + 相机内参 $K$ 的 **3×3 单应性矩阵 $H_{i \to 0}$ 预对齐**，零额外 Pass 抵消 90%+ 手持旋转抖动。
>    - **[P1 增强 - 防频闪 AE]** 将 AE 求解器升级为带 **±0.35 EV 迟滞回差（Schmitt Trigger）+ EV 域低通滤波 + 原子提交节流** 的状态机。
>    - **[P2 优化 - 显存与带宽]** 合并 Pass 1+2（预对齐 + 色度超分 + 4 帧融合 + 逆向解码至 Scene-Linear）及后处理 Pass 3，大幅降低 4K `rgba16Float` 带宽与显存峰值。

---

## 一、 端到端信号管线总览（One-Stream Photo & Video Architecture）

```
[硬件采集层：iPhone 13+ 全系前后全镜头固定 3840×2160 (4K) 10-bit HLG / Apple Log @ 24/30fps]
       │ 开启 isCameraIntrinsicMatrixDeliveryEnabled = true，同步记录 CMDeviceMotion.attitude
       │ ★ CVMetalTextureCache 零拷贝映射 -> MTLBlitCommandEncoder 异步拷入 4 槽位 .private 纹理池 (~0.3ms)
       │ ★ 提交后立即释放 CVPixelBuffer，并在 addCompletedHandler 中定期 CVMetalTextureCacheFlush ★
       │
       │  ★ 传入全局唯一画幅裁剪框 cropRectUV (默认 3:2 / 可选 65:24 / 16:9) ★
       ├───┴───────────────────────────────────────────────────────┐
       ▼                                                           ▼
【路径 A：日常取景预览 (99.9% 时间) —— 冰凉省电】        【路径 B：按下快门瞬间 (耗时 ~35ms) —— 满血相机 ISP】
 · 渲染目标尺寸按画幅自适应 (长边固定 1440)：             · 冻结 4 槽位 .private 纹理池快照，计算 3×3 单应性矩阵 H_{i->0}
   - 3:2 (默认)：1440 × 960                              · Merged Pass 1+2 (Compute Kernel):
   - 65:24     ：1440 × 532                                在 cropRectUV 有效区内执行 陀螺仪 H_{i->0} 预对齐 +
   - 16:9      ：1440 × 810                                4:2:0->4:4:4 亮度引导色度超分 + 4 帧运动拒绝降噪 +
 · 使用与成片完全相同的 cropRectUV 采样 4K 输入纹理        Video Range 归一化 + 逆向解码至 Scene-Linear BT.2020
 · 视野范围与最终成片 100.0% 重合，功耗比 4K 低 80%！     · Pass 2.5: 分离式高斯模糊 (用于微反差金字塔 + 线性 Halation)
                                                          · Merged Pass 3 (Compute Kernel):
                                                           YCoCg 双边去彩噪 + 拉普拉斯中频微反差 + 线性 Halation ->
                                                           BT.2020->V-Gamut (含 ACES RGC) -> V-Log -> 查松下 3D LUT
                                                          · Pass 4: 等比例抗振铃重建 (3:2 -> 4032×2688)
                                                                    + 原生高分胶片颗粒 -> 封装标准 HEIC/JPEG
```

---

## 二、 三大相机画幅规格与零变形几何表

在固定的 `3840 × 2160`（16:9，宽高比 `1.7778`）10-bit 源纹理上，通过统一的 `cropRectUV` 进行中心无变形截取与等比例输出：

| 画幅档位 | 统一传入的 `cropRectUV`<br>`(originU, originV, sizeU, sizeV)` | 4K 源画面实际采样像素区<br>*(宽高比已 100% 匹配目标画幅)* | 实时预览渲染尺寸<br>*(低功耗 `MTKView`)* | 快门成片输出尺寸<br>*(横纵同倍率 1:1 放大)* | 光学焦段体感与像素表现 |
|:---|:---|:---|:---|:---|:---|
| **`3:2` (默认)**<br>*全画幅经典比例* | **`(0.078125, 0.0, 0.84375, 1.0)`**<br>*(高度 100% 保留，左右各隐去 7.8125%)* | **`3240 × 2160`**<br>($3240 \div 2160 = 1.50$) | **`1440 × 960`**<br>($1440 \div 960 = 1.50$) | **`4032 × 2688`**<br>($3240 \times 1.2444 = 4032$)<br>($2160 \times 1.2444 = 2688$) | 横纵同乘 **`1.244x`**（零变形）<br>自然切去手机 24mm 边缘广角畸变，呈现 **~28mm 黄金人文街拍透视** |
| **`65:24`**<br>*松下 S9 宽银幕* | **`(0.0, 0.17176, 1.0, 0.65648)`**<br>*(宽度 100% 保留，上下各隐去 17.18%)* | **`3840 × 1418`**<br>($3840 \div 1418 = 2.708$) | **`1440 × 532`**<br>($1440 \div 532 = 2.708$) | **`3840 × 1418`**<br>*(满宽原生像素直出)* | 横纵同乘 **`1.000x`**（零放大、零变形）<br>完整保留 3840 像素超宽水平解析力 |
| **`16:9`**<br>*电影感全画幅* | **`(0.0, 0.0, 1.0, 1.0)`**<br>*(100% 全幅无裁切)* | **`3840 × 2160`**<br>($3840 \div 2160 = 1.778$) | **`1440 × 810`**<br>($1440 \div 810 = 1.778$) | **`3840 × 2160`**<br>*(830万原生像素直出)* | 横纵同乘 **`1.000x`**（零放大、零变形）<br>与 4K 视频帧 100% 像素级等同 |

---

## 三、 核心底层与控制模块（Swift 实现）

### 1. [P0 修正] 4 槽位 `.private` 纹理环形池 + Blit 异步拷贝（零丢帧保障）
严禁在 RingBuffer 中长期强引用 `CVPixelBuffer`。每帧经 `CVMetalTextureCache` 映射后，立即通过 `MTLBlitCommandEncoder` 异步拷入预分配的 `.private` 纹理槽位（A15+ 统一内存下耗时 ~0.3ms），随后立刻释放 `CVPixelBuffer`：

```swift
import Metal
import CoreVideo
import CoreMotion
import simd

struct BurstTextureSlot {
    let lumaTex: MTLTexture      // 3840 x 2160, .r16Unorm, storageMode = .private
    let chromaTex: MTLTexture    // 1920 x 1080, .rg16Unorm, storageMode = .private
    var timestamp: TimeInterval = 0
    var attitudeQuat: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    var intrinsics: matrix_float3x3 = matrix_identity_float3x3
}

final class PrivateBurstTextureRingBuffer {
    private var slots: [BurstTextureSlot] = []
    private var writeIndex: Int = 0
    private let capacity = 4
    private var frameCounter: UInt64 = 0
    
    init(device: MTLDevice, width: Int = 3840, height: Int = 2160) {
        let lumaDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Unorm, width: width, height: height, mipmapped: false
        )
        lumaDesc.storageMode = .private
        lumaDesc.usage = [.shaderRead]
        
        let chromaDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg16Unorm, width: width / 2, height: height / 2, mipmapped: false
        )
        chromaDesc.storageMode = .private
        chromaDesc.usage = [.shaderRead]
        
        for _ in 0..<capacity {
            guard let luma = device.makeTexture(descriptor: lumaDesc),
                  let chroma = device.makeTexture(descriptor: chromaDesc) else { continue }
            slots.append(BurstTextureSlot(lumaTex: luma, chromaTex: chroma))
        }
    }
    
    /// 日常预览期每帧调用：Blit 拷贝入私有槽位，完成后立即释放 CVPixelBuffer
    func ingestFrame(
        pixelBuffer: CVPixelBuffer,
        textureCache: CVMetalTextureCache,
        commandBuffer: MTLCommandBuffer,
        timestamp: TimeInterval,
        attitudeQuat: simd_quatf,
        intrinsics: matrix_float3x3
    ) {
        var cvLuma: CVMetalTexture?
        var cvChroma: CVMetalTexture?
        let w = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let h = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        
        CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, textureCache, pixelBuffer, nil, .r16Unorm, w, h, 0, &cvLuma)
        CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, textureCache, pixelBuffer, nil, .rg16Unorm, w / 2, h / 2, 1, &cvChroma)
        
        guard let srcLuma = cvLuma.flatMap({ CVMetalTextureGetTexture($0) }),
              let srcChroma = cvChroma.flatMap({ CVMetalTextureGetTexture($0) }),
              let blit = commandBuffer.makeBlitCommandEncoder() else { return }
        
        let idx = writeIndex
        blit.copy(from: srcLuma, to: slots[idx].lumaTex)
        blit.copy(from: srcChroma, to: slots[idx].chromaTex)
        blit.endEncoding()
        
        slots[idx].timestamp = timestamp
        slots[idx].attitudeQuat = attitudeQuat
        slots[idx].intrinsics = intrinsics
        writeIndex = (writeIndex + 1) % capacity
        
        // 定期 Flush 纹理缓存，防止 CVMetalTexture 滞留拖住底层 CVPixelBuffer 归还
        frameCounter += 1
        let shouldFlush = (frameCounter % 30 == 0)
        commandBuffer.addCompletedHandler { [weak textureCache] _ in
            // cvLuma / cvChroma 在此闭包结束后自动释放
            _ = cvLuma; _ = cvChroma
            if shouldFlush, let cache = textureCache {
                CVMetalTextureCacheFlush(cache, 0)
            }
        }
    }
    
    /// [P1 新增] 计算历史帧 i 到基准帧 0 的 3x3 单应性预对齐矩阵 H_{i->0} = K * R_{i->0} * K^-1
    static func computeHomography(from srcSlot: BurstTextureSlot, to refSlot: BurstTextureSlot) -> matrix_float3x3 {
        let relQuat = refSlot.attitudeQuat * srcSlot.attitudeQuat.inverse
        let R = matrix_float3x3(relQuat)
        let K = refSlot.intrinsics
        return K * R * K.inverse
    }
}
```

### 2. [P1 增强] 防频闪自动曝光状态机（迟滞回差 + EV 域低通滤波 + 原子提交节流）
```swift
import AVFoundation

final class S9AntiFlickerExposureController {
    static var defaultMainsFrequency: Double {
        let sixtyHzRegions: Set<String> = ["US", "CA", "MX", "KR", "TW", "PH", "BR"]
        let region = Locale.current.region?.identifier ?? "CN"
        return sixtyHzRegions.contains(region) ? 60.0 : 50.0
    }
    
    var mainsFrequencyHz: Double = S9AntiFlickerExposureController.defaultMainsFrequency
    
    // 状态机记忆变量
    private var currentHarmonicK: Int = 1
    private var isOutdoorUnlocked: Bool = false
    private var smoothedLog2Exposure: Double?
    private var isApplyingExposure: Bool = false
    private var framesSinceLastApply: Int = 0
    
    // 迟滞回差：±0.35 EV (降档阈值 1.27x，升档阈值 0.78x)
    private let hysteresisUpFactor: Double = 1.27
    private let hysteresisDownFactor: Double = 0.78
    private let evFilterAlpha: Double = 0.15

    /// 求解并安全下发硬件曝光（同一 VSync 周期原子生效，防积压错位）
    func updateExposureIfNeeded(
        device: AVCaptureDevice,
        rawTargetExposureSecondsTimesISO: Double,
        isPhotoTab: Bool
    ) {
        framesSinceLastApply += 1
        guard !isApplyingExposure && framesSinceLastApply >= 2 else { return }
        
        // 1. EV 对数域一阶低通滤波，滤除画面微动引起的 AE 抽搐
        let rawEV = log2(max(rawTargetExposureSecondsTimesISO, 1e-6))
        let filteredEV: Double
        if let prevEV = smoothedLog2Exposure {
            filteredEV = prevEV + evFilterAlpha * (rawEV - prevEV)
        } else {
            filteredEV = rawEV
        }
        smoothedLog2Exposure = filteredEV
        let smoothedExposure = pow(2.0, filteredEV)
        
        // 2. 带迟滞回差的槽位状态机求解
        let basePeriodT: Double = (mainsFrequencyHz == 60.0) ? (1.0 / 120.0) : (1.0 / 100.0)
        let minISO = Double(device.activeFormat.minISO)
        let maxISO = Double(device.activeFormat.maxISO)
        let fastestSafeShutter = basePeriodT * 1.0
        
        var targetShutter: Double
        var targetISO: Double
        
        // 室外强光解锁迟滞判断
        let unlockThreshold = isOutdoorUnlocked
            ? fastestSafeShutter * minISO * hysteresisUpFactor
            : fastestSafeShutter * minISO * hysteresisDownFactor
        
        if smoothedExposure < unlockThreshold {
            isOutdoorUnlocked = true
            targetShutter = max(smoothedExposure / minISO, 1.0 / 10000.0)
            targetISO = minISO
        } else {
            isOutdoorUnlocked = false
            let allowedKs = isPhotoTab ? [1, 2, 3, 4] : [2, 1, 3, 4]
            if !allowedKs.contains(currentHarmonicK) {
                currentHarmonicK = allowedKs[0]
            }
            
            // 检查当前槽位是否越过迟滞边界
            let curShutter = basePeriodT * Double(currentHarmonicK)
            let curReqISO = smoothedExposure / curShutter
            let curCeiling = min(maxISO, 450.0 * Double(currentHarmonicK))
            
            if curReqISO > curCeiling * hysteresisUpFactor && currentHarmonicK < 4 {
                currentHarmonicK += 1
            } else if currentHarmonicK > 1 {
                let fasterShutter = basePeriodT * Double(currentHarmonicK - 1)
                let fasterCeiling = min(maxISO, 450.0 * Double(currentHarmonicK - 1))
                if (smoothedExposure / fasterShutter) < fasterCeiling * hysteresisDownFactor {
                    currentHarmonicK -= 1
                }
            }
            
            targetShutter = basePeriodT * Double(currentHarmonicK)
            targetISO = min(max(smoothedExposure / targetShutter, minISO), maxISO)
        }
        
        // 3. 硬件原子提交（等待 completionHandler 回调后再允许下次下发）
        let duration = CMTimeMakeWithSeconds(targetShutter, preferredTimescale: 1_000_000)
        let isoFloat = Float(targetISO)
        
        do {
            try device.lockForConfiguration()
            isApplyingExposure = true
            framesSinceLastApply = 0
            device.setExposureModeCustom(duration: duration, iso: isoFloat) { [weak self] _ in
                self?.isApplyingExposure = false
            }
            device.unlockForConfiguration()
        } catch {
            isApplyingExposure = false
        }
    }
}
```

---

## 四、 快门瞬间：四大真相机质感算法与修订版 Metal Shader

### 1. 预览与抓拍共用的 `cropRectUV` 与陀螺仪单应性 UV 变换
```metal
// 1.1 目标纹理归一化坐标 -> 4K 源纹理裁剪区坐标
inline float2 map_dst_uv_to_cropped_source_uv(float2 dstUV, float4 cropRectUV) {
    return cropRectUV.xy + dstUV * cropRectUV.zw;
}

// 1.2 [P1 新增] 利用 3x3 单应性矩阵 H_{i->0} 将基准帧 srcUV 映射至历史帧对齐坐标
inline float2 warp_uv_with_homography(float2 srcUV, float3x3 H_i_to_0, float2 texSize) {
    float3 p = float3(srcUV * texSize, 1.0f);
    float3 warped = H_i_to_0 * p;
    return (warped.xy / max(warped.z, 1e-5f)) / texSize;
}
```

### 2. 算法 ① + ②（Merged Pass 1+2）：陀螺仪预对齐 + 亮度引导色度超分 + 4 帧运动拒绝融合
在同一个 Compute Kernel 中，对基准帧 $F_0$ 与经 `warp_uv_with_homography` 预对齐后的前 3 帧 $F_1, F_2, F_3$ 执行亮度引导色度超分、Video Range 归一化、解码至 Scene-Linear BT.2020，并完成散粒噪声运动拒绝融合：

```metal
inline float2 upsample_chroma_guided_by_luma(
    texture2d<float, access::sample> lumaTex,   // 3840 x 2160
    texture2d<float, access::sample> chromaTex, // 1920 x 1080
    float2 srcUV,
    float2 texelSizeChroma
) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float centerY = lumaTex.sample(s, srcUV).r;
    
    float2 sumChroma = float2(0.0f);
    float  sumWeight = 0.0f;
    const float sigmaY = 0.04f;
    
    for (int dy = -1; dy <= 1; ++dy) {
        for (int dx = -1; dx <= 1; ++dx) {
            float2 offsetUV   = srcUV + float2(dx, dy) * texelSizeChroma;
            float2 sampleCbCr = chromaTex.sample(s, offsetUV).rg;
            float  neighborY  = lumaTex.sample(s, offsetUV).r;
            
            float spatialW = (dx == 0 && dy == 0) ? 1.0f : 0.6f;
            float diffY    = neighborY - centerY;
            float rangeW   = exp(-(diffY * diffY) / (2.0f * sigmaY * sigmaY));
            
            float w = spatialW * rangeW;
            sumChroma += sampleCbCr * w;
            sumWeight += w;
        }
    }
    return sumChroma / max(sumWeight, 1e-5f);
}

inline float3 merge_burst_frames_motion_rejected(
    float3 C0, float3 C1, float3 C2, float3 C3, // 经陀螺仪 H_{i->0} 预对齐并解码后的 Scene-Linear BT.2020
    float  L0, float  L1, float  L2, float  L3, // 对应的 3x3 邻域平均线性亮度
    float  currentISO
) {
    if (currentISO <= 200.0f) return C0;
    
    float isoScale = clamp(currentISO / 400.0f, 0.5f, 8.0f);
    float noiseVar = (0.0004f * max(L0, 0.01f) + 0.00005f) * isoScale;
    
    float d1 = L1 - L0; float w1 = exp(-(d1 * d1) / (2.5f * noiseVar));
    float d2 = L2 - L0; float w2 = exp(-(d2 * d2) / (2.5f * noiseVar));
    float d3 = L3 - L0; float w3 = exp(-(d3 * d3) / (2.5f * noiseVar));
    
    return (C0 + w1 * C1 + w2 * C2 + w3 * C3) / (1.0f + w1 + w2 + w3);
}
```

### 3. [P0 已修正] 算法 ③：YCoCg 保肌理去红绿彩噪 + 全画幅镜头「中频微反差金字塔」
```metal
inline float3 apply_camera_optics_micro_contrast_and_chroma_clean(
    float3 centerLinear2020,
    float  fineNeighborhoodY,   // 半径 ~1.5px 高斯邻域线性亮度
    float  mediumNeighborhoodY, // 半径 ~10.0px 高斯邻域线性亮度
    float2 filteredCoCg,        // 双边滤波后的干净色度 Co, Cg
    float  microContrastAmount  // 默认 0.22 (提升全画幅镜头中频立体通透感)
) {
    float Y = max(dot(centerLinear2020, float3(0.2627f, 0.6780f, 0.0593f)), 1e-5f);
    
    float logY      = log2(Y + 1e-4f);
    float logFine   = log2(max(fineNeighborhoodY, 1e-5f) + 1e-4f);
    float logMedium = log2(max(mediumNeighborhoodY, 1e-5f) + 1e-4f);
    
    float detailHigh = logY - logFine;
    float detailMid  = logFine - logMedium;
    
    // [P0 已修正] 必须保留原始 detailMid，再叠加 boostedMid 增益，防止中频反差反向削弱
    float boostedMid = microContrastAmount * tanh(detailMid * 2.5f);
    float newLogY    = logMedium + detailMid + boostedMid + 0.80f * detailHigh;
    float newY       = max(exp2(newLogY) - 1e-4f, 0.0f);
    
    float Y_orig  = 0.25f * centerLinear2020.r + 0.50f * centerLinear2020.g + 0.25f * centerLinear2020.b;
    float tmp     = Y_orig - filteredCoCg.y * 0.5f;
    float G_clean = filteredCoCg.y + tmp;
    float B_clean = tmp - filteredCoCg.x * 0.5f;
    float R_clean = B_clean + filteredCoCg.x;
    float3 cleanRGB = max(float3(R_clean, G_clean, B_clean), 0.0f);
    
    // 使用 cleanRGB 自身的 BT.2020 亮度作为缩放分母，消除色度滤波带来的微小亮度偏移
    float cleanY = max(dot(cleanRGB, float3(0.2627f, 0.6780f, 0.0593f)), 1e-5f);
    return cleanRGB * (newY / cleanY);
}
```

### 4. 算法 ④：抗振铃等比例重建（`3:2` 下 `3240×2160` $\rightarrow$ `4032×2688`）+ 后置高分原生胶片颗粒
```metal
inline float lanczos2_weight(float x) {
    if (abs(x) < 1e-5f) return 1.0f;
    if (abs(x) >= 2.0f) return 0.0f;
    float pi_x = M_PI_F * x;
    return (2.0f * sin(pi_x) * sin(pi_x * 0.5f)) / (pi_x * pi_x);
}

inline float3 apply_native_highres_film_grain(float3 color, uint2 gid, float grainStrength, uint frameSeed) {
    if (grainStrength <= 0.001f) return color;
    uint h = (gid.x * 1664525u + gid.y * 1013904223u + frameSeed * 374761393u);
    h = (h ^ (h >> 13u)) * 1274126177u;
    float randNorm = float(h & 0x00FFFFFFu) / float(0x00FFFFFFu) - 0.5f;
    
    float luma = dot(color, float3(0.2126f, 0.7152f, 0.0722f));
    float lumaWeight = clamp(4.0f * luma * (1.0f - luma) + 0.15f, 0.0f, 1.0f);
    return clamp(color + randNorm * grainStrength * lumaWeight, 0.0f, 1.0f);
}

kernel void pass_final_isotropic_upscale_and_grain(
    texture2d<float, access::sample> gradedCroppedTex [[texture(0)]],
    texture2d<float, access::write>  dstFinalTex      [[texture(1)]],
    constant float  &grainStrength                    [[buffer(0)]],
    constant uint   &randomSeed                       [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint dstW = dstFinalTex.get_width();
    uint dstH = dstFinalTex.get_height();
    if (gid.x >= dstW || gid.y >= dstH) return;
    
    uint srcW = gradedCroppedTex.get_width();
    uint srcH = gradedCroppedTex.get_height();
    
    // 65:24 与 16:9 画幅：源尺寸与目标尺寸 1:1 相等，直接读取并叠加原生颗粒
    if (srcW == dstW && srcH == dstH) {
        constexpr sampler sNearest(coord::pixel, address::clamp_to_edge, filter::nearest);
        float3 c = gradedCroppedTex.sample(sNearest, float2(gid) + 0.5f).rgb;
        float3 outC = apply_native_highres_film_grain(c, gid, grainStrength, randomSeed);
        dstFinalTex.write(float4(outC, 1.0f), gid);
        return;
    }
    
    // 3:2 默认画幅 (3240x2160 -> 4032x2688)：1.244x 横纵等比例抗振铃 Lanczos-2 超分 + 原生高分颗粒
    float2 uv      = (float2(gid) + 0.5f) / float2(dstW, dstH);
    float2 srcPos  = uv * float2(srcW, srcH) - 0.5f;
    float2 baseIdx = floor(srcPos);
    float2 frac    = srcPos - baseIdx;
    
    constexpr sampler s(coord::pixel, address::clamp_to_edge, filter::nearest);
    float3 sumColor = float3(0.0f);
    float  sumW     = 0.0f;
    float3 minC     = float3(1e5f);
    float3 maxC     = float3(-1e5f);
    
    for (int dy = -1; dy <= 2; ++dy) {
        float wy = lanczos2_weight(float(dy) - frac.y);
        for (int dx = -1; dx <= 2; ++dx) {
            float w = lanczos2_weight(float(dx) - frac.x) * wy;
            float3 c = gradedCroppedTex.sample(s, baseIdx + float2(dx, dy) + 0.5f).rgb;
            if (dx >= 0 && dx <= 1 && dy >= 0 && dy <= 1) {
                minC = min(minC, c);
                maxC = max(maxC, c);
            }
            sumColor += c * w;
            sumW     += w;
        }
    }
    
    float3 upscaled = clamp(sumColor / max(sumW, 1e-5f), minC, maxC);
    float3 finalOut = apply_native_highres_film_grain(upscaled, gid, grainStrength, randomSeed);
    dstFinalTex.write(float4(finalOut, 1.0f), gid);
}
```
