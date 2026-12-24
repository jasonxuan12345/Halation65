import { BakeMidSample, ColorRegressionResult } from '../types/libhalation65_native'

export interface H1BakeSummary {
  testKind: string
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
  odtMode: number
}

export class ColorH1Report {
  static build(
    productModel: string,
    sdkApiVersion: number,
    displayVersion: string,
    pingLinked: boolean,
    sampleHlg: string,
    regression: ColorRegressionResult | undefined,
    hlgBake: H1BakeSummary | undefined,
    rec709Bake: H1BakeSummary | undefined,
    baseName: string,
    lookName: string,
    useBuiltin: boolean,
    baseOpacity: number,
    lookOpacity: number,
    extra: string
  ): string {
    const lines: string[] = []
    lines.push('=== Halation65 H1 色彩离线验收（分轨，不依赖 H0）===')
    lines.push(`机型: ${productModel || '（未采集）'}`)
    lines.push(`系统: ${displayVersion || '—'} API${sdkApiVersion || '—'}`)
    lines.push(`采集 IDT: 固定 BT.2020 HLG（方案 B，无 Apple Log / 8-bit 开关）`)
    lines.push(`core/color 链接: ${pingLinked ? '是' : '否'} · HLG 探针 ${sampleHlg}`)
    if (regression !== undefined) {
      lines.push(
        `共享中性 HLG→HLG 回归: ${regression.ok ? '通过' : '失败'} · ` +
          `${regression.bakeMs.toFixed(3)} ms · xorMix64=${regression.xorMix64}`)
      if (regression.failures.length > 0) {
        lines.push('回归失败明细:')
        regression.failures.forEach((f: string) => lines.push(`  - ${f}`))
      }
    }
    lines.push('--- 测试 A：HLG 中性出片（无创意 LUT，DR-008）---')
    if (hlgBake !== undefined) {
      const mid = hlgBake.midSample
      lines.push(
        `${hlgBake.testKind} status=${hlgBake.status} · ${hlgBake.bakeMs.toFixed(3)} ms · ` +
          `RGBA16F ${hlgBake.byteLength} bytes · ODT=HLG`)
      lines.push(`中灰四面体采样 R=${mid.r.toFixed(6)} G=${mid.g.toFixed(6)} B=${mid.b.toFixed(6)}`)
    } else {
      lines.push('（尚未运行测试 A）')
    }
    lines.push('--- 测试 B：Rec709 域 RGBA16F 双 LUT 诊断（非 HEVC/非 HLG 成片）---')
    lines.push(
      `LUT 来源: ${useBuiltin ? '内置参考（无文件）' : '导入文件'} · ` +
        `Base=${baseName.length > 0 ? baseName : '—'} · Look=${lookName.length > 0 ? lookName : '—'}`)
    lines.push(`Base 强度 ${baseOpacity.toFixed(2)} · Look 强度 ${lookOpacity.toFixed(2)}`)
    if (rec709Bake !== undefined) {
      const mid = rec709Bake.midSample
      lines.push(
        `${rec709Bake.testKind} status=${rec709Bake.status} · ${rec709Bake.bakeMs.toFixed(3)} ms · ` +
          `RGBA16F ${rec709Bake.byteLength} bytes · ODT=Rec709 Filmic（诊断专用）`)
      lines.push(
        `解析 base=${rec709Bake.baseParseStatus}` +
          `${rec709Bake.baseParseDetail !== undefined ? ' ' + rec709Bake.baseParseDetail : ''}`)
      lines.push(
        `解析 look=${rec709Bake.lookParseStatus}` +
          `${rec709Bake.lookParseDetail !== undefined ? ' ' + rec709Bake.lookParseDetail : ''}`)
      lines.push(`中灰四面体采样 R=${mid.r.toFixed(6)} G=${mid.g.toFixed(6)} B=${mid.b.toFixed(6)}`)
    } else {
      lines.push('（尚未运行测试 B）')
    }
    lines.push('--- H2 范围备忘 ---')
    lines.push('GPU 四面体采样、预览/录像 LUT 绑定、Main10 HLG 编码不在 H1；见 docs/H1_color_offline.md')
    if (extra.length > 0) {
      lines.push(extra)
    }
    return lines.join('\n')
  }
}