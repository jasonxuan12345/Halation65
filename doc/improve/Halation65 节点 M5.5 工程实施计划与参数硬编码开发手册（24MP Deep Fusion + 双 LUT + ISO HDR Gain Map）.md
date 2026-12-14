# Halation65 节点 M5.5 工程实施计划与参数硬编码开发手册（v1.1 · ARB 终审修订版）

> **文档状态**：v1.1 硬编码可执行终版（已全量合入 ARB 三位专家 6 项 P0/P1 必改补丁 · **100% GO**）  
> **修订基线**：淘汰原草案 A，以原草案 B 为唯一基线完成代码级重构与算法收敛。  
> **本次 v1.1 核心修订摘要**：
> 
> 1. **[P0]** 修复 `selectBestPhotoFormat` 布尔反转与低清预览流漏洞（强制 `dims.width >= 1920`）。
> 2. **[P0]** 修复 `decodeCapturedPackage` 漏传 `kCGImageSourceThumbnailMaxPixelSize` 导致 24MP 退化为缩略图的隐患。
> 3. **[P0]** 收口 Gain Map 写入逻辑，移除高风险手拼 `ISOGainMap`，锁死 100% 兼容 iOS 17/18 的 `HDRGainMap` + `{MakerApple}` 双重校准。
> 4. **[P1]** 强制 XPAN 及所有画幅输出宽高为 **4 的倍数**（XPAN 24MP 修正为 $5712 \times 2108$，半分辨率 GainMap 为 $2856 \times 1054$）。
> 5. **[P1]** 升级反 S 曲线为**保色相亮度比例缩放 + 暗部线性保护脚**；将反 Deep Fusion 柔化移至线性域；增加原厂 GainMap 暗部噪点门控。
> 6. **[P1]** 解除 `PHOTO` 模式强制负曝光偏置（不干扰苹果 Smart HDR 3A 括号测光）；移除 `StillPhotoUniforms` 死参数 `invLtmStrength` 并重排 16 字节对齐。

---

## 一、 四大不可逾越的施工铁律

1. **`core/color/` 保持 0 行修改**：24MP 静态照片与 Photo 取景器统一通过 GPU 侧精确桥接复用 `IdtBaseplateMode::kMaster10BitAppleLog` 烘焙产出的 `BakedLut33`。
2. **严禁在 `PHOTO` 模态开启 `.custom` 曝光、强制负偏置或 `.appleLog` 采集色彩空间**：必须保持 `.continuousAutoExposure`（仅响应用户手动拨盘）+ `.P3_D65`，确保 100% 激活苹果 ISP 的 24MP Photonic Engine、Deep Fusion 多帧降噪与原厂 `HDRGainMap` 输出。
3. **严禁分配 24MP/48MP `RGBA16F` 全幅纹理**：静态管线输出缓冲锁死 `BGRA8Unorm`（Display P3 + TPDF 抖动）+ 半分辨率 `R8Unorm` Gain Map，并发在途信号量锁死 `2`（48MP 锁 `1`），杜绝连拍 Jetsam OOM。
4. **全量保留光学 EXIF 与 4 倍数几何对齐**：成片在系统相册上滑必须完整显示镜头焦距、光圈、真实快门、ISO 与 `24 MP` 标识；所有实裁画幅宽高强制 4 的倍数对齐。

---

## 二、 全局实施批次总表（4 阶段推进计划）

| 实施阶段                                                 | 涉及新建/修改的精确文件清单                                                                                                                                                                                                                              | 阶段核心目标                                                                                                                                                                                                                                                          | 阶段放行验证门禁（Exit Gate）                                                                                                                       |
| ---------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------- |
| **Phase 1**<br>Photo 模态会话与 24MP ZSL 采集器              | 1. **[新建]** `ios/Camera/PhotoCaptureOutputController.swift`<br>2. **[更新]** `ios/Camera/CameraSessionManager.swift`<br>3. **[更新]** `ios/Camera/DeviceTierPolicy.swift`                                                                       | 1. 枚举物理单摄支持 $5712 \times 4284$ (24MP) / $4032 \times 3024$ (12MP) 且预览流 $\ge 1920\text{\ px}$ 的 4:3 30fps `.P3_D65` 格式；<br>2. 挂载 `AVCapturePhotoOutput`，开启 ZSL、`.balanced` Deep Fusion 与原厂 `HDRGainMap`；<br>3. 实现 `VIDEO` $\leftrightarrow$ `PHOTO` 高斯模糊遮罩无黑闪切换。 | 真机切入 `PHOTO` 模式 0 崩溃、取景器清晰；连按快门 5 次间隔 $< 200\text{\ ms}$；回调拿到 $5712 \times 4284$ HEIC Data 且成功提取非空 `kCGImageAuxiliaryDataTypeHDRGainMap`。 |
| **Phase 2**<br>24MP 尺度自适应双 LUT + GainMap 同核 Metal 引擎 | 1. **[更新]** `ios/Renderer/Shaders/CommonUniforms.h`<br>2. **[新建]** `ios/Renderer/Shaders/PassStillPhoto24MP.metal`<br>3. **[新建]** `ios/Renderer/StillPhotoMetalPipeline.swift`<br>4. **[更新]** `ios/Renderer/Shaders/Pass1MainOptical.metal` | 1. 实现 `PHOTO` 取景器（保色相 P3 反 S 桥接至 AppleLog LUT）与成片色彩同源；<br>2. 实现 24MP 静态金字塔（$960 \times 720$）、线性域反 Deep Fusion 柔化、XPAN 4 倍数实裁、四面体查表与 `quad_shuffle_xor` 半分辨率胶片 Gain Map 单核双写出。                                                                                   | Metal `-Werror` 编译 **0 Warning**；恒等配置下 18% 中灰 `0.4618 sRGB` 往返误差 $< 0.003$；连拍 20 张内存峰值增量 $< 165\text{\ MB}$、0 泄漏。                         |
| **Phase 3**<br>全尺寸 EXIF 摆正 + Apple HDR Gain Map 封装器  | 1. **[新建]** `ios/Media/IsoHdrHeicEncoder.swift`<br>2. **[更新]** `ios/Media/StillPhotoEncoder.swift`<br>3. **[更新]** `ios/App/M5Live/LiveCameraTransport.swift`                                                                                | 1. 强制全尺寸硬件解码原片主图与原厂 GainMap 并同步摆正方向；<br>2. 封装 Display P3 主图 + Apple `hdrgainmap`（携带 `hdrgm` XMP 与 `{MakerApple}` 校准）+ 完整相机 EXIF/GPS，对接 Live Photo 配对入库。                                                                                                         | 系统相册左上角显示 `HDR` / `实况` 徽标，点开高光柔和通透不刺眼，上滑信息完整显示 `24 MP · 24mm f/1.78`；XPAN 尺寸精确为 $5712 \times 2108$。                                       |
| **Phase 4**<br>自动化单测与单次云打包真机验收                       | 1. **[新建]** `ios/Tests/MediaPipelineTests/StillPhotoHdrPipelineTests.swift`                                                                                                                                                                 | 本地/CI 跑通色彩同源、GainMap 编解码闭环、EXIF 完整性与 XPAN 几何单测，云打包一次装机验收。                                                                                                                                                                                                       | 全部 XCTest 100% 全绿；真机暗光抓拍不糊、烈日逆光窗外有云且肤色零跳变。                                                                                                |

---

## 三、 全局硬编码参数字典（v1.1 锁定值）

| 参数/矩阵名                                | 所属文件                            | 硬编码精确值                                                                                                                        | 物理含义与数学锁定依据                                                                         |
| ------------------------------------- | ------------------------------- | ----------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------- |
| `kMidGrayAnchor` & `kIspInvSContrast` | `PassStillPhoto24MP.metal`      | `m = 0.18f`, `exponent = 0.82f`, `yToe = 0.002f`                                                                              | 亮度比例缩放反 S 曲线，严格保证 $0.18 \to 0.18$ 中灰不动点、零色相偏移与暗部防炸噪。                                |
| `kMatP3ToBT2020`                      | `PassStillPhoto24MP.metal`      | `row0: ( 0.753833, 0.198597, 0.047570)`<br>`row1: ( 0.045744, 0.941777, 0.012479)`<br>`row2: (-0.001210, 0.017602, 0.983609)` | CIE 1931 D65 标准原色双精度推导的 Linear Display P3 $\to$ Linear BT.2020 矩阵（行和严格 `1.000000`）。 |
| `kMatBT709ToP3`                       | `PassStillPhoto24MP.metal`      | `row0: (0.822462, 0.177538, 0.000000)`<br>`row1: (0.033194, 0.966806, 0.000000)`<br>`row2: (0.017083, 0.072397, 0.910520)`    | 将 `BakedLut33` 输出的线性 Rec.709 色彩无损装入 Display P3 容器，杜绝广色域相册过饱和偏红。                     |
| `opticalScale` ($s_{\text{opt}}$)     | `StillPhotoMetalPipeline.swift` | `Float(max(srcWidth, srcHeight)) / 3840.0`                                                                                    | 24MP (`5712`) 为 `1.4875`，48MP (`8064`) 为 `2.1000`；保证解锐、红晕与颗粒物理尺寸与 4K 100% 一致。       |
| `deDeepFusionStrength`                | `StillPhotoMetalPipeline.swift` | `ispDeringStrength = 0.58`, `overshootThr = 0.020`                                                                            | 线性域定向削平 Deep Fusion 在发丝、树叶边缘合成的数码白边，同时保留光学微反差、杜绝伪色。                                 |
| `filmMaxHeadroom` ($H_{\text{film}}$) | `StillPhotoUniforms`            | 默认 `2.45` ($+1.293\text{\ EV}$)；关闭 HDR 档为 `1.0`                                                                               | 电影银幕/相纸级柔和高光峰值余量，防止 $+3\text{\ EV}$ 刺眼数码 HDR 破坏胶片影调。                                |
| `filmEdrKnee` & `rolloffDiv`          | `PassStillPhoto24MP.metal`      | `sceneKnee = 0.78f`, `rolloffDiv = 2.20f`, `sdrGate = smoothstep(0.72f, 0.95f, ySdrLin)`                                      | 强制 $Y_{\text{scene}} \le 0.78$（全部暗部、肤色与中间调）Gain 恒为 `1.0`（$G_{u8} = 0$），仅高光柔和舒展。     |
| `hdrgm` 元数据                           | `IsoHdrHeicEncoder.swift`       | `GainMapMin = 0.0`, `GainMapMax = log2(2.45) = 1.29278`<br>`Gamma = 1.0`, `OffsetSDR = 0.015625`, `OffsetHDR = 0.015625`      | 对数域线性编码（`Gamma = 1.0`），编解码往返误差 $< 0.003$，100% 兼容 iOS 17/18 系统相册。                    |

---

## 四、 分阶段代码实施详单（v1.1 可直接合入）

### Phase 1：Photo 模态会话配置与 24MP ZSL 采集控制器

#### Step 1.1 新建 `ios/Camera/PhotoCaptureOutputController.swift`

```swift
import AVFoundation
import CoreMedia
import ImageIO

struct RawCapturedPhotoPayload: Sendable {
    let heicFileData: Data
    let resolvedDimensions: CMVideoDimensions
    let livePhotoMovieURL: URL?
    let captureTimestamp: CMTime
}

final class PhotoCaptureOutputController: NSObject {
    let photoOutput = AVCapturePhotoOutput()
    private var inFlightDelegates: [Int64: PhotoCaptureDelegateProxy] = [:]
    private let stateLock = NSLock()

    /// 在 session.beginConfiguration() ... commitConfiguration() 内挂载并锁死最高 24MP/48MP 能力
    func configureInSession(_ session: AVCaptureSession, activeFormat: AVCaptureDevice.Format, prefer48MP: Bool = false) {
        if !session.outputs.contains(photoOutput), session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
        }

        let supportedDims = activeFormat.supportedMaxPhotoDimensions
        let targetMaxWidth: Int32 = prefer48MP ? 8064 : 5712
        let chosenDim = supportedDims
            .filter { $0.width <= targetMaxWidth }
            .max(by: { ($0.width * $0.height) < ($1.width * $1.height) })
            ?? supportedDims.last
            ?? CMVideoDimensions(width: 4032, height: 3024)

        photoOutput.maxPhotoDimensions = chosenDim
        photoOutput.maxPhotoQualityPrioritization = .quality

        if photoOutput.isResponsiveCaptureSupported {
            photoOutput.isResponsiveCaptureEnabled = true
        }
        if photoOutput.isFastCapturePrioritizationSupported {
            photoOutput.isFastCapturePrioritizationEnabled = true
        }
    }

    /// [v1.1 补丁 1] 修复布尔反转与低清预览漏洞：强制预览宽度 >= 1920px 且为 4:3 P3_D65 格式
    static func selectBestPhotoFormat(for device: AVCaptureDevice) -> AVCaptureDevice.Format? {
        let candidates = device.formats.filter { format in
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let is4By3 = abs(Double(dims.width) / Double(max(dims.height, 1)) - (4.0 / 3.0)) < 0.03
            let isHighResPreview = dims.width >= 1920
            let supports30fps = format.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 30.0 }
            let supportsP3 = format.supportedColorSpaces.contains(.P3_D65)
            let maxPhotoW = format.supportedMaxPhotoDimensions.map(\.width).max() ?? 0
            return is4By3 && isHighResPreview && supports30fps && supportsP3 && maxPhotoW >= 4032
        }

        return candidates.max(by: { a, b in
            let maxA = a.supportedMaxPhotoDimensions.map { Int($0.width) * Int($0.height) }.max() ?? 0
            let maxB = b.supportedMaxPhotoDimensions.map { Int($0.width) * Int($0.height) }.max() ?? 0
            if maxA != maxB { return maxA < maxB }
            // 同等最大照片像素下，优先非 binned 高画质预览流
            if a.isVideoBinned != b.isVideoBinned { return a.isVideoBinned && !b.isVideoBinned }
            let dimA = CMVideoFormatDescriptionGetDimensions(a.formatDescription)
            let dimB = CMVideoFormatDescriptionGetDimensions(b.formatDescription)
            return dimA.width < dimB.width
        }) ?? device.formats.filter {
            $0.supportedColorSpaces.contains(.P3_D65) && ($0.supportedMaxPhotoDimensions.map(\.width).max() ?? 0) >= 4032
        }.last
    }

    func capture24MPPhoto(
        flashMode: AVCaptureDevice.FlashMode = .off,
        completion: @escaping (Result<RawCapturedPhotoPayload, Error>) -> Void
    ) {
        let settings: AVCapturePhotoSettings
        if photoOutput.availablePhotoCodecTypes.contains(.hevc) {
            settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
        } else {
            settings = AVCapturePhotoSettings()
        }

        settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions
        settings.photoQualityPrioritization = .balanced
        if photoOutput.supportedFlashModes.contains(flashMode) {
            settings.flashMode = flashMode
        }

        let uid = settings.uniqueID
        let proxy = PhotoCaptureDelegateProxy(uniqueID: uid) { [weak self] id, result in
            self?.stateLock.lock()
            self?.inFlightDelegates.removeValue(forKey: id)
            self?.stateLock.unlock()
            completion(result)
        }
        stateLock.lock()
        inFlightDelegates[uid] = proxy
        stateLock.unlock()

        photoOutput.capturePhoto(with: settings, delegate: proxy)
    }
}

private final class PhotoCaptureDelegateProxy: NSObject, AVCapturePhotoCaptureDelegate {
    private let uniqueID: Int64
    private let handler: (Int64, Result<RawCapturedPhotoPayload, Error>) -> Void

    init(uniqueID: Int64, handler: @escaping (Int64, Result<RawCapturedPhotoPayload, Error>) -> Void) {
        self.uniqueID = uniqueID
        self.handler = handler
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error {
            handler(uniqueID, .failure(error))
            return
        }
        guard let data = photo.fileDataRepresentation() else {
            handler(uniqueID, .failure(NSError(domain: "Halation65.M55", code: -101, userInfo: [NSLocalizedDescriptionKey: "Empty HEIC data"])))
            return
        }
        let payload = RawCapturedPhotoPayload(
            heicFileData: data,
            resolvedDimensions: photo.resolvedSettings.photoDimensions,
            livePhotoMovieURL: nil,
            captureTimestamp: photo.timestamp
        )
        handler(uniqueID, .success(payload))
    }
}
```

#### Step 1.2 更新 `ios/Camera/CameraSessionManager.swift`（`PHOTO` vs `VIDEO` 模态切换铁律）

在 `sessionQueue` 中实现 `switchCaptureModality(_ mode: CaptureModality)`：

1. 切换前通知 UI 层拉起 `140ms` 高斯模糊过渡遮罩，并同步排空陀螺仪 2 帧引用队列 `drainLookaheadQueueSynchronously()`；
2. **`mode == .photo` 配置顺序（严禁颠倒）**：
   - `device.activeFormat = PhotoCaptureOutputController.selectBestPhotoFormat(for: device)`；
   - `device.automaticallyAdjustsVideoHDREnabled = true`（释放硬件多帧括号 HDR）；
   - `device.activeColorSpace = .P3_D65`（严禁设 `.appleLog`！）；
   - `device.exposureMode = .continuousAutoExposure`；
   - **[v1.1 补丁 6]** `device.setExposureTargetBias(userExposureBiasEV)`（**不再减去 `lutMeta.headroomBiasEV`**，避免干扰苹果 Smart HDR 3A 括号测光与暗光 ISO 策略）；
   - `device.whiteBalanceMode = .continuousAutoWhiteBalance`；
   - `device.isSmoothAutoFocusEnabled = false`（释放 VCM 满速抓拍对焦）；
   - 调用 `photoController.configureInSession(captureSession, activeFormat: device.activeFormat)`；
   - 通知 `LutEngineBridge` 将当前双 LUT 配方统一按 **`IdtBaseplateMode::kMaster10BitAppleLog`** 烘焙。
3. 等待切换后第 2 帧有效预览渲染完成，淡出模糊遮罩。

---

### Phase 2：24MP 尺度自适应双 LUT + 胶片 Gain Map 单核双输出 Metal 引擎

#### Step 2.1 更新 `ios/Renderer/Shaders/CommonUniforms.h`

**[v1.1 补丁 6]** 移除未使用的 `invLtmStrength`，重排字段保持严格 16 字节对齐（总大小 96 字节）：

```c
// 追加至 ios/Renderer/Shaders/CommonUniforms.h
struct H65_ALIGN16 StillPhotoUniforms {
    uint32_t    srcWidth;            // 原片宽 (如 5712)
    uint32_t    srcHeight;           // 原片高 (如 4284)
    uint32_t    outWidth;            // 实裁后输出宽 (强制 4 的倍数：4:3 为 5712, XPAN 为 5712)
    uint32_t    outHeight;           // 实裁后输出高 (强制 4 的倍数：4:3 为 4284, XPAN 为 2108)

    simd_float2 cropOriginUV;        // 实裁片门左上角归一化起点
    simd_float2 cropSpanUV;          // 实裁片门归一化跨度

    float       opticalScale;        // max(srcWidth, srcHeight) / 3840.0f (24MP 为 1.4875f)
    float       ispInvSExponent;     // 默认 0.82f (保色相 0.18 不动点反 S 指数)
    float       inGainMapMinLog2;    // 原片 hdrgm:GainMapMin (默认 0.0f)
    float       inGainMapMaxLog2;    // 原片 hdrgm:GainMapMax (无原厂GainMap时为 0.0f)

    float       inGainMapGamma;      // 原片 hdrgm:Gamma (默认 1.0f；旧 Apple MakerNote 模式传 -1.0f)
    float       inOffsetSDR;         // 默认 1.0f / 64.0f (0.015625f)
    float       inOffsetHDR;         // 默认 1.0f / 64.0f (0.015625f)
    float       hasInputGainMap;     // 1.0f: 存在原厂辅助 GainMap; 0.0f: 仅 SDR 底片

    float       deDeepFusionDering;  // 默认 0.58f (线性域消除 Deep Fusion 锐化白边)
    float       halationStrength;    // 继承当前配方物理红晕强度
    float       vignetteStrength;    // 继承当前配方 Pre-LUT cos^4 光学暗角强度
    float       grainSigma;          // 继承当前配方银盐颗粒强度

    float       filmMaxHeadroomLog2; // 输出胶片 GainMap 上限 log2(2.45) = 1.29278f (关闭 HDR 时传 0.0f)
    float       _pad0;               // 16 字节显式对齐填充
    simd_float2 grainPhaseOffset;    // 随机蓝噪声相位偏移
};
```

#### Step 2.2 新建 `ios/Renderer/Shaders/PassStillPhoto24MP.metal`

**[v1.1 补丁 5]** 已合入：**线性域反 Deep Fusion 柔化**、**保色相亮度比例反 S 曲线 + 暗部线性脚**、**原厂 Gain Map 暗部噪点门控**：

```metal
#include <metal_stdlib>
#include "CommonUniforms.h"
using namespace metal;

inline float3 srgbToLinear3(float3 c) {
    float3 lo = c * (1.0f / 12.92f);
    float3 hi = pow((max(c, 0.0f) + 0.055f) * (1.0f / 1.055f), 2.4f);
    return select(hi, lo, c <= 0.04045f);
}

inline float3 linearToSrgb3(float3 l) {
    float3 x  = clamp(l, 0.0f, 1.0f);
    float3 lo = x * 12.92f;
    float3 hi = 1.055f * pow(x, 1.0f / 2.4f) - 0.055f;
    return select(hi, lo, x <= 0.0031308f);
}

inline half3 encodeLinear2020ToAppleLog(float3 rLin) {
    constexpr float R0    = -0.05641088f;
    constexpr float Rt    =  0.01000000f;
    constexpr float c     =  47.28711236f;
    constexpr float beta  =  0.00964052f;
    constexpr float gamma =  0.08550479f;
    constexpr float delta =  0.69336945f;

    float3 r = clamp(rLin, R0, 12.0f);
    float3 toeVal = c * (r - R0) * (r - R0);
    float3 logVal = gamma * log2(max(r + beta, 1e-6f)) + delta;
    float3 outEnc = select(logVal, toeVal, r < Rt);
    outEnc = select(outEnc, float3(0.0f), r <= R0);
    return half3(clamp(outEnc, 0.0f, 1.0f));
}

inline half3 sampleLut33Tetrahedral(texture3d<half, access::read> lutTex, half3 rgbIn) {
    half3 p   = clamp(rgbIn, half3(0.0h), half3(1.0h)) * 32.0h;
    uint3 i0  = min(uint3(p), uint3(31u));
    uint3 i1  = i0 + 1u;
    half3 f   = p - half3(i0);

    half fMax = max3(f.x, f.y, f.z);
    half fMin = min3(f.x, f.y, f.z);
    half fMid = (f.x + f.y + f.z) - fMax - fMin;

    bool xy = (f.x >= f.y), yz = (f.y >= f.z), zx = (f.z >= f.x);
    uint3 v1 = i0, v2 = i0;
    if (xy && !zx)       { v1.x = i1.x; v2.xy = (yz ? uint2(i1.x, i1.y) : uint2(i1.x, i0.y)); v2.z = (yz ? i0.z : i1.z); }
    else if (!xy && yz)  { v1.y = i1.y; v2.yz = (zx ? uint2(i1.y, i1.z) : uint2(i1.y, i0.z)); v2.x = (zx ? i0.x : i1.x); }
    else                 { v1.z = i1.z; v2.zx = (xy ? uint2(i1.z, i1.x) : uint2(i1.z, i0.x)); v2.y = (xy ? i0.y : i1.y); }

    half3 c000 = lutTex.read(i0).rgb;
    half3 cV1  = lutTex.read(v1).rgb;
    half3 cV2  = lutTex.read(v2).rgb;
    half3 c111 = lutTex.read(i1).rgb;

    return (1.0h - fMax) * c000 + (fMax - fMid) * cV1 + (fMid - fMin) * cV2 + fMin * c111;
}

kernel void kernelStillPhoto24MPDualOut(
    texture2d<float, access::sample> texPhotoIn   [[texture(0)]],
    texture2d<float, access::sample> texGainIn    [[texture(1)]],
    texture2d<half,  access::sample> texPyr0B     [[texture(2)]],
    texture2d<half,  access::sample> texPyr0C     [[texture(3)]],
    texture3d<half,  access::read>   texLut33     [[texture(4)]],
    texture2d<half,  access::sample> texBlueNoise [[texture(5)]],
    texture2d<half,  access::write>  texSdrOut    [[texture(6)]],
    texture2d<half,  access::write>  texGainOut   [[texture(7)]],
    constant StillPhotoUniforms&     u            [[buffer(0)]],
    uint2                            gid          [[thread_position_in_grid]])
{
    uint2 clampedGid = min(gid, uint2(u.outWidth - 1u, u.outHeight - 1u));
    float2 gateUV    = (float2(clampedGid) + 0.5f) / float2(float(u.outWidth), float(u.outHeight));
    float2 srcUV     = u.cropOriginUV + gateUV * u.cropSpanUV;

    constexpr sampler linClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    constexpr sampler noiseWrap(coord::normalized, address::repeat, filter::linear);
    constexpr float3 kLumaP3 = float3(0.2290f, 0.6917f, 0.0793f);

    // 1. 线性域反 Deep Fusion 尺度自适应去白边 (按亮度比例缩放，杜绝 sRGB 域伪色)
    float2 d = float2(u.opticalScale / float(u.srcWidth), u.opticalScale / float(u.srcHeight));
    float3 cLinC = srgbToLinear3(texPhotoIn.sample(linClamp, srcUV).rgb);
    float3 cLinN = srgbToLinear3(texPhotoIn.sample(linClamp, srcUV + float2(0.0f, -d.y)).rgb);
    float3 cLinS = srgbToLinear3(texPhotoIn.sample(linClamp, srcUV + float2(0.0f,  d.y)).rgb);
    float3 cLinW = srgbToLinear3(texPhotoIn.sample(linClamp, srcUV + float2(-d.x, 0.0f)).rgb);
    float3 cLinE = srgbToLinear3(texPhotoIn.sample(linClamp, srcUV + float2( d.x, 0.0f)).rgb);

    float yC   = dot(cLinC, kLumaP3);
    float yAvg = 0.25f * dot(cLinN + cLinS + cLinW + cLinE, kLumaP3);
    float lap  = yC - yAvg;
    float overshoot = max(abs(lap) - 0.020f, 0.0f) * sign(lap);
    float2 centered = gateUV - 0.5f;
    float edgeMask  = smoothstep(0.18f, 0.88f, dot(centered, centered) * 2.0f);
    float lumaDelta = -u.deDeepFusionDering * overshoot - 0.18f * edgeMask * lap;
    float yDering   = max(yC + lumaDelta, 0.0f);
    float3 rgbDispP3 = clamp(cLinC * (yDering / max(yC, 1e-4f)), 0.0f, 1.0f);

    // 2. [v1.1 补丁 5] 保色相 0.18 不动点反 S 曲线 + 暗部线性脚保护
    float yDisp = dot(rgbDispP3, kLumaP3);
    float ySafe = max(yDisp, 0.002f);
    float yFlat = 0.18f * pow(ySafe * (1.0f / 0.18f), u.ispInvSExponent);
    float3 rgbFlatP3 = rgbDispP3 * (yFlat / ySafe);

    // 3. 解码原厂辅助 HDRGainMap + [v1.1 补丁 5] 暗部噪点门控
    float gainHdr = 1.0f;
    float peakDisp = max3(rgbDispP3.r, rgbDispP3.g, rgbDispP3.b);
    if (u.hasInputGainMap > 0.5f) {
        float gRaw = texGainIn.sample(linClamp, srcUV).r;
        if (u.inGainMapGamma < 0.0f) {
            float gLin = (gRaw <= 0.04045f) ? (gRaw / 12.92f) : pow((gRaw + 0.055f) / 1.055f, 2.4f);
            float hOrig = exp2(u.inGainMapMaxLog2);
            gainHdr = 1.0f + max(hOrig - 1.0f, 0.0f) * gLin;
        } else {
            float gNorm    = pow(max(gRaw, 0.0f), max(u.inGainMapGamma, 0.1f));
            float log2Gain = mix(u.inGainMapMinLog2, u.inGainMapMaxLog2, gNorm);
            gainHdr = ((peakDisp + u.inOffsetSDR) * exp2(log2Gain) - u.inOffsetHDR) / max(peakDisp, 1e-3f);
            gainHdr = clamp(gainHdr, 1.0f, 10.0f);
        }
        float darkGate = smoothstep(0.02f, 0.08f, peakDisp);
        gainHdr = mix(1.0f, gainHdr, darkGate);
    }
    float hiBlend = smoothstep(0.65f, 0.96f, peakDisp);
    float3 rgbSceneP3 = mix(rgbFlatP3, rgbDispP3, hiBlend) * gainHdr;
    float  ySceneLin  = dot(rgbSceneP3, kLumaP3);

    // 4. Pre-LUT 中心光学暗角 + 960p 等比例胶片红晕 (Halation)
    float2 aspectCentered = centered * float2(1.0f, float(u.outHeight) / float(u.outWidth));
    float r2 = dot(aspectCentered, aspectCentered) * 2.2f;
    float cosTheta = rsqrt(1.0f + r2 * 0.35f);
    float vigFactor = mix(1.0f, cosTheta * cosTheta * cosTheta * cosTheta, u.vignetteStrength);
    rgbSceneP3 *= vigFactor;

    if (u.halationStrength > 1e-4f) {
        half hMid  = texPyr0B.sample(linClamp, srcUV).b;
        half hWide = texPyr0C.sample(linClamp, srcUV).r;
        float hEnergy = float(0.45h * hMid + 0.55h * hWide);
        float wDamp   = exp2(-6.0f * min(ySceneLin, 2.0f));
        rgbSceneP3   += u.halationStrength * hEnergy * wDamp * float3(1.00f, 0.26f, 0.04f);
    }

    // 5. 精确 CIE D65 M_P3_to_BT2020 + Apple Log 编码 + 33^3 四面体双 LUT 查表
    float3 rgbScene2020 = float3(
        dot(rgbSceneP3, float3( 0.753833f, 0.198597f, 0.047570f)),
        dot(rgbSceneP3, float3( 0.045744f, 0.941777f, 0.012479f)),
        dot(rgbSceneP3, float3(-0.001210f, 0.017602f, 0.983609f))
    );
    half3 appleLogIn = encodeLinear2020ToAppleLog(rgbScene2020);
    half3 lutOut709Enc = sampleLut33Tetrahedral(texLut33, appleLogIn);

    // 6. 解码 BT.1886 (2.4) 至显示线性 Rec.709 -> M_709_to_P3 装入 Display P3 容器
    float3 rgbGraded709Lin = pow(max(float3(lutOut709Enc), float3(0.0f)), 2.4f);
    float3 rgbGradedP3Lin  = float3(
        dot(rgbGraded709Lin, float3(0.822462f, 0.177538f, 0.000000f)),
        dot(rgbGraded709Lin, float3(0.033194f, 0.966806f, 0.000000f)),
        dot(rgbGraded709Lin, float3(0.017083f, 0.072397f, 0.910520f))
    );
    rgbGradedP3Lin = clamp(rgbGradedP3Lin, 0.0f, 1.0f);
    float ySdrLin  = dot(rgbGradedP3Lin, kLumaP3);

    // 7. 3840 物理片门尺度锁定的有机银盐颗粒 + 8-bit TPDF 防断层微抖动
    float3 sdrP3Encoded = linearToSrgb3(rgbGradedP3Lin);
    float  aspectOut    = float(u.outWidth) / max(float(u.outHeight), 1.0f);
    float2 grainUV      = (gateUV * float2(3840.0f, 3840.0f / aspectOut)) * (1.0f / 64.0f) + u.grainPhaseOffset;
    float  n1 = float(texBlueNoise.sample(noiseWrap, grainUV).r);
    float  n2 = float(texBlueNoise.sample(noiseWrap, grainUV + float2(0.37f, 0.71f)).g);
    float  tpdf = (n1 + n2 - 1.0f);
    float  yEncSdr = dot(sdrP3Encoded, kLumaP3);
    float  grainBell = 4.0f * yEncSdr * (1.0f - yEncSdr);
    float  grainAmp  = (u.grainSigma > 1e-4f) ? (u.grainSigma * grainBell) : (0.5f / 255.0f);
    sdrP3Encoded = clamp(sdrP3Encoded + tpdf * grainAmp, 0.0f, 1.0f);

    if (gid.x < u.outWidth && gid.y < u.outHeight) {
        texSdrOut.write(half4(half3(sdrP3Encoded), 1.0h), gid);
    }

    // 8. 胶片软肩一致性 Gain Map 计算 + quad_shuffle_xor 2x2 均值半分辨率同核写出
    float normLog2Gain = 0.0f;
    if (u.filmMaxHeadroomLog2 > 0.01f && ySceneLin > 0.78f) {
        float hFilm    = exp2(u.filmMaxHeadroomLog2);
        float sdrGate  = smoothstep(0.72f, 0.95f, ySdrLin);
        float edrBoost = 1.0f + (hFilm - 1.0f) * tanh((ySceneLin - 0.78f) * (1.0f / 2.20f)) * sdrGate;
        constexpr float eps = 1.0f / 64.0f;
        float ratio    = (ySdrLin * edrBoost + eps) / (ySdrLin + eps);
        normLog2Gain   = clamp(log2(max(ratio, 1.0f)) / u.filmMaxHeadroomLog2, 0.0f, 1.0f);
    }

    float gQuadAvg = normLog2Gain;
    gQuadAvg += quad_shuffle_xor(gQuadAvg, 1);
    gQuadAvg += quad_shuffle_xor(gQuadAvg, 2);
    gQuadAvg *= 0.25f;

    uint2 halfGid = gid >> 1u;
    uint2 halfDim = uint2(max(u.outWidth >> 1u, 1u), max(u.outHeight >> 1u, 1u));
    if (((gid.x | gid.y) & 1u) == 0u && halfGid.x < halfDim.x && halfGid.y < halfDim.y) {
        texGainOut.write(half4(half(gQuadAvg), 0.0h, 0.0h, 1.0h), halfGid);
    }
}
```

#### Step 2.3 同步 `PHOTO` 模式实时取景器（`Pass1MainOptical.metal`）

当 `kFC_IsPhotoPreviewP3 == true` 时，使用与上述第 2 & 第 5 步完全一致的**保色相亮度比例反 S 曲线**（`ySafe = max(yDisp, 0.002f)` $\to$ `yFlat = 0.18f * pow(ySafe / 0.18f, 0.82f)` $\to$ `rgbDispP3 * (yFlat / ySafe)`）+ `M_P3_to_2020` + `encodeLinear2020ToAppleLog` 送入同一张 `texLut`。

---

### Phase 3：全尺寸 EXIF 摆正与 Apple HDR Gain Map HEIC 封装器

#### Step 3.1 新建 `ios/Media/IsoHdrHeicEncoder.swift`

**[v1.1 补丁 2 & 3]** 已合入：**强制传入 `kCGImageSourceThumbnailMaxPixelSize` 锁死 24MP 全尺寸解码**；**收口为经过验证的 `kCGImageAuxiliaryDataTypeHDRGainMap` + `{MakerApple}` 写入**，杜绝 iOS 18 `ISOGainMap` 容器损坏：

```swift
import CoreGraphics
import CoreImage
import CoreVideo
import ImageIO
import UniformTypeIdentifiers

struct DecodedInputPhotoPackage {
    let orientedPrimaryCGImage: CGImage
    let orientedGainMapCGImage: CGImage?
    let inGainMinLog2: Float
    let inGainMaxLog2: Float
    let inGamma: Float        // -1.0 表示旧式 Apple MakerNote sRGB 模式
    let sanitizedMetadata: [String: Any]
}

enum IsoHdrHeicEncoder {

    static func decodeCapturedPackage(from rawHeicData: Data) throws -> DecodedInputPhotoPackage {
        guard let source = CGImageSourceCreateWithData(rawHeicData as CFData, nil) else {
            throw NSError(domain: "Halation65.IsoHdr", code: -201, userInfo: nil)
        }

        var rawProps = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]) ?? [:]
        let pixelW = (rawProps[kCGImagePropertyPixelWidth as String] as? Int) ?? 5712
        let pixelH = (rawProps[kCGImagePropertyPixelHeight as String] as? Int) ?? 4284

        // [v1.1 补丁 2] 必传 kCGImageSourceThumbnailMaxPixelSize，锁死 24MP 全尺寸硬件解码与方向摆正
        let fullDecodeOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(pixelW, pixelH),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let primaryCG = CGImageSourceCreateThumbnailAtIndex(source, 0, fullDecodeOpts as CFDictionary) else {
            throw NSError(domain: "Halation65.IsoHdr", code: -202, userInfo: nil)
        }

        let rawOrientation = (rawProps[kCGImagePropertyOrientation as String] as? UInt32) ?? 1
        rawProps[kCGImagePropertyOrientation as String] = 1
        if var tiff = rawProps[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            rawProps[kCGImagePropertyTIFFDictionary as String] = tiff
        }

        var auxDict: [String: Any]?
        if #available(iOS 18.0, *) {
            auxDict = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeISOGainMap) as? [String: Any]
        }
        if auxDict == nil {
            auxDict = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeHDRGainMap) as? [String: Any]
        }

        var gainCG: CGImage?
        var gMin: Float = 0.0
        var gMax: Float = 0.0
        var gGamma: Float = 1.0

        if let aux = auxDict,
           let auxData = aux[kCGImageAuxiliaryDataInfoData as String] as? Data,
           let desc = aux[kCGImageAuxiliaryDataInfoDataDescription as String] as? [String: Any],
           let gw = desc[kCGImagePropertyWidth as String] as? Int,
           let gh = desc[kCGImagePropertyHeight as String] as? Int,
           let bpr = desc[kCGImagePropertyBytesPerRow as String] as? Int {

            let graySpace = CGColorSpaceCreateDeviceGray()
            if let provider = CGDataProvider(data: auxData as CFData),
               let rawGainCG = CGImage(
                   width: gw, height: gh,
                   bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: bpr,
                   space: graySpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
               ) {
                let orientedCI = CIImage(cgImage: rawGainCG).oriented(forExifOrientation: Int32(rawOrientation))
                let ciCtx = CIContext(options: [.workingColorSpace: NSNull()])
                gainCG = ciCtx.createCGImage(orientedCI, from: orientedCI.extent, format: .L8, colorSpace: graySpace)
            }

            if let metaRef = aux[kCGImageAuxiliaryDataInfoMetadata as String] {
                let meta = metaRef as! CGImageMetadata
                func readTagFloat(_ name: String) -> Float? {
                    guard let tag = CGImageMetadataCopyTagWithPath(meta, nil, "hdrgm:\(name)" as CFString),
                          let val = CGImageMetadataTagCopyValue(tag) else { return nil }
                    return Float("\(val)")
                }
                if let maxVal = readTagFloat("GainMapMax") ?? readTagFloat("HDRCapacityMax") {
                    gMin   = readTagFloat("GainMapMin") ?? 0.0
                    gMax   = maxVal
                    gGamma = readTagFloat("Gamma") ?? 1.0
                } else {
                    gGamma = -1.0
                }
            } else {
                gGamma = -1.0
            }

            if gGamma < 0.0 {
                let maker = rawProps[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any]
                let appleGain = (maker?["33"] as? Float) ?? 1.8
                let headroom = max(1.0, appleGain >= 1.0 ? appleGain : (1.0 + appleGain))
                gMax = log2f(headroom)
            }
        }

        return DecodedInputPhotoPackage(
            orientedPrimaryCGImage: primaryCG,
            orientedGainMapCGImage: gainCG,
            inGainMinLog2: gMin,
            inGainMaxLog2: gMax,
            inGamma: gGamma,
            sanitizedMetadata: rawProps
        )
    }

    static func encodeFilmHdrHeic(
        gradedBaseBuffer: CVPixelBuffer,
        filmGainMapBuffer: CVPixelBuffer?,
        filmMaxHeadroomLog2: Float,
        sourceMetadata: [String: Any],
        compressionQuality: Double = 0.92
    ) throws -> Data {
        guard let p3Space = CGColorSpace(name: CGColorSpace.displayP3) else {
            throw NSError(domain: "Halation65.IsoHdr", code: -203, userInfo: nil)
        }
        let ciCtx = CIContext(options: [.workingColorSpace: p3Space, .cacheIntermediates: false])

        let baseCI = CIImage(cvPixelBuffer: gradedBaseBuffer, options: [.colorSpace: p3Space])
        guard let baseCG = ciCtx.createCGImage(baseCI, from: baseCI.extent, format: .RGBA8, colorSpace: p3Space) else {
            throw NSError(domain: "Halation65.IsoHdr", code: -204, userInfo: nil)
        }

        var mergedProps = sourceMetadata
        mergedProps[kCGImageDestinationLossyCompressionQuality as String] = compressionQuality
        mergedProps[kCGImagePropertyPixelWidth as String]  = CVPixelBufferGetWidth(gradedBaseBuffer)
        mergedProps[kCGImagePropertyPixelHeight as String] = CVPixelBufferGetHeight(gradedBaseBuffer)

        var makerApple = (mergedProps[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any]) ?? [:]
        if filmGainMapBuffer != nil && filmMaxHeadroomLog2 > 0.01 {
            makerApple["33"] = powf(2.0, filmMaxHeadroomLog2)
            makerApple["48"] = Float(0.0)
            mergedProps[kCGImagePropertyMakerAppleDictionary as String] = makerApple
        } else {
            makerApple.removeValue(forKey: "33")
            makerApple.removeValue(forKey: "48")
            mergedProps[kCGImagePropertyMakerAppleDictionary as String] = makerApple
        }

        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData, UTType.heic.identifier as CFString, 1, nil) else {
            throw NSError(domain: "Halation65.IsoHdr", code: -205, userInfo: nil)
        }

        CGImageDestinationAddImage(dest, baseCG, mergedProps as CFDictionary)

        // [v1.1 补丁 3] 锁死 Apple HDRGainMap + hdrgm XMP 规范写入，100% 兼容 iOS 17/18 系统相册
        if let gainBuf = filmGainMapBuffer, filmMaxHeadroomLog2 > 0.01 {
            CVPixelBufferLockBaseAddress(gainBuf, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(gainBuf, .readOnly) }

            let gw  = CVPixelBufferGetWidth(gainBuf)
            let gh  = CVPixelBufferGetHeight(gainBuf)
            let bpr = CVPixelBufferGetBytesPerRow(gainBuf)
            if let baseAddr = CVPixelBufferGetBaseAddress(gainBuf) {
                let gainData = Data(bytes: baseAddr, count: bpr * gh)
                let auxMeta  = buildHdrgmMetadata(maxHeadroomLog2: filmMaxHeadroomLog2)
                let auxInfo: [CFString: Any] = [
                    kCGImageAuxiliaryDataInfoData: gainData as CFData,
                    kCGImageAuxiliaryDataInfoDataDescription: [
                        kCGImagePropertyWidth: gw,
                        kCGImagePropertyHeight: gh,
                        kCGImagePropertyPixelFormat: kCVPixelFormatType_OneComponent8,
                        kCGImagePropertyBytesPerRow: bpr,
                        kCGImagePropertyColorModel: kCGImagePropertyColorModelGray
                    ] as CFDictionary,
                    kCGImageAuxiliaryDataInfoMetadata: auxMeta
                ]
                CGImageDestinationAddAuxiliaryDataInfo(dest, kCGImageAuxiliaryDataTypeHDRGainMap, auxInfo as CFDictionary)
            }
        }

        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "Halation65.IsoHdr", code: -206, userInfo: nil)
        }
        return outData as Data
    }

    private static func buildHdrgmMetadata(maxHeadroomLog2: Float) -> CGImageMetadata {
        let meta = CGImageMetadataCreateMutable()
        let ns = "http://ns.adobe.com/hdr-gain-map/1.0/" as CFString
        CGImageMetadataRegisterNamespaceForPrefix(meta, ns, "hdrgm" as CFString, nil)

        func setTag(_ key: String, _ value: String) {
            if let tag = CGImageMetadataTagCreate(ns, "hdrgm" as CFString, key as CFString, .string, value as CFString) {
                CGImageMetadataSetTagWithPath(meta, nil, "hdrgm:\(key)" as CFString, tag)
            }
        }
        let maxStr = String(format: "%.5f", maxHeadroomLog2)
        setTag("Version", "1.0")
        setTag("GainMapMin", "0.00000")
        setTag("GainMapMax", maxStr)
        setTag("Gamma", "1.00000")
        setTag("OffsetSDR", "0.015625")
        setTag("OffsetHDR", "0.015625")
        setTag("HDRCapacityMin", "0.00000")
        setTag("HDRCapacityMax", maxStr)
        setTag("BaseRenditionIsHDR", "False")
        return meta
    }
}
```

---

## 五、 Phase 4：自动化单测与真机验收门禁（v1.1 修正版）

### 5.1 `StillPhotoHdrPipelineTests.swift` 必跑 5 项自动化断言

1. **`testMiddleGrayZeroShiftAcrossP3ToAppleLogBridge()`**：构造纯 `0.4618` sRGB（线性 `0.18`）输入图像与空 GainMap，经 `kernelStillPhoto24MPDualOut` + 无 LUT 中性 `BakedLut33` 渲染后，断言输出线性亮度与视频流恒等输出误差 $< 0.01\text{\ EV}$，且输出 GainMap 全图最大码值 `== 0`。
2. **`testHighlightRecoveryAndFilmGainMapRoundTrip()`**：构造主图 `0.98` + 输入 GainMap $+2.2\text{\ EV}$ 测试帧，断言 SDR 基图高光平滑不硬削，输出半分辨率 GainMap 峰值落在 `[210, 255]`，重新读回 `inGainMaxLog2` $\approx 1.2928$（误差 $< 10^{-3}$）。
3. **`testExifOrientationAndMetadataPreservation()`**：传入 `Orientation = 6`（竖拍）与 `Orientation = 3`（倒置）带 GainMap 样本，断言输出 HEIC 像素宽高已正确转正、主图与 GainMap 空间几何 100% 重合、且 24MP 分辨率未退化为缩略图。
4. **`testXpan24MPCropExactGeometry()`**：**[v1.1 补丁 4]** 输入 $5712 \times 4284$ 样本开启 `65:24 XPAN` 画幅，断言输出主图尺寸严格为 **$5712 \times 2108$**（4 的倍数），输出辅助 GainMap 尺寸严格为 **$2856 \times 1054$**（偶数）。
5. **`testRapidBurst20PhotosBoundedMemory()`**：使用 `DispatchSemaphore(2)` 连续异步提交 20 次 24MP 渲染与 HEIC 编码，断言全程 0 失败，活跃 `IOSurface` 显存水位回落至基线（无泄漏）。

### 5.2 真机装机实测 4 大终审门禁

1. **门禁 1（像素与相册 EDR 点亮门禁）**：拍摄室内挂灯与窗边逆光，系统相册上滑显示 **`24 MP · 24 mm f/1.78`**，点开大图高光柔和点亮，桌面与肤色稳如胶片相纸不泛白。
2. **门禁 2（取景器 vs 成片色彩同源门禁）**：挂载强风格双 LUT，对比取景器截屏与成片（关闭 EDR 对照），**中间调、肤色、暗部色调与颗粒粗细 100% 一致，且成片高光动态范围优于取景器**。
3. **门禁 3（室内运动抓拍防糊门禁）**：室内灯光下抓拍挥手人物，EXIF 快门由系统 ISP 自动拉升至 `1/100s ~ 1/250s` 清晰定格，暗部干净无彩噪。
4. **门禁 4（Live Photo 24MP 动静无缝配对门禁）**：开启实况照片拍摄，系统相册长按回放，24MP HDR 主图与 1080p 动态视频切换丝滑、色彩无闪烁。
