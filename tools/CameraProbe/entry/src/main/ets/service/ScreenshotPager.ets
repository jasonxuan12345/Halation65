import {
  CameraProbeReport,
  LensProbeResult,
  ModeProbeResult,
  ProfileRow,
  ScreenshotPagePlan
} from '../model/ProbeTypes'

const LINES_PER_PAGE = 30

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
    const allLenses: LensProbeResult[] = []
    report.logicalLenses.forEach((l: LensProbeResult) => allLenses.push(l))
    report.physicalLenses.forEach((l: LensProbeResult) => allLenses.push(l))
    allLenses.forEach((lens: LensProbeResult) => {
      const tag = lens.isLogical ? '逻辑镜' : '物理镜'
      const label = `${tag} ${lens.position}/${lens.lensType}`
      plans.push(...ScreenshotPager.paginate(label, '镜头首屏',
        ScreenshotPager.lensFirstScreenLines(lens), report))
      lens.modes.forEach((mode: ModeProbeResult) => {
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
      lines.push(`[逻辑] ${l.cameraId} ${l.position} ${l.lensType} 峰值照:${l.peak.maxPhoto}`)
    })
    report.physicalLenses.forEach((l: LensProbeResult) => {
      lines.push(`[物理] ${l.cameraId} ${l.position} ${l.lensType} 峰值照:${l.peak.maxPhoto}`)
    })
    if (report.warnings.length > 0) {
      lines.push('告警:')
      report.warnings.forEach((w: string) => lines.push(`- ${w}`))
    }
    return lines
  }

  private static lensFirstScreenLines(lens: LensProbeResult): string[] {
    const lines: string[] = ScreenshotPager.lensMetaLines(lens)
    lines.push('--- 各格式最高分辨率 ---')
    lines.push(`最高拍照: ${lens.peak.maxPhoto}`)
    lines.push(`最高录像: ${lens.peak.maxVideo}`)
    lines.push(`最高P010: ${lens.peak.maxP010}`)
    lines.push(`最高RAW: ${lens.peak.maxRaw}`)
    lines.push(`模式数: ${lens.modes.length}`)
    lens.modes.forEach((m: ModeProbeResult) => {
      lines.push(`· ${m.modeName}: 配置${m.profiles.length}条`)
    })
    return lines
  }

  private static lensMetaLines(lens: LensProbeResult): string[] {
    const lines: string[] = [
      `镜头ID: ${lens.cameraId}`,
      `位置: ${lens.position}  类型: ${lens.lensType}`,
      `连接: ${lens.connection}  逻辑: ${lens.isLogical ? '是' : '否'}`,
      `朝向: ${lens.orientation}°  远端: ${lens.hostDevice}`,
      `远端类型: ${lens.hostDeviceType}`,
      `构成镜头: ${lens.constituentIds.length > 0 ? lens.constituentIds.join(',') : '无'}`
    ]
    if (lens.lensError.length > 0) {
      lines.push(`镜头错误: ${lens.lensError}`)
    }
    if (lens.lensEquivalentFocalLength.length > 0) {
      lines.push(`等效焦距: ${lens.lensEquivalentFocalLength}`)
    }
    if (lens.lensFocalLength >= 0) {
      lines.push(`实际焦距: ${lens.lensFocalLength}`)
    }
    if (lens.minimumFocusDistance >= 0) {
      lines.push(`最近对焦: ${lens.minimumFocusDistance}`)
    }
    if (lens.sensorPhysicalSize.length > 0) {
      lines.push(`传感器尺寸: ${lens.sensorPhysicalSize}`)
    }
    if (lens.sensorPixelArraySize.length > 0) {
      lines.push(`像素阵列: ${lens.sensorPixelArraySize}`)
    }
    if (lens.sensorColorFilterArrangement.length > 0) {
      lines.push(`CFA: ${lens.sensorColorFilterArrangement}`)
    }
    if (lens.automotiveCameraPosition.length > 0) {
      lines.push(`车载位: ${lens.automotiveCameraPosition}`)
    }
    if (lens.lensDistortion.length > 0) {
      lines.push(`畸变系数: ${lens.lensDistortion}`)
    }
    if (lens.lensIntrinsicCalibration.length > 0) {
      lines.push(`内参标定: ${lens.lensIntrinsicCalibration}`)
    }
    return lines
  }

  private static detailLines(lens: LensProbeResult, mode: ModeProbeResult): string[] {
    const lines: string[] = ScreenshotPager.lensMetaLines(lens)
    lines.push(`场景模式: ${mode.modeName} (${mode.modeValue})`)
    lines.push(`静态配置条数: ${mode.profiles.length}`)
    if (mode.metadataTypes.length > 0) {
      lines.push(`元数据类型: ${mode.metadataTypes.join(',')}`)
    }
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