# 节点 M2 开发指导书：三级双流状态机与空间三频段 GPU 渲染引擎

> **文档状态**：可执行开发定稿基线（融合 M0 硬件探针、解耦 M3 编码器、针对海思 Maleoon TBDR 微架构深度排雷）  
> **对齐基线**：《鸿蒙原生 Real-Time LUT 影像引擎技术架构书（v5.1）》、《ArkTS + NDK C++ 工程目录结构与核心模块职责说明文档（v5.1）》、《项目节点安排与分模块独立开发路线图（v5.1）》、《节点 M1 开发指导书（v5.1）》  
> **开发角色**：阶段 B —— GPU 渲染工程师（专注硬件栅栏同步、三级双流状态机与空间三频段着色器管线，严禁混入音视频编码与重型 UI 逻辑）  
> **运行与验证环境**：HarmonyOS 6.1.1+（API 24+，兼容 API 26+），DevEco Studio Stage 模型，C++17 NDK（仅编译 `arm64-v8a`），1 台主力华为纯血鸿蒙真机（同时跑通满血 10-bit `P010` 与 `forceTierBMock` 8-bit `NV12` 降级双模式）  
> **预计工期**：$8 \sim 9$ 个有效工作日（Step 1 $\sim$ Step 6 逐层亮屏锁死）

---

## 一、 上下游解耦边界、M0 吸收策略与跨文档勘误声明

为确保单兵开发在 M2 阶段**一次编译跑通、零架构返工**，动工前首先锁定 M2 与前置节点（M0/M1）、后置节点（M3/M4/M5）的硬性工程边界，并明确一处对顶层架构书显存核算的正式修正。

### 1. M0 平滑吸收与相机消费/采样双路径契约

由于 M0 尚未单独执行，本指导书将 M0 的核心探测资产（`CapabilityProbe.ets`、`DeviceTierPolicy.ets` 及 15 行 `dlopen` VPE 可用性探针）纳入 Step 2 首日落地，并在底层确立**统一消费模型 + 主备双采样通路**：

1. **统一 `OH_ConsumerSurface_Create()` 消费契约（严禁混用 API）**：
   - 鸿蒙官方 `native_image.h` 严禁在同一实例上混用 `OH_NativeImage_UpdateSurfaceImage` 与 `OH_NativeImage_AcquireNativeWindowBuffer`，且二者均非线程安全。
   - M2 彻底废弃 `UpdateSurfaceImage`，双路（`1080p` 与 `4K`）统一使用 **`OH_ConsumerSurface_Create()`** 创建纯消费端实例；无论正常渲染帧还是 Dummy Drain 空消费帧，**100% 统一走 `AcquireNativeWindowBuffer` + `ReleaseNativeWindowBuffer`**，并将队列操作统一收口至 T2 渲染线程串行执行。
2. **纹理采样主备优先级（避免 Day 2 卡死在双平面拆包）**：

| 采样路径分支                                | 绑定目标与前置条件                                                                                              | 驱动行为与微架构特征                                                                                                        | 关键排雷与内置防御措施                                                                                                                                                                                                                                      |
| ------------------------------------- | ------------------------------------------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| **路径 B（首日默认必通主路）：`EGLImage + OES`**   | `eglCreateImageKHR(..., EGL_NATIVE_BUFFER_OHOS, buf, nullptr)` $\rightarrow$ `GL_TEXTURE_EXTERNAL_OES` | 海思 Maleoon TPU 原生硬件直读华为私有 **HEBC/AFBC 块压缩**，硬件 CSC 自动完成 **Limited-to-Full 归一化**与 YUV$\rightarrow$RGB 转换，零 API 盲区。 | 1. **严禁二次乘加多平面的 `u_YRangeScaleOffset`**（会导致暗部死黑、高光削顶），仅保留默认 `(1.0, 0.0)` 的独立微调项 `u_OesCalibScaleOffset`；<br>2. CPU 端剥离 `TransformMatrixV2` 中的 $90^\circ/270^\circ$ 旋转分量，仅保留轴对齐裁剪系数，死保光栅行序读取；<br>3. 内置 `fract(Y * 64.0)` 锯齿波诊断开关，量化验明真 10-bit 精度。 |
| **路径 A（扩展就绪后进阶替换）：`Y/UV Dual-Plane`** | 需运行期探测同时支持 `EGL_EXT_image_dma_buf_import_modifiers`（保活 HEBC Modifier）与 `GL_EXT_texture_norm16`         | Pass 1 的 4-Tap 解锐仅采样单通道 `u_TexY`（`GL_R16_EXT` / `GL_R8`），相比 OES 节省 50% 邻域纹理带宽与 TPU 矩阵开销，且完全免疫系统 OTA 更改驱动色域策略。     | 1. 由 Shader 显式执行 `u_YRangeScaleOffset` Limited-to-Full 归一化；<br>2. 8-bit 模式下由 `BufferAuditor` 自动识别 `NV21 (YCRCB_420_SP)` 并下发 `u_SwapUV = 1` 防止红蓝反相。                                                                                               |

### 2. 【重要勘误声明】微统计金字塔容量核算与三级双核升级说明

- **勘误背景**：《技术架构书 v5.1》将 $960 \times 540 + 480 \times 270$ 的 `GL_R11F_G11F_B10F`（每像素 $32\text{-bit} = 4\text{\ Bytes}$）误按 $1\text{\ Byte/pixel}$ 算作 $632\text{\ KB}$，其真实未压缩体积高达 $2.07\text{\ MB} + 0.52\text{\ MB} = 2.59\text{\ MB}$（易在 $1 \sim 2\text{\ MB}$ L2 Cache 的马良 GPU 上引发缓存抖动），且两级下采样在 4K 下的物理模糊支撑半径仅约 $13.5\text{\ px}$（无法呈现柔和宽域胶片红晕）。
- **M2 正式修正基准（同步约束后续 M4a）**：本指导书正式将微统计金字塔修正为**三级双核结构**：
  - **Pass 0A（$640 \times 360$，`GL_R11F_G11F_B10F`）**：裸体积 $921,600\text{\ Bytes} = 900\text{\ KiB}$；
  - **Pass 0B（$320 \times 180$，`GL_R11F_G11F_B10F`）**：裸体积 $230,400\text{\ Bytes} = 225\text{\ KiB}$（输出紧致红晕核 $H_{\text{core}}$、局部均值 $\mu_Y$、纹理复杂度 $4.0 \cdot \sigma_{\text{MAD}}$）；
  - **Pass 0C（$160 \times 90$，`GL_RG16F`）**：裸体积仅 $57,600\text{\ Bytes} = 56.25\text{\ KiB}$（`.r` 通道输出等效 4K 半径 $45 \sim 55\text{\ px}$ 的宽域红晕 $H_{\text{wide}}$；`.g` 通道顺手聚合局部峰值亮度 $Y_{\text{local\_max}}$，为后续 M4a 提供零 Compute Shader 队列切换的 $Y_{\text{p99}}$ 高速统计底座）。
  - 三级裸体积合计 **$1.15\text{\ MiB}$**（AFBC 无损压缩后约 $550 \sim 700\text{\ KiB}$，XPAN 画幅下进一步缩减 34%），真正实现 100% 稳驻马良片上 L2 Cache。

### 3. 与 M3 / M4 / M5 的后置解耦桩

1. **解耦 M3（录制层）且 100% 还原真实外部 Buffer 带宽**：
   - M2 不编译任何 `VPE`、`AVCodec`、`OHAudio` 或 `MP4Muxer` 业务代码（仅在 Step 2 用 15 行 `dlopen` 验证系统 VPE 动态库可创建）。
   - 定义 `IEncodeSurfaceSink` 纯虚接口：M2 默认挂载 **`LocalFboEncodeSink`**，其内部直接使用 `OH_NativeBuffer_Alloc`（`USAGE_HW_RENDER | USAGE_HW_TEXTURE`，零 `CPU_READ`）预分配 **2 块乒乓交替的原生 4K `OHNativeWindowBuffer`** 并通过 `EGLImage` 挂载至 `m_fbo4K`。这样无需编写编码器即可在 M2 100% 压测出与 M3 完全一致的外部硬件压缩 Buffer 读写带宽；到了 M3 仅需实现 `VpeWindowEncodeSink` 替换之，Shader 与渲染主干 **0 行修改**。
2. **解耦 M4 与 M5**：
   - M2 不做 15fps $Y_{\text{p99}}$ 异步回读闭环（留给 M4a），`OpticalModulator` 先以默认光学元数据（`iso = 100, focusDistM = 2.0f, cctK = 5500.0f`）运行并实现 `CCT` 防抖唤醒逻辑；
   - 前端仅构建扁平不透明 **Debug HUD**，内置 **Split-Wipe 左右滑动原片对比**、**$8\times$ 像素级最近邻放大镜** 与 **顶部 4px 硬件遥测色块条** 加速单人真机验收。

---

## 二、 M2 目录结构、文件清单与零气泡双栅栏时序

### 1. M2 精确新增/实现文件树

```text
RealtimeLutCamera/
├── entry/src/main/
│   ├── resources/rawfile/
│   │   ├── builtin_luts/                     # [放入 2 款测试 .cube: 1 个 V-Log Base + 1 个 Look 709]
│   │   └── textures/
│   │       └── blue_noise_64x64.bin          # [Step 3 新建] 8192 Bytes (64x64 RG8 双独立通道蓝噪声)
│   │
│   ├── ets/
│   │   ├── model/                            # [Step 2 新建] 数据契约模型
│   │   │   ├── CapabilityMatrix.ets
│   │   │   ├── DeviceTierProfile.ets
│   │   │   ├── LutRecipe.ets
│   │   │   └── RecordConfig.ets
│   │   ├── camera/                           # [Step 2 新建] 硬件探测 + 双流预配会话管理
│   │   │   ├── CapabilityProbe.ets
│   │   │   ├── DeviceTierPolicy.ets          # 内置 forceTierBMock 软开关
│   │   │   └── CameraSessionMgr.ets
│   │   ├── bridge/                           # [Step 6 新建] N-API 类型安全薄封装
│   │   │   ├── NativeEngineBridge.ets
│   │   │   └── liblutengine/index.d.ts
│   │   └── pages/
│   │       └── ViewfinderPage.ets            # [Step 1 骨架 -> Step 6 挂载 HWC 合规 Debug HUD]
│   │
│   └── cpp/
│       ├── CMakeLists.txt                    # [Step 1 新建] 链接 M1 color 静态库与鸿蒙图形 NDK
│       ├── color/                            # [M1 已交付] 保持纯 C++17 静态链接 (同步核查四面体 idx0 钳制)
│       ├── core/                             # [Step 1/2/3 实现] 核心线程、三槽交换、状态机与审计
│       │   ├── buffer_auditor.h / .cpp       # Step 1
│       │   ├── frame_pacer.h / .cpp          # Step 1
│       │   ├── render_thread.h / .cpp        # Step 1
│       │   ├── stream_state_machine.h / .cpp # Step 2 (含 PREWARM->IDLE 取消排空与 3s 看门狗)
│       │   ├── lut_double_buffer.h           # Step 3 (三槽无锁交换 + 底片模式元数据咬合校验)
│       │   ├── optical_modulator.h / .cpp    # Step 3 (互逆 YCbCr 常数对 + OES/DualPlane 解耦 + CCT 防抖)
│       │   └── render_pipeline.h / .cpp      # Step 3 骨架 -> Step 5 全管线编排 (内聚 T3 烘焙线程)
│       ├── surface/                          # [Step 1/2/5 实现] 统一 ConsumerSurface 输入与动态视口
│       │   ├── camera_dual_input.h / .cpp    # Step 2
│       │   └── preview_target.h / .cpp       # Step 1 (含 1x1 Pbuffer 保活) -> Step 5 动态旋转与视口
│       ├── gpu/                              # [Step 1/4/5 实现] GLES 3.2 空间三频段渲染后端
│       │   ├── render_backend.h              # Step 1 (IRenderBackend 与 IEncodeSurfaceSink)
│       │   └── gles32/
│       │       ├── egl_context_mgr.h / .cpp  # Step 1 (双栅栏拆分、DupFenceFd、清池屏障、Binary 缓存)
│       │       ├── micro_pyramid_fbo.h / .cpp# Step 4 (640x360 -> 320x180 -> 160x90 三级双核金字塔)
│       │       ├── gles32_backend.h / .cpp   # Step 3 最小查表 -> Step 5 全管线串联
│       │       └── shaders/
│       │           ├── shader_pass0a_down.h  # Step 4 (640x360: Karis 防闪烁 + 4.0*d_640)
│       │           ├── shader_pass0b_down.h  # Step 4 (320x180: H_core + mu_Y + 4.0*sigma_MAD)
│       │           ├── shader_pass0c_wide.h  # Step 4 (160x90: 宽域红晕 H_wide + 局部峰值 Y_max)
│       │           ├── shader_pass1_main4k.h # Step 5 (FP16 混合精度、无 pow 有理逼近、双核红晕、TPDF 抖动)
│       │           └── shader_pass2_tent_blit.h # Step 5 (4-Tap Tent + 旋转 + 8x 放大镜 + 遥测条)
│       └── napi/                             # [Step 1/6 实现]
│           ├── napi_init.cpp                 # Step 1
│           └── engine_napi_bridge.cpp        # Step 6
```

### 2. 海思 Maleoon TBDR 零气泡双栅栏提交时序（根除 Tile Reload 与所有权竞态）

在移动 TBDR 架构上，若在 `FBO 0`（屏幕表面）录制完 Pass 2 后、`eglSwapBuffers` 前强插 `glFlush()`，会迫使驱动提前切分未完结的屏幕 RenderPass 诱发 Tile Buffer Flush/Reload；同时相机输入纹理在 Pass 1 结束时已读取完毕，无需被 Pass 2 拖慢归还。M2 严格锁定以下**双栅栏零气泡时序**：

```text
[T2 RenderThread: 活跃帧内 0 次 eglMakeCurrent (退后台销毁窗口时切 1x1 Pbuffer 保活)]
  │
  ├── 1. T2 串行消费相机队列：
  │      • 非活跃流 (RECORDING 下的 1080p / PREWARM 下的 4K): Acquire -> 原样透传 fenceFd 立即 Release
  │      • 活跃主驱动流: AcquireNativeWindowBuffer(&camBuf, &camAcquireFd)
  │        └─> 底片格式防闪帧校验：若 camBuf 硬件格式与当前 3D LUT 的 idtMode 尚未对齐，跳过重绘保持上一帧画面
  │        └─> EglContextMgr::WaitReleaseFenceOnGpu(camAcquireFd) [GPU 硬件等待，CPU 0 阻塞]
  │        └─> 通过 EGLImage LRU 池绑定 camBuf 纹理 (并剥离 TransformMatrixV2 旋转，仅提取轴对齐 Crop)
  │
  ├── 2. 准备 Pass 1 靶面：
  │      • IDLE 态: 绑定 m_fboIdle1080 (1920x1080 / 2.35:1 1920x816 / XPAN 1920x708)
  │      • RECORDING 态: encodeSink->AcquireEncodeTarget(&tex4KEnc) [内部等待下游 releaseFenceFd] -> 绑至 m_fbo4K
  │
  ├── 3. 执行离屏渲染管线 (全程每次绑 FBO 必调 glInvalidateFramebuffer 防 TBDR 回读旧 Tile):
  │      Pass 0A (640x360) -> Pass 0B (320x180) -> Pass 0C (160x90) -> Pass 1 (原生横置光栅行序写入 Pass1 FBO)
  │
  ├── 4. 【栅栏 1 · 提前解放相机 Buffer】：
  │      紧接 Pass 1 结束插入 syncCam = CreateGpuSyncMarker() [注意：此处绝不调 glFlush()，仅在命令流打标！]
  │
  ├── 5. Pass 2 上屏与编码防背压分流 (切回 FBO 0 Surface_Screen):
  │      • 常规帧 (含 RECORDING 态设置 eglSwapInterval(dpy, 0) 异步非阻塞交换):
  │          录制 Pass 2 DrawCall (读取 tex4KEnc 经 4-Tap Tent 滤波 + 旋转上屏)
  │          插入 syncEnc = CreateGpuSyncMarker() (仅 RECORDING 态)
  │          调用 eglSwapBuffers(dpy, m_eglSurfaceScreen) [单次干净 Kick 整个帧命令流，0 次 FBO 0 Tile Reload！]
  │      • 极端热降频保护分支 (当录制 4K 60fps 但系统强锁屏幕为 30Hz 导致距离上次上屏不足刷新周期时):
  │          跳过当帧 Pass 2 (完全不触碰 FBO 0！)，插入 syncEnc 后直接调用 glFlush() 保死 60fps 编码零丢帧！
  │
  └── 6. 独立导出双路 Fence fd 安全移交 (严禁多消费者共用同一 fd 整数)：
         • 导出 camReleaseFd = ExportAndDestroySync(syncCam) -> ReleaseNativeWindowBuffer(camImg, camBuf, camReleaseFd)
         • 导出 encAcquireFd = ExportAndDestroySync(syncEnc) -> encodeSink->SubmitEncodeTarget(cameraPtsNs, encAcquireFd)
```

---

## 三、 分步开发执行详单（Step 1 $\sim$ Step 6）

---

### Step 1（Day 1 $\sim$ 1.5）：CMake 合流、`1x1 Pbuffer` 保活 `EglContextMgr`、Program 磁盘缓存与 `BufferAuditor`

#### 1. 新建文件清单

- `entry/src/main/cpp/CMakeLists.txt`
- `entry/src/main/cpp/gpu/render_backend.h`
- `entry/src/main/cpp/gpu/gles32/egl_context_mgr.h` / `.cpp`
- `entry/src/main/cpp/core/buffer_auditor.h` / `.cpp`
- `entry/src/main/cpp/core/frame_pacer.h` / `.cpp`
- `entry/src/main/cpp/core/render_thread.h` / `.cpp`
- `entry/src/main/cpp/surface/preview_target.h` / `.cpp`（基础生命周期与窗口绑定）
- `entry/src/main/cpp/napi/napi_init.cpp`

#### 2. 开发目的

打通 NDK 编译与 M1 色彩库静态链接，构建具备**前后台生命周期抗毁能力（`1x1 Pbuffer` 保活）**、**双栅栏独立 `fd` 管理**、**切流显式清池**与 **Shader 二进制磁盘缓存** 的 `EglContextMgr` 基座，并在真机上稳定点亮 `XComponent`。

#### 3. 核心工程与实现规范

- **安全的 `CMakeLists.txt` 编译标志（禁用全局 `-ffast-math`）**：
  
  - **防坑红线**：严禁开启 `-ffast-math`（其隐含的 `-ffinite-math-only` 会使 `std::isnan / std::isfinite` 安全检查被 Clang 直接常量折叠失效，危及光学调制与 M3 音频限幅器）。
  - 统一使用：`target_compile_options(lutengine PRIVATE -O3 -march=armv8.2-a+fp16+dotprod -fno-math-errno -fno-trapping-math -Wall -Wextra)`。
  - 定义 `GL_CHECK` 调试宏在 `NDEBUG`（Release）模式下**彻底编译为空语句**，严禁在渲染热路径残留任何打断马良命令合批的 `glGetError()` 或 `glFinish()`。

- **`EglContextMgr` 四大生产级加固（`egl_context_mgr.h/.cpp`）**：
  
  1. **`1x1 Pbuffer` 退后台与折叠屏切屏保活机制**：
     
     - 初始化 `EGLContext` 时同步创建一块 $1 \times 1$ 的 `m_dummyPbufferSurface` 并默认绑定。
     - 当 `XComponent` 触发 `OnSurfaceCreated(win)` 时绑定 `m_eglSurfaceScreen`；当用户退后台、锁屏或开合折叠屏触发 `OnSurfaceDestroyed` 时，**立即执行 `eglMakeCurrent(m_dpy, m_dummyPbufferSurface, m_dummyPbufferSurface, m_ctx)` 后再销毁旧 `m_eglSurfaceScreen`**——确保唯一 `EGLContext`、T3 已上传的 $33^3$ 3D LUT、8KB 蓝噪声纹理及着色器对象 100% 存活不丢失！
  
  2. **无提前 Flush 的栅栏打标与 `DupFenceFd` 安全工具**：
     
     ```cpp
     // 仅在 GPU 命令流插入同步点，不触发 glFlush()，避免切分马良 TBDR 当前 RenderPass
     EGLSyncKHR EglContextMgr::InsertGpuSyncMarker() noexcept {
        return pfn_eglCreateSyncKHR(m_dpy, EGL_SYNC_NATIVE_FENCE_ANDROID, nullptr);
     }
     
     // 在帧末 eglSwapBuffers() 或显式 glFlush() 之后调用，导出独立 fd 并销毁 EGLSync 对象
     int EglContextMgr::ExportFenceFdAndDestroySync(EGLSyncKHR& inoutSync) noexcept {
        if (inoutSync == EGL_NO_SYNC_KHR) return -1;
        int fd = pfn_eglDupNativeFenceFDANDROID(m_dpy, inoutSync);
        pfn_eglDestroySyncKHR(m_dpy, inoutSync);
        inoutSync = EGL_NO_SYNC_KHR;
        return fd;
     }
     
     // 若同一栅栏需同时移交两个下游消费者，必须克隆独立文件描述符，严防双边 close 误杀其他线程句柄！
     inline int DupFenceFd(int fd) noexcept { return (fd >= 0) ? ::dup(fd) : -1; }
     ```
  
  3. **`EGLImage` LRU 缓存池与切流显式清池屏障（防 DMA-BUF 显存泄漏）**：
     
     - 缓存池（容量 `16`）以 `{ OHNativeWindowBuffer*, uint32_t bufferSeqNum }` 为联合 Key；
     - 暴露 **`ClearCameraEglImageCache()`** 与 **`ClearEncodeEglImageCache()`**：凡触发 `setBaseplateMode`（10-bit $\leftrightarrow$ 8-bit 切换）、相机重配流或编码窗口释放时，**必须显式清池销毁旧 `EGLImageKHR`**，否则内核 `dma_buf` 引用计数无法归零，数次切换即会泄漏上百 MB ION 物理内存。
  
  4. **Program Binary 磁盘缓存（保 M5 冷启动 $< 750\text{\ ms}$）**：
     
     - 首次编译链接 Pass 0A/0B/0C/1/2 后，调用 `glGetProgramBinary` 以 `Hash64(GL_VERSION + GL_RENDERER + ShaderSource)` 为文件名写入应用 `cacheDir`；二次启动直接调 `glProgramBinary` 加载（若驱动升级返回失败则自动回退源码编译），将整套管线冷启动着色器编译耗时从 $\sim 150\text{\ ms}$ 压降至 $< 3\text{\ ms}$。

- **`BufferAuditor` 分级审计策略（`buffer_auditor.h/.cpp`）**：
  
  - **区分相机输入与自建/VPE 输出**：部分鸿蒙固件 Camera HAL 内部默认对相机流附带 `NATIVEBUFFER_USAGE_CPU_READ`（应用层无法强行剥离），因此对**相机输入 Buffer** 检测到 `CPU_READ` 时仅输出一次 `HILOG_WARN` 性能诊断标记、绝不崩溃；而对我们自建的 **`LocalFboEncodeSink` 与后续 VPE 输出 Buffer** 则执行严格硬断言 `(usage & NATIVEBUFFER_USAGE_CPU_READ) == 0`。
  - 渲染活跃帧期间，`AuditZeroMakeCurrentInFrame()` 强制断言帧内 `eglMakeCurrent` 调用次数为 `0`。

#### 4. 单步验收标准

- 编译 `liblutengine.so` 零警告通过；真机点亮 `XComponent`，反复执行“锁屏 $\rightarrow$ 解锁”、“上滑退后台 $\rightarrow$ 回前台”各 15 次，画面瞬时恢复、零 `EGL_BAD_SURFACE` 报错；二次冷启动日志确认命中 `glProgramBinary` 缓存（耗时 $< 5\text{\ ms}$）。

---

### Step 2（Day 2 $\sim$ 3）：M0 探测吸收、统一 `ConsumerSurface` 三级零死锁状态机与真 10-bit 验身

#### 1. 新建文件清单

- `entry/src/main/ets/model/{CapabilityMatrix.ets, DeviceTierProfile.ets, RecordConfig.ets}`
- `entry/src/main/ets/camera/{CapabilityProbe.ets, DeviceTierPolicy.ets, CameraSessionMgr.ets}`
- `entry/src/main/cpp/core/stream_state_machine.h` / `.cpp`
- `entry/src/main/cpp/surface/camera_dual_input.h` / `.cpp`

#### 2. 开发目的

完成真机硬件底牌嗅探与 VPE 动态库探针，落地 100% 契约合规的 `OH_ConsumerSurface_Create` 统一消费链路，闭环全部状态转移边（含 **`PREWARM -> IDLE` 取消排空与超时看门狗**），并用量化条纹在真机上验明 `OES` 10-bit 通路无隐式 8-bit 截断。

#### 3. 核心工程与实现规范

- **M0 吸收项 1：15 行零头文件依赖 VPE 动态探针（`CapabilityProbe` 调用 N-API）**：
  
  ```cpp
  bool ProbeSystemVpeHardwareCscAvailable() noexcept {
      void* handle = ::dlopen("libvideo_processing.so", RTLD_LAZY | RTLD_LOCAL);
      if (!handle) return false;
      using CreateFn  = int32_t (*)(void**);
      using DestroyFn = int32_t (*)(void*);
      auto pCreate  = reinterpret_cast<CreateFn>(::dlsym(handle, "OH_VideoProcessing_Create"));
      auto pDestroy = reinterpret_cast<DestroyFn>(::dlsym(handle, "OH_VideoProcessing_Destroy"));
      void* instance = nullptr;
      bool ok = (pCreate && pDestroy && pCreate(&instance) == 0 && instance != nullptr);
      if (instance && pDestroy) pDestroy(instance);
      ::dlclose(handle);
      return ok; // 在 Day 2 即确认真机 VPE 硬转底座畅通，不引入任何 M3 头文件污染
  }
  ```

- **ArkTS 会话预配顺序铁律（`CameraSessionMgr.ets`）**：
  
  - 严格按 `beginConfig() -> addInput() -> addOutput(preview1080) -> addOutput(video4K) -> commitConfig() -> setColorSpace(BT2020_HLG_LIMIT / BT709_LIMIT) -> setVideoStabilizationMode(AUTO) -> start()` 顺序执行（`setColorSpace` 必须在 `commitConfig` 之后，否则必报 `7400103`）。
  - 开启 `DeviceTierPolicy.forceTierBMock` 时强制请求 `CAMERA_FORMAT_YUV_420_SP` + `BT709_LIMIT` 并屏蔽物理光圈。

- **统一 `OH_ConsumerSurface_Create` 串行消费与完整四边状态机（`camera_dual_input.cpp` & `stream_state_machine.cpp`）**：
  
  1. **纯消费端实例创建**：两路均调用 `OH_ConsumerSurface_Create()` 创建 `m_img1080` 与 `m_img4K`，通过 `OH_NativeImage_AcquireNativeWindow` 设置 `SET_USAGE` 为 `NATIVEBUFFER_USAGE_HW_TEXTURE`。`OnFrameAvailable` 回调仅设置 `std::atomic<uint32_t> m_pending1080Count` / `m_pending4KCount` 并通知 `RenderThread`，**所有 `Acquire / Release` 100% 由 T2 线程独家串行执行**。
  2. **闭环 `TOUCH_DOWN_PREWARM -> IDLE` 取消转移边与 3 秒看门狗**：
     - 用户手指按住快门触发 `PREWARM`（ArkTS 调用 `videoOutput4K.start()`），若未开录便将手指滑出快门区取消（`TouchCancel` / 移出边界），状态机转回 `IDLE`：ArkTS 立即调用 `videoOutput4K.stop()`，T2 在收到 `IDLE` 指令及每次退出 `4K` 态时调用 **`DrainAllPendingFrames(m_img4K)` 循环排空队列中残留的 $2 \sim 3$ 帧在途 Buffer**，防止下次开录闪出数秒前的“幽灵旧帧”！
     - 同时在 `StreamStateMachine` 内置 **3.0 秒预热超时看门狗**：若停留在 `PREWARM` 超过 $3\text{\ s}$ 仍未收到 `RECORDING`（例如系统来电弹窗吞掉了 UI `TouchUp` 事件），自动回调通知休眠 4K 流回退至 `IDLE`，彻底杜绝后台偷跑 4K 烧电。
  3. **剥离 `TransformMatrixV2` 旋转分量（死保 Pass 0/1 光栅行序）**：
     - 调用 `OH_NativeImage_GetTransformMatrixV2(activeImg, mat16)` 后，在 CPU 端解析左上角 $2 \times 2$ 矩阵提取有效裁剪缩放与偏移（消除 $1088 \rightarrow 1080$ 对齐绿边），**将其中可能包含的 $90^\circ / 270^\circ$ 传感器安装旋转角剥离出来合并进 Pass 2 的 `u_DisplayRotMat`**，仅向 Pass 0A / Pass 1 下发纯轴对齐的 `vec4 u_CamCropScaleOffset (scaleX, scaleY, offsetX, offsetY)`，确保 Pass 0A / Pass 1 100% 按传感器物理横置行序连续读取纹理缓存行。
  4. **真 10-bit 锯齿波量化验身开关（防假 10-bit 暗亏）**：
     - 在 Step 2 调试 Shader 中加入临时诊断分支 `outColor = vec4( vec3(fract(Y_linear_or_hlg * 64.0)), 1.0 );` 对准室内阴影渐变墙面：真 10-bit `P010` 输入下每条锯齿带内部有 $1024 / 64 = 16$ 级细腻过渡；若驱动偷偷截断为 8-bit，则每条带内仅剩 $4$ 级肉眼清晰可见的粗大色阶。

#### 4. 单步验收标准

- 控制台输出完整 `CapabilityMatrix` JSON，`ProbeSystemVpeHardwareCscAvailable()` 返回 `true`；
- `fract(Y * 64.0)` 诊断画面确认 `OES` 路径为真 10-bit 细腻过渡，画面四周无 8 像素绿边；
- 连续执行 30 次“按下快门预热 $\rightarrow$ 滑出取消回 `IDLE`”与 50 次“`IDLE -> PREWARM -> RECORDING -> IDLE`”，零死锁、零幽灵旧帧、零 `fd` 增长。

---

### Step 3（Day 4）：T3 异步烘焙、防闪帧咬合 `LutTripleSwapBuffer`、`OpticalModulator` 与 8KB 蓝噪声

#### 1. 新建文件清单

- `entry/src/main/cpp/core/lut_double_buffer.h`
- `entry/src/main/cpp/core/optical_modulator.h` / `.cpp`
- `entry/src/main/cpp/core/render_pipeline.h` / `.cpp`
- `entry/src/main/resources/rawfile/textures/blue_noise_64x64.bin`

#### 2. 开发目的

打通 T3 后台无锁色彩烘焙通道，**消除冷启动首帧黑屏与 10-bit / 8-bit 切换瞬间的品红/过曝闪帧**，建立数学严格互逆的双色域 `OpticalModulator` 参数中心，并加载 8KB 双通道蓝噪声资产。

#### 3. 核心工程与实现规范

- **带底片元数据咬合校验的三槽无锁 `LutTripleSwapBuffer`（`lut_double_buffer.h`）**：
  
  1. **Frame 0 同步首帧初始化**：引擎 `initEngine` 阶段在启动相机流之前，直接在当前线程耗时 $< 1.0\text{\ ms}$ 同步烘焙一次默认配方并上传至 `u_FilmLut3D`，彻底消灭冷启动前 $1 \sim 2$ 帧采样全零 3D 纹理导致的黑屏闪烁。
  
  2. **三槽原子交换 + 硬件 Buffer 格式精确咬合（零切流闪帧屏障）**：
     
     ```cpp
     struct BakedLutSlot {
        alignas(64) color::BakedLut33 lutData;
        color::IdtBaseplateMode bakedIdtMode = color::IdtBaseplateMode::kMaster10BitHlg;
        uint64_t recipeGeneration = 0;
     };
     ```
     
     - 采用 `writeIdx`（T3 独占）、`readyIdx`（`std::atomic<int>` 中转）、`readIdx`（T2 独占）三槽位 `exchange` 协议，120Hz 高频拖动白平衡时零锁竞争、零 TSan 告警。
     - **防闪帧铁律**：当用户切换“大师 10-bit / 极寒 8-bit”时，相机重启流耗时约 $80 \sim 150\text{\ ms}$，而 T3 重烘焙新 LUT 仅需 $1\text{\ ms}$。T2 每帧通过 `BufferAuditor` 读取当前 `camBuf` 的真实硬件格式（`YCBCR_P010` 对应 `kMaster10BitHlg`，`420_SP` 对应 `kArctic8Bit709`），并与当前 GPU 绑定 3D LUT 的 `bakedIdtMode` 比对——**若新旧交界期二者不匹配，T2 直接归还 `camBuf` 并保持屏幕上一帧有效画面不动（Freeze Last Valid Frame），直至新格式相机帧与新模式 LUT 精确咬合才恢复渲染**，实现切换过程绝对零闪帧！

- **`OpticalModulator` 精确常数对与 `CCT` 防抖（`optical_modulator.h/.cpp`）**：
  
  1. **`OES` 与 `Dual-Plane` Range 系数严格物理隔离**：
     - `u_OesCalibScaleOffset`：默认恒锁定为 **`(1.0f, 0.0f)`**（因硬件 TPU 已完成 Limited-to-Full，仅留给极特殊异常固件微调）；
     - `u_YRangeScaleOffset` / `u_UVRangeCenterScale`（**仅 `Dual-Plane` 分支使用**）：10-bit `P010`（`UNORM16` 高 10 位有效）下发 `Y=(65535.0f/56064.0f, -4096.0f/56064.0f)`、`UV=(32768.0f/65535.0f, 65535.0f/57344.0f)`；8-bit `NV12/NV21` 下发 `Y=(255.0f/219.0f, -16.0f/219.0f)`、`UV=(128.0f/255.0f, 255.0f/224.0f)`。
  2. **编译期互逆校验的非线性 Y'CbCr 常数对（消除中性灰偏绿误差）**：
     - **BT.2020 NCL**：`Luma = (0.2627f, 0.6780f, 0.0593f)`；`R_Cr = 2*(1-0.2627) = 1.4746f`，`B_Cb = 2*(1-0.0593) = 1.8814f`，`G_Cb = -0.0593*1.8814/0.6780 = -0.164553f`，`G_Cr = -0.2627*1.4746/0.6780 = -0.571353f`。
     - **BT.709**：`Luma = (0.2126f, 0.7152f, 0.0722f)`；`R_Cr = 1.5748f`，`B_Cb = 1.8556f`，`G_Cb = -0.187324f`，`G_Cr = -0.468124f`。
     - 在 `optical_modulator.cpp` 中加入 `static_assert` 校验纯白 `(1,1,1)` 正逆往返色度残差 $< 10^{-6}$。
  3. **红枫 `CCT` 死区防抖唤醒**：当 `updateFrameOpticalMeta(..., cctK, isRec)` 被调用时，若 `isRec == true` 则 100% 锁死色温；若处于取景态，仅当 `std::abs(cctK - m_lastBakedCctK) >= 150.0f` 且距离上次烘焙 $\ge 200\text{\ ms}$ 时才唤醒 T3 更新双照度暗部暖偏阻尼，避免环境光微小波动频繁唤醒后台线程。
  4. **无周期帧偏移**：每帧除了更新浮点 `u_GoldenOffset`，同步下发整数像素偏移 `u_GoldenOffsetPx = ivec2(int(frameIdx * 48.312) & 63, int(frameIdx * 36.470) & 63)` 供原生 4K TPDF 微抖动执行零开销 `texelFetch` 位与寻址。

#### 4. 单步验收标准

- 同时核验 M1 `tetrahedral_ref.cpp` 的 `idx0` 边界已按 `min(floor(p), N - 2)` 对齐；
- 真机冷启动首帧直接呈现正确双 LUT 色彩（零黑屏闪烁）；反复点击切换“10-bit 满血 / 8-bit Mock 降级”20 次，画面平滑过渡、零品红或过曝坏帧。

---

### Step 4（Day 5 $\sim$ 6）：三级双核微统计金字塔（$640 \rightarrow 320 \rightarrow 160$）、防脏边钳制与 $< 0.8\text{\ ms}$ 核验

#### 1. 新建文件清单

- `entry/src/main/cpp/gpu/gles32/micro_pyramid_fbo.h` / `.cpp`
- `entry/src/main/cpp/gpu/gles32/shaders/shader_pass0a_down.h`
- `entry/src/main/cpp/gpu/gles32/shaders/shader_pass0b_down.h`
- `entry/src/main/cpp/gpu/gles32/shaders/shader_pass0c_wide.h`

#### 2. 开发目的

构建真正 100% 驻留马良 L2 Cache 的 $1.15\text{\ MiB}$ 三级统计金字塔，彻底解决 XPAN 宽银幕下红晕压扁变形、动态子视口边缘吸入旧画幅高光脏数据问题，同时顺手产出 $Y_{\text{local\_max}}$ 并实测锁死 $< 0.8\text{\ ms}$ 性能红线。

#### 3. 核心工程与着色器定稿规范

- **预分配 16:9 不可变显存 + 动态画幅子视口 + 防脏边 UV 上限钳制（`micro_pyramid_fbo.cpp`）**：
  
  1. 初始化一次性调用 `glTexStorage2D` 分配：`Pass 0A`（$640 \times 360$，`GL_R11F_G11F_B10F`）、`Pass 0B`（$320 \times 180$，`GL_R11F_G11F_B10F`）、`Pass 0C`（$160 \times 90$，`GL_RG16F`），全程 `GL_LINEAR` + `GL_CLAMP_TO_EDGE`。
  
  2. 当画幅切至 `2.35:1` 或 `65:24 XPAN`（长边横置宽银幕裁切，`cropRatio` 为 $0.75556$ 或 $0.65556$）时，无需重新分配纹理，仅等比缩小渲染视口高度（如 XPAN 下视口依次为 $640 \times 236 \rightarrow 320 \times 118 \rightarrow 160 \times 59$，既保证纹素物理长宽比恒为 $1:1$ 正方形使红晕维持 99% 正圆，又立省 34% 金字塔算力）。
  
  3. **防陈旧脏高光渗边铁律**：由于 XPAN 仅覆写了纹理底部 $[0, v_{\text{scale}}]$ 区域，$v > v_{\text{scale}}$ 处残留着旧 16:9 画面的高光垃圾值！因此 Pass 0B、Pass 0C 与 Pass 1 在采样上一级金字塔纹理时，**必须将采样坐标钳制在有效视口最后半个纹素中心以内**：
     
     ```glsl
     highp vec2 uv_safe = clamp(uv_target, 0.5 * u_PrevTexelSize, u_ActiveUvScale - 0.5 * u_PrevTexelSize);
     ```
  
  4. **TBDR 防回读与 4 槽位非阻塞 Timer Query 环形池**：每次绑定 FBO 必调 `glInvalidateFramebuffer`；计时探针采用 **4 槽位 RingBuffer**，在第 `N` 帧仅轮询第 `N - 3` 槽位的 `GL_QUERY_RESULT_AVAILABLE_EXT`，为真才读取 `GL_QUERY_RESULT_EXT`，严禁同步等待卡顿流水线。

- **Pass 0A 着色器定稿（修复 OES 双重 Range 拉伸 Bug，`shader_pass0a_down.h`）**：
  
  ```glsl
  #version 320 es
  #ifdef USE_OES_SAMPLER
  #extension GL_OES_EGL_image_external_essl3 : require
  #else
  #extension GL_EXT_texture_norm16 : enable
  #endif
  precision highp float;
  
  layout(location = 0) in highp vec2 v_uv;          // 当前有效视口归一化坐标 [0, 1]^2
  layout(location = 0) out mediump vec3 out_Stats640; // R11F: H_640, G11F: Y_640, B10F: 4.0 * d_640
  
  #ifdef USE_OES_SAMPLER
  layout(binding = 0) uniform mediump samplerExternalOES u_TexCamOES;
  uniform mediump vec2 u_OesCalibScaleOffset;       // 默认恒为 (1.0, 0.0)，严禁混用多平面系数！
  #else
  layout(binding = 0) uniform mediump sampler2D u_TexY;
  layout(binding = 1) uniform mediump sampler2D u_TexUV;
  uniform mediump vec2 u_YRangeScaleOffset;         // 仅 Dual-Plane 使用的 Limited->Full 系数
  uniform mediump vec2 u_UVRangeCenterScale;
  uniform mediump vec4 u_YuvToRgbCoeffs;
  uniform int          u_SwapUV;
  #endif
  
  uniform highp   vec4  u_CamCropScaleOffset;       // 已剥离旋转的纯轴对齐裁剪 (含宽银幕纵向居中裁剪)
  uniform highp   vec2  u_SourceTexelStep;          // 4K: (1/3840, 1/2160); IDLE 1080p: (1/1920, 1/1080)
  uniform mediump vec3  u_LumaWeights;
  uniform mediump float u_HaloThreshold;            // 默认 0.72
  uniform mediump float u_HaloKnee;                 // 默认 0.12
  uniform mediump float u_IdleMadCompensate;        // RECORDING 4K: 1.0; IDLE 1080p: 1.45 (补偿分辨率频响差)
  
  void sampleCamYAndHighlight(highp vec2 uv_sensor, out mediump float Y, out mediump float h) {
  #ifdef USE_OES_SAMPLER
      // 硬件 TPU 已输出 [0, 1] Full Range RGB，直接读取 (u_OesCalibScaleOffset 默认 1.0, 0.0)
      mediump vec3 rgb = clamp(texture(u_TexCamOES, uv_sensor).rgb * u_OesCalibScaleOffset.x + u_OesCalibScaleOffset.y, 0.0, 1.0);
      Y = dot(rgb, u_LumaWeights);
      mediump float i_red = 0.70 * rgb.r + 0.30 * rgb.g;
  #else
      mediump float y_raw  = texture(u_TexY, uv_sensor).r;
      mediump vec2  uv_raw = texture(u_TexUV, uv_sensor).rg;
      if (u_SwapUV == 1) uv_raw = uv_raw.yx;
      Y = clamp(y_raw * u_YRangeScaleOffset.x + u_YRangeScaleOffset.y, 0.0, 1.0);
      mediump vec2 cbcr = (uv_raw - vec2(u_UVRangeCenterScale.x)) * u_UVRangeCenterScale.y;
      mediump float r_val = clamp(Y + u_YuvToRgbCoeffs.x * cbcr.y, 0.0, 1.0);
      mediump float g_val = clamp(Y + u_YuvToRgbCoeffs.y * cbcr.x + u_YuvToRgbCoeffs.z * cbcr.y, 0.0, 1.0);
      mediump float i_red = 0.70 * r_val + 0.30 * g_val;
  #endif
      mediump float excess = i_red - u_HaloThreshold;
      mediump float knee_w = clamp(excess / u_HaloKnee + 0.5, 0.0, 1.0);
      h = max(0.0, excess) + 0.25 * u_HaloKnee * knee_w * knee_w * (1.0 - step(0.5 * u_HaloKnee, abs(excess)));
  }
  
  void main() {
      highp vec2 uv_c = v_uv * u_CamCropScaleOffset.xy + u_CamCropScaleOffset.zw;
      highp vec2 o    = u_SourceTexelStep;
      mediump float Y0, Y1, Y2, Y3, Y4, h0, h1, h2, h3, h4;
      sampleCamYAndHighlight(uv_c,                   Y0, h0);
      sampleCamYAndHighlight(uv_c + vec2(-o.x, -o.y), Y1, h1);
      sampleCamYAndHighlight(uv_c + vec2( o.x, -o.y), Y2, h2);
      sampleCamYAndHighlight(uv_c + vec2(-o.x,  o.y), Y3, h3);
      sampleCamYAndHighlight(uv_c + vec2( o.x,  o.y), Y4, h4);
  
      mediump float wk0 = 0.500 / (1.0 + h0);
      mediump float wk1 = 0.125 / (1.0 + h1);
      mediump float wk2 = 0.125 / (1.0 + h2);
      mediump float wk3 = 0.125 / (1.0 + h3);
      mediump float wk4 = 0.125 / (1.0 + h4);
      mediump float H_640 = (wk0 * h0 + wk1 * h1 + wk2 * h2 + wk3 * h3 + wk4 * h4) / (wk0 + wk1 + wk2 + wk3 + wk4);
      highp   float Y_640 = 0.500 * float(Y0) + 0.125 * float(Y1 + Y2 + Y3 + Y4);
      highp   float d_640 = 0.25 * (abs(float(Y1) - Y_640) + abs(float(Y2) - Y_640) +
                                    abs(float(Y3) - Y_640) + abs(float(Y4) - Y_640)) * float(u_IdleMadCompensate);
      out_Stats640 = mediump vec3(H_640, Y_640, 4.0 * d_640);
  }
  ```

- **Pass 0B（`320x180`）与 Pass 0C（`160x90 GL_RG16F`）要点**：
  
  - `Pass 0B`：对 `Stats640` 执行 9-Tap 各向同性高斯扩散（偏移 $\pm 0.75, \pm 1.50$ 纹素，全部经过 `uv_safe` 上限钳制），输出 `vec3(H_core, mu_Y, mad_4x)`；
  - `Pass 0C`：对 `Stats320.rg` 执行更宽跨度的 9-Tap 高斯扩散（偏移 $\pm 1.25, \pm 2.50$ 纹素，同样经 `uv_safe` 钳制），`.r` 输出宽域红晕 `H_wide`（等效 4K 下 $48 \sim 55\text{\ px}$ 散射半径），`.g` 输出 9 点局部最大值 `max(s0.g, max(...))` 作为 `Y_local_max` 供后续 M4a 直接采样。

#### 4. 单步验收标准

- 切换 `16:9 -> 65:24 XPAN` 对着顶边强光灯具拍摄，XPAN 上边缘干净利落，**零旧画幅残留脏高光渗入**，且点光源红晕保持标准正圆形；
- 4 槽位 Timer Query 与 DevEco GPU Profiler 核验：三级金字塔（`Pass 0A + 0B + 0C`）总耗时 **$< 0.8\text{\ ms}$**（马良实测预期 $0.35 \sim 0.55\text{\ ms}$）。

---

### Step 5（Day 7 $\sim$ 8）：Pass 1 马良混合精度无 `pow` 主渲染、原生 Buffer 靶面与 Pass 2 显微镜上屏

#### 1. 新建/修改文件清单

- **完善** `entry/src/main/cpp/surface/preview_target.h` / `.cpp`
- **完善** `entry/src/main/cpp/gpu/gles32/gles32_backend.h` / `.cpp`（含基于 `OH_NativeBuffer_Alloc` 的 `LocalFboEncodeSink`）
- **新建** `entry/src/main/cpp/gpu/gles32/shaders/shader_pass1_main4k.h`
- **新建** `entry/src/main/cpp/gpu/gles32/shaders/shader_pass2_tent_blit.h`
- **完善** `entry/src/main/cpp/core/render_pipeline.h` / `.cpp`

#### 2. 开发目的

落地吃满马良 FP16 双发射 ALU 红利、零 SFU `pow()` 瓶颈、零高光 `NaN` 越界的生产级 `Pass 1`，用真实 `OHNativeWindowBuffer` 模拟录制靶面，并在 `Pass 2` 集成 4-Tap Tent 滤波、全动态阔屏视口、Split-Wipe 滑动对比与 $8\times$ 像素放大镜。

#### 3. 核心工程与着色器定稿规范

- **宽银幕画幅方向与双态 FBO 规范（`LocalFboEncodeSink`）**：
  
  - **画幅产品几何契约**：`16:9`（$3840 \times 2160$）、`2.35:1`（$3840 \times 1632$）与 `65:24 XPAN`（$3840 \times 1416$）定义为沿**传感器原生 $3840$ 长边横置电影画幅门（Cinema Gate）**裁切（横握手机呈现经典超宽银幕 XPAN；竖握手机若开启 XPAN 仍保持传感器长边裁切并在旋转后居中显示，与专业电影机逻辑一致，Pass 1 FBO 永远满足 `width > height`）。
  - `LocalFboEncodeSink` 使用 `OH_NativeBuffer_Alloc`（`width = 3840, height = H_active, format = NATIVEBUFFER_PIXEL_FMT_RGBA_8888, usage = NATIVEBUFFER_USAGE_HW_RENDER | NATIVEBUFFER_USAGE_HW_TEXTURE`）分配 2 块原生 Buffer 乒乓轮转绑至 `m_fbo4K`，在 M2 提前 100% 验证硬件块压缩写带宽。

- **Pass 1 终极定稿着色器（含全部马良 FP16 / 去 `pow` / 防 `NaN` / TPDF / Split-Wipe 优化，`shader_pass1_main4k.h`）**：
  
  ```glsl
  #version 320 es
  #ifdef USE_OES_SAMPLER
  #extension GL_OES_EGL_image_external_essl3 : require
  #else
  #extension GL_EXT_texture_norm16 : enable
  #endif
  precision mediump float; // 默认全面开启马良 FP16 双倍吞吐，仅坐标与关键差值显式声明 highp！
  
  layout(location = 0) in highp vec2 v_uv;          // 当前裁剪后 Pass 1 FBO 归一化坐标 [0, 1]^2
  layout(location = 0) out mediump vec4 out_Color;
  
  #ifdef USE_OES_SAMPLER
  layout(binding = 0) uniform mediump samplerExternalOES u_TexCamOES;
  uniform mediump vec2 u_OesCalibScaleOffset;       // 默认 (1.0, 0.0)
  #else
  layout(binding = 0) uniform mediump sampler2D u_TexY;
  layout(binding = 1) uniform mediump sampler2D u_TexUV;
  uniform mediump vec2 u_YRangeScaleOffset;
  uniform mediump vec2 u_UVRangeCenterScale;
  uniform int          u_SwapUV;
  #endif
  
  layout(binding = 2) uniform mediump sampler2D u_Stats320Tex;  // Pass 0B: (H_core, mu_Y, 4*sigma_MAD)
  layout(binding = 3) uniform mediump sampler3D u_FilmLut3D;    // 33^3 RGBA16F
  layout(binding = 4) uniform lowp    sampler2D u_BlueNoiseTex; // 64x64 RG8 常驻 L1 Cache
  layout(binding = 5) uniform mediump sampler2D u_Halo160Tex;   // Pass 0C: .r = H_wide
  
  uniform highp   vec4  u_CamCropScaleOffset; // 映射至传感器有效区的轴对齐变换
  uniform highp   vec2  u_SensorCropRatio;    // 相对未裁切 16:9 像场的比例: 16:9=(1,1), XPAN=(1, 1416/2160)
  uniform highp   vec2  u_SourceTexelSize;    // RECORDING: (1/3840, 1/2160); IDLE: (1/1920, 1/1080)
  uniform highp   vec2  u_Pyr320UvScale;      // 有效子视口比例，如 XPAN 下为 (1.0, 118.0/180.0)
  uniform highp   vec2  u_Pyr320TexelSize;    // (1.0/320.0, 1.0/180.0)
  uniform highp   vec2  u_Pyr160UvScale;      // 如 XPAN 下为 (1.0, 59.0/90.0)
  uniform highp   vec2  u_Pyr160TexelSize;    // (1.0/160.0, 1.0/90.0)
  uniform highp   vec2  u_GrainGridSize;      // 16:9=(1920,1080), 2.35:1=(1920,816), XPAN=(1920,708)
  uniform highp   vec2  u_GoldenOffset;
  uniform highp   ivec2 u_GoldenOffsetPx;     // [0..63] 帧随机像素整数偏移
  
  uniform mediump vec4  u_YuvToRgbCoeffs;     // (R_Cr, G_Cb, G_Cr, B_Cb) 精确互逆常数
  uniform mediump vec3  u_LumaWeights;
  uniform mediump float u_k_desharp_iso;
  uniform mediump float u_mu_overshoot;       // 0.035
  uniform mediump float u_sigma_overshoot;    // 0.025
  uniform mediump float u_k_body_iso;
  uniform mediump float u_shadow_floor_iso;   // 0.04 ~ 0.14
  uniform mediump float u_sigma_mid;          // 0.08
  uniform mediump float u_sigma_edge_x4;      // 0.14
  uniform mediump float u_eta_halo;
  uniform highp   float u_HlgDampRate;        // 默认 8.0
  uniform mediump float u_k_vignette;         // 0.18
  uniform mediump float u_sigma_grain;
  uniform mediump float u_sigma_grain_mask_x4;// 0.20
  uniform mediump float u_DitherScale8Bit;    // 1.0 / 255.0
  uniform highp   float u_SplitWipeX;         // 调试原片对比线: <=0 关闭(全渲染), (0,1) 左原片右成片
  
  // 零越界 NaN 风险的无分支四面体查表
  mediump vec3 sampleLutTetrahedral(mediump sampler3D lut, mediump vec3 rgb) {
      const highp float N = 33.0;
      highp vec3 p    = clamp(highp vec3(rgb), 0.0, 1.0) * (N - 1.0);
      highp vec3 idx0 = min(floor(p), vec3(N - 2.0)); // 严格锁死 [0, 31]，确保 idx0 + 1 <= 32 永不越界！
      mediump vec3 f  = mediump vec3(p - idx0);
      ivec3 i0        = ivec3(idx0);
  
      mediump vec3 g  = step(f.gbr, f.rgb);
      ivec3 v1 = ivec3(vec3(g.x * (1.0 - g.z), g.y * (1.0 - g.x), g.z * (1.0 - g.y)));
      ivec3 v2 = ivec3(vec3(max(g.x, 1.0 - g.z), max(g.y, 1.0 - g.x), max(g.z, 1.0 - g.y)));
  
      mediump float f_max = max(max(f.r, f.g), f.b);
      mediump float f_min = min(min(f.r, f.g), f.b);
      mediump float f_mid = (f.r + f.g + f.b) - f_max - f_min;
  
      mediump vec3 c0 = texelFetch(lut, i0,      0).rgb;
      mediump vec3 c1 = texelFetch(lut, i0 + v1, 0).rgb;
      mediump vec3 c2 = texelFetch(lut, i0 + v2, 0).rgb;
      mediump vec3 c3 = texelFetch(lut, i0 + 1,  0).rgb;
  
      return (1.0 - f_max) * c0 + (f_max - f_mid) * c1 + (f_mid - f_min) * c2 + f_min * c3;
  }
  
  mediump float sampleLumaAt(highp vec2 uv_s) {
  #ifdef USE_OES_SAMPLER
      mediump vec3 rgb = clamp(texture(u_TexCamOES, uv_s).rgb * u_OesCalibScaleOffset.x + u_OesCalibScaleOffset.y, 0.0, 1.0);
      return dot(rgb, u_LumaWeights);
  #else
      return clamp(texture(u_TexY, uv_s).r * u_YRangeScaleOffset.x + u_YRangeScaleOffset.y, 0.0, 1.0);
  #endif
  }
  
  void main() {
      // 0. 始终基于裁剪前 16:9 完整镜头物理像场计算径向距离 r^2 (切 XPAN 四角暗角绝不异常变重)
      highp vec2 uv_16_9  = vec2(0.5) + (v_uv - vec2(0.5)) * u_SensorCropRatio;
      highp vec2 d_center = (uv_16_9 - vec2(0.5)) * vec2(16.0 / 9.0, 1.0) * 0.65;
      mediump float r2    = mediump float(dot(d_center, d_center));
  
      // 1. 传感器空间中心采样 + 4-Tap L1 旋转网格微偏移采样
      highp vec2 uv_c = v_uv * u_CamCropScaleOffset.xy + u_CamCropScaleOffset.zw;
      mediump float Y_0;
      mediump vec2  UV_0;
      mediump vec3  raw_rgb_0;
  #ifdef USE_OES_SAMPLER
      raw_rgb_0 = clamp(texture(u_TexCamOES, uv_c).rgb * u_OesCalibScaleOffset.x + u_OesCalibScaleOffset.y, 0.0, 1.0);
      Y_0    = dot(raw_rgb_0, u_LumaWeights);
      UV_0.x = (raw_rgb_0.b - Y_0) / u_YuvToRgbCoeffs.w; // Cb
      UV_0.y = (raw_rgb_0.r - Y_0) / u_YuvToRgbCoeffs.x; // Cr
  #else
      Y_0 = clamp(texture(u_TexY, uv_c).r * u_YRangeScaleOffset.x + u_YRangeScaleOffset.y, 0.0, 1.0);
      mediump vec2 uv_raw = texture(u_TexUV, uv_c).rg;
      if (u_SwapUV == 1) uv_raw = uv_raw.yx;
      UV_0 = (uv_raw - vec2(u_UVRangeCenterScale.x)) * u_UVRangeCenterScale.y;
      raw_rgb_0 = clamp(vec3(Y_0 + u_YuvToRgbCoeffs.x * UV_0.y,
                             Y_0 + u_YuvToRgbCoeffs.y * UV_0.x + u_YuvToRgbCoeffs.z * UV_0.y,
                             Y_0 + u_YuvToRgbCoeffs.w * UV_0.x), 0.0, 1.0);
  #endif
  
      // Split-Wipe 调试对比左半屏：直接走无空间风格化的纯净查表对照原片ISP白边与扁平感
      if (u_SplitWipeX > 0.0 && v_uv.x < u_SplitWipeX) {
          mediump vec3 c_ref = sampleLutTetrahedral(u_FilmLut3D, raw_rgb_0);
          out_Color = vec4(c_ref, 1.0);
          return;
      }
  
      highp vec2 d_uv1 = vec2( 0.375,  0.875) * u_SourceTexelSize;
      highp vec2 d_uv2 = vec2(-0.875,  0.375) * u_SourceTexelSize;
      mediump float Y_high_avg = 0.25 * (
          sampleLumaAt(uv_c + d_uv1) + sampleLumaAt(uv_c - d_uv1) +
          sampleLumaAt(uv_c + d_uv2) + sampleLumaAt(uv_c - d_uv2)
      );
  
      // 2. 高频数码白边剥离 + 径向光学微柔化
      mediump float dY_high   = Y_0 - Y_high_avg;
      mediump float z_halo    = (abs(dY_high) - u_mu_overshoot) / u_sigma_overshoot;
      mediump float dY_desharp = -(u_k_desharp_iso * (1.0 + 0.55 * r2)) * exp(-z_halo * z_halo) * dY_high;
  
      // 3. 安全上限钳制采样三级金字塔 + 逆 LTM 重塑
      highp vec2 uv_320 = clamp(v_uv * u_Pyr320UvScale, 0.5 * u_Pyr320TexelSize, u_Pyr320UvScale - 0.5 * u_Pyr320TexelSize);
      highp vec2 uv_160 = clamp(v_uv * u_Pyr160UvScale, 0.5 * u_Pyr160TexelSize, u_Pyr160UvScale - 0.5 * u_Pyr160TexelSize);
      mediump vec3  stats320  = texture(u_Stats320Tex, uv_320).rgb;
      mediump float H_wide    = texture(u_Halo160Tex,  uv_160).r;
      mediump float H_dual    = 0.35 * stats320.r + 0.65 * H_wide; // 双高斯核 (紧致核 + 55px 宽尾)
      mediump float mu_Y      = stats320.g;
      mediump float sigma_MAD = stats320.b;
  
      mediump float dY_mid     = Y_0 - mu_Y;
      mediump float soft_dY    = dY_mid / (1.0 + abs(dY_mid) / u_sigma_mid);
      mediump float edge_ratio = sigma_MAD / u_sigma_edge_x4;
      mediump float dY_sculpt  = u_k_body_iso
                               * smoothstep(u_shadow_floor_iso, u_shadow_floor_iso + 0.22, Y_0)
                               * soft_dY / (1.0 + edge_ratio * edge_ratio);
  
      // 4. Pre-LUT cos^4 物理暗角 + 帕德有理逼近色度缩放 (彻底消灭 pow(r, 0.65) SFU 瓶颈！)
      mediump float v_denom    = 1.0 + u_k_vignette * r2;
      mediump float Y_sculpted = clamp((Y_0 + dY_desharp + dY_sculpt) / (v_denom * v_denom), 0.0, 1.0);
      mediump float rc         = clamp(mediump float(highp float(Y_sculpted) / max(highp float(Y_0), 1e-3)), 0.2, 2.5);
      mediump float chroma_sc  = (rc * (0.675 + 0.325 * rc)) / (0.325 + 0.675 * rc); // f(1)=1, f'(1)=0.65
      mediump vec2  UV_sculpt  = UV_0 * chroma_sc;
  
      mediump vec3 c_hlg = clamp(vec3(
          Y_sculpted + u_YuvToRgbCoeffs.x * UV_sculpt.y,
          Y_sculpted + u_YuvToRgbCoeffs.y * UV_sculpt.x + u_YuvToRgbCoeffs.z * UV_sculpt.y,
          Y_sculpted + u_YuvToRgbCoeffs.w * UV_sculpt.x
      ), 0.0, 1.0);
  
      // 5. exp2() HLG 雅可比指数阻尼注入双核物理红晕
      highp   float hlg_excess = max(0.0, highp float(Y_sculpted) - 0.45);
      mediump float w_hlg_damp = mediump float(exp2(-u_HlgDampRate * hlg_excess));
      mediump vec3  c_halo     = (H_dual * u_eta_halo * w_hlg_damp) * vec3(1.00, 0.32, 0.06);
      mediump vec3  c_pre_lut  = clamp(c_hlg + (vec3(1.0) - c_hlg) * c_halo, 0.0, 1.0);
  
      // 6. 33^3 无分支四面体查表
      mediump vec3 c_graded = sampleLutTetrahedral(u_FilmLut3D, c_pre_lut);
  
      // 7. 无 pow 四次多项式银盐颗粒包络 + 原生 4K 像素级双通道 TPDF 三角微抖动 (零分支融合)
      mediump float Y_g         = dot(c_graded, vec3(0.2126, 0.7152, 0.0722));
      mediump float t_g         = Y_g * (1.0 - Y_g);
      mediump float w_grain_env = 4.0 * t_g * (1.15 - 0.30 * Y_g);
      mediump float mask_ratio  = sigma_MAD / u_sigma_grain_mask_x4;
      mediump float grain_amp   = u_sigma_grain * w_grain_env / (1.0 + mask_ratio * mask_ratio);
  
      highp   vec2  grain_uv    = (floor(v_uv * u_GrainGridSize) + 0.5) / 64.0 + u_GoldenOffset;
      mediump float grain_n     = texture(u_BlueNoiseTex, grain_uv).r - 0.5;
  
      // 始终用 8KB RG8 双通道叠加原生像素级 TPDF 三角分布微抖动，彻底粉碎天空与暗部 8-bit 色带
      ivec2         dither_coord = (ivec2(gl_FragCoord.xy) + u_GoldenOffsetPx) & 63;
      mediump vec2  bn_rg        = texelFetch(u_BlueNoiseTex, dither_coord, 0).rg;
      mediump float tpdf_dither  = (bn_rg.r - bn_rg.g) * u_DitherScale8Bit;
  
      mediump vec3  c_final = clamp(c_graded + grain_amp * grain_n + tpdf_dither, 0.0, 1.0);
      if (u_SplitWipeX > 0.0 && abs(v_uv.x - u_SplitWipeX) < 0.0015) {
          c_final = vec3(0.92, 0.12, 0.12); // Split-Wipe 1px 徕卡红分割指示线
      }
      out_Color = vec4(c_final, 1.0);
  }
  ```

- **Pass 2 抗摩尔纹上屏、阔屏动态视口与单兵显微镜工具（`shader_pass2_tent_blit.h`）**：
  
  1. **动态 Aspect-Fit 视口与 HWC 保活**：根据净旋转角 $\theta_{\text{disp}} \in \{0^\circ, 90^\circ, 180^\circ, 270^\circ\}$ 与 `XComponent` 物理像素宽高（原生适配 `16:9.5` 阔屏与常规直板），先全屏 `glClearColor(0, 0, 0, 1.0f)` 纯黑不透明清屏，再切居中视口执行 **4-Tap 双线性 Tent 滤波（偏移 $\pm 0.75$ 纹素）**。
  2. **内置 $8\times$ 最近邻像素放大镜（Pixel Loupe）与顶部 4px 帧遥测色块条**：
     - 当 `u_EnablePixelLoupe == 1` 时，在屏幕中心小窗对焦点坐标 `u_LoupeFocusUv` 直接使用 `texelFetch` 执行 $8\times$ 无插值放大，手机肉眼即可看清高光是否零坏点、8-bit 天空是否零色带；
     - 当 `u_ShowTelemetryBar == 1` 时，在屏幕顶边 `gl_FragCoord.y < 4.0` 绘制三格状态码（第 1 格绿=`P010` / 蓝=`NV12` / 品红=防闪帧拦截中；第 2 格绿/黄/红反映帧耗时水位），支持用慢动作视频帧级核验状态机切换。

#### 4. 单步验收标准

- 开启 Split-Wipe 左右滑动对比：右侧成片相比左侧原片 ISP 锐化白边消失、面部立体通透；开启 $8\times$ 放大镜对准高光灯芯确认无任何 `NaN` 黑点或品红噪点；
- 对着纱窗与斜线建筑轻微晃动，Pass 2 画面零摩尔纹；`RECORDING` 4K 60fps 态下即使模拟屏幕限频至 30Hz，编码靶面依然维持 60fps 满帧吞吐。

---

### Step 6（Day 8.5 $\sim$ 9）：N-API 全量契约贯通、HWC 合规 Debug HUD 与千帧封板验收

#### 1. 新建/完善文件清单

- `entry/src/main/cpp/napi/engine_napi_bridge.cpp`
- `entry/src/main/ets/bridge/liblutengine/index.d.ts`
- `entry/src/main/ets/bridge/NativeEngineBridge.ets`
- `entry/src/main/ets/pages/ViewfinderPage.ets`

#### 2. 开发目的

补齐与 M1 `ColorCalibrationConfig` 完全对齐的 N-API 控制面契约，集成不破坏 DPU HWC 直通的极简调参 HUD，完成千帧句柄/显存泄漏压测与双模式全门禁封板。

#### 3. 核心接口契约（`liblutengine/index.d.ts`）

```ts
# 节点 M2 开发指导书：三级双流状态机与空间三频段 GPU 渲染引擎（v5.2 定稿版）

> **文档状态**：红蓝终审封板基线（兼容「M0 探针融合推进」与「M3 编码器后置解耦」模式）  
> **对齐基线**：《鸿蒙原生 Real-Time LUT 影像引擎技术架构书（v5.1）》、《ArkTS + NDK C++ 工程目录结构与核心模块职责说明文档（v5.1）》、《项目节点安排与分模块独立开发路线图（v5.1）》、《节点 M1 开发指导书（v5.1）》  
> **架构勘误同步声明**：原 v5.1 架构书将 `GL_R11F_G11F_B10F`（实际 $4\text{ Bytes/pixel}$）误按 $1\text{ Byte/pixel}$ 估算为 $632\text{ KB}$（$960\times 540 + 480\times 270$ 裸大小实为 $2.47\text{ MB}$，且 4K 下物理红晕支撑半径仅约 $13.5\text{ px}$）。本指导书正式将其修正为 **$640\times 360 \rightarrow 320\times 180 \rightarrow 160\times 90$（`GL_R16F`，仅 $28.1\text{ KiB}$）三级双核微金字塔**（裸大小合计 $1.15\text{ MB}$，AFBC 压缩态约 $600\text{ KB}$ 真驻留马良 L2 Cache，物理双核红晕半径达 $54\text{ px}$）。后续节点 M4a 涉及金字塔尺寸处均以此为准。  
> **开发角色**：阶段 B —— GPU 渲染工程师（专注硬件同步、三级双流状态机与四级着色器管线，严禁混入音视频编码与重型 UI 逻辑）  
> **运行与验证环境**：HarmonyOS 6.1.1+（API 24+，兼容 API 26+），DevEco Studio Stage 模型，C++17 NDK（仅编译 `arm64-v8a`），1 台主力纯血鸿蒙真机（同时跑通满血 10-bit `P010` 与 `forceTierBMock` 8-bit `NV12` 降级双模式）  
> **预计工期**：$8 \sim 9$ 个有效工作日（Step 1 $\sim$ Step 6 逐层亮屏锁死）

---

## 一、 上下游解耦边界与 M0 自适应双路径契约

为确保单兵开发在 M2 阶段**一次编译点亮、零返工**，动工前首先锁定 M2 与前置节点（M0/M1）及后置节点（M3/M4/M5）的硬性工程边界。

### 1. 统一相机消费模型与双采样路径契约（吸收 M0 探针）

1. **废除 `UpdateSurfaceImage` 混用，全盘统一 `OH_ConsumerSurface_Create()`**：
   - 鸿蒙官方契约严禁在同一 `OH_NativeImage` 实例上混用 `UpdateSurfaceImage` 与 `AcquireNativeWindowBuffer`。
   - `1080p Preview` 与 `4K Video` 双路输入全部采用 **`OH_ConsumerSurface_Create()`** 创建纯消费端实例，所有 `AcquireNativeWindowBuffer / ReleaseNativeWindowBuffer`（含正常渲染、Dummy Drain 空消费与取消预热排空）**统一收口至 T2 渲染线程串行执行**，彻底根除跨线程槽位竞态。
2. **双采样路径优先级（Day 2 首日保底主路 + 进阶可选路）**：

| 采样路径分支 | 绑定目标与硬件行为 | 定位与启用条件 | 核心工程防呆措施 |
| :--- | :--- | :--- | :--- |
| **路径 A（默认主路）：`EGLImage + samplerExternalOES`** | `OHNativeWindowBuffer*` 经 LRU 缓存池创建 `EGLImageKHR` 绑定至 `GL_TEXTURE_EXTERNAL_OES` | **首日默认必通主路**。100% 保活海思马良（Maleoon）TPU 原生直读 **HEBC/AFBC 无损块压缩**，硬件硬化电路自动完成 Limited-to-Full 与 YUV$\rightarrow$RGB。 | 1. **严禁叠加 `u_YRangeScaleOffset`**（防双重拉伸导致暗部死黑），独立设置默认 $(1.0, 0.0)$ 的 `u_OesCalibScaleOffset`；<br>2. CPU 端剥离 `TransformMatrixV2` 中的 $90^\circ/270^\circ$ 旋转分量，仅保留纯轴对齐裁剪 `u_CamCropScaleOffset`，死保光栅行序读取；<br>3. Pass 1 采用线性代数恒等式直接完成色度缩放，零 UV 往返转换误差；<br>4. Step 2 用 `fract(Y * 64.0)` 条纹探针量化验明真 10-bit 精度。 |
| **路径 B（进阶备选）：`Y/UV Dual-Plane`** | 平面 0：`GL_R16_EXT` / `GL_R8`<br>平面 1：`GL_RG16_EXT` / `GL_RG8` | 仅当真机探测同时支持 `EGL_EXT_image_dma_buf_import_modifiers` 与 `GL_EXT_texture_norm16` 且 GPU Profiler 确认未触发 HEBC 隐式解压时启用。 | 1. 由 Shader 执行精确 `P010` MSB `UNORM16` 与 `NV12` Limited-to-Full 归一化；<br>2. 由 `BufferAuditor` 自动识别 `NV21 (YCrCb)` 下发 `u_SwapUV = 1` 防红蓝反相。 |

### 2. 与 M3 / M4 / M5 的后置解耦桩（明确“不做什么”）

1. **彻底解耦 M3（录制编码层）—— `IEncodeSurfaceSink` + 15 行 `dlopen` VPE 探针**：
   - M2 绝不引入 VPE、`OH_AVCodec`、`OHAudio` 或 `MP4Muxer` 头文件；仅在 Step 2 用 15 行 `dlopen("libvideo_processing.so", RTLD_NOW)` 动态验证真机 VPE 实例可创建性，补齐 M0 探针闭环。
   - 抽象 `IEncodeSurfaceSink` 接口：M2 默认挂载 **`LocalFboEncodeSink`**——内部通过 `OH_NativeBuffer_Alloc`（`HW_RENDER | HW_TEXTURE`，不带 `CPU_READ`）分配 2 块原生 4K 硬件缓冲，并经 **`OH_NativeWindow_CreateNativeWindowBufferFromNativeBuffer`** 包装为合法 `OHNativeWindowBuffer*` 乒乓轮转，100% 模拟 M3 真实外部 AFBC/HEBC 内存压缩带宽。M3 仅需实现 `VpeWindowEncodeSink` 替换该实例，M2 着色器与渲染主循环 **0 行修改**。
2. **解耦 M4（高光 AE 与传感器帧联动）**：
   - 不实现 15fps 直方图计算（留至 M4a）；`Pass 0C` 保持纯粹单通道 `GL_R16F` 宽域红晕职责。
   - `OpticalModulator` 完整落地色彩矩阵、标定参数透传、红枫 `CCT` 死区防抖唤醒（$\Delta \text{CCT} \ge 150\text{ K}$ 且间隔 $\ge 200\text{ ms}$ 才唤醒 T3，`isRec == true` 时完全锁死）以及 ISO/焦距阻尼公式（M4b 前默认以基准值 `iso = 100, focusDistM = 2.0f, cctK = 5500.0f` 运行）。
3. **解耦 M5（松下 S9 极简 UI）与全动态视口适配**：
   - 仅构建扁平不透明 **Debug HUD**（禁用 `backdropBlur` 死保 DPU HWC 直通），暴露双底片切换、三级状态触发、M1 标定参数滑杆及 **Split-Wipe 分屏对比 / $8\times$ 像素放大镜**。
   - `PreviewTarget` 全动态计算任意物理屏幕宽高（原生适配 `16:9.5` 阔直屏、`20:9` 直板与折叠屏）下的 `16:9`、`2.35:1`、`65:24 (XPAN)` 居中视口。

---

## 二、 目录结构、并发拓扑与零气泡双栅栏时序

### 1. M2 精确新增/实现文件树

```text
RealtimeLutCamera/
├── entry/src/main/
│   ├── resources/rawfile/
│   │   ├── builtin_luts/                     # [放入 2 款测试 .cube: 1 个 V-Log Base + 1 个 Look 709]
│   │   └── textures/
│   │       └── blue_noise_64x64.bin          # [Step 3 新建] 8192 Bytes (64x64 GL_RG8 独立双通道蓝噪声)
│   │
│   ├── ets/
│   │   ├── model/                            # [Step 2 新建] 数据契约模型
│   │   │   ├── CapabilityMatrix.ets
│   │   │   ├── DeviceTierProfile.ets
│   │   │   ├── LutRecipe.ets
│   │   │   └── RecordConfig.ets
│   │   ├── camera/                           # [Step 2 新建] 硬件探测 + 双流预配会话管理
│   │   │   ├── CapabilityProbe.ets
│   │   │   ├── DeviceTierPolicy.ets          # 内置 forceTierBMock 软开关
│   │   │   └── CameraSessionMgr.ets          # 含 PREWARM->IDLE 滑出取消与超时保护
│   │   ├── bridge/                           # [Step 6 新建] N-API 类型安全薄封装
│   │   │   ├── NativeEngineBridge.ets
│   │   │   └── liblutengine/index.d.ts
│   │   └── pages/
│   │       └── ViewfinderPage.ets            # [Step 1 骨架 -> Step 6 挂载 HWC 合规 Debug HUD]
│   │
│   └── cpp/
│       ├── CMakeLists.txt                    # [Step 1 新建] 链接 M1 color 静态库与鸿蒙图形/VSync NDK
│       ├── color/                            # [M1 已交付] 静态链接 (同步确认 tetrahedral_ref 边界钳制)
│       ├── core/                             # [Step 1/2/3 实现] 线程、三槽无锁交换、状态机与审计
│       │   ├── buffer_auditor.h / .cpp       # Step 1 (区分相机输入告警与自建输出强断言)
│       │   ├── frame_pacer.h / .cpp          # Step 1 (含 OH_NativeVSync 自续订前瞻门控与背压计时)
│       │   ├── render_thread.h / .cpp        # Step 1 (T2 QoS 中核独占事件循环)
│       │   ├── stream_state_machine.h / .cpp # Step 2 (含 PREWARM 取消与 3s 超时看门狗)
│       │   ├── lut_double_buffer.h           # Step 3 (单原子位打包三槽交换 + 硬件格式防闪帧元数据)
│       │   ├── optical_modulator.h / .cpp    # Step 3 (编译期互逆矩阵校验 + Q0.32 R2 序列 + 4槽 UBO 数据)
│       │   └── render_pipeline.h / .cpp      # Step 3 -> Step 5 完整编排 (内聚 T3 烘焙线程与首帧同步初始化)
│       ├── surface/                          # [Step 2/5 实现] 纯消费端双路相机输入与全动态屏幕视口
│       │   ├── camera_dual_input.h / .cpp    # Step 2 (OH_ConsumerSurface_Create + T2 串行 Acquire/Release)
│       │   └── preview_target.h / .cpp       # Step 1 -> Step 5 (1x1 Pbuffer 保活 + 动态旋转与宽银幕视口)
│       ├── gpu/                              # [Step 1/4/5 实现] GLES 3.2 空间三频段渲染后端
│       │   ├── render_backend.h              # Step 1 (IRenderBackend 与 IEncodeSurfaceSink)
│       │   └── gles32/
│       │       ├── egl_context_mgr.h / .cpp  # Step 1 (seqNum 主键容量8缓存池 + 双栅栏 + ProgramBinary缓存)
│       │       ├── micro_pyramid_fbo.h / .cpp# Step 4 (640->320->160 R16F 三级双核微金字塔)
│       │       ├── gles32_backend.h / .cpp   # Step 3 -> Step 5 (4槽环形 std140 UBO + 非侵入测试纹理)
│       │       └── shaders/
│       │           ├── shader_common_ubo.h   # Step 3 (std140 共享常量块定义)
│       │           ├── shader_pass0a_down.h  # Step 4 (640x360: Karis 防闪烁高光 + 4.0*d_640)
│       │           ├── shader_pass0b_down.h  # Step 4 (320x180: 半纹素 9-Tap 核心红晕 + 级联 sigma_MAD)
│       │           ├── shader_pass0c_wide.h  # Step 4 (160x90 GL_R16F: 54px 宽域散射红晕 H_wide)
│       │           ├── shader_pass1_main4k.h # Step 5 (mediump 混合精度 + 帕德有理式 + 纯整数颗粒与 TPDF)
│       │           └── shader_pass2_tent_blit.h # Step 5 (4-Tap Tent + 屏幕 TPDF 微抖动 + 放大镜/遥测条)
│       └── napi/
│           ├── napi_init.cpp                 # Step 1
│           └── engine_napi_bridge.cpp        # Step 6
```

### 2. 海思马良 TBDR 零气泡双栅栏与 `OH_NativeVSync` 前瞻门控时序

针对马良 EGL 驱动“在首次绘制 `FBO 0` 时懒加载触发阻塞式 `dequeueBuffer`”以及“`BufferQueue` 所有权移交铁律”，T2 帧循环严格执行以下**两次干净 `glFlush()` + 硬件 VSync 脉冲前瞻门控**时序：

```text
[T2 渲染线程帧入口: 保持标准 eglSwapInterval(dpy, 1)]
  │
  ├── 1. 串行排空后台流 & 获取当前主驱动相机帧 (AcquireNativeWindowBuffer -> camBuf, camAcquireFd)
  │      └── 校验 camBuf 硬件格式 (P010/NV12) 与当前 3D LUT idtMode 是否精确咬合:
  │          • 若切流期尚未咬合 -> 立即归还 camBuf，直接跳至步骤 4 重绘上一有效帧 FBO (Freeze 防闪屏！)
  │          • 若已咬合 -> WaitReleaseFenceOnGpu(camAcquireFd)，更新当前帧环形 UBO 槽位 (frameIdx & 3)
  │
  ├── 2. 离屏渲染管线 (全程传感器横置光栅行序，每次绑 FBO 必调 glInvalidateFramebuffer):
  │      Pass 0A (640x360) -> Pass 0B (320x180) -> Pass 0C (160x90 R16F)
  │      └── Pass 1: IDLE 态写入 m_fboIdle1080 (GL_RGB10_A2)；RECORDING 态借出 buf4K 写入 m_fbo4K
  │
  ├── 3. 【第 1 次 Flush —— 绑 FBO 0 之前早释放相机，0 次 FBO 0 Tile Reload！】
  │      读取 OH_NativeVSync 脉冲序号判定是否允许触碰 FBO 0 (canPresentToScreen):
  │      • 插入 syncCam = InsertGpuSyncMarker()；若 !canPresentToScreen 且为 RECORDING，同步插入 syncEnc
  │      • 调用 glFlush() -> 立即将离屏 Pass 0/1 Kick 至马良硬件执行！
  │      • 导出 camReleaseFd 并调用 ReleaseNativeWindowBuffer 归还相机 (比等 Pass 2 提前 ~1.8ms 解放 ISP)
  │      • 若 !canPresentToScreen (如 60fps 录遇 30Hz 高温降频屏，物理 VSync 未推进):
  │          直接导出 encAcquireFd 提交 buf4K 给编码靶面 -> 本帧结束！(彻底绕开 FBO 0 懒 dequeueBuffer 阻塞)
  │
  ├── 4. 屏幕预览 Pass (canPresentToScreen == true):
  │      启动上屏全段计时器 -> glBindFramebuffer(GL_FRAMEBUFFER, 0) -> 不透明纯黑清屏 + 子视口 Pass 2
  │
  ├── 5. 【第 2 次 Flush —— eglSwapBuffers 前安全移交编码靶面，0 所有权竞态、0 Tile Reload！】
  │      • 若处于 RECORDING 态: 插入 syncEnc = InsertGpuSyncMarker() -> 调用 glFlush()
  │        -> 导出 encAcquireFd 注入 cameraPtsNs 提交给 IEncodeSurfaceSink (syncEnc 完整保护 Pass 2 只读采样！)
  │      • (因之后到 Swap 之间 0 条新增 DrawCall，马良驱动绝不生成空 RenderPass 或触发 Tile Reload)
  │
  └── 6. 调用 eglSwapBuffers(dpy, Surface_Screen) -> 停止计时器:
         记录 m_lastSwappedVsyncSeq = curVsync；若 RECORDING 态全段耗时 > 4.0ms，置位下一帧背压轮空 1 次
```

---

## 三、 分步开发执行详单（Step 1 $\sim$ Step 6）

---

### Step 1（Day 1 $\sim$ 1.5）：CMake 合流、`1x1 Pbuffer` 保活上下文、`seqNum` 缓存池与 `OH_NativeVSync` 基座

#### 1. 新建文件清单
- `entry/src/main/cpp/CMakeLists.txt`
- `entry/src/main/cpp/gpu/render_backend.h`
- `entry/src/main/cpp/gpu/gles32/egl_context_mgr.h` / `.cpp`
- `entry/src/main/cpp/core/{buffer_auditor.h, buffer_auditor.cpp, frame_pacer.h, frame_pacer.cpp, render_thread.h, render_thread.cpp}`
- `entry/src/main/cpp/surface/preview_target.h` / `.cpp`
- `entry/src/main/cpp/napi/napi_init.cpp`

#### 2. 开发目的
打通 NDK 编译与 M1 色彩库静态链接，构建具备前后台热拔插抗毁能力（`1x1 Pbuffer` 保活）的单 `EGLContext` 底座、防 ABA 悬垂的 `EGLImage` 缓存池、非阻塞硬件 VSync 脉冲计数器以及分级 `BufferAuditor`。

#### 3. 核心工程与实现规范
- **安全的 CMake 编译选项（`CMakeLists.txt`）**：
  - 校验 `OHOS_ARCH STREQUAL "arm64-v8a"`，编译参数严格设为 **`-O3 -march=armv8.2-a+fp16+dotprod -fno-math-errno -fno-trapping-math`**（**严禁开启 `-ffast-math`**，防止隐式激活 `-ffinite-math-only` 导致 `std::isnan / std::isfinite` 保护被编译器优化失效）。
  - `add_subdirectory(color)` 静态链接 `lut_color_engine`，并同步检查确认 M1 `tetrahedral_ref.cpp` 整数基点已钳制在 `N - 2`；链接系统库：`ace_ndk.z`、`ace_napi.z`、`hilog_ndk.z`、`native_window`、`native_image`、`native_buffer`、`native_vsync`、`rawfile.z`、`qos`、`EGL`、`GLESv3`。
- **`EglContextMgr` 四大基础设施（`egl_context_mgr.h/.cpp`）**：
  1. **`1x1 Pbuffer` 退后台与折叠屏重绑保活**：初始化创建 GLES 3.2 `m_ctx` 时同步创建 $1\times 1$ `m_dummyPbufferSurface` 并首次绑定；`OnSurfaceCreated(win)` 创建 `m_eglSurfaceScreen` 绑定并设置标准 `eglSwapInterval(m_dpy, 1)`；当触发锁屏/退后台/折叠屏切换 `OnSurfaceDestroyed()` 时，立即调用 `eglMakeCurrent(m_dpy, m_dummyPbufferSurface, m_dummyPbufferSurface, m_ctx)` 安全销毁旧窗口 Surface，**100% 保活已烘焙 3D LUT、蓝噪声与编译好的 Shader Program**（稳态帧渲染循环内 `eglMakeCurrent` 调用次数严格断言为 $0$）。
  2. **以内核唯一 `seqNum` 为主键的 `EGLImage` LRU 缓存池（容量 = 8）**：
     - 通过 `uint32_t seqNum = OH_NativeBuffer_GetSeqNum(OH_NativeBuffer_FromNativeWindowBuffer(winBuf))` 作为唯一哈希主键（彻底消除 Buffer 回收后虚拟地址复用的 ABA 误命中风险）。
     - `eglCreateImageKHR(..., EGL_NATIVE_BUFFER_OHOS, winBuf, nullptr)` 内部已自动管理 `dma_buf` 引用计数，外部**严禁重复手动调用 `NativeWindowObjectReference`**。提供 `ClearEglImageCache()` 供切底片、切画幅与停录屏障点显式清池防 ION 显存驻留泄漏。
  3. **双向 Fence 与 `DupFenceFd` 安全封装**：
     ```cpp
     // 多消费者移交时必须先克隆 fd，严禁同一整数 fd 交由两处底层接口关闭
     inline int DupFenceFd(int fd) noexcept { return (fd >= 0) ? ::dup(fd) : -1; }

     void EglContextMgr::WaitReleaseFenceOnGpu(int& inoutFenceFd) noexcept {
         if (inoutFenceFd < 0) return;
         int fd = inoutFenceFd;
         inoutFenceFd = -1;
         EGLint attribs[] = { EGL_SYNC_NATIVE_FENCE_FD_ANDROID, fd, EGL_NONE };
         EGLSyncKHR sync = pfn_eglCreateSyncKHR(m_dpy, EGL_SYNC_NATIVE_FENCE_ANDROID, attribs);
         if (sync != EGL_NO_SYNC_KHR) {
             pfn_eglWaitSyncKHR(m_dpy, sync, 0); // GPU 硬件流等待，CPU 0 阻塞，所有权已移交驱动
             pfn_eglDestroySyncKHR(m_dpy, sync);
         } else {
             ::close(fd); // 仅在创建失败时由 CPU 兜底关闭
         }
     }

     EGLSyncKHR EglContextMgr::InsertGpuSyncMarker() noexcept {
         return pfn_eglCreateSyncKHR(m_dpy, EGL_SYNC_NATIVE_FENCE_ANDROID, nullptr);
     }

     int EglContextMgr::ExportFenceFdAndDestroySync(EGLSyncKHR& inoutSync) noexcept {
         if (inoutSync == EGL_NO_SYNC_KHR) return -1;
         int outFd = pfn_eglDupNativeFenceFDANDROID(m_dpy, inoutSync);
         pfn_eglDestroySyncKHR(m_dpy, inoutSync);
         inoutSync = EGL_NO_SYNC_KHR;
         return outFd;
     }
     ```
  4. **`glProgramBinary` 磁盘缓存（保 M5 冷启动 $< 750\text{ ms}$ 门禁）**：以 `GL_VERSION + GL_RENDERER + Shader 源码 FNV-1a 64-bit Hash` 作为缓存文件名读写应用沙箱 `cacheDir`，二次冷启动着色器链接耗时从 $\sim 150\text{ ms}$ 压至 $< 3\text{ ms}$。
- **`FramePacer` 的 `OH_NativeVSync` 单次触发自续订与防饿死实现（`frame_pacer.h/.cpp`）**：
  ```cpp
  // 鸿蒙 OH_NativeVSync_RequestFrame 为单次触发 (One-Shot)，必须在活跃态回调内自续订！
  void FramePacer::OnHardwareVSync(long long /*timestamp*/, void* data) noexcept {
      auto* self = static_cast<FramePacer*>(data);
      self->m_vsyncSeq.fetch_add(1, std::memory_order_relaxed);
      if (self->m_isActive.load(std::memory_order_relaxed)) {
          OH_NativeVSync_RequestFrame(self->m_nativeVsync, &FramePacer::OnHardwareVSync, self);
      }
  }

  bool FramePacer::CanPresentToScreen(bool isRecording, int64_t cameraPtsNs) noexcept {
      if (!isRecording) return true;
      if (m_skipNextPass2Backpressure) {
          m_skipNextPass2Backpressure = false;
          return false; // 泄压 1 帧排空合成器队列
      }
      uint64_t curVsync = m_vsyncSeq.load(std::memory_order_relaxed);
      // 物理 VSync 已推进，或距上次上屏已超 35ms (防极端丢回调饿死取景器)
      return (curVsync > m_lastSwappedVsyncSeq) || ((cameraPtsNs - m_lastPresentPtsNs) > 35'000'000LL);
  }
  ```
- **`BufferAuditor` 分级审计与 Release 零查错**：
  - **相机输入 Buffer**：若检测到系统 Camera HAL 默认附带 `NATIVEBUFFER_USAGE_CPU_READ`，仅打印一次 `HILOG_WARN` 并记录遥测位，**绝不触发崩溃断言**；
  - **自建 FBO / 编码输出 Buffer**：严格断言 `(usage & NATIVEBUFFER_USAGE_CPU_READ) == 0` 且 `width > height`（0 GPU 旋转）；
  - `GL_CHECK` 宏在 `#ifdef NDEBUG` 下完全展开为空，杜绝 `glGetError()` 打断马良命令合批。

#### 4. 单步验收标准
- 编译安装后 `XComponent` 正常渲染不透明纯色；反复锁屏亮屏、退后台回前台 20 次无黑屏或 `EGL_BAD_SURFACE`，后台状态下 Profiler 确认 `OnHardwareVSync` 停止自续订（0% CPU 空转）。

---

### Step 2（Day 2 $\sim$ 3）：能力探测（含 VPE 动态探针）、纯消费端三级双流状态机与真 10-bit 验身

#### 1. 新建文件清单
- `entry/src/main/ets/model/{CapabilityMatrix.ets, DeviceTierProfile.ets, RecordConfig.ets}`
- `entry/src/main/ets/camera/{CapabilityProbe.ets, DeviceTierPolicy.ets, CameraSessionMgr.ets}`
- `entry/src/main/cpp/core/stream_state_machine.h` / `.cpp`
- `entry/src/main/cpp/surface/camera_dual_input.h` / `.cpp`

#### 2. 开发目的
完成硬件探测（含 `dlopen` VPE 探针与 `forceTierBMock` 降级开关），打通 `OH_ConsumerSurface_Create()` 双流预配、**含 `PREWARM -> IDLE` 取消排空的三级零死锁状态机**、相机矩阵旋转剥离，并用量化条纹验明 `OES` 真 10-bit 精度。

#### 3. 核心工程与实现规范
- **15 行零头文件污染 VPE 探针（合入初始化探测）**：
  ```cpp
  bool ProbeHardwareVpeSupport() noexcept {
      void* handle = ::dlopen("libvideo_processing.so", RTLD_NOW | RTLD_LOCAL);
      if (!handle) return false;
      using CreateFn  = int32_t (*)(void**);
      using DestroyFn = int32_t (*)(void*);
      auto fnCreate  = reinterpret_cast<CreateFn>(::dlsym(handle, "OH_VideoProcessing_Create"));
      auto fnDestroy = reinterpret_cast<DestroyFn>(::dlsym(handle, "OH_VideoProcessing_Destroy"));
      void* instance = nullptr;
      bool ok = (fnCreate && fnDestroy && fnCreate(&instance) == 0 && instance != nullptr);
      if (instance && fnDestroy) fnDestroy(instance);
      ::dlclose(handle);
      return ok;
  }
  ```
- **CameraKit 会话顺序铁律与 `PREWARM -> IDLE` 闭环（`CameraSessionMgr.ets`）**：
  1. 严格遵循：`beginConfig -> addInput -> addOutput(preview1080) -> addOutput(video4K) -> commitConfig() -> setColorSpace(BT2020_HLG_LIMIT / BT709_LIMIT) -> start()`（先 `commitConfig` 再设色域，杜绝 `7400103` 异常）。
  2. **手势取消与超时闭环**：手指按下快门触发 `TOUCH_DOWN_PREWARM`（`videoOutput4K.start()`）；若手指滑出按钮触发 `TouchCancel` 或移出抬起，立即调用 `videoOutput4K.stop()` 并下发 `setStreamState(IDLE)`；C++ `StreamStateMachine` 同时内置 **3.0 秒预热超时看门狗**，防止系统弹窗吞掉手势导致 4K 流后台常驻耗电。
- **纯消费端 `CameraDualInput` 与 T2 串行消费（`camera_dual_input.cpp`）**：
  1. 双路均调用 **`OH_ConsumerSurface_Create()`** 创建，获取 `OHNativeWindow*` 设置 `NATIVEBUFFER_USAGE_HW_TEXTURE` 并导出 `surfaceId`；`OnFrameAvailable` 回调**仅设置原子计数并唤醒 T2**，绝不在回调线程触碰 Buffer。
  2. **T2 线程统一分流与残帧排空**：
     - `kIdle`：排空 `m_img4K` 所有残留尾帧（防下次开录闪出数秒前的“幽灵旧帧”），取 `m_img1080` 最新帧绑定 `EGLImage` 渲染；
     - `kTouchDownPrewarm`：对 `m_img4K` 执行零拷贝排空（`Acquire` 后将 `fenceFd` 原样移交 `ReleaseNativeWindowBuffer`，若返回非 0 则兜底 `::close(fenceFd)`），由 `m_img1080` 继续驱动渲染；
     - `kRecording`：反转主从——对 `m_img1080` 执行零拷贝排空（防 Preview 队列满阻塞 Camera HAL），由 `m_img4K` 唯一驱动全管线！
  3. **剥离 `TransformMatrixV2` 旋转分量（死保光栅行序读取）**：
     - 读取 `OH_NativeImage_GetTransformMatrixV2`（$4\times 4$ 列主序矩阵 `m[16]`）后，在 CPU 端提取有效内容裁剪边界 $(u_{\min}, v_{\min}) \sim (u_{\max}, v_{\max})$，剥离其中的 $90^\circ/270^\circ$ 置换项，生成纯轴对齐 `vec4 u_CamCropScaleOffset = (scaleX, scaleY, offsetX, offsetY)` 交由顶点着色器插值；将传感器物理安装角单独汇入 Pass 2 的 `u_DisplayRotMat`。
  4. **真 10-bit 验身诊断模式**：在直通测试 Shader 中加入开关输出 `fract(Y * 64.0)` 锯齿条纹——对着明暗渐变墙面观察，确认每个条纹带内呈 16 级丝滑过渡（真 10-bit），而非 4 级粗大断层台阶（假 8-bit 偷降）。

#### 4. 单步验收标准
- `hilog` 输出完整硬件探测底牌（含 `vpeSupported: true`）；`fract(Y * 64.0)` 验证 10-bit `P010` 通路无隐式 8-bit 截断；
- 连续混合压测 `IDLE -> PREWARM -> IDLE（滑开取消）` 与 `IDLE -> PREWARM -> RECORDING -> IDLE` 各 50 次，0 死锁、0 幽灵残帧、0 `fd` 泄漏。

---

### Step 3（Day 4）：单原子三槽无锁交换、防闪帧咬合屏障、4 槽环形 UBO 与 8KB 蓝噪声

#### 1. 新建文件清单
- `entry/src/main/cpp/core/{lut_double_buffer.h, optical_modulator.h, optical_modulator.cpp, render_pipeline.h, render_pipeline.cpp}`
- `entry/src/main/cpp/gpu/gles32/shaders/shader_common_ubo.h`
- `entry/src/main/resources/rawfile/textures/blue_noise_64x64.bin`

#### 2. 开发目的
集成 M1 `LutBaker33` 至 T3 异步线程，用**单原子位打包三槽协议**消除高频并发回退，建立 Frame 0 同步初始化与**底片格式精确咬合防闪帧屏障**，落地 4 槽位环形 `std140` UBO 与 $Q0.32$ 定点二维 $R_2$ 序列。

#### 3. 核心工程与实现规范
- **单原子脏位打包三槽无锁交换（`lut_double_buffer.h`）**：
  ```cpp
  struct BakedLutSlot {
      alignas(64) color::BakedLut33 lutData;
      color::IdtBaseplateMode idtMode = color::IdtBaseplateMode::kMaster10BitHlg;
      uint64_t recipeSeq = 0;
  };

  class LutTripleSwapBuffer {
  public:
      BakedLutSlot& AcquireWriteSlot() noexcept { return m_slots[m_writeIdx]; }

      // T3 烘焙完成后发布：单条原子 RMW 同时更新中转索引并置位 kNewDataBit (0x80)
      void PublishWrittenSlot() noexcept {
          int prev = m_readyState.exchange(m_writeIdx | kNewDataBit, std::memory_order_acq_rel);
          m_writeIdx = prev & kIndexMask;
      }

      // T2 每帧开头调用：无新数据时 0 次 RMW、0 次纹理上传；有新数据时单指令原子换槽并清脏位
      bool AcquireLatestSlotIfUpdated(const BakedLutSlot*& outSlot) noexcept {
          int cur = m_readyState.load(std::memory_order_acquire);
          if ((cur & kNewDataBit) == 0) {
              outSlot = &m_slots[m_readIdx];
              return false;
          }
          int swapped = m_readyState.exchange(m_readIdx, std::memory_order_acq_rel);
          m_readIdx = swapped & kIndexMask;
          outSlot = &m_slots[m_readIdx];
          return true;
      }
  private:
      static constexpr int kNewDataBit = 0x80;
      static constexpr int kIndexMask  = 0x03;
      BakedLutSlot m_slots[3];
      int m_writeIdx = 0;
      int m_readIdx  = 2;
      std::atomic<int> m_readyState{ 1 }; // 初始中转槽为 1，无脏位
  };
  ```
- **首帧零黑屏初始化与双底片切换防闪帧屏障（`RenderPipeline`）**：
  1. `initEngine` 阶段在 CPU 同步耗时 $< 1.0\text{ ms}$ 烘焙默认首套 LUT 上传至 `m_texLut3D`，杜绝冷启动首帧采样全零纹理闪黑屏；
  2. 当用户在“大师 10-bit（`P010`）”与“极寒 8-bit（`NV12`）”间切换时，T2 比对当前帧 `camBuf` 的真实硬件像素格式与当前已生效 `m_activeLutIdtMode`：在相机流重启过渡的 $1 \sim 3$ 帧未对齐窗口内，立即释放不匹配的 `camBuf` 并保持屏幕显示上一有效帧（**Freeze Last Valid Frame**），彻底消灭切流瞬间的品红/过曝闪屏。
- **`OpticalModulator` 编译期互逆常数、$Q0.32$ 定点 $R_2$ 序列与 4 槽环形 UBO**：
  1. **严格互逆色彩常数校验**：固化 `BT.2020 NCL`（$Y = 0.2627 R' + 0.6780 G' + 0.0593 B'$, $B'-Y'=1.8814 Cb$, $R'-Y'=1.4746 Cr$）与 `BT.709`（$Y = 0.2126 R' + 0.7152 G' + 0.0722 B'$, $B'-Y'=1.8556 Cb$, $R'-Y'=1.5748 Cr$），加 `static_assert` 校验权重和精确等于 $1.0$。
  2. **永不退化的 $Q0.32$ 定点二维 $R_2$ 低差异序列（彻底取代浮点 `u_GoldenOffset`）**：
     ```cpp
     // 2^32 * 0.7548776662 与 2^32 * 0.5698402910 (奇数步长，2^32 帧不重复，100% 遍历全部 4096 个二维相位)
     m_r2PhaseX += 3242174889u;
     m_r2PhaseY += 2447445413u;
     ubo.goldenOffsetAndFlags.x = static_cast<int32_t>(m_r2PhaseX >> 26); // [0..63]
     ubo.goldenOffsetAndFlags.y = static_cast<int32_t>(m_r2PhaseY >> 26); // [0..63]
     ```
  3. **4 槽位环形 `std140` UBO（`shader_common_ubo.h`）**：结构体全部采用 `vec4 / ivec4 / mat4` 对齐（严禁出现 `vec3` 防跨平台 Padding 错位），预分配 4 个独立 UBO（按 `frameIdx & 3` 轮转调用 `glBindBufferBase(GL_UNIFORM_BUFFER, 0, m_uboRing[slot])` + `glBufferSubData`），吃满马良 Constant Register 突发预取且 **0 次跨帧 Buffer 重命名停顿**。
- **8KB 双通道独立蓝噪声加载**：加载离线生成的 $64\times 64$ `GL_RG8`（通道 R 与通道 G 统计独立，共 $8192\text{ Bytes}$）至纹理单元 4（`GL_NEAREST` + `GL_REPEAT`），常驻 L1 Cache。

#### 4. 单步验收标准
- 真机实时套用双 LUT 正常出图；来回切换 10-bit / 8-bit 底片模式 20 次，过渡平滑、**0 帧品红或过曝闪屏**。

---

### Step 4（Day 5 $\sim$ 6）：真驻留 L2 的三级双核微统计金字塔（`640 -> 320 -> 160`）与 $< 0.8\text{ ms}$ 核验

#### 1. 新建文件清单
- `entry/src/main/cpp/gpu/gles32/micro_pyramid_fbo.h` / `.cpp`
- `entry/src/main/cpp/gpu/gles32/shaders/{shader_pass0a_down.h, shader_pass0b_down.h, shader_pass0c_wide.h}`

#### 2. 开发目的
落地修正后的三级微金字塔（`Pass 0A 640x360` + `Pass 0B 320x180` + `Pass 0C 160x90 GL_R16F`），采用**半纹素双线性交界对齐偏移**与**动态宽银幕 UV 上限钳制**，消灭移动点光源网格闪烁与 XPAN 边缘脏高光渗漏，锁死 $< 0.8\text{ ms}$ GPU 耗时。

#### 3. 核心工程与着色器定稿规范
- **`MicroPyramidFbo` 规格与动态子视口（`micro_pyramid_fbo.cpp`）**：
  - 预分配不可变纹理：
    - `m_tex640`：`glTexStorage2D(GL_TEXTURE_2D, 1, GL_R11F_G11F_B10F, 640, 360)`（裸大小 $900\text{ KiB}$）；
    - `m_tex320`：`glTexStorage2D(GL_TEXTURE_2D, 1, GL_R11F_G11F_B10F, 320, 180)`（裸大小 $225\text{ KiB}$，存核心红晕 `H_core`、均值 `mu_Y`、级联偏差 `4.0 * sigma_MAD`）；
    - `m_tex160Wide`：`glTexStorage2D(GL_TEXTURE_2D, 1, GL_R16F, 160, 90)`（裸大小仅 **$28.125\text{ KiB}$**，专存宽域散射红晕 `H_wide`）。
  - **宽银幕等比缩减视口（保 99% 正圆红晕且再省 $34\%$ 算力）**：在 `XPAN (65:24)` 下，三级 `glViewport` 动态设为 `640x236 -> 320x118 -> 160x59`（有效纵向 UV 比例 `u_ActiveUvScale = (1.0, 236.0/360.0)`）；每次绑定 FBO 必先调用 `glInvalidateFramebuffer` 消除马良 TBDR Tile-Load。
- **Pass 0A 着色器核心逻辑（`shader_pass0a_down.h`）**：
  - `#ifdef USE_OES_SAMPLER` 分支直接读取 `clamp(texture(u_TexCamOES, uv).rgb * u_OesCalibScaleOffset.x + u_OesCalibScaleOffset.y, 0.0, 1.0)`（**绝不乘 `u_YRangeScaleOffset`**）；
  - 5-Tap Karis 逆亮度阻尼提取 `H_640`，`highp` 计算初级绝对偏差 `4.0 * d_640 * u_IdleMadCompensate`（`RECORDING` 为 `1.0`，`IDLE` 1080p 下默认 `1.45` 补偿缩放频响差）。
- **Pass 0B & Pass 0C 半纹素交界对齐与防渗边着色器（`shader_pass0b_down.h` / `shader_pass0c_wide.h`）**：
  - **信号处理黄金对齐**：在 $2\times$ 降采样中，采用整数纹素偏移 `(±1.0, ±1.0)`（权重各 `0.13`）与 `(±2.0, 0.0) / (0.0, ±2.0)`（权重各 `0.07`）配合中心权重 `0.20`，使全部 9 次 `GL_LINEAR` 采样 $100\%$ 骑在半纹素双线性中心交界处，彻底根除点光源移动时的单纹素闪烁；
  - **XPAN 防旧画幅脏数据渗漏钳制**：所有采样坐标强制通过 `min(..., uv_max)` 锁死在活跃子视口最后半个纹素中心之内：
    ```glsl
    // Pass 0C Fragment Shader (320x180 -> 160x90 GL_R16F): 宽域散射核提取
    #version 320 es
    precision mediump float;
    layout(location = 0) in highp vec2 v_uv_sub; // 当前活跃子视口内坐标 [0, u_ActiveUvScale]
    layout(location = 0) out mediump float out_WideHalo;

    layout(binding = 0) uniform mediump sampler2D u_Stats320Tex;
    uniform highp vec2 u_TexelSize320;   // (1.0/320.0, 1.0/180.0)
    uniform highp vec2 u_ActiveUvScale;  // 16:9 为 (1.0, 1.0); XPAN 为 (1.0, 118.0/180.0)

    mediump float sampleH(highp vec2 uv) {
        highp vec2 uv_max = u_ActiveUvScale - 0.5 * u_TexelSize320;
        return texture(u_Stats320Tex, min(uv, uv_max)).r;
    }

    void main() {
        highp vec2 t = u_TexelSize320;
        mediump float h0 = sampleH(v_uv_sub);
        mediump float h_diag = sampleH(v_uv_sub + vec2(-t.x, -t.y)) + sampleH(v_uv_sub + vec2( t.x, -t.y))
                             + sampleH(v_uv_sub + vec2(-t.x,  t.y)) + sampleH(v_uv_sub + vec2( t.x,  t.y));
        mediump float h_axis = sampleH(v_uv_sub + vec2(-2.0 * t.x, 0.0)) + sampleH(v_uv_sub + vec2(2.0 * t.x, 0.0))
                             + sampleH(v_uv_sub + vec2(0.0, -2.0 * t.y)) + sampleH(v_uv_sub + vec2(0.0, 2.0 * t.y));
        out_WideHalo = 0.20 * h0 + 0.13 * h_diag + 0.07 * h_axis;
    }
    ```
- **4 槽位非阻塞 GPU Timer Query**：使用容量为 4 的环形查询池，每帧仅轮询 3 帧前的 `GL_QUERY_RESULT_AVAILABLE_EXT`，为真时才读取耗时（严禁当帧同步读取阻塞 TBDR 流水线）。

#### 4. 单步验收标准
- 切换至 XPAN 画幅对着顶部强光源晃动镜头，画面上边缘**零脏高光红边渗入**；点光源缓慢平移时宽域光晕丝滑圆润无网格闪烁；
- DevEco GPU Profiler / 非阻塞 Timer Query 实测：`Pass 0A + 0B + 0C` 总耗时 **$< 0.8\text{ ms}$**（马良预期 $0.35 \sim 0.55\text{ ms}$）。

---

### Step 5（Day 7 $\sim$ 8）：马良混合精度 Pass 1 主渲染、原生 `OH_NativeBuffer` 靶面与 Pass 2 双端抖动上屏

#### 1. 新建/修改文件清单
- **完善** `entry/src/main/cpp/surface/preview_target.h` / `.cpp`
- **完善** `entry/src/main/cpp/gpu/gles32/gles32_backend.h` / `.cpp`
- **新建** `entry/src/main/cpp/gpu/gles32/shaders/{shader_pass1_main4k.h, shader_pass2_tent_blit.h}`
- **完善** `entry/src/main/cpp/core/render_pipeline.h` / `.cpp`

#### 2. 开发目的
实现吃满海思马良 FP16 双倍吞吐红利的 `Pass 1` 与 `Pass 2` 定稿着色器，落地基于 `OH_NativeBuffer` 桥接包装的 `LocalFboEncodeSink` 与 `GL_RGB10_A2` `m_fboIdle1080`，锁死零气泡双栅栏时序。

#### 3. 核心工程与定稿着色器实现
- **双工作态目标 FBO 规范**：
  - `IDLE` 态（`m_fboIdle1080`）：采用 **`GL_RGB10_A2`**（与 `RGBA8` 同为 $32\text{ bpp}$ 零额外带宽，具备 10-bit 精度，并为 V2.0 纯净 V-Log 监看提前铺路），尺寸随画幅设为 $1920\times 1080$ / $1920\times 816$ / $1920\times 708$；
  - `RECORDING` 态（`LocalFboEncodeSink`）：通过 `OH_NativeBuffer_Alloc`（`RGBA_8888`, `HW_RENDER | HW_TEXTURE`）+ `OH_NativeWindow_CreateNativeWindowBufferFromNativeBuffer` 分配 2 块乒乓缓冲（$3840\times 2160$ / $3840\times 1632$ / $3840\times 1416$）经 `EGLImage` 挂载至 `m_fbo4K`。
- **Pass 1 马良极值优化着色器定稿（`shader_pass1_main4k.h`）**：
  ```glsl
  #version 320 es
  #ifdef USE_OES_SAMPLER
  #extension GL_OES_EGL_image_external_essl3 : require
  #endif
  precision mediump float; // 默认激活马良 FP16 双发射 ALU，压半 VGPR 寄存器占用！

  layout(location = 0) in highp vec2 v_uv;          // 当前裁切画幅归一化坐标 [0, 1]^2
  layout(location = 0) out mediump vec4 out_Color;

  #ifdef USE_OES_SAMPLER
  layout(binding = 0) uniform mediump samplerExternalOES u_TexCamOES;
  #else
  layout(binding = 0) uniform mediump sampler2D u_TexY;
  layout(binding = 1) uniform mediump sampler2D u_TexUV;
  #endif
  layout(binding = 2) uniform mediump sampler2D u_Stats320Tex;  // R: H_core, G: mu_Y, B: 4*sigma_MAD
  layout(binding = 3) uniform mediump sampler3D u_FilmLut3D;    // 33^3 RGBA16F
  layout(binding = 4) uniform lowp    sampler2D u_BlueNoiseTex; // 64x64 GL_RG8 常驻 L1
  layout(binding = 5) uniform mediump sampler2D u_WideHalo160Tex;// 160x90 GL_R16F: H_wide

  layout(std140, binding = 0) uniform FrameUniforms {
      highp   vec4  u_CamCropScaleOffset;   // 剥离旋转后的纯轴对齐相机有效区缩放偏移
      highp   vec4  u_SourceAndPyrTexel;    // xy: u_SourceTexelSize(4K或1080p), zw: (1/320, 1/180)
      highp   vec4  u_CropAndActivePyr;     // x: u_CropHeightRatio, y: reserved, zw: u_ActiveUvScale
      highp   vec4  u_GrainGridAndSplit;    // xy: u_GrainGridSize(1920xH), z: u_SplitWipeX, w: u_DitherScale
      mediump vec4  u_RangeNormParams;      // xy: u_YRangeScaleOffset / OesCalib, zw: u_UVRangeCenterScale
      mediump vec4  u_YuvToRgbCoeffs;       // (R_Cr, G_Cb, G_Cr, B_Cb)
      mediump vec4  u_LumaWeightsAndSwap;   // xyz: LumaWeights, w: float(u_SwapUV)
      mediump vec4  u_DesharpAndVignette;   // x: k_desharp_iso, y: mu_over, z: inv_sigma_over, w: k_vignette
      mediump vec4  u_InverseLtmParams;     // x: k_body_iso, y: shadow_floor, z: sigma_mid, w: sigma_edge_x4
      mediump vec4  u_HalationAndGrain;     // x: eta_halo, y: u_HlgDampRate, z: sigma_grain, w: grain_mask_x4
      highp   ivec4 u_GoldenOffsetAndFlags; // xy: u_GoldenOffsetPx [0..63], z: enableSplitWipe, w: frameIdx
  };

  // 无分支安全四面体查表：基点严格钳制在 [0, 31]，彻底杜绝高光 1.0 处 texelFetch(33) 越界 NaN 黑点！
  mediump vec3 sampleLutTetrahedral(mediump vec3 rgb) {
      const mediump float N = 33.0;
      mediump vec3 p    = clamp(rgb, 0.0, 1.0) * (N - 1.0);
      mediump vec3 idx0 = min(floor(p), vec3(N - 2.0));
      mediump vec3 f    = p - idx0;

      mediump vec3 g = step(f.gbr, f.rgb);
      mediump vec3 v1 = vec3(g.x * (1.0 - g.z), g.y * (1.0 - g.x), g.z * (1.0 - g.y));
      mediump vec3 v2 = vec3(max(g.x, 1.0 - g.z), max(g.y, 1.0 - g.x), max(g.z, 1.0 - g.y));

      mediump float f_max = max(max(f.r, f.g), f.b);
      mediump float f_min = min(min(f.r, f.g), f.b);
      mediump float f_mid = (f.r + f.g + f.b) - f_max - f_min;

      ivec3 base = ivec3(idx0);
      mediump vec3 c0 = texelFetch(u_FilmLut3D, base, 0).rgb;
      mediump vec3 c1 = texelFetch(u_FilmLut3D, base + ivec3(v1), 0).rgb;
      mediump vec3 c2 = texelFetch(u_FilmLut3D, base + ivec3(v2), 0).rgb;
      mediump vec3 c3 = texelFetch(u_FilmLut3D, base + ivec3(1), 0).rgb;
      return (1.0 - f_max) * c0 + (f_max - f_mid) * c1 + (f_mid - f_min) * c2 + f_min * c3;
  }

  mediump float sampleCamLuma(highp vec2 uv_sensor) {
      highp vec2 uv = uv_sensor * u_CamCropScaleOffset.xy + u_CamCropScaleOffset.zw;
  #ifdef USE_OES_SAMPLER
      mediump vec3 rgb = clamp(texture(u_TexCamOES, uv).rgb * u_RangeNormParams.x + u_RangeNormParams.y, 0.0, 1.0);
      return dot(rgb, u_LumaWeightsAndSwap.xyz);
  #else
      return clamp(texture(u_TexY, uv).r * u_RangeNormParams.x + u_RangeNormParams.y, 0.0, 1.0);
  #endif
  }

  void main() {
      // 0. 映射回传感器原生 16:9 像场坐标计算微偏移与物理暗角 (XPAN 裁切不改变真实镜头像场半径！)
      highp vec2 uv_sensor = vec2(v_uv.x, 0.5 + (v_uv.y - 0.5) * u_CropAndActivePyr.x);
      mediump vec2 d_lens  = mediump vec2((uv_sensor - vec2(0.5)) * vec2(16.0 / 9.0, 1.0) * 0.65);
      mediump float r2     = dot(d_lens, d_lens);

      // 1. 中心采样与命中同一 L1 Cache Block 的 4-Tap 旋转网格采样
      highp vec2 uv_center = uv_sensor * u_CamCropScaleOffset.xy + u_CamCropScaleOffset.zw;
  #ifdef USE_OES_SAMPLER
      mediump vec3 raw_rgb_0 = clamp(texture(u_TexCamOES, uv_center).rgb * u_RangeNormParams.x + u_RangeNormParams.y, 0.0, 1.0);
      mediump float Y_0      = dot(raw_rgb_0, u_LumaWeightsAndSwap.xyz);
  #else
      mediump float Y_0    = clamp(texture(u_TexY, uv_center).r * u_RangeNormParams.x + u_RangeNormParams.y, 0.0, 1.0);
      mediump vec2  uv_raw = texture(u_TexUV, uv_center).rg;
      if (u_LumaWeightsAndSwap.w > 0.5) uv_raw = uv_raw.yx;
      mediump vec2  UV_0   = (uv_raw - vec2(u_RangeNormParams.z)) * u_RangeNormParams.w;
  #endif

      highp vec2 d_uv1 = vec2( 0.375,  0.875) * u_SourceAndPyrTexel.xy;
      highp vec2 d_uv2 = vec2(-0.875,  0.375) * u_SourceAndPyrTexel.xy;
      mediump float Y_high_avg = 0.25 * (
          sampleCamLuma(uv_sensor + d_uv1) + sampleCamLuma(uv_sensor - d_uv1) +
          sampleCamLuma(uv_sensor + d_uv2) + sampleCamLuma(uv_sensor - d_uv2)
      );

      // 2. 径向光学微柔化解锐
      mediump float dY_high   = Y_0 - Y_high_avg;
      mediump float z_halo    = (abs(dY_high) - u_DesharpAndVignette.y) * u_DesharpAndVignette.z;
      mediump float dY_desharp = -u_DesharpAndVignette.x * (1.0 + 0.55 * r2) * exp(-z_halo * z_halo) * dY_high;

      // 3. 防渗边钳制采样微金字塔 (320x180 统计量 + 160x90 宽域散射红晕)
      highp vec2 uv_pyr_raw = v_uv * u_CropAndActivePyr.zw;
      mediump vec3 stats320 = texture(u_Stats320Tex, min(uv_pyr_raw, u_CropAndActivePyr.zw - 0.5 * u_SourceAndPyrTexel.zw)).rgb;
      mediump float H_wide  = texture(u_WideHalo160Tex, min(uv_pyr_raw, u_CropAndActivePyr.zw - 1.0 * u_SourceAndPyrTexel.zw)).r;

      mediump float dY_mid    = Y_0 - stats320.g;
      mediump float soft_dY   = dY_mid / (1.0 + abs(dY_mid) / u_InverseLtmParams.z);
      mediump float edge_r    = stats320.b / u_InverseLtmParams.w;
      mediump float w_shadow  = smoothstep(u_InverseLtmParams.y, u_InverseLtmParams.y + 0.22, Y_0);
      mediump float dY_sculpt = u_InverseLtmParams.x * w_shadow * soft_dY / (1.0 + edge_r * edge_r);

      // 4. Pre-LUT cos^4 物理暗角 + 帕德有理式替代 pow(r_Y, 0.65) + OES 零往返向量恒等式
      mediump float vig_denom  = 1.0 + u_DesharpAndVignette.w * r2;
      mediump float Y_sculpted = clamp((Y_0 + dY_desharp + dY_sculpt) / (vig_denom * vig_denom), 0.0, 1.0);
      mediump float rc         = clamp(mediump float(highp float(Y_sculpted) / max(highp float(Y_0), 1e-3)), 0.2, 2.5);
      mediump float chroma_sc  = (rc * (0.675 + 0.325 * rc)) / (0.325 + 0.675 * rc);

  #ifdef USE_OES_SAMPLER
      mediump vec3 c_hlg = clamp(vec3(Y_sculpted) + (raw_rgb_0 - vec3(Y_0)) * chroma_sc, 0.0, 1.0);
  #else
      mediump vec2 UV_s = UV_0 * chroma_sc;
      mediump vec3 c_hlg = clamp(vec3(
          Y_sculpted + u_YuvToRgbCoeffs.x * UV_s.y,
          Y_sculpted + u_YuvToRgbCoeffs.y * UV_s.x + u_YuvToRgbCoeffs.z * UV_s.y,
          Y_sculpted + u_YuvToRgbCoeffs.w * UV_s.x
      ), 0.0, 1.0);
  #endif

      // 5. 双高斯核 (54px 胶片红晕) + 单指令 exp2() 雅可比指数阻尼
      mediump float H_dual   = 0.35 * stats320.r + 0.65 * H_wide;
      mediump float w_damp   = exp2(highp float(-u_HalationAndGrain.y * max(0.0, Y_sculpted - 0.45)));
      mediump vec3 c_pre_lut = clamp(c_hlg + (vec3(1.0) - c_hlg) * ((H_dual * u_HalationAndGrain.x * w_damp) * vec3(1.00, 0.32, 0.06)), 0.0, 1.0);

      // Debug Split-Wipe 分屏对比支持：左半屏跳过空间三频段重塑直入 LUT 对比原片数码感
      if (u_GoldenOffsetAndFlags.z == 1 && v_uv.x < u_GrainGridAndSplit.z) {
  #ifdef USE_OES_SAMPLER
          c_pre_lut = raw_rgb_0;
  #else
          c_pre_lut = clamp(vec3(Y_0 + u_YuvToRgbCoeffs.x * UV_0.y, Y_0 + u_YuvToRgbCoeffs.y * UV_0.x + u_YuvToRgbCoeffs.z * UV_0.y, Y_0 + u_YuvToRgbCoeffs.w * UV_0.x), 0.0, 1.0);
  #endif
      }

      // 6. 33^3 无分支四面体查表
      mediump vec3 c_graded = sampleLutTetrahedral(c_pre_lut);

      // 7. 纯整数 texelFetch 银盐颗粒 (环面保距平移 +ivec2(29,43)) + 原生 4K 像素级 TPDF 三角微抖动
      mediump float Y_g    = dot(c_graded, vec3(0.2126, 0.7152, 0.0722));
      mediump float t_g    = Y_g * (1.0 - Y_g);
      mediump float w_env  = 4.0 * t_g * (1.15 - 0.30 * Y_g); // 四次多项式零 SFU 替代双 pow()
      mediump float m_r    = stats320.b / u_HalationAndGrain.w;
      mediump float g_amp  = u_HalationAndGrain.z * w_env / (1.0 + m_r * m_r);

      highp ivec2 g_coord  = (ivec2(v_uv * u_GrainGridAndSplit.xy) + u_GoldenOffsetAndFlags.xy + ivec2(29, 43)) & 63;
      mediump float g_val  = texelFetch(u_BlueNoiseTex, g_coord, 0).r - 0.5;

      highp ivec2 d_coord  = (ivec2(gl_FragCoord.xy) + u_GoldenOffsetAndFlags.xy) & 63;
      mediump vec2 bn_rg   = texelFetch(u_BlueNoiseTex, d_coord, 0).rg;
      mediump float dither = (bn_rg.r - bn_rg.g) * u_GrainGridAndSplit.w;

      out_Color = vec4(clamp(c_graded + g_amp * g_val + dither, 0.0, 1.0), 1.0);
  }
  ```
- **Pass 2 抗摩尔纹旋转、屏幕级 TPDF 抖动与非侵入调试工具（`shader_pass2_tent_blit.h`）**：
  1. 4-Tap 双线性 Tent 滤波（偏移 $\pm 0.75$ 源纹素）+ 顶点 $2\times 2$ 正交旋转矩阵 + 全动态屏幕宽高比居中视口（`glClearColor(0,0,0,1)` 死保 HWC）；
  2. **输出前补加屏幕像素级 TPDF 微抖动**：复用 `u_BlueNoiseTex` 施加 `(bn.r - bn.g) * (1.0 / 255.0)`，彻底消除 4-Tap 平均后二次写入 8-bit 屏幕缓冲产生的取景器色带；
  3. **单兵调试利器（严格隔离生产性能）**：
     - **$8\times$ 最近邻像素放大镜（Pixel Loupe）**：点击屏幕任意高光或蓝天，中心小窗直接以 `texelFetch` 无插值放大 $8\times$ 肉眼验坏点与色带；
     - **`#ifndef NDEBUG` 顶部 4px 硬件遥测条**：4 个色块直观编码「底片格式与 Freeze 拦截态」、「三级双流状态」、「GPU 帧耗时水位」与 **`frameIdx & 1` 奇偶帧黑白交替心跳格**（Release 构建 100% 编译剥离）；
     - **非侵入式静态测试卡纹理**：Debug 下由 CPU 初始化生成一张 10-bit 灰阶斜坡 + 色块 + 高亮点光源 + 西门子星静态纹理替换相机槽位，**绝不在生产 Pass 0/1 Shader 内塞入测试图形超越函数污染 VGPR**。

#### 4. 单步验收标准
- 开启 $8\times$ 放大镜对准纯白灯珠中心与强饱和霓虹灯，确认 **0 颗 `NaN` 黑点/品红坏点**，红晕呈 $50\text{ px}+$ 自然宽尾胶片散射；开启 Split-Wipe 左右拖动对比，去数码锐化白边与立体反差效果一目了然，全屏左上至右下银盐颗粒锐度 $100\%$ 均匀一致。

---

### Step 6（Day 8.5 $\sim$ 9）：N-API 全契约贯通、M1 标定入口对齐与千帧封板压测

#### 1. 新建/完善文件清单
- `entry/src/main/cpp/napi/engine_napi_bridge.cpp`
- `entry/src/main/ets/bridge/{NativeEngineBridge.ets, liblutengine/index.d.ts}`
- `entry/src/main/ets/pages/ViewfinderPage.ets`

#### 2. 开发目的
对齐 M1 全部预留标定字段与角色覆写开关，封装 N-API 控制面，执行高温降频模拟、状态机随机乱按与 1000 帧句柄/显存泄漏终审验收。

#### 3. 完整 N-API 接口契约（`liblutengine/index.d.ts`）

```typescript
export interface EngineInitResult {
  previewSurfaceId: string;
  video4KSurfaceId: string;
  vpeHardwareSupported: boolean;
}

export interface OpticalTextureParams {
  desharpStrength: number;     // [0.0, 1.0] 默认 0.65
  inverseLtmBody: number;      // [0.0, 1.0] 默认 0.45
  halationIntensity: number;   // [0.0, 1.5] 默认 0.50
  hlgDampRate: number;         // [4.0, 12.0] 默认 8.0 (高光红晕雅可比指数阻尼)
  vignetteAmount: number;      // [0.0, 0.5] 默认 0.18
  grainIntensity: number;      // [0.0, 0.15] 0.0 时底层 TPDF 防断层微抖动持续生效
  aspectMode: number;          // 0: 16:9, 1: 2.35:1, 2: 65:24 (XPAN)
}

export interface DualLutRecipePayload {
  baseCubePath: string;
  baseRoleOverride: number;    // 0: Auto(5锚点嗅探), 1: Force Base Log, 2: Force Look 709
  baseOpacity: number;
  lookCubePath: string;
  lookRoleOverride: number;
  lookOpacity: number;
  wbAbOffset: number;          // [-1.0, 1.0]
  wbGmOffset: number;          // [-1.0, 1.0]
  skinProtectStrength: number; // [0.0, 1.0] 默认 0.75
  hkDensityStrength: number;   // [0.0, 0.6] 默认 0.25
  highlightKneeT: number;      // [0.70, 0.95] 默认 0.82
  highlightDesatEta: number;   // [0.0, 1.0] 默认 0.65 (对齐 M1 归白脱色契约)
  gammaCalib: number;          // [0.95, 1.05] 默认 1.0 (对齐 M1 标定槽)
  kappaScale: number;          // [1.80, 2.60] 默认 2.16 (对齐 M1 线性中灰缩放)
}

export interface DebugToolConfig {
  enableSplitWipe: boolean;
  splitWipeX: number;          // [0.0, 1.0]
  enablePixelLoupe8x: boolean;
  loupeCenterX: number;
  loupeCenterY: number;
  useStaticTestPattern: boolean;
}

export function initEngine(is10BitHlg: boolean, displayRotDeg: number): EngineInitResult;
export function setBaseplateMode(is10BitHlg: boolean, isLimitRange: boolean): void;
export function setStreamState(state: number, displayRotDeg: number): void; // 0: IDLE, 1: PREWARM, 2: RECORDING
export function updateDualLutRecipe(recipe: DualLutRecipePayload): void;
export function updateOpticalTextureParams(params: OpticalTextureParams): void;
export function updateFrameOpticalMeta(iso: number, focusDistM: number, cctK: number, isRec: boolean): void;
export function setDebugToolConfig(cfg: DebugToolConfig): void;
export function getDebugPerfSnapshot(): { pass0GpuMs: number; totalFrameMs: number; skippedPass2Count: number };
export function releaseEngine(): void;
```

---

## 四、 M2 红蓝终审 12 条防呆铁律速查表（Code Review Redlines）

| 模块分类 | 编号 | 硬性工程防呆红线（编码时逐条自检） |
| :--- | :---: | :--- |
| **1. 相机消费与显存桥接** | **R1** | 双路相机输入统一使用 `OH_ConsumerSurface_Create()`，所有 `Acquire/Release` 收口至 T2 线程串行处理，严禁混用 `UpdateSurfaceImage`。 |
| | **R2** | `LocalFboEncodeSink` 经 `OH_NativeBuffer_Alloc` 分配的缓冲，必须通过 `OH_NativeWindow_CreateNativeWindowBufferFromNativeBuffer` 包装后再传入 `eglCreateImageKHR`。 |
| | **R3** | `EGLImage` 缓存池（容量 8）以 `OH_NativeBuffer_GetSeqNum()` 为唯一主键，不重复手动调 `Reference`，切底片/切画幅/停录屏障强制调用 `ClearEglImageCache()`。 |
| **2. 双栅栏与 VSync 零阻塞** | **R4** | **第 1 次 Flush**：`Pass 1` 完结、绑 `FBO 0` 前插入 `syncCam + glFlush()`，立即导出 `camReleaseFd` 归还相机（0 Tile Reload，提前解放 ISP）。 |
| | **R5** | **VSync 前瞻门控**：保持 `eglSwapInterval(dpy, 1)`；`OH_NativeVSync` 回调内仅在活跃态自续订，并配 $35\text{ ms}$ 超时兜底，在触碰 `FBO 0` 前拦截无新 VSync 周期的冗余上屏。 |
| | **R6** | **第 2 次 Flush**：`Pass 2` 录完后、`eglSwapBuffers` 前插入 `syncEnc + glFlush()` 移交编码靶面（严守 `BufferQueue` 所有权，杜绝 Use-After-Queue，0 Tile Reload）；配 `1x1 Pbuffer` 保活与 `PREWARM -> IDLE` 排空。 |
| **3. 无锁并发与防闪屏** | **R7** | `LutTripleSwapBuffer` 采用单 `std::atomic<int>` 打包 `slotIdx | 0x80` 脏位，单指令交换并清零，消灭分离原子变量的 1 帧回退窗口。 |
| | **R8** | Frame 0 同步烘焙保底；T2 每帧比对硬件 Buffer `format` 与 LUT `idtMode`，切流未咬合期执行 Freeze 上一有效帧，杜绝切底片闪屏。 |
| **4. 三级金字塔与马良压榨** | **R9** | 三级金字塔锁定 `640x360 -> 320x180 -> 160x90 (GL_R16F)`；`Pass 0B/0C` 采用半纹素对齐整数偏移 `(±1, ±1)*0.13 + (±2, 0)*0.07 + 0.20`，并强制钳制 XPAN 子视口采样上限。 |
| | **R10** | `USE_OES_SAMPLER` 严禁乘 `u_YRangeScaleOffset`，采用 `Y_sculpted + (raw_rgb_0 - Y_0) * chroma_sc` 砍掉 UV 往返；四面体查表锁死 `min(floor(p), N - 2.0)` 防 `0.0 * NaN` 黑点。 |
| | **R11** | CPU 用 $Q0.32$ 定点二维 $R_2$ 递推生成 `u_GoldenOffsetPx`；Shader 用 `(ivec2(...) + u_GoldenOffsetPx + ivec2(29, 43)) & 63` 纯整数 `texelFetch` 采颗粒；`m_fboIdle1080` 用 `GL_RGB10_A2` 且 `Pass 2` 尾补屏幕级 TPDF 抖动。 |
| | **R12** | 采用 4 槽位环形 `std140` UBO（全 `vec4/ivec4` 对齐）+ `glProgramBinary` 缓存；非侵入式静态测试纹理替代 Shader 内置图案；顶部 4px 遥测条严格包裹于 `#ifndef NDEBUG`。 |

---

## 五、 M2 结项硬性门禁核对单（Exit Gates Checklist）

在宣布节点 M2 完成并切入节点 M3 之前，必须在真机上逐项实测勾选以下全部门禁：

- [ ] **门禁 1（资源审计、前后台抗毁与零泄漏全绿）**：
  - 稳态渲染循环内 `new/malloc` 次数 $= 0$，`eglMakeCurrent` 切换次数 $= 0$；反复退后台、锁屏恢复 20 次正常无崩溃；
  - 4K 60fps `RECORDING` 态连续运行 $> 1000$ 帧并混合切换状态机/底片/画幅各 30 次，`/proc/<pid>/fd` 句柄数与 GPU ION 显存稳态零增长。
- [ ] **门禁 2（三级双流状态机与 VSync 背压防御验证）**：
  - 快速点按、长按及按住滑开取消（`PREWARM -> IDLE`）连续测试 50 次，0 死锁、0 幽灵残帧；
  - 模拟屏幕刷新率锁 30Hz 下运行 4K 60fps `RECORDING` 态，通过 `getDebugPerfSnapshot()` 确认自动触发跳 `Pass 2` 保护，Pass 1 维持 60fps 满帧零阻塞。
- [ ] **门禁 3（三级双核微金字塔与马良 4K 60fps 性能红线）**：
  - DevEco Studio GPU Profiler 实测：4K 输入下 `Pass 0A + Pass 0B + Pass 0C` 总耗时 **$< 0.8\text{ ms}$**；
  - 4K 60fps 全管线在主力真机（含 3CU 马良 GPU 机型）上稳定满帧，二次冷启动 Shader 缓存加载耗时 $< 5\text{ ms}$。
- [ ] **门禁 4（电影光学画质与像素级无瑕核验）**：
  - 夜间路灯与极亮灯珠在 $8\times$ 放大镜下 **0 颗 `NaN` 坏点**，$54\text{ px}$ 双核胶片红晕自然柔和无运镜闪烁，XPAN 画幅顶边零脏高光渗入；
  - 纱窗与斜线建筑取景零砖墙摩尔纹；颗粒强度设为 `0.0` 及大于 `0.0` 时，成片靶面与屏幕预览暗部/蓝天均 **100% 零 8-bit 阶梯色带**，全画幅颗粒锐度均匀一致。
- [ ] **门禁 5（单机双模、阔屏视口与 HWC 直通回归）**：
  - 10-bit `P010` 满血态与 `forceTierBMock` 8-bit `NV12` 降级态切换零闪屏、黑位扎实不发灰；
  - `16:9`、`2.35:1`、`65:24 (XPAN)` 在 `16:9.5` 阔屏及横竖屏下比例精准，`hidumper` 确认 `XComponent` 命中 DPU HWC 硬件直通。

---

## 六、 向节点 M3（VPE + AVCodec 零旋转录制）的无缝交接契约

完成 M2 封板后，进入节点 M3 时无需修改任何 GPU 着色器或双流状态机代码，仅需实现 `VpeWindowEncodeSink` 接入第二章锁定的双栅栏时序：

1. **AcquireTarget**：在 `Pass 1` 开始前，调用 `OH_NativeWindow_NativeWindowRequestBuffer(vpeInWindow, &buf4K, &vpeRelFenceFd)` $\rightarrow$ `WaitReleaseFenceOnGpu(vpeRelFenceFd)` $\rightarrow$ 从 `seqNum` 主键 `EGLImage` 缓存池取出 `tex4KEnc` 挂载至 `m_fbo4K`；
2. **Pass 1 & Flush #1**：完成 `Pass 1` 原生横置光栅写入后，执行第 1 次 `syncCam + glFlush()` 提前归还相机 Buffer（若当帧因无新 VSync 跳过 `Pass 2`，同步导出 `encAcquireFd` 直接移交 VPE）；
3. **Pass 2 & Flush #2**：常规上屏帧在 `Pass 2` 采样 `tex4KEnc` 绘制完毕后、`eglSwapBuffers` 之前，执行第 2 次 `syncEnc + glFlush()`，注入 `cameraPtsNs` 并调用 `OH_NativeWindow_NativeWindowFlushBuffer(vpeInWindow, buf4K, encAcquireFd, ...)` 安全移交 VPE，最后调用 `eglSwapBuffers`，实现零所有权竞态、零 Tile Reload 的单流双输出硬编闭环。
```

> 💡 **单兵效率选配锦囊（非强制门禁）**：由于 `shader_pass0a/0b/0c/1/2` 均为纯 `#version 320 es` 字符串头文件，若希望进一步省去真机打包等待，可在 Step 2 顺手Dump 一帧真机 `.p010` 原始文件，在 PC `tests/` 下用 `GLFW + ANGLE (GLES 3.2)` 搭一个 150 行窗口程序直接链接 M1 `color` 库热重载调参，再将定稿参数一键同步回手机。

#### 4. 单步验收标准

- `ViewfinderPage.ets` 的 Debug 折叠面板采用纯色不透明背景、零 `backdropBlur`，通过 `hdc shell hidumper -s RenderService -a screen` 确认 `XComponent` 稳定命中 `DEVICE / HWC` 硬件合成直通；
- 运行 $> 1000$ 帧并穿插执行 30 次 `10-bit <-> 8-bit` 切换、30 次 `PREWARM -> IDLE` 取消与 `RECORDING` 切换，`/proc/<pid>/fd` 句柄数与 GPU/ION 内存稳态零增长。

---

## 四、 M2 致命雷区与海思马良防呆对照表

| 编号     | 隐蔽致命陷阱                                                                    | 触发后果                                                             | 本指导书已锁死的根治机制                                                                         |
| ------ | ------------------------------------------------------------------------- | ---------------------------------------------------------------- | ------------------------------------------------------------------------------------ |
| **P1** | 同一 `OH_NativeImage` 混用 `UpdateSurfaceImage` 与 `AcquireNativeWindowBuffer` | 内部 BufferQueue 槽位状态错乱，随机卡死或崩溃                                    | 全盘采用 `OH_ConsumerSurface_Create()`，所有 `Acquire/Release` 收口至 T2 串行执行                  |
| **P2** | `USE_OES_SAMPLER` 分支误乘多平面的 `u_YRangeScaleOffset`                          | 双重 Limited-to-Full 拉伸，暗部死黑截断、高光严重炸裂                              | OES 分支物理隔离该系数，直接读取 TPU 已归一化的 Full-Range RGB                                          |
| **P3** | 在 `FBO 0` `eglSwapBuffers` 前强调 `glFlush()`，或多消费者共用同一 `fenceFd`            | 马良 TBDR 提前切分屏幕 RenderPass 引发 Tile Reload；双边 `close(fd)` 炸毁无关文件句柄 | Pass 1 尾插 `syncCam` 不 Flush，随 `eglSwapBuffers` 单次 Kick 提交；多路移交强制 `DupFenceFd`        |
| **P4** | XPAN 动态缩小金字塔视口后，采样未钳制有效边界 `u_ActiveUvScale`                               | 顶部双线性滤波吸入旧 16:9 画幅残留高光，画面上沿出现诡异红边闪烁                              | Pass 0B / 0C / 1 采样统一执行 `clamp(..., u_ActiveUvScale - 0.5 * texelSize)`              |
| **P5** | 四面体查表 `idx0 = floor(p)` 在纯白 `1.0` 处执行 `texelFetch(..., 33)`               | GLES 3.2 越界返回 `NaN`，`0.0 * NaN = NaN` 将高光灯芯炸成离散黑点                | 强制基点钳制 `min(floor(p), vec3(N - 2.0))`，确保索引严格落在 `[0, 32]`                             |
| **P6** | 退后台 `XComponent` 销毁窗口时未切 `Pbuffer`，或切流未清 `EGLImage` 池                     | 回前台 `EGL_BAD_SURFACE` 黑屏，或旧 BufferQueue 的 `dma_buf` 显存永久泄漏       | `OnSurfaceDestroyed` 自动切 `1x1 Pbuffer` 保活 Context；切流/切底片屏障点强制 `ClearEglImageCache()` |

---

## 五、 M2 结项硬性门禁核对单（Exit Gates Checklist）

在宣布节点 M2 结项并进入节点 M3 之前，必须在真机上逐项实测勾选以下全部门禁，**任一项未达标严禁启动 M3**：

- [ ] **门禁 1（契约、同步与句柄零泄漏审计全绿）**：
  - 帧渲染热路径 `new / malloc` 次数 $= 0$，活跃帧内 `eglMakeCurrent` 切换次数 $= 0$，退后台/锁屏再恢复 20 次零异常；
  - Pass 1 FBO 在横屏、竖屏及 XPAN 下均保持横置光栅行序（`width > height`，相机采样已剥离旋转分量）；
  - 连续运行 $> 1000$ 帧并穿插切换底片、画幅与三级状态机 50 次，`/proc/<pid>/fd` 与 ION 内存稳态零泄漏。
- [ ] **门禁 2（完整四边状态机零死锁与防闪帧验证）**：
  - `IDLE -> PREWARM -> IDLE`（滑开取消）与 `IDLE -> PREWARM -> RECORDING -> IDLE` 各快速切换 50 次，零死锁、零幽灵旧帧，3 秒预热超时看门狗生效；
  - `10-bit P010` 与 `8-bit NV12` 实时互切 20 次，帧格式咬合屏障生效，零品红/过曝闪帧。
- [ ] **门禁 3（三级双核微金字塔与 4K 60fps 马良性能红线）**：
  - 4 槽位非阻塞 Timer Query 与 DevEco GPU Profiler 实测：4K 输入下 `Pass 0A + 0B + 0C` 总耗时 **$< 0.8\text{\ ms}$**；
  - 基于 `OH_NativeBuffer_Alloc` 双缓冲靶面的 4K 60fps `RECORDING` 态稳定满帧，高频拖动滑杆与双 LUT 零掉帧。
- [ ] **门禁 4（光学物理画质与显微镜级像素核验）**：
  - `fract(Y * 64.0)` 验明 10-bit 通路无隐式 8-bit 截断；$8\times$ 像素放大镜核验高光灯芯零 `NaN` 坏点、8-bit 纯净天空在双通道 TPDF 微抖动下零色带；
  - 夜间点光源呈现 $45 \sim 55\text{\ px}$ 柔和正圆双核胶片红晕（XPAN 上边缘零脏数据渗入），密集纱窗与斜线建筑经 Pass 2 Tent 滤波后零摩尔纹；`hidumper` 确认 `XComponent` 命中 HWC 硬件直通。

---

## 六、 向节点 M3（VPE + AVCodec 零旋转录制）的无缝交接契约

完成 M2 后，进入节点 M3 时无需修改任何着色器、状态机或 `EglContextMgr` 代码，仅需在 `cpp/media/vpe_csc_bridge.cpp` 中编写 `VpeWindowEncodeSink` 实现 `IEncodeSurfaceSink` 接口替换 `LocalFboEncodeSink`：

1. **`AcquireEncodeTarget(&outTex4K)`**：调用 `OH_NativeWindow_NativeWindowRequestBuffer(vpeInWindow, &m_curVpeBuf, &releaseFenceFd)` $\rightarrow$ `EglContextMgr::WaitReleaseFenceOnGpu(releaseFenceFd)` $\rightarrow$ 从 `EGLImage` 缓存池取出 `outTex4K` 挂载至 `m_fbo4K`；
2. **`Pass 1 -> Pass 2 -> 单次 Kick 零竞态提交`**：T2 依次执行 `Pass 0A/0B/0C` $\rightarrow$ `Pass 1 (原生行序写 outTex4K)` $\rightarrow$ 插入 `syncCam` $\rightarrow$ `Pass 2 (读 outTex4K 绘入屏幕命令流)` $\rightarrow$ 插入 `syncEnc` $\rightarrow$ `eglSwapBuffers`（或热限频跳预览帧时调 `glFlush()`）；
3. **`SubmitEncodeTarget(cameraPtsNs, encAcquireFd)`**：确保 `encAcquireFd` 已完整覆盖 Pass 1 写入与 Pass 2 只读采样后，调用 `OH_NativeWindow_NativeWindowHandleOpt(vpeInWindow, SET_UI_TIMESTAMP, cameraPtsNs)` 与 `OH_NativeWindow_NativeWindowFlushBuffer(vpeInWindow, m_curVpeBuf, encAcquireFd, dirtyRegion)` 安全移交 VPE 硬转编码（停录释放 VPE 窗口时调用 `ClearEncodeEglImageCache()` 清池）。