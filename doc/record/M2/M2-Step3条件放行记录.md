# M2 Step 3 条件放行记录（2026-12-05）

用户明确采纳专家建议：停止扩大 Pass0 微基准，将 `coop_gather_1bank` 设为唯一生产直方图实现，进入 Step4。**本记录是条件放行，不是 Step3 最终验收通过。**

## 当前代码

`PyramidPipeline` 默认且仅支持 `coopGather1Bank`，直方图帧调用 `pass0APyramidAndHistCoopGather1Bank`，非直方图帧调用 `pass0APyramid`。A/B/C 仍只有一套纹理，未增加金字塔副本。原样保留已测的 gather、SIMD 合并及倒数分桶函数；移除 legacy、orig、cooperative、4bank、split 实验 PSO/Shader 和饱和流诊断。历史实现可在 `a308489` 找回。

当前包精度回归：S/A/B × 六输入 = **18项**，独立全4K CPU bins/CDF，另核对 plain/hist 的三层逐字节 SHA-256 一致、plain 不触碰直方图。旧五策略 **90/90 是历史实测证据**，CI 复算其原始报告，绝不声称本包重新运行了已删除的四个实现。

## 放行依据与保留失败

原始报告：`tests/m2/step3_diagnostics/2/m2_step3_report.json`，来自 `a3084891d29058946575de1b7ad5382e5ab9b7c1`；SHA-256 `07463b3ebc5a1e26640706fcb070fd695db121e9c55a53efac581d9a9cd9aaca`。

历史全桶精度90/90、输出散列全部与 orig 一致、最大P99误差0.0016115904 <0.005。gather单桶隔离白场/斜坡/噪声 ×三档，均值全部<0.40ms；用户批准组合口径9/9：Mean/P50 <0.45ms、P95 <0.50ms、P99 <0.65ms。

严格“每帧<0.45ms”仍是8/9，S白场原始下标111的0.5753750010626391ms保留，不剔除、不改写。饱和3:1流仍有失败，原报告保留。共享纹理依赖和系统调度是待Trace区分的解释，尚无证据把某次尖峰确定归因于OS，亦不推导实采绝无争用。

## Step6 必须收口

1. 完整Pass0/1/2 +真实编码，S/A/B各4K60录制10秒，关闭逐帧重审计，Metal System Trace确认Pass0稳态<0.45ms / Exit Gate<0.50ms、全管线<5ms、0在途丢帧。
2. 单独开启必要数值审计，强光场景0 NaN/Inf、每次完整8,294,400 histogram计数；对照审计开/关窗口与历史B档13次在途丢帧，不提前判定审计就是原因。
3. Pass1的IDLE<1.1ms、REC<3.6ms和SLC>92%也需真机Trace/性能计数证据，机内时间戳不等同于缓存命中率。

本条覆盖旧开发记录中“生产保持baseline/候选未推广”的当前状态；旧记录作为历史保留。Step1精确频率等既有挂账项不随本条关闭。
