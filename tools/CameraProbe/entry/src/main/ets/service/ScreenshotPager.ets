import {
  CameraProbeReport,
  LensProbeResult,
  ModeProbeResult,
  ProfileRow,
  ScreenshotPagePlan
} from '../model/ProbeTypes'

const LINES_PER_PAGE = 22

export class ScreenshotPager {
  static buildPlans(report: CameraProbeReport, includeOverview: boolean): ScreenshotPagePlan[] {
    const plans: ScreenshotPagePlan[] = []
    if (includeOverview) {
      plans.push(...ScreenshotPager.paginate(
        '概览',
        '全部',
        ScreenshotPager.overviewLines(report),
        report
      ))
    }
    report.logicalLenses.forEach((lens: LensProbeResult) => {
      lens.modes.forEach((mode: ModeProbeResult) => {
        const label = `逻辑镜 ${lens.position}/${lens.lensType}`
        plans.push(...ScreenshotPager.paginate(label, mode.modeName,
          ScreenshotPager.detailLines(lens, mode), report))
      })
    })
    report.physicalLenses.forEach((lens: LensProbeResult) => {
      lens.modes.forEach((mode: ModeProbeResult) => {
        const label = `物理镜 ${lens.position}/${lens.lensType}`
        plans.push(...ScreenshotPager.paginate(label, mode.modeName,
          ScreenshotPager.detailLines(lens, mode), report))
      })
    })
    return plans
  }

  private static overviewLines(report: CameraProbeReport): string[] {
    const lines: string[] = [
      `机型: ${report.productModel}`,
      `系统: ${report.displayVersion}`,
      `SDK API: ${report.sdkApiVersion}`,
      `探测时间: ${report.probedAt}`,
      `逻辑镜头数(去重): ${report.logicalLenses.length}`,
      `物理镜头数(去重): ${report.physicalLenses.length}`
    ]
    report.logicalLenses.forEach((l: LensProbeResult) => {
      lines.push(`[逻辑] ${l.cameraId} ${l.position} ${l.lensType} 模式${l.modes.length}`)
    })
    report.physicalLenses.forEach((l: LensProbeResult) => {
      lines.push(`[物理] ${l.cameraId} ${l.position} ${l.lensType} 模式${l.modes.length}`)
    })
    if (report.warnings.length > 0) {
      lines.push('告警:')
      report.warnings.forEach((w: string) => lines.push(`- ${w}`))
    }
    return lines
  }

  private static detailLines(lens: LensProbeResult, mode: ModeProbeResult): string[] {
    const lines: string[] = [
      `镜头ID: ${lens.cameraId}`,
      `位置: ${lens.position}  类型: ${lens.lensType}`,
      `连接: ${lens.connection}  逻辑: ${lens.isLogical ? '是' : '否'}`,
      `朝向: ${lens.orientation}°  远端: ${lens.hostDevice}`,
      `构成镜头: ${lens.constituentIds.length > 0 ? lens.constituentIds.join(',') : '无'}`,
      `场景模式: ${mode.modeName} (${mode.modeValue})`,
      `静态配置条数: ${mode.profiles.length}`
    ]
    if (mode.error.length > 0) {
      lines.push(`备注: ${mode.error}`)
    }
    mode.profiles.forEach((p: ProfileRow, idx: number) => {
      const fps = p.fpsMax > 0 ? ` ${p.fpsMin}-${p.fpsMax}fps` : ''
      lines.push(`${idx + 1}. [${p.kind}] ${p.format} ${p.width}x${p.height}${fps}`)
    })
  return lines
  }

  private static paginate(lensLabel: string, modeLabel: string, lines: string[],
    report: CameraProbeReport): ScreenshotPagePlan[] {
    const chunks: string[][] = []
    for (let i = 0; i < lines.length; i += LINES_PER_PAGE) {
      chunks.push(lines.slice(i, i + LINES_PER_PAGE))
    }
    if (chunks.length === 0) {
      chunks.push(['无数据'])
    }
    const total = chunks.length
    const plans: ScreenshotPagePlan[] = []
    chunks.forEach((chunk: string[], index: number) => {
      plans.push({
        lensLabel,
        modeLabel,
        pageIndex: index + 1,
        pageTotal: total,
        title: `${report.productModel} | ${report.displayVersion} | ${lensLabel} | ${modeLabel} | ${index + 1}/${total}`,
        lines: chunk
      })
    })
    return plans
  }
}