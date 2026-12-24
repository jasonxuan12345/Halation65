import { PreviewSessionSnapshot } from './PreviewTypes'

export class DiagnosticReport {
  static build(snapshot: PreviewSessionSnapshot): string {
    const lines: string[] = []
    lines.push('=== Halation65 H0 诊断 ===')
    lines.push(`机型: ${snapshot.productModel || '（未采集）'}`)
    lines.push(`系统: ${snapshot.displayVersion || '—'} API${snapshot.sdkApiVersion || '—'}`)
    lines.push(`场景: ${snapshot.sceneMode || '未开流'}`)
    lines.push(`预览: ${snapshot.running ? '运行中' : '已停止'}`)
    lines.push(`G1 HLG 配置: ${snapshot.hlgSetOk ? '成功' : '失败'}`)
    lines.push(`G1 HLG 开流回读: ${snapshot.hlgAfterStartOk ? '成功' : '失败'} (${snapshot.activeColorSpaceAfterStart || '—'})`)
    lines.push(`协商: ${snapshot.negotiatedFormat || '—'} ${snapshot.negotiatedWidth}x${snapshot.negotiatedHeight}`)
    lines.push(`配置期色彩: ${snapshot.activeColorSpace || '—'}`)
    lines.push(`档位列: ${snapshot.profilePickReason || '—'}`)
    lines.push(`目标帧率: ${snapshot.targetFps} 配置=${snapshot.activeFrameRateMin}..${snapshot.activeFrameRateMax} 观测≈${snapshot.observedFps.toFixed(1)} fps`)
    lines.push(`计帧: ${snapshot.previewSeconds}s / ${snapshot.frameCount} 帧 → ${snapshot.previewFramesOk ? '流动' : '停滞或未出帧'}`)
    const g1c = snapshot.gradient10bitOk ? '通过' : '未通过'
    lines.push(`G1c P010打包1024阶GPU: ${g1c} (${snapshot.gradientUniqueSteps} 阶) ${snapshot.running ? '' : ''}`)
    lines.push(`对照 EGL8位离屏FBO: ${snapshot.gradientEgl8Steps} 阶（独立标注，不可替代 G1c）`)
    if (snapshot.gradientEgl8Detail.length > 0) {
      lines.push(`  ${snapshot.gradientEgl8Detail}`)
    }
    lines.push(`core/color NAPI: ${snapshot.colorEngineLinked ? '已加载' : '未加载'}`)
    if (snapshot.nativeLoadError.length > 0) {
      lines.push(`原生加载: ${snapshot.nativeLoadError}`)
    }
    lines.push('--- 普通拍照模式（静态探测，未开预览流）---')
    lines.push(`拍照 P010: ${snapshot.photoProbe.p010ProfileSummary}`)
    lines.push(`拍照 HLG 枚举: ${snapshot.photoProbe.hlgListed ? '列表含 HLG' : '列表无 HLG'}`)
    if (snapshot.photoProbe.stageError.length > 0) {
      lines.push(`拍照探测: ${snapshot.photoProbe.stageError}`)
    }
    const overallOk = snapshot.hlgSetOk && snapshot.hlgAfterStartOk && snapshot.previewFramesOk &&
      snapshot.gradient10bitOk && snapshot.colorEngineLinked &&
      (snapshot.running ? snapshot.frameCount > 0 : false)
    lines.push(`H0 阶段结论: ${overallOk ? '可继续 D1（真机长测 G1b）' : '未通过，勿判成功'}`)
    if (snapshot.lastError.length > 0) {
      lines.push(`最近错误: ${snapshot.lastError}`)
    }
    if (snapshot.warnings.length > 0) {
      lines.push('警告:')
      snapshot.warnings.forEach((w: string) => lines.push(`- ${w}`))
    }
    lines.push('说明: H0 仅预览，无拍照成片、无录像。G1b≥10min 需真机停留。')
    return lines.join('\n')
  }
}