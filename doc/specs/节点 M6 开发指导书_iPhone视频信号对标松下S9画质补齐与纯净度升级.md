# Halation65 节点 M6 开发指导书：iPhone 视频对标松下 S9 画质补齐与纯净度升级

> **核心定位（纠偏声明）**：
> Halation65 视频管线的核心标尺是 **松下 LUMIX S9（全画幅 Real-Time LUT）**——即 iPhone 在挂载同一张松下 V-Log `.cube` 时，直出应尽可能逼近 S9 的**大底暗部纯净度、高光/高饱和色彩保真度与阶调连续性**。
>
> **严守红线**：
> 1. **零色彩破坏**：任何 M6 新增算子**严禁**修改 18% 中灰锚点、标准色域矩阵与中间调局部饱和度/反差；禁止引入 S9 机身不存在且会破坏 LUT 一致性的特效（如 DIR 化学微反差、无阈值全画面 Halation 漫反射）。
> 2. **直击 iPhone vs S9 最大物理差距**：把算力与工程优先级聚焦在 **暗部色度纯净度（降彩噪）**、**进 V-Gamut/V-Log LUT 前的色域对齐（统一替换现有简易 RGC，严禁双重压缩）**、**Tier-A (HLG) 与 Tier-S (Apple Log) 入口一致性与高光滚落**、以及 **10-bit 抗 HEVC 压缩断层保护**。
> 3. **性能底线**：4K60 实时录制单帧 GPU 增量 ≤ `1.2 ms`，白天/低 ISO 自动零开销旁路重负载模块。

---

## 0. M6 升级总览（对标 S9 物理差距清单）

| 优先级 | Topic | 解决的 iPhone vs S9 物理差距 | 核心改动位置 | 额外功耗 |
| :--- | :--- | :--- | :--- | :--- |
| **P0** | **Topic 1：暗部 4×4 色度块级 TNR** | 小底单帧高感（尤其 Apple Log 绕过系统降噪）暗部红绿彩噪明显，远逊 S9 全画幅双原生 ISO 纯净度 | 新增 `pass0DChromaTNR`（`Pass0PyramidAndHist.metal`）+ `Pass1MainOptical.metal` | `3% ~ 5%`（**白天/低 ISO 旁路 = 0**） |
| **P0** | **Topic 2：统一升级进 LUT 前 RGC 色域对齐** | 现有 `S9PanasonicBackend.h` 中的 `apply_lightweight_aces_rgc` 仅在转 V-Gamut 后做简易统一阈值压缩，极端 LED/霓虹仍可能出现轻微色偏与边界陡降 | 直接升级 `S9PanasonicBackend.h` 的 `apply_lightweight_aces_rgc`（**严禁外层叠加第二套压缩**） | `~ 0%` |
| **P1** | **Topic 3：Tier-A (HLG) / Tier-S (Apple Log) 入口与高光滚落对齐** | iPhone 切掉系统 HDR 后高光动态余量与 S9 V-Log 仍有差异，且 HLG `knee=1.20` 线性扩展与 Apple Log 之间存在高光滚落手感和锐度差异 | `S9SignalFrontend.h` + `Pass1MainOptical.metal` | `< 0.5%` |
| **P1** | **Topic 4：纯净态 TPDF 防断层与抗 HEVC 颗粒解耦** | S9 10-bit 4:2:2 暗部渐变平滑；iPhone HEVC 4:2:0 易压出暗部 Banding，且现行蓝噪被直接用作颗粒导致暗部偏脏、压缩后易被抹平 | `Pass1MainOptical.metal`（末端输出阶段） | `< 0.5%` |

> **关于 Halation 与其他胶片特效的边界约定**：
> - **DIR 化学微反差**：**不纳入 M6 视频管线**。S9 无此机制，且在进 LUT 前篡改局部亮度/饱和度会直接破坏双 LUT 的色彩确定性。
> - **Halation（红晕）**：仅作为**用户显式开启的可选风味特效（默认关闭）**保留现有高光触发路线，**禁止改为无阈值全局散射**，避免污染正常黑位、白平衡与 S9 标准色彩还原。

---

## 1. 管线数据流与锚点对齐

现有 S9 视频主链路锚点：
- `ios/Renderer/Shaders/CommonUniforms.h`：`struct FrameUniforms`（已用至 offset 108 `shadowLiftParam`，总 112B）
- `ios/Renderer/Shaders/S9SignalFrontend.h`：
  - `decode_tier_s_apple_log(float3)`
  - `decode_tier_a_hlg_to_aligned_linear_bt2020(float3)`
- `ios/Renderer/Shaders/S9PanasonicBackend.h`：
  - `apply_lightweight_aces_rgc(float3 rgb)`（**当前已存在于 `linear_bt2020_to_panasonic_vgamut` 内部**）
  - `linear_bt2020_to_panasonic_vgamut(float3 rgb2020)`
  - `render_s9_vlog_lut_from_scene_linear_bt2020(...)`
- `ios/Renderer/Shaders/Pass1MainOptical.metal`：
  - 第 293 行：`decodeChromaCentered(texCamUV.sample(linearClamp, uvC).rg)`
  - 第 360-381 行：S9 实时 V-Log LUT 主路径
  - 第 441-470 行：颗粒与 `codeDither` 量化抖动

升级后 **S9 主路径执行顺序**：

```text
Cam Y/UV (4K 10-bit x420)
  ├─> [P0 · Topic 1] 暗部 4×4 色度块级 TNR（仅高 ISO / 暗光开启；白天直接跳过，Luma 100% 不动）
  ├─> [P1 · Topic 3] 前端解码至 Scene-Linear BT.2020（HLG / Apple Log 高光滚落与去锐化平滑对齐）
  ├─> [现有] Trim Gain + 光学暗角 + (仅显式开启时的局部高光 Halation)
  ├─> [P0 · Topic 2] Linear BT.2020 -> Panasonic V-Gamut + 升级版 ACES RGC（单次精准色域压缩，零双重叠加）
  ├─> [现有] V-Log 编码 -> 33³ 原生 Lumix 双 LUT 采样
  └─> [P1 · Topic 4] 纯净态关闭脏颗粒 / 可选开启抗 HEVC 中亮部团簇颗粒 + 独立 10-bit/8-bit 蓝噪 TPDF 防断层
```

### `FrameUniforms` 新增字段建议（追加在 offset 112 之后，16B 对齐）

```c
// ios/Renderer/Shaders/CommonUniforms.h -> FrameUniforms
float    chromaTnrStrength;       // [0.0 ~ 0.75]，ISO < 400 时强制 0.0（旁路）
float    chromaTnrMotionThresh;   // 默认 0.035（块亮度变化运动截断阈值）
uint32_t chromaTnrReset;          // 1 = 首帧 / 切镜 / 曝光突变 > 1EV / 从旁路唤醒首帧，强制清零历史权重
float    s9HighlightShoulder;     // [0.0 ~ 1.0]，仅 Tier-A (HLG) 高光软肩对齐强度（Tier-S 强制旁路）
```
> 颗粒粗细 `grainClumpSize` 在采用预计算 `256²` 无缝 35mm 扫描/团簇贴图后无需传入动态采样尺度，由贴图频谱与分辨率自适应映射即可；Host 侧负责在 `60fps` 时将 `grainSigma` 乘以 `0.65f`（`1 / √(60/24)`）。

---

## 2. Topic 1（P0）：暗部 4×4 色度块级时域降噪（弥补小底暗光差距）

### 2.1 为什么这是补齐 S9 差距的 P0 第一优先，且不做 Gyro 对齐
1. **最大物理短板**：关闭系统 `automaticallyAdjustsVideoHDREnabled` 后，iPhone 视频退回小底单帧直出；特别是 `Tier-S (Apple Log)` 绕过了系统降噪，高 ISO 下暗部会暴露出大底 S9 没有的红绿彩噪块。
2. **为何禁止使用 `MotionTelemetryService` 做 Gyro Homography**：
   - iPhone 主摄/长焦自带物理 **OIS 光学防抖**，硬件实时位移不向 App 暴露，拿原始陀螺仪算单矩阵会与 OIS 反向打架；
   - 4K60 帧间隔仅 `16.67 ms`，2~3 ms 时间偏置加卷帘扫描延迟就会让边缘纹理错位成重影。
3. **最优工程解（4×4 色度块级 TNR + 强运动截断）**：
   - **只压色度（Cb/Cr），100% 保留亮度（Luma）细节与锐度**，彻底杜绝涂抹塑料感；
   - **只作用于暗部**（`Y < 0.35`），中亮部与高光零介入；
   - 一旦检测到局部亮度/色度突变，历史权重瞬间清零退回单帧，**物理级零鬼影**。

### 2.2 Metal 实现规范

**Step A：Ping-Pong 历史纹理**
- 分辨率：`480 × 270`（4K `3840×2160` 下对应每 `8×8` 原图像素 1 个统计块；或 `960×540` 对应每 `4×4` 原图像素 1 个统计块，建议优先 `480×270` 换取更稳的块均值与极低带宽）。
- 格式：`MTLPixelFormat.rgba16Float`（`.r = meanY`, `.g = filteredCb`, `.b = filteredCr`, `.a = lumaMAD`）。

**Step B：`pass0DChromaTNR` Kernel（`Pass0PyramidAndHist.metal`）**
```metal
kernel void pass0DChromaTNR(
    texture2d<float, access::sample> texCamY     [[texture(0)]],
    texture2d<float, access::sample> texCamUV    [[texture(1)]],
    texture2d<half,  access::read>   texHistPrev [[texture(2)]],
    texture2d<half,  access::write>  texHistCurr [[texture(3)]],
    constant FrameUniforms&          uniforms    [[buffer(0)]],
    uint2                            gid         [[thread_position_in_grid]])
{
    const uint2 histSize = uint2(texHistCurr.get_width(), texHistCurr.get_height());
    if (gid.x >= histSize.x || gid.y >= histSize.y) return;

    constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    const float2 uv = (float2(gid) + 0.5f) / float2(histSize);
    const float2 d  = 0.25f / float2(histSize);

    // 4-tap 块亮度统计（兼顾抗混叠与局部边缘检测）
    float y0 = decodeLumaFull(texCamY.sample(linearClamp, uv + float2(-d.x, -d.y)).r);
    float y1 = decodeLumaFull(texCamY.sample(linearClamp, uv + float2( d.x, -d.y)).r);
    float y2 = decodeLumaFull(texCamY.sample(linearClamp, uv + float2(-d.x,  d.y)).r);
    float y3 = decodeLumaFull(texCamY.sample(linearClamp, uv + float2( d.x,  d.y)).r);
    float meanY = (y0 + y1 + y2 + y3) * 0.25f;
    float madY  = (abs(y0 - meanY) + abs(y1 - meanY) + abs(y2 - meanY) + abs(y3 - meanY)) * 0.25f;

    float2 uvC = texCamUV.sample(linearClamp, uv).rg;
    half4 prev = texHistPrev.read(gid);

    // 1. 亮度门控：按编码底座精确避开阴影肤色（Apple Log 18% 中灰=0.488，HLG 18% 中灰=0.3783）
    const float darkLo = (kBaseplateMode == 2u) ? 0.14f : 0.12f;
    const float darkHi = (kBaseplateMode == 2u) ? 0.30f : 0.28f;
    float darkGate = 1.0f - smoothstep(darkLo, darkHi, meanY);

    // 2. 强运动 & 边缘方差截断 + 首帧/唤醒强制重置：零重影、零首帧闪屏
    float diffY  = abs(meanY - float(prev.r));
    float diffUV = length(uvC - float2(prev.gb));
    float mTh = max(uniforms.chromaTnrMotionThresh, 0.01f);
    float edgeGate   = 1.0f - smoothstep(0.025f, 0.075f, madY);
    float motionGate = (1.0f - smoothstep(mTh * 0.35f, mTh, diffY))
                     * (1.0f - smoothstep(mTh * 0.60f, mTh * 1.50f, diffUV));

    float alpha = (uniforms.chromaTnrReset != 0u)
        ? 0.0f
        : (clamp(uniforms.chromaTnrStrength, 0.0f, 0.78f) * darkGate * edgeGate * motionGate);
    float2 outUV = mix(uvC, float2(prev.gb), alpha);

    // 数值安全保护
    outUV = select(uvC, outUV, isfinite(outUV));
    texHistCurr.write(half4(half(meanY), half(outUV.x), half(outUV.y), half(madY)), gid);
}
```

**Step C：`Pass1MainOptical.metal` 接入点（第 293 行处，含零额外采样双边护栏防 8px 串色）**
```metal
half2 chroma = decodeChromaCentered(texCamUV.sample(linearClamp, uvC).rg);
if (uniforms.chromaTnrStrength > 0.0f) {
    half4 tnr = texChromaHistCurr.sample(linearClamp, uvC);
    const float darkLo = (kBaseplateMode == 2u) ? 0.14f : 0.12f;
    const float darkHi = (kBaseplateMode == 2u) ? 0.30f : 0.28f;
    float darkMask = 1.0f - smoothstep(darkLo, darkHi, float(yFull));
    float edgeMask = 1.0f - smoothstep(0.025f, 0.075f, float(tnr.a));

    // 零额外采样像素级双边护栏：拦截“等亮度异色边缘”（如暗红衣袖贴暗灰墙）8px 串色
    half2 chromaTnr = decodeChromaCentered(float2(tnr.gb));
    float lumaDiff   = abs(float(yFull) - float(tnr.r));
    float chromaDiff = length(float2(chroma - chromaTnr));
    float bilateral  = (1.0f - smoothstep(0.02f, 0.06f, lumaDiff))
                     * (1.0f - smoothstep(0.03f, 0.08f, chromaDiff));

    chroma = mix(chroma, chromaTnr,
                 half(darkMask * edgeMask * bilateral * uniforms.chromaTnrStrength * 0.85f));
}
```

**Host 侧调度逻辑（`Swift`）**：
- `ISO < 400`：不调度 `pass0DChromaTNR`、`chromaTnrStrength = 0.0f`（零耗电、零带宽）；同时记录“当前处于旁路态”；
- `ISO 400 ~ 1600`：线性插值 `0.0f -> 0.65f`；`ISO > 1600`：封顶 `0.75f`；
- **强制置位 `chromaTnrReset = 1u` 的条件**（满足任一即触发单帧复位，下一帧清回 `0u`）：
  1. 录制/预览启动首帧；
  2. 从 `ISO < 400` 旁路态切入 `ISO >= 400` 激活态的第 1 帧（防止读取陈旧 `texHistPrev` 闪屏）；
  3. 切镜头、分辨率变更或曝光突变 > `1.0 EV`。

---

## 3. Topic 2（P0）：升级 `S9PanasonicBackend.h` 中的 RGC 色域对齐（避免双重压缩）

### 3.1 现状问题精确定位
查看 `ios/Renderer/Shaders/S9PanasonicBackend.h`（第 24-48 行）：
```metal
inline float3 linear_bt2020_to_panasonic_vgamut(float3 rgb2020) {
    const float3 vgamut = float3(...);
    return apply_lightweight_aces_rgc(vgamut);
}
```
现有 `apply_lightweight_aces_rgc` 存在三个细粒度短板：
1. 固定统一阈值 `th = 0.85f, lim = 0.999f`：当强蓝色舞台灯 / 红色汽车尾灯转换到 V-Gamut 后出现较深负值（例如 `d = 1.35`）时，简单一次双曲 `excess / (excess + s)` 在 `lim = 0.999f` 下收敛过早且不具备标准 ACES RGC 的幂次曲线渐近控制，导致高纯度蓝色/品红易轻微偏青或发平；
2. 缺乏可精确对标 V-Gamut 边界的渐近上限 `limit` 参数化，导致极端高纯度源无法平滑压缩进 `[0, 1]` 立方体边界；
3. **关键**：C++ 侧 `core/color/s9_panasonic_backend.cpp` 与 Metal 侧 `S9PanasonicBackend.h` 必须保持算法完全同源一致！**绝不能在 `Pass1MainOptical.metal` 外层再套第二套 Gamut Compression**。

### 3.2 升级方案：标准 ACES 1.3 RGC 幂次算子（原地替换 `apply_lightweight_aces_rgc`）
保持对 `d <= th` 常规色域（全部肤色、灰阶、自然色卡）**误差严格为 `0.0`（Bit-exact 不变）**，仅优化越界高饱和区的压缩平滑度与边界渐近特性：

```metal
// 原地升级 S9PanasonicBackend.h -> apply_lightweight_aces_rgc
// 以及同步更新 core/color/s9_panasonic_backend.cpp 中的 ApplyLightweightAcesRgc
inline float rgc_compress_channel(float dist, float th, float lim, float power) {
    if (dist <= th) return dist;
    const float range = max(lim - th, 1e-4f);
    // 计算缩放因子 s，确保 dist == lim 时精确映射至 1.0（色域边界）
    const float tNorm = clamp((1.0f - th) / range, 1e-4f, 0.9999f);
    const float s = range / pow(pow(tNorm, -power) - 1.0f, 1.0f / power);
    const float nd = (dist - th) / max(s, 1e-4f);
    return th + s * nd / pow(1.0f + pow(nd, power), 1.0f / power);
}

inline float3 apply_lightweight_aces_rgc(float3 rgb) {
    const float achromatic = max(max(rgb.r, rgb.g), rgb.b);
    if (achromatic <= 1e-6f) {
        return max(rgb, 0.0f);
    }

    // 严格保护常规颜色：d <= 0.803 恒等返回，不改变任何正常色相与饱和度
    // limit > 1.0 允许把深负越界高饱和 LED/霓虹平滑压回 [0, 1] 边界而不早衰
    constexpr float3 kThreshold = float3(0.815f, 0.803f, 0.880f);
    constexpr float3 kLimit     = float3(1.147f, 1.264f, 1.312f);
    constexpr float  kPower     = 1.20f;

    const float invA = 1.0f / achromatic;
    const float3 d = (achromatic - rgb) * invA;

    const float3 dCompressed = float3(
        rgc_compress_channel(d.r, kThreshold.r, kLimit.r, kPower),
        rgc_compress_channel(d.g, kThreshold.g, kLimit.g, kPower),
        rgc_compress_channel(d.b, kThreshold.b, kLimit.b, kPower));

    const float3 compressedRGB = achromatic * (1.0f - dCompressed);
    return max(compressedRGB, 0.0f);
}
```

> **性能与同步要求（含 V-Gamut 极端边界核验）**：
> - `tNorm` / `s` 在 `kThreshold`、`kLimit`、`kPower` 为编译期常量时，可由编译器直接常量折叠为 3 个 `float` 常数，运行时几乎零代价（无额外功耗）；
> - 修改时必须**同步修改 `core/color/s9_panasonic_backend.cpp` 的 `ApplyLightweightAcesRgc`** 并跑通 `tests/native_color_unit/test_s9_panasonic_backend.cpp`，确保 CPU/GPU 数学同源；
> - **V-Gamut 边界单测必补用例**：由于 `(0.815, 0.803, 0.880)` / `(1.147, 1.264, 1.312)` 源于 ACES 1.3 AP1 预设而本项目后端矩阵输出为 Panasonic V-Gamut，必须在 `test_s9_panasonic_backend.cpp` 中追加 **极端蓝紫 / 深红 LED（`BT.2020 -> V-Gamut` 后存在负通道且 `d > 1.3`）** 测试用例，验证 `kLimit.r = 1.147` 是否过早撞到 `max(..., 0.0f)` 硬截断；若出现早期硬截断，可针对 V-Gamut 适度放宽 `kLimit.r`（如 `1.25f ~ 1.35f`）并重跑门禁确认平滑收敛。

---

## 4. Topic 3（P1）：Tier-A (HLG) 与 Tier-S (Apple Log) 入口一致性与高光滚落对齐

### 4.1 现状问题精确定位
查看 `ios/Renderer/Shaders/S9SignalFrontend.h`（第 63-86 行）：
```metal
inline float3 decode_tier_a_hlg_to_aligned_linear_bt2020(float3 hlgRGB) {
    ...
    const float knee = 1.20f;
    if (Y_lin > knee) {
        const float excess = Y_lin - knee;
        const float Y_expanded = knee + excess * (1.0f + 0.35f * excess);
        sceneLinear *= (Y_expanded / Y_lin);
    }
    const float Y_final = dot(sceneLinear, float3(0.2627f, 0.6780f, 0.0593f));
    return max(mix(float3(Y_final), sceneLinear, 0.92f), 0.0f);
}
```
这里存在两个影响“iPhone 稳稳对齐 S9”的细节：
1. **Tier-A (HLG) 线性高光扩展斜率与 `V-Log` 软肩衔接**：`Y_expanded = knee + excess * (1.0f + 0.35f * excess)` 是二次多项式硬扩展，当高光从 `1.2` 跃升至 `3.0+` 时，进入 `V-Log` 对数曲率前斜率较陡，容易在部分强对比 LUT 下出现高光边缘过渡偏硬；同时 `0.92f` 固定全亮度降饱和会把暗部/中间调色度也一并略降 8%。
2. **Tier-A HLG 的 ISP 锐化抑制（`Desharp`）**：`Pass1MainOptical.metal`（第 273-288 行）在 HLG 下做了 4-tap 旋转网格 `Desharp`，但对暗部高感噪点和极高反差边缘没有区分门控，容易把高 ISO 暗部颗粒当作高频纹理误减或破坏边缘自然度。

### 4.2 对齐改进方案（严禁误伤 Tier-S Apple Log，仅限 Tier-A HLG 对齐）
> **红线约束**：松下 S9 的 V-Log 是纯 1D 对数曲线，机内编码阶段**不做高光去饱和**（高光滚落与去饱和全部烘焙在 `.cube` LUT 内）。若给 `Tier-S (Apple Log)` 叠加前端高光去饱和，拍晚霞/夕阳/霓虹灯会遭遇“前端 + LUT”双重去饱和而比真机 S9 发白。因此 **`align_highlight_rolloff_bt2020` 仅限 `TIER_A_HLG_10BIT` 启用，`TIER_S_APPLE_LOG_10BIT` 高光区保持 100% 原始线性透传**（仅由 Topic 2 的 RGC 保护越界纯度）。

1. **Tier-A (HLG) 专属平滑高光软肩**：
   - 将 `decode_tier_a_hlg_to_aligned_linear_bt2020` 中原本粗糙的全域固定 `0.92f` 降饱和与 `knee = 1.20f` 二次硬折点，替换为 **亮度门控高亮柔和渐进滚落**（中间调与肤色 `Y <= 1.0` 恢复 `1.0` 全色度，仅在超越漫反射白的高光区平滑向无彩轴收敛）；
   - `Tier-S (Apple Log)` 完全跳过此函数，直接透传进 `render_s9_vlog_lut_from_scene_linear_bt2020`。
2. **HLG `Desharp` 增加局部方差保护（Edge & Noise Guard）**：
   - 仅抑制典型的 ISP 过锐化中高频振铃（`|hp|` 处于 `0.01 ~ 0.08` 区间），对极微弱暗部噪底（`< 0.008`）放行，防止无意义计算与暗部平滑斑驳。

```metal
// S9SignalFrontend.h 仅限 Tier-A (HLG) 路径使用（Tier-S Apple Log 禁止调用）
// 注：需同步更新 core/color/s9_signal_align.cpp 中 Tier-A 解码保持双端一致
inline float3 align_hlg_highlight_rolloff_bt2020(float3 sceneLinear, float shoulderStrength) {
    if (shoulderStrength <= 0.0f) return sceneLinear;
    const float Y = max(dot(sceneLinear, float3(0.2627f, 0.6780f, 0.0593f)), 1e-5f);
    // 仅在超越漫反射白 (1.0) 的 HLG 高光区施加平滑 Path-to-White（替代原全域 0.92f 硬降饱和）
    // 中间调与肤色 (Y <= 1.0) 100% 恒等不变
    float hiGate = smoothstep(1.0f, 4.5f, Y) * clamp(shoulderStrength, 0.0f, 1.0f);
    return max(mix(sceneLinear, float3(Y), hiGate * 0.28f), 0.0f);
}
```
> **关键约束**：所有 `S9SignalFrontend.h` 改动必须与 `core/color/s9_signal_align.cpp` 及 `tests/native_color_unit/test_s9_signal_align.cpp` 同步核验，确保 18% 中灰及常规色卡 `ΔE = 0`，且 `Tier-S` 晚霞/高光色彩不发白。

---

## 5. Topic 4（P1）：纯净态 TPDF 防断层与抗 HEVC 颗粒解耦

### 5.1 现状问题精确定位
查看 `Pass1MainOptical.metal` 第 441-470 行：
- 当前 `grainSigma > 0` 时直接用 64×64 高频蓝噪做颗粒，且暗部留有 `0.45h` 底噪（`0.45h + 0.55h * lumaGate`）：
  1. 在追求 **S9 纯净画质** 时（或暗光高感），暗部掺杂 45% 的噪声会加剧画面脏感；
  2. 高频单像素蓝噪在 HEVC 4:2:0 编码后基本被抹掉，只白白消耗编码器码率（甚至抢占真正纹理的码率预算！）。
- 而真正对标 S9 10-bit 4:2:2 平滑渐变**最有用的，是纯量化级的 TPDF Dither**，它应该**永远独立于胶片颗粒开关**，只压制量化断层（Banding），肉眼不可见颗粒感、编码器也不会被高频噪点拖累码率。

### 5.2 两层解耦实现
1. **默认纯净 S9 态（`grainSigma == 0.0f`）**：
   - 不施加任何可见美学颗粒；
   - 在 `writeRecordingValues` / `writeRecordingPixel` 最终 10-bit（`1/1023`）与 8-bit（`1/255`）量化前，统一施加 **±0.5 LSB 蓝噪 TPDF Dithering**，彻底消除大面积纯色天空、暗部墙面的阶梯断层（Banding）。
2. **可选胶片颗粒态（`grainSigma > 0.0f`，用户显式开启颗粒档位时）**：
   - **颗粒源**：直接采用预计算的 **`256²` 无缝 35mm 团簇灰度贴图**（`texFilmGrain`，仅 1 次硬件双线性纹理采样 + 每帧随机平移/旋转 UV，彻底避免每像素多次 `pow()` 与程序化哈希 ALU 开销）；
   - **纯多项式亮度包络**：`float env = 4.0f * t * (1.0f - t);`（0 次 `pow()`，死黑 `t -> 0` 与极亮 `t -> 1` 严格归零，保护 Topic 1 暗部纯净度并避免高光污浊）；
   - **帧率振幅缩放**：Host 侧在 `60fps` 时将传入 `grainSigma` 乘以 `0.65f`（`1 / √(60/24)`），保持 `60fps` 与 `24fps` 主观颗粒强度一致。

```metal
// Pass1MainOptical.metal 末端解耦示例（零 pow、零实时哈希 ALU）
float grainDelta = 0.0f;
if (uniforms.grainSigma > 0.0f) {
    float yClean = saturate(dot(float3(rgbClean), float3(0.2126f, 0.7152f, 0.0722f)));
    float env = 4.0f * yClean * (1.0f - yClean); // 纯多项式包络，死黑与极亮严格为 0
    // 预计算 256x256 无缝 35mm 团簇颗粒纹理：1 次纹理采样，按帧号偏移避免固定图案
    float2 grainUV = uvGate * (float2(outSize) * (1.0f / 256.0f)) + uniforms.grainPhaseOffset;
    float g = float(texFilmGrain.sample(grainRepeatLinear, grainUV).r) - 0.5f;
    grainDelta = g * uniforms.grainSigma * env;
}
half3 rgbMaster = saturate(rgbClean + half(grainDelta));

// 独立量化层 TPDF Dither（10-bit 与 8-bit 均执行，专治暗部渐变断层，肉眼无噪点感）
half bn1 = texBlueNoise.sample(noiseRepeat, noiseUV).r - 0.5h;
half bn2 = texBlueNoise.sample(noiseRepeat, noiseUV + float2(0.37f, 0.73f)).r - 0.5h;
float codeDither = 0.5f * float(bn1 + bn2);
```
> **重要细节**：当前 `Pass1MainOptical.metal` 第 468 行仅在 `recordingOutput8Bit()` 时计算 `codeDither`，而 10-bit `x420` 写入路径可结合 `writeRecordingValues` 的 `float16 -> 10-bit` 舍入位置做 `±0.5 / 1023.0` 级别 TPDF 抖动，压制低码率 HEVC 10-bit 暗部块状断层（可实测对比编码后码率变化，确保不明显拉高编码码率）。

---

## 6. 回归验证与 S9 基准对标门禁

### 6.1 色彩一致性不可退化门禁（最高优先级）
1. **CPU/GPU 同源回归**：同步修改 `core/color/s9_panasonic_backend.cpp` 与 `ios/Renderer/Shaders/S9PanasonicBackend.h` 后，运行现有原生单元测试（`tests/native_color_unit/test_s9_panasonic_backend.cpp` 等），确保 18% 中灰、24 色卡常规色域像素误差 **0.000**（仅高饱和越界区改善）。
2. **S9 真机同场景 A/B 对拍**：
   - **白天标准风光 / 人像肤色**：开启 M6 全套后，与改动前版本及 S9 实拍对比——肤色、灰阶、黑位、白平衡必须 **完全一致**，无任何整体泛暖、泛灰或局部反差过冲。
   - **夜间暗光高 ISO（ISO 800 ~ 3200，Apple Log & HLG）**：对比暗部阴影区域——红绿彩噪大幅收敛，文字/建筑砖缝等亮度细节**零涂抹**，快速摇镜/挥手**零重影**。
   - **极端高纯度光源（霓虹灯牌 / 汽车尾灯 / 舞台 LED）**：无硬边界切变、无荧光紫爆色。
   - **HEVC 暗部渐变（大面积灰墙/夜空）**：无明显色块阶梯断层（Banding）。

### 6.2 性能与热控底线
- 白天（`ISO < 400`）：Topic 1 自动旁路，整机功耗增量 **< 1%**；
- 夜间（`ISO >= 400`）：4K60 连续录制 10 分钟，单帧 GPU 渲染时间增量 ≤ `1.2 ms`，**零掉帧**，不提前触发 `serious` 热控降频。
