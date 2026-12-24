import { BakeMidSample, ColorRegressionResult } from '../types/libhalation65_native'

export interface H1BakeSummary {
  status: number
  bakeMs: number
  baseParseStatus: number
  lookParseStatus: number
  baseParseDetail?: string
  lookParseDetail?: string
  byteLength: number
  midSample: BakeMidSample
  baseOpacity: number
  lookOpacity: number
}

export class ColorH1Report {
  static build(
    productModel: string,
    sdkApiVersion: number,
    displayVersion: string,
    pingLinked: boolean,
    sampleHlg: string,
    regression: ColorRegressionResult | undefined,
    bake: H1BakeSummary | undefined,
    baseName: string,
    lookName: string,
    baseOpacity: number,
    lookOpacity: number,
    extra: string
  ): string {
    const lines: string[] = []
    lines.push('=== Halation65 H1 色彩离线自检 ===')
    lines.push(`机型: ${productModel || '（未采集）'}`)
    lines.push(`系统: ${displayVersion || '—'} API${sdkApiVersion || '—'}`)
    lines.push(`IDT/ODT: 固定 HLG→HLG（方案 B）`)
    lines.push(`core/color 链接: ${pingLinked ? '是' : '否'} · HLG 探针 ${sampleHlg}`)
    if (regression !== undefined) {
      lines.push(`回归烘焙: ${regression.ok ? '通过' : '失败'} · ${regression.bakeMs.toFixed(3)} ms · xorMix64=${regression.xorMix64}`)
      if (regression.failures.length > 0) {
        lines.push('回归失败明细:')
        regression.failures.forEach((f: string) => lines.push(`  - ${f}`))
      }
    }
    lines.push(`Base 槽: ${baseName.length > 0 ? baseName : '（未选）'} · 强度 ${baseOpacity.toFixed(2)}`)
    lines.push(`Look 槽: ${lookName.length > 0 ? lookName : '（未选）'} · 强度 ${lookOpacity.toFixed(2)}`)
    if (bake !== undefined) {
      const mid = bake.midSample
      lines.push(
        `烘焙 status=${bake.status} · ${bake.bakeMs.toFixed(3)} ms · RGBA16F ${bake.byteLength} bytes` +
          ` · 记录强度 base=${bake.baseOpacity.toFixed(2)} look=${bake.lookOpacity.toFixed(2)}`)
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