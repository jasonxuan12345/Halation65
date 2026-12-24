import { PreviewSessionSnapshot } from './PreviewTypes'

export class DiagnosticReport {
  static build(snapshot: PreviewSessionSnapshot): string {
    const lines: string[] = []
    lines.push('=== Halation65 H0 诊断 ===')
    lines.push(`机型: ${snapshot.productModel}`)
    lines.push(`系统: ${snapshot.displayVersion} API${snapshot.sdkApiVersion}`)
    lines.push(`预览: ${snapshot.running ? '运行中' : '已停止'}`)
    lines.push(`HLG: ${snapshot.hlgSetOk ? '成功' : '失败'}`)
    lines.push(`协商: ${snapshot.negotiatedFormat} ${snapshot.negotiatedWidth}x${snapshot.negotiatedHeight}`)
    lines.push(`色彩空间: ${snapshot.activeColorSpace}`)
    lines.push(`档位列: ${snapshot.profilePickReason}`)
    lines.push(`目标帧率: ${snapshot.targetFps} 观测≈${snapshot.observedFps.toFixed(1)} fps`)
    lines.push(`累计: ${snapshot.previewSeconds}s / ${snapshot.frameCount} 帧`)
    lines.push(`10bit梯度: ${snapshot.gradient10bitOk ? '通过' : '未通过'} (${snapshot.gradientUniqueSteps} 阶)`)
    lines.push(`core/color NAPI: ${snapshot.colorEngineLinked ? '已链' : '未链'}`)
    if (snapshot.lastError.length > 0) {
      lines.push(`最近错误: ${snapshot.lastError}`)
    }
    if (snapshot.warnings.length > 0) {
      lines.push('警告:')
      snapshot.warnings.forEach((w: string) => lines.push(`- ${w}`))
    }
    lines.push('说明: H0 仅预览，不含拍照/录像。G1b 十分钟需真机停留。')
    return lines.join('\n')
  }
}