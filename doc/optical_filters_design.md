# Halation65 Optical Filters 正式设计文档

版本：融合正式稿 · Phase 1 落盘  
适用范围：视频实时预览 / 录制、24MP 独立拍照、S9 连拍成片三条光学管线

本文给出四种光学滤镜的产品规格、共享光学模型、64 字节统一 ABI、GND 仿射平面、三管线一致性、4 Tab 光学 UI、快门快照、4K60 性能预算与验收标准。Phase 1 只完成文档、金字塔宽层升级、S9 `mediumY` 通道修复和 `OpticalFilterUniforms` 绑定；统一算法切换属于 Phase 2，UI 属于 Phase 3。

---

## 1. 产品目标与四种滤镜

光学滤镜工作在 LUT 之前的场景线性域，模拟镜头前物理滤镜，而不是后期调色。四种滤镜互斥启用，强度连续可调；关闭时三条管线输出与当前成片一致。

| 滤镜 | `diffusionType` | 光学意图 | 主散射来源 | 着色倾向 |
| --- | --- | --- | --- | --- |
| 关闭 | 0 | 旁路 | 无 | 无 |
| Black Mist | 1 | 压高光、抬黑、暖色光晕 | 宽频高光 `H_wide` + 中频 `H_mid` | 轻微暖色 `warmTint` |
| White Mist | 2 | 中性雾化、降低局部对比 | 宽频亮度 `M_wide` 与高光能量 | 中性白 |
| Pearlescent | 3 | 珍珠柔光、保留肤色与材质色 | 中频亮度 + 宽频亮度 | 高 `chromaPreserve` |
| GND | 独立通道 | 天空减光、地面保持 | 仿射平面 `gndPlane` | 中性灰衰减 |

### 1.1 档位映射

柔光三类共用感知强度 `diffusionStrength ∈ [0, 1]`，产品档位按下表映射。GND 使用离散 `gndStops ∈ {0, 1, 2, 3}` EV。

| 产品档位 | Black Mist `diffusionStrength` | White Mist | Pearlescent | GND |
| --- | --- | --- | --- | --- |
| Off | 0 | 0 | 0 | 0 EV |
| 1/8 | 0.22 | 0.20 | 0.18 | 1 EV |
| 1/4 | 0.45 | 0.42 | 0.38 | 2 EV |
| 1/2 | 0.72 | 0.68 | 0.62 | 3 EV |
| 1 | 1.00 | 1.00 | 1.00 | — |

连续滑杆在相邻档位之间线性插值。`diffusionType == 0` 或 `diffusionStrength == 0` 时柔光旁路；`gndStops == 0` 时 GND 旁路。二者可同时开启：先 GND，再柔光。

### 1.2 默认光学系数

| 字段 | Black Mist | White Mist | Pearlescent |
| --- | --- | --- | --- |
| `highlightGain` | 0.85 | 0.70 | 0.55 |
| `midWeight` | 0.40 | 0.45 | 0.50 |
| `wideWeight` | 0.60 | 0.55 | 0.50 |
| `midtoneScatter` | 0.18 | 0.32 | 0.28 |
| `textureSoften` | 0.22 | 0.30 | 0.35 |
| `shadowProtect` | 0.70 | 0.55 | 0.60 |
| `edgeProtect` | 0.45 | 0.35 | 0.40 |
| `chromaPreserve` | 0.55 | 0.70 | 0.88 |
| `warmTint` | 0.18 | 0.00 | 0.06 |
| `highlightDampK` | 6.0 | 5.0 | 4.5 |

Host 按滤镜类型填入上表，再乘以 `diffusionStrength`。Phase 1 绑定默认全零结构体，现有 mist 兼容路径保持不变。

---

## 2. 共享光学模型与四项融合优化

三条管线共用同一套场景线性光学顺序：

1. 解码到场景线性 RGB  
2. 暗角  
3. **先 GND 再柔光**  
4. 既有 Halation（胶片红晕）  
5. LUT / 显示编码  

### 2.1 宽频金字塔：`texPyr0C` 升为 RG16F，补 `M_wide`

现有宽层只存高光能量 `H`。柔光还需要宽半径局部亮度 `M_wide`，否则 White Mist / Pearlescent 只能用高光通道冒充雾化，暗部会被错误抬亮。

升级约定：

- 视频：`MicroPyramidResources.texPyr0C` 160×90，`.r16Float` → `.rg16Float`
- 24MP 照片：`StillPhotoMetalPipeline.pyrC` 240×180，`.r16Float` → `.rg16Float`
- S9：`eighthSeed` / `eighthTemp` / `halationWide` 升为 `.rg16Float`
- **0 新增 Pass、0 新增纹理**

通道语义：

| 纹理 | `.r` | `.g` |
| --- | --- | --- |
| 视频 / 24MP `texPyr0C` | 宽半径高光 `H_wide`（兼容现有 Halation） | 宽半径局部亮度 `M_wide` |
| S9 `halationWide` | 宽半径高光（兼容现有测试） | 宽半径线性平均亮度 `wideMuY` |
| S9 `mediumAndHalation` | 中频亮度 `mediumY` | 中频高光 `hMid` |

`pass0CHalationBlur` 与 `kernelStillPhotoPyr0C` 在同一 9-tap 高斯循环内一次采样 `texPyr0B.rb`：`.b` 累加宽半径高光，`.r` 累加宽半径局部亮度，写出 `half4(outH, outWideMuY, 0, 0)`。S9 的 `s9Pass25DownsampleHalf` 同时下采样中频亮度与高光，可分离模糊按 `float4` 自然保留双通道。

### 2.2 局部色度跟随着色

柔光散射不得把画面洗成无彩色灰雾。设局部场景色为 `C`，亮度为 `Y`，散射能量为 `S`：

```
C_tint = mix(vec3(Y), C, chromaPreserve)
C_out  = C + S * mix(vec3(1), C_tint / max(Y, eps), chromaPreserve)
```

Black Mist 再叠加轻微暖色：`C_out.r *= 1 + warmTint * S`，`C_out.b *= 1 - 0.5 * warmTint * S`。Pearlescent 取高 `chromaPreserve`，肤色与织物色相保持稳定。

### 2.3 先 GND 再柔光，防止天际线穿帮

若先柔光再 GND，天空高光会被雾化扩散到地平线以下，随后 GND 只压暗天空，地面留下一条亮边。正确顺序：

1. 用仿射平面得到该像素的 GND 衰减  
2. 在线性域乘到 RGB  
3. 再计算柔光散射  

这样天际线两侧的散射源已经按 GND 衰减，雾化不会把天空亮度“漏”到地面。

### 2.4 C2 五次 smootherstep，抑制马赫带

GND 过渡带若使用线性或三次 `smoothstep`，一阶或二阶导数不连续，天空渐变会出现可见马赫带。过渡权重使用五次 smootherstep：

```
smootherstep(e0, e1, x):
    t = saturate((x - e0) / (e1 - e0))
    return t * t * t * (t * (t * 6 - 15) + 10)
```

该函数在端点处一阶、二阶导数均为 0，属于 C2 连续，适合大面积天空渐变。

GND 衰减：

```
plane = gndAx * uv.x + gndAy * uv.y + gndB
w     = smootherstep(-soft, +soft, plane)
atten = exp2(-gndStops * w)
rgb  *= atten
```

`soft` 由过渡带宽度决定，默认覆盖约 8% 画面高度。`gndStops == 0` 时 `atten = 1`。

---

## 3. 64B `OpticalFilterUniforms` ABI

三条主 kernel 统一从 `[[buffer(1)]]` 读取同一结构体。`FrameUniforms` 保持 128B，`StillPhotoUniforms` 保持 96B，字段偏移不变。

```c
typedef struct H65_ALIGN16 OpticalFilterUniforms {
    uint32_t diffusionType;      // offset 0:  0=off, 1=blackMist, 2=whiteMist, 3=pearlescent
    float    diffusionStrength;  // offset 4:  perceptual strength [0, 1]
    float    highlightGain;      // offset 8
    float    midWeight;          // offset 12
    float    wideWeight;         // offset 16
    float    midtoneScatter;     // offset 20
    float    textureSoften;      // offset 24
    float    shadowProtect;      // offset 28
    float    edgeProtect;        // offset 32
    float    chromaPreserve;     // offset 36
    float    warmTint;           // offset 40
    float    highlightDampK;     // offset 44
    float    gndAx;              // offset 48: affine plane dot(uv, (gndAx,gndAy)) + gndB
    float    gndAy;              // offset 52
    float    gndB;               // offset 56
    float    gndStops;           // offset 60: 0, 1, 2, 3 EV
} OpticalFilterUniforms; // sizeof == 64, alignof == 16
```

默认构造全零，等价于滤镜关闭。Swift 侧 `MemoryLayout.size == 64` 且 `alignment == 16`。

### 3.1 GND 仿射平面预计算

取景器给出地平线：过点 `p0`、方向角 `theta`、过渡带朝向天空一侧。Host 在 CPU 预计算：

```
n  = normalize(float2(-sin(theta), cos(theta)))  // 指向天空
gndAx = n.x / soft
gndAy = n.y / soft
gndB  = -dot(n, p0) / soft
```

Shader 只做 `dot(uv, (gndAx, gndAy)) + gndB`，避免每像素三角函数。旋转、裁切、XPAN 时由 Host 把 UV 变到当前输出门坐标后再写入平面系数。

---

## 4. 三管线一致性与 S9 `mediumY` 修复

| 管线 | 主 kernel | 宽层纹理 | buffer(0) | buffer(1) |
| --- | --- | --- | --- | --- |
| 视频实时 | `pass1MainOptical` | `texPyr0C` 160×90 RG16F | `FrameUniforms` | `OpticalFilterUniforms` |
| 24MP 照片 | `kernelStillPhoto24MPDualOut` | `pyrC` 240×180 RG16F | `StillPhotoUniforms` | `OpticalFilterUniforms` |
| S9 连拍 | `s9MergedPass3ColorFinish` | `halationWide` RG16F | `S9MergedPass3Params` | `OpticalFilterUniforms` |

Swift 编码入口 `OpticalPipeline.encode`、`StillPhotoMetalPipeline.render`、`S9BurstMergePass3Pipeline.encode` 增加默认参数 `opticalFilters: OpticalFilterUniforms = OpticalFilterUniforms()`，并执行：

```
encoder.setBytes(&filters, length: MemoryLayout<OpticalFilterUniforms>.stride, index: 1)
```

现有测试调用点无需改签名。

### 4.1 S9 `mediumY` 通道修复

`mediumAndHalationTex` 为 RG16F：`.r = mediumY`，`.g = hMid`。预览路径 `S9MicroContrastPass3Preview` 已正确读取 `.r`。成片路径 `S9BurstMergePass3` 曾误写：

```
const float hMid = halationMid.g;
const float mediumY = hMid;   // 错误：把高光当成中频亮度
```

修复后：

```
const float hMid = float(halationMid.g);
const float mediumY = float(halationMid.r);
```

微对比与双光源暗部白平衡重新使用真实中频亮度，与预览路径对齐。

### 4.2 Phase 1 兼容策略

Phase 1 绑定默认关闭的 `OpticalFilterUniforms`，三条管线继续走现有 mist 兼容逻辑：

- 视频：`histRingSlotIndex` 高 8 位打包 mist  
- 24MP：`StillPhotoUniforms._pad0` 承载 `mistStrength`  
- S9：`S9MergedPass3Params.mistStrength`  

Phase 2 再切换到统一 `OpticalFilters` 算法并清理上述 hack。

---

## 5. 4 Tab 光学 UI 与 GND 取景器编辑态

UI 属于 Phase 3，此处只锁定交互契约。

光学面板四个 Tab：

1. **Black Mist** — 档位 Off / 1/8 / 1/4 / 1/2 / 1，连续强度滑杆  
2. **White Mist** — 同上  
3. **Pearlescent** — 同上  
4. **GND** — 0 / 1 / 2 / 3 EV，外加取景器编辑  

同一时刻只允许一种柔光类型；GND 可与当前柔光叠加。切换 Tab 不自动清零另一类参数，但未选中的柔光 `diffusionType` 不写入 GPU。

GND 取景器编辑态：

- 进入后取景器显示地平线手柄与过渡带  
- 单指拖动平移地平线，双指旋转角度  
- 过渡带宽度用边缘手柄调节  
- 实时预览使用当前 `gndStops`  
- 确认后退出编辑态，取消则恢复进入前平面  

编辑态期间 AE/AWB 锁定策略与现有点测光编辑一致，避免拖动手柄时曝光跳动。

---

## 6. 快门快照

按下快门时冻结一份光学快照，保证预览、成片、Live Photo 使用同一组滤镜参数：

```
OpticalFilterSnapshot {
    OpticalFilterUniforms uniforms
    diffusionGear          // 产品档位，便于回看
    gndHorizonP0, gndTheta, gndSoft
    captureTimestamp
}
```

规则：

- 快门瞬间拷贝，后续 UI 改动不影响正在处理的这一张  
- 视频录制开始时冻结，录制中改滤镜只影响预览，不写入当前片段；若产品允许录中调节，则按帧写入 sidecar  
- 24MP 与 S9 连拍在 `StillPhotoMetalPipeline.render` / `S9BurstMergePass3Pipeline.encode` 入口读取快照  
- 快照随成片元数据保存，相册回看可还原当时档位  

---

## 7. 4K60 性能预算

目标：4K60 预览 + 录制，光学滤镜开启后 Pass 1 增量可控。

| 项目 | 预算 | 说明 |
| --- | --- | --- |
| Pass 0C 额外带宽 | ≈ 0 | 同一次 9-tap，多累加一个 half 通道 |
| `texPyr0C` 容量 | 160×90×4 B = 57.6 KiB | 原 28.8 KiB，增量 28.8 KiB |
| 24MP `pyrC` | 240×180×4 B = 172.8 KiB | 原 86.4 KiB |
| Pass 1 额外 ALU | < 0.08 ms @ 4K | GND 平面 + smootherstep + 色度跟随 |
| 额外采样 | 0 | `M_wide` 已在宽层，无需新金字塔 |
| 4K60 帧预算 | 16.67 ms | 光学滤镜开启后整帧仍须留出编码与显示余量 |

热控：`.serious` 时允许把柔光降为仅宽频一层，GND 保持开启。禁止为滤镜新增全分辨率中间纹理。

---

## 8. 验收标准

### 8.1 Phase 1

- `doc/optical_filters_design.md` 落盘且内容完整  
- `OpticalFilterUniforms` 为 64B / 16 对齐，关键字段偏移与本文一致  
- `FrameUniforms` 128B、`StillPhotoUniforms` 96B 布局不变  
- 视频 `texPyr0C` 与 24MP `pyrC` 为 `.rg16Float`  
- S9 `halationWide.r` 仍为宽半径高光，`.g` 为 `wideMuY`  
- `S9BurstMergePass3` 中 `mediumY` 读取 `halationMid.r`  
- 三条主 kernel 均声明 `OpticalFilterUniforms [[buffer(1)]]`  
- 现有测试调用点因默认参数保持可编译  
- 默认关闭时成片与升级前一致（S9 `mediumY` 修复除外，该修复使成片与预览对齐）

### 8.2 光学效果（Phase 2 起）

- Black Mist：高光周围出现暖色柔光，黑位轻微抬起，肤色不过度发灰  
- White Mist：中性雾化，中间调对比下降，暗部不被高光通道误抬  
- Pearlescent：柔光可见，色相偏移小于 White Mist  
- GND 1/2/3 EV：天空按档位减光，地面曝光保持；天际线无亮边、无马赫带  
- 先 GND 再柔光：天空雾化不泄漏到地平线以下  
- 三条管线同一组参数下，中灰与肤色观感一致  

### 8.3 性能与稳定性

- 4K60 开启任一滤镜，无持续掉帧  
- 无新增 NaN / Inf；宽层审计兼容 RG16F  
- 快门快照与预览参数一致  
- 关闭滤镜后 GPU 路径可旁路，不改变现有 Halation / LUT 结果  

---

## 9. 实施分期

| 阶段 | 内容 |
| --- | --- |
| Phase 1 | 本文档、RG16F 宽层、`M_wide`、S9 `mediumY` 修复、64B ABI、三管线 `buffer(1)` 绑定 |
| Phase 2 | 统一光学算法接入三条 kernel，清理 mist 打包 hack |
| Phase 3 | 4 Tab UI、GND 取景器编辑态、快门快照写入产品路径 |
