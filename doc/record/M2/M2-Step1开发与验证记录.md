# M2 Step 1 开发与验证记录

日期：2026-12-05。范围：M2 指导书 Step 1 的共享 Uniform、三槽 LUT 和 CoreVideo/Metal 零拷贝底座。

状态：**实现、本地与 CI 验证完成；本次真机 ABI、双平面预检、完整性、样本数及抖动通过，严格频率门禁未通过，整体暂未放行。**

## 实现

- 复用 M0 已有的 `LutEngineBridge`、`LutTextureRing` 和 `MetalPipelineBridge`，不重写已验证底座，`core/color/` 无修改。
- `FrameUniforms` 固定为 112 字节、16 字节对齐，全部字段偏移进入共享头的 C++/ObjC++ 编译断言。保留 M0 对末尾预留字的 `debugViewMode` 用途；0–5 功能常量保持指导书值，6/7 保留既有诊断与 BT.1886 特化扩展。
- 三张独立 `33³ rgba16Float / shared / shaderRead` 纹理直接从 Bake 载荷 `replace`，无中间 Data、GPU Blit 或互斥锁。补充桥接调用契约及 LUT 对齐/载荷静态校验。
- 保留单个 `atomic<uint64_t>` 所有权字：除了 write/latest/read，还记录各槽 GPU 引用数。指导书的单字节索引交换无法独立保护三个在途 Command Buffer；当前做法在 GPU 完成回调前禁止回收被引用的槽。无空闲槽立即跳过更新，禁止等待或覆盖。`is_always_lock_free` 为编译门禁。
- 映射只接受 IOSurface 支持的 x420/420v、完整 Y 面和半宽半高 UV 面；检查实际 Metal 纹理非空。输入为 shaderRead，输出为 shaderRead|shaderWrite。PixelBuffer 与两个 CVMetalTexture wrapper 随帧保活。
- 自建输出池和 VT 实际输出池创建后，审计 Metal 兼容及 IOSurface 属性。拒绝不满足约束的池，不隐式转成 CPU 拷贝路径。

指导书的“池属性 CPU 同步锁标志”按实际 API 落地：`CVPixelBufferLockFlags` 是 Lock/Unlock 调用参数，不是可查询的池属性。映射路径不调用 Lock/Unlock，不宣称能探测外部代码是否曾锁定缓冲。[Apple 锁标志说明](https://developer.apple.com/documentation/corevideo/cvpixelbufferlockflags)、[池像素属性](https://developer.apple.com/documentation/corevideo/cvpixelbufferpoolgetpixelbufferattributes%28_%3A%29?language=objc)。

## 本地验证

环境：Windows x64、MSVC、CMake；以 Debug 与 Release 分别构建 `tests/ios_m0_ring`，均为 **2/2 PASS**，编译无告警。

- 10,000 次发布，每槽有效载荷 287,496 字节，三个并发延迟读者逐字校验；Release 60,669 次读取，Debug 69,564 次读取，零撕裂。
- 确定性覆盖：三个在途代际无空槽、同一代际多次借用、乱序完成、最后一个读者释放后才能重用、取消写入不改变 latest。
- Uniform 全字段偏移、大小/对齐、功能常量 0–7，以及 x420/420v UNorm 往返通过。
- 重建并运行现有 `tests/native_color_unit/build/batch1-waiver` Release 回归，10/10 PASS，含 Bake 状态、数值与分配审计。该既有配置启用 `M0_WAIVE_VIRTUALIZED_BAKER_TIMING=ON`；吞吐量只记录，不作为桌面或 M2 性能达标证据。

重跑：

```powershell
cmake -S tests/ios_m0_ring -B tests/ios_m0_ring/build
cmake --build tests/ios_m0_ring/build --config Release --parallel
ctest --test-dir tests/ios_m0_ring/build -C Release --verbose --no-tests=error
cmake --build tests/ios_m0_ring/build --config Debug --parallel
ctest --test-dir tests/ios_m0_ring/build -C Debug --verbose --no-tests=error
```

## 真机专项验证

沿用 `ios/project.yml` 和现有 iOS 构建流程；新增 Swift/Metal 文件由现有 sources 自动收录。2026-12-05 在 GitHub Actions 的 Xcode 27.1 / Apple Silicon runner 上完成 iOS arm64 Release 编译、零告警门禁和未签名 IPA 打包，M1 ARM64 回归及三槽/ABI 测试通过。被测代码提交为 `85bd38a756edc1c666b9c2480545f18ea780b5cc`，分支 `codex/ios-m2-step1`；[Actions #27 双绿](https://github.com/jasonxuan12345/Halation65/actions/runs/47469806522)，[IPA 下载](https://github.com/jasonxuan12345/Halation65/actions/runs/47469806522/artifacts/15911465516)。初轮新增 Metal 验证 Shader 的头文件搜索路径错误已改为相对路径，并由此轮完整重编译确认修复。用户已回传该版本的真机报告，结果见下节。

1. 构建并安装新版本，在测试 App 中点击 **“M2 Step 1：10,000 次三槽 / 零拷贝专项验证”**。测试暂停相机与常规预览，使用独立环、队列和缓冲，保持前台，至少约 84 秒；Bake 低于目标频率时会更久。
2. 预检：Swift 逐字段赋不同值，经 Metal 逐字段读回，比对 112B/16B 及功能常量；x420/420v 4K 输出池各做同一 IOSurface 的双映射、cache flush 后 GPU 写入/读取一致性检查，另检查拒绝 BGRA。
3. T3 请求 500Hz，10,000 次真实 `LutBaker33::Bake`、上传与发布尝试，S/A/B 轮换；T2 请求 120Hz，10,000 次读取机会，最多三个在途 Command Buffer。每次 GPU 校验全部 35,937 个节点，完成回调后释放租约。压测路径无 GPU/信号量同步等待。
4. 从“文件 → 我的 iPhone → Halation65 M0 → M0Reports”导出 `m2_step1_report.json`。预检失败时同名文件会写入 FAILED 与错误，避免误读上次成功报告。

报告分别记录实际生产/读取 Hz、Bake 与 Bake+上传+CPU checksum 耗时、发布跳过、在途跳过、GPU 错误、撕裂，以及 acquire+setTexture 的 P50/P95/P99/max。`acquireBindJitterMS` 定义为原始样本 max−min，目标严格 `<0.02 ms`；不含 Bake、上传和 GPU checksum 的耗时。

`passed` 要求：ABI/双平面预检成功、无 Bake/GPU/撕裂错误、10,000 次发布和 GPU 校验均完成、抖动达标、实测频率分别达到 500Hz/120Hz。频率使用未舍入值，不设置隐含容差；目标频率不代替实测。跳过更新是正常的非阻塞保护，但会使本次完整样本数验收不通过。CPU 测试的生产者握手仅用于保证每个代际均被检查，不是生产交换路径。

## 2026-12-05 真机回传核对

原始证据：[m2_step1_report.json](<../../../tests/m2/m2_step1_report.json>)，SHA-256 `05b602d586165e9e70d88d0a01ffc3e9ad8f734234674e2be5e7992c3579b844`。保留原始字节及 `passed=false`，未修改判定阈值。设备为报告记录的 `iPhone18,2 / Apple A19 Pro GPU`，系统 `27.3 (24C5037i)`，提交与 CI 产物一致，为 `85bd38a`。

- ABI、x420/420v GPU 双映射读写及不支持格式拒绝检查通过。
- 10,000 次生产尝试全部发布，10,000 次读取全部完成 GPU 校验；Bake/GPU/撕裂错误、生产跳过、在途跳过均为 0。完整性和完整样本数通过。
- acquire+bind 均值 `0.0006032 ms`，P99 `0.00125 ms`，抖动 `0.0129167 ms < 0.02 ms`，通过。
- Bake 均值 `1.43126 ms`、P99 `1.73946 ms`、最大 `2.92579 ms`；包含上传和 CPU checksum 后均值 `1.48061 ms`、P99 `1.79558 ms`、最大 `3.08412 ms`。不据此宣称每次 Bake 均小于 2ms，既有 1.2ms 优化目标也未达到。
- 唯一失败项是严格频率比较：生产者 `499.8935287 Hz`，比 500Hz 低 `0.0212943%`；读者 `119.9991890 Hz`，比 120Hz 低 `0.0006758%`。计数/时间反推首末回调跨度分别为 `20.0022593s` / `83.3255631s`，相对理想跨度多约 `4.2593ms` / `0.5631ms`，是整个窗口的累计偏差，不是每次交换抖动。

已重算四项门禁和总结果，均与报告字段一致。频率偏差很小，但当前报告不包含逐 tick 调度或超期分布，无法单独区分定时调度影响与计算超期影响。结论为 **正确性、样本数与交换抖动通过；频率边界项待处理，整体保持未通过**。不通过舍入、改写原报告或追溯放宽阈值进行放行。
