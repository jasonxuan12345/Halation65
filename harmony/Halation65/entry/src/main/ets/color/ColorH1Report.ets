import { BakeDualLutResult, ColorRegressionResult } from '../types/libhalation65_native'

export class ColorH1Report {
  static build(
    pingLinked: boolean,
    sampleHlg: string,
    regression: ColorRegressionResult | undefined,
    bake: BakeDualLutResult | undefined,
    baseName: string,
    lookName: string,
    extra: string
  ): string {
    const lines: string[] = []
    lines.push('=== Halation65 H1 色彩离线自检 ===')
    lines.push(`core/color 链接: ${pingLinked ? '是' : '否'} · HLG 探针 ${sampleHlg}`)
  if (regression !== undefined) {
      lines.push(`回归烘焙: ${regression.ok ? '通过' : '失败'} · ${regression.bakeMs.toFixed(3)} ms · xorMix64=${regression.xorMix64}`)
      if (regression.failures.length > 0) {
        lines.push('回归失败明细:')
        regression.failures.forEach((f: string) => lines.push(`  - ${f}`))
      }
    }
    lines.push(`Base: ${baseName.length > 0 ? baseName : '（未选）'}`)
    lines.push(`Look: ${lookName.length > 0 ? lookName : '（未选）'}`)
  if (bake !== undefined) {
      const mid = bake.midSample
      lines.push(
        `烘焙 status=${bake.status} · ${bake.bakeMs.toFixed(3)} ms · RGBA16F ${bake.byteLength} bytes`)
      lines.push(
        `解析 base=${bake.baseParseStatus}${bake.baseParseDetail !== undefined ? ' ' + bake.baseParseDetail : ''}`)
      lines.push(
        `解析 look=${bake.lookParseStatus}${bake.lookParseDetail !== undefined ? ' ' + bake.lookParseDetail : ''}`)
      lines.push(`中灰四面体采样 R=${mid.r.toFixed(6)} G=${mid.g.toFixed(6)} B=${mid.b.toFixed(6)}`)
    }
    if (extra.length > 0) {
      lines.push(extra)
    }
    return lines.join('\n')
  }
}