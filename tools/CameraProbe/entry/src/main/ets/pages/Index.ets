import { common } from '@kit.AbilityKit'
import { fileIo, picker } from '@kit.CoreFileKit'
import { image } from '@kit.ImageKit'
import { pasteboard } from '@kit.BasicServicesKit'
import { CameraCapabilityProbe } from '../service/CameraCapabilityProbe'
import { ScreenshotPager } from '../service/ScreenshotPager'
import {
  CameraProbeReport,
  LensProbeResult,
  ModeProbeResult,
  ProfileRow,
  ScreenshotPagePlan
} from '../model/ProbeTypes'

@Entry
@Component
struct Index {
  @State statusText: string = '启动中，正在静态枚举镜头…'
  @State reportJson: string = ''
  @State activeTab: number = 0
  @State overviewText: string = ''
  @State selectedLensKey: string = ''
  @State selectedModeValue: number = 0
  @State detailText: string = ''
  @State exportPath: string = ''
  @State shotStatus: string = ''
  @State shotPageIndex: number = 0
  @State shotPlans: ScreenshotPagePlan[] = []
  @State shotFullscreen: boolean = false
  @State copySummaryText: string = ''
  @State legacyToolExpanded: boolean = false
  private report: CameraProbeReport | undefined = undefined
  private hostContext: common.UIAbilityContext | undefined = undefined

  aboutToAppear(): void {
    this.hostContext = this.getUIContext().getHostContext() as common.UIAbilityContext
    this.refreshProbe()
  }

  private refreshProbe(): void {
    const ctx = this.hostContext as common.UIAbilityContext
    this.statusText = '探测中（不打开相机）…'
    const next = CameraCapabilityProbe.run(ctx)
    this.report = next
    this.reportJson = JSON.stringify(next)
    this.copySummaryText = this.buildCopySummary(next)
    const overviewPlans = ScreenshotPager.buildPlans(next, true)
    this.overviewText = overviewPlans.length > 0 ? overviewPlans[0].lines.join('\n') : '无概览'
    const firstLens = next.logicalLenses.length > 0 ? next.logicalLenses[0] :
      (next.physicalLenses.length > 0 ? next.physicalLenses[0] : undefined)
    if (firstLens !== undefined) {
      this.selectedLensKey = firstLens.cameraId
      if (firstLens.modes.length > 0) {
        this.selectedModeValue = firstLens.modes[0].modeValue
      }
    }
    this.shotPlans = ScreenshotPager.buildPlans(next, true)
    this.shotPageIndex = 0
    this.updateDetailText()
    this.statusText = `完成：逻辑${next.logicalLenses.length} / 物理${next.physicalLenses.length}`
  }

  private lensOptions(): LensProbeResult[] {
    if (this.report === undefined) {
      return []
    }
    return [...this.report.logicalLenses, ...this.report.physicalLenses]
  }

  private allProfilesForLens(lens: LensProbeResult): ProfileRow[] {
    const rows: ProfileRow[] = []
    lens.modes.forEach((mode: ModeProbeResult) => {
      mode.profiles.forEach((p: ProfileRow) => {
        if (p.kind === '预览') {
          return
        }
        rows.push(p)
      })
    })
    return rows
  }

  private maxPhotoSize(profiles: ProfileRow[], formats: string[]): string {
    let bestArea = 0
    let bestW = 0
    let bestH = 0
    profiles.forEach((p: ProfileRow) => {
      if (p.kind !== '拍照') {
        return
      }
      if (!formats.includes(p.format)) {
        return
      }
      const area = p.width * p.height
      if (area > bestArea) {
        bestArea = area
        bestW = p.width
        bestH = p.height
      }
    })
    if (bestArea === 0) {
      return '未知'
    }
    return `${bestW}x${bestH}`
  }

  private maxVideoPeak(profiles: ProfileRow[], p010Only: boolean): string {
    const p010Formats: string[] = ['YCBCR_P010', 'YCRCB_P010']
    const candidates: ProfileRow[] = []
    profiles.forEach((p: ProfileRow) => {
      if (p.kind !== '录像') {
        return
      }
      const isP010 = p010Formats.includes(p.format)
      if (p010Only !== isP010) {
        return
      }
      candidates.push(p)
    })
    let maxArea = 0
    candidates.forEach((p: ProfileRow) => {
      const area = p.width * p.height
      if (area > maxArea) {
        maxArea = area
      }
    })
    if (maxArea === 0) {
      return '未知'
    }
    let bestW = 0
    let bestH = 0
    let bestFps = 0
    candidates.forEach((p: ProfileRow) => {
      const area = p.width * p.height
      if (area !== maxArea) {
        return
      }
      if (bestW === 0 || p.fpsMax > bestFps) {
        bestW = p.width
        bestH = p.height
        bestFps = p.fpsMax
      }
    })
    if (bestW === 0) {
      return '未知'
    }
    const fps = bestFps > 0 ? ` ${bestFps}fps` : ''
    return `${bestW}x${bestH}${fps}`
  }

  private lensPeakLines(lens: LensProbeResult): string[] {
    const profiles = this.allProfilesForLens(lens)
    return [
      `XDRAW ${this.maxPhotoSize(profiles, ['DNG_XDRAW'])}`,
      `DNG ${this.maxPhotoSize(profiles, ['DNG'])}`,
      `YUV ${this.maxPhotoSize(profiles, ['YUV_420_SP'])}`,
      `P010 ${this.maxPhotoSize(profiles, ['YCBCR_P010', 'YCRCB_P010'])}`,
      `HEIC ${this.maxPhotoSize(profiles, ['HEIC'])}`,
      `录P010 ${this.maxVideoPeak(profiles, true)}`,
      `录普通 ${this.maxVideoPeak(profiles, false)}`
    ]
  }

  private skipWarning(w: string): boolean {
    if (w.includes('预览') && w.includes('JPEG')) {
      return true
    }
    return false
  }

  private lensFeedbackLines(lens: LensProbeResult): string[] {
    const lines: string[] = []
    if (lens.lensError.length > 0) {
      lines.push(lens.lensError)
    }
    lens.modes.forEach((mode: ModeProbeResult) => {
      if (mode.error.length > 0) {
        lines.push(`${mode.modeName}: ${mode.error}`)
      }
    })
    return lines
  }

  private buildCopySummary(report: CameraProbeReport): string {
    const lines: string[] = [
      `机型: ${report.productModel}`,
      `系统: ${report.displayVersion}`,
      `SDK API: ${report.sdkApiVersion}`,
      `逻辑镜头: ${report.logicalLenses.length}  物理镜头: ${report.physicalLenses.length}`
    ]
    this.lensOptionsFromReport(report).forEach((lens: LensProbeResult) => {
      const tag = lens.isLogical ? '逻辑' : '物理'
      lines.push(`--- ${tag} ${lens.cameraId} ${lens.position}/${lens.lensType} ---`)
      this.lensPeakLines(lens).forEach((line: string) => {
        lines.push(line)
      })
      const feedback = this.lensFeedbackLines(lens)
      if (feedback.length > 0) {
        lines.push(`反馈: ${feedback.join(' | ')}`)
      }
    })
    const warnings = report.warnings.filter((w: string) => !this.skipWarning(w))
    if (warnings.length > 0) {
      lines.push('全局告警:')
      warnings.forEach((w: string) => {
        lines.push(`- ${w}`)
      })
    }
    return lines.join('\n')
  }

  private lensOptionsFromReport(report: CameraProbeReport): LensProbeResult[] {
    return [...report.logicalLenses, ...report.physicalLenses]
  }

  private copyAllSummary(): void {
    const data = pasteboard.createPlainTextData(this.copySummaryText)
    const sysBoard = pasteboard.getSystemPasteboard()
    sysBoard.setData(data)
    this.statusText = '已复制全部摘要'
  }

  private currentLens(): LensProbeResult | undefined {
    return this.lensOptions().find((l: LensProbeResult) => l.cameraId === this.selectedLensKey)
  }

  private currentMode(): ModeProbeResult | undefined {
    const lens = this.currentLens()
    if (lens === undefined) {
      return undefined
    }
    return lens.modes.find((m: ModeProbeResult) => m.modeValue === this.selectedModeValue)
  }

  private updateDetailText(): void {
    const lens = this.currentLens()
    const mode = this.currentMode()
    if (lens === undefined || mode === undefined) {
      this.detailText = '无可选镜头或模式'
      return
    }
    const lines: string[] = []
    lines.push(`镜头 ${lens.cameraId} (${lens.isLogical ? '逻辑' : '物理'})`)
    lines.push(`${lens.position} / ${lens.lensType} / ${lens.connection}`)
    this.lensPeakLines(lens).forEach((line: string) => {
      lines.push(line)
    })
    lines.push(`模式: ${mode.modeName}`)
    if (mode.error.length > 0) {
      lines.push(`备注: ${mode.error}`)
    }
    mode.profiles.forEach((p: ProfileRow, i: number) => {
      if (p.kind === '预览') {
        return
      }
      const fps = p.fpsMax > 0 ? ` ${p.fpsMin}-${p.fpsMax}fps` : ''
      lines.push(`${i + 1}. ${p.kind} ${p.format} ${p.width}x${p.height}${fps}`)
    })
    if (mode.profiles.length === 0) {
      lines.push('未知（无静态配置条目）')
    }
    this.detailText = lines.join('\n')
    if (this.report !== undefined) {
      this.shotPlans = ScreenshotPager.buildPlans(this.report, true)
    }
  }

  private prevShotPage(): void {
    if (this.shotPageIndex > 0) {
      this.shotPageIndex--
    }
  }

  private nextShotPage(): void {
    if (this.shotPageIndex < this.shotPlans.length - 1) {
      this.shotPageIndex++
    }
  }

  private async exportJson(): Promise<void> {
    const ctx = this.hostContext as common.UIAbilityContext
    const path = `${ctx.filesDir}/camera_probe_report.json`
    const file = fileIo.openSync(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY)
    fileIo.writeSync(file.fd, this.reportJson)
    fileIo.closeSync(file.fd)
    this.exportPath = path
    this.statusText = 'JSON 已导出'
  }

  private async saveJsonViaPicker(): Promise<void> {
    const ctx = this.hostContext as common.UIAbilityContext
    const model = this.report !== undefined ? this.report.productModel : 'report'
    const saveOpts = new picker.DocumentSaveOptions()
    saveOpts.newFileNames = [`camera_probe_${model}.json`]
    const docPicker = new picker.DocumentViewPicker(ctx)
    const uris = await docPicker.save(saveOpts)
    if (uris.length === 0) {
      this.statusText = '已取消另存'
      return
    }
    const out = fileIo.openSync(uris[0], fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC)
    fileIo.writeSync(out.fd, this.reportJson)
    fileIo.closeSync(out.fd)
    this.exportPath = uris[0]
    this.statusText = 'JSON 已另存到系统'
  }

  private async saveCurrentShotPage(): Promise<void> {
    if (this.shotPlans.length === 0) {
      this.shotStatus = '无截图页'
      return
    }
    const ctx = this.hostContext as common.UIAbilityContext
    const dir = `${ctx.filesDir}/probe_shots`
    fileIo.mkdirSync(dir, true)
    const ui = this.getUIContext()
    const snap = ui.getComponentSnapshot()
    await new Promise<void>((resolve) => setTimeout(resolve, 80))
    const pm = await snap.get('shot_page')
    const packer = image.createImagePacker()
    const buf = await packer.packToData(pm, { format: 'image/png', quality: 100 })
    const filePath = `${dir}/probe_${this.shotPageIndex + 1}.png`
    const file = fileIo.openSync(filePath, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY)
    fileIo.writeSync(file.fd, buf)
    fileIo.closeSync(file.fd)
    this.shotStatus = `本页已保存 ${filePath}`
  }

  private async capturePagedShots(): Promise<void> {
    if (this.report === undefined || this.shotPlans.length === 0) {
      this.shotStatus = '无截图页'
      return
    }
    const ctx = this.hostContext as common.UIAbilityContext
    const dir = `${ctx.filesDir}/probe_shots`
    fileIo.mkdirSync(dir, true)
    const ui = this.getUIContext()
    const snap = ui.getComponentSnapshot()
    let saved = 0
    for (let i = 0; i < this.shotPlans.length; i++) {
      this.shotPageIndex = i
      await new Promise<void>((resolve) => setTimeout(resolve, 120))
      const pm = await snap.get('shot_page')
      const packer = image.createImagePacker()
      const buf = await packer.packToData(pm, { format: 'image/png', quality: 100 })
      const filePath = `${dir}/probe_${i + 1}.png`
      const file = fileIo.openSync(filePath, fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.WRITE_ONLY)
      fileIo.writeSync(file.fd, buf)
      fileIo.closeSync(file.fd)
      saved++
    }
    this.shotStatus = `已保存 ${saved} 张至 ${dir}`
  }

  @Builder
  lensCompactCard(lens: LensProbeResult) {
    Column({ space: 2 }) {
      Text(`${lens.isLogical ? '逻辑' : '物理'} ${lens.cameraId}`)
        .fontSize(11)
        .fontWeight(FontWeight.Medium)
        .fontColor('#1A1A1A')
      Text(`${lens.position} · ${lens.lensType}`)
        .fontSize(9)
        .fontColor('#555555')
      ForEach(this.lensPeakLines(lens), (line: string) => {
        Text(line)
          .fontSize(9)
          .fontColor('#333333')
          .width('100%')
      })
      if (this.lensFeedbackLines(lens).length > 0) {
        Text(this.lensFeedbackLines(lens).join(' '))
          .fontSize(8)
          .fontColor('#A04000')
          .maxLines(2)
      }
    }
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 8, right: 8, top: 6, bottom: 6 })
    .margin({ bottom: 4 })
    .width('100%')
    .backgroundColor('#F4F6F8')
    .borderRadius(6)
  }

  @Builder
  shotPageBody(plan: ScreenshotPagePlan) {
    Column({ space: 4 }) {
      Text(plan.title)
        .fontSize(13)
        .fontWeight(FontWeight.Bold)
        .fontColor('#1A1A1A')
      Scroll() {
        Column({ space: 2 }) {
          ForEach(plan.lines, (line: string) => {
            Text(line)
              .fontSize(11)
              .fontColor('#333333')
              .width('100%')
              .maxLines(3)
              .textOverflow({ overflow: TextOverflow.None })
          })
        }
        .width('100%')
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
    }
    .padding(12)
    .backgroundColor('#F7F7F7')
    .width('100%')
    .height('100%')
  }

  @Builder
  shotPagerBar() {
    Row({ space: 8 }) {
      Button('上一页')
        .enabled(this.shotPageIndex > 0)
        .onClick(() => this.prevShotPage())
      Text(`${this.shotPageIndex + 1}/${this.shotPlans.length}`)
        .fontSize(13)
      Button('下一页')
        .enabled(this.shotPageIndex < this.shotPlans.length - 1)
        .onClick(() => this.nextShotPage())
      Button('截本页')
        .onClick(() => {
          this.saveCurrentShotPage()
        })
    }
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .margin({ top: 6, bottom: 6 })
  }

  @Builder
  legacyToolPanel() {
    Column() {
      Row({ space: 8 }) {
        Button('导出 JSON')
          .onClick(() => {
            this.exportJson()
          })
        Button('另存 JSON')
          .onClick(() => {
            this.saveJsonViaPicker()
          })
        Button('全屏翻页')
          .onClick(() => {
            this.shotFullscreen = true
          })
        Button('批量截图')
          .onClick(() => {
            this.capturePagedShots()
          })
      }
      .margin({ top: 4, bottom: 8 })

      if (this.exportPath.length > 0) {
        Text(`JSON: ${this.exportPath}`)
          .fontSize(11)
          .fontColor('#0A7C42')
      }
      if (this.shotStatus.length > 0) {
        Text(this.shotStatus)
          .fontSize(11)
          .fontColor('#0A7C42')
      }

      Tabs({ barPosition: BarPosition.Start, index: this.activeTab }) {
        TabContent() {
          Scroll() {
            Text(this.overviewText)
              .fontSize(13)
              .fontColor('#222222')
              .width('100%')
          }
          .width('100%')
          .height('100%')
        }.tabBar('概览')

        TabContent() {
          Column({ space: 8 }) {
            Scroll() {
              Row({ space: 8 }) {
                ForEach(this.lensOptions(), (lens: LensProbeResult) => {
                  Button(`${lens.isLogical ? '逻辑' : '物理'} ${lens.cameraId}`)
                    .fontSize(11)
                    .backgroundColor(this.selectedLensKey === lens.cameraId ? '#0A59F7' : '#E5E5E5')
                    .fontColor(this.selectedLensKey === lens.cameraId ? Color.White : '#333333')
                    .onClick(() => {
                      this.selectedLensKey = lens.cameraId
                      const mode = lens.modes[0]
                      if (mode !== undefined) {
                        this.selectedModeValue = mode.modeValue
                      }
                      this.updateDetailText()
                    })
                })
              }
            }
            .scrollable(ScrollDirection.Horizontal)
            .width('100%')
            .height(44)

            Scroll() {
              Row({ space: 8 }) {
                ForEach(this.currentLens()?.modes ?? [], (mode: ModeProbeResult) => {
                  Button(mode.modeName)
                    .fontSize(11)
                    .backgroundColor(this.selectedModeValue === mode.modeValue ? '#0A59F7' : '#E5E5E5')
                    .fontColor(this.selectedModeValue === mode.modeValue ? Color.White : '#333333')
                    .onClick(() => {
                      this.selectedModeValue = mode.modeValue
                      this.updateDetailText()
                    })
                })
              }
            }
            .scrollable(ScrollDirection.Horizontal)
            .width('100%')
            .height(40)

            Scroll() {
              Text(this.detailText)
                .fontSize(13)
                .fontColor('#222222')
                .width('100%')
            }
            .layoutWeight(1)
            .width('100%')
          }
          .width('100%')
          .height(280)
        }.tabBar('明细')
      }
      .onChange((idx: number) => {
        this.activeTab = idx
      })
      .width('100%')
      .height(320)

      if (this.shotPlans.length > 0) {
        this.shotPagerBar()
      }
    }
    .width('100%')
  }

  build() {
    Stack() {
      if (!this.shotFullscreen) {
        Column() {
          Text('镜头峰值（云机）')
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .margin({ top: 8, bottom: 2 })
          Text(this.statusText)
            .fontSize(12)
            .fontColor('#666666')
          if (this.report !== undefined) {
            Text(`${this.report.productModel} · ${this.report.displayVersion}`)
              .fontSize(11)
              .fontColor('#444444')
              .margin({ bottom: 4 })
          }

          Row({ space: 8 }) {
            Button('重新探测')
              .fontSize(12)
              .height(32)
              .onClick(() => this.refreshProbe())
            Button('复制全部摘要')
              .fontSize(12)
              .height(32)
              .backgroundColor('#0A7C42')
              .onClick(() => this.copyAllSummary())
          }
          .width('100%')
          .margin({ bottom: 6 })

          Scroll() {
            Column({ space: 0 }) {
              ForEach(this.lensOptions(), (lens: LensProbeResult) => {
                this.lensCompactCard(lens)
              })
            }
            .width('100%')
          }
          .layoutWeight(1)
          .width('100%')
          .scrollBar(BarState.Off)

          Button(this.legacyToolExpanded ? '收起原工具' : '展开原工具')
            .fontSize(11)
            .height(28)
            .margin({ top: 6, bottom: 4 })
            .onClick(() => {
              this.legacyToolExpanded = !this.legacyToolExpanded
            })

          if (this.legacyToolExpanded) {
            this.legacyToolPanel()
          }
        }
        .height('100%')
        .width('100%')
        .padding({ left: 10, right: 10, bottom: 8 })
        .backgroundColor(Color.White)
      }

      if (this.legacyToolExpanded && this.shotPlans.length > 0) {
        Column() {
          if (this.shotFullscreen) {
            Row() {
              Text('全屏截图翻页（可停留）')
                .fontSize(16)
                .fontWeight(FontWeight.Bold)
                .layoutWeight(1)
              Button('退出')
                .onClick(() => {
                  this.shotFullscreen = false
                })
            }
            .width('100%')
            .margin({ top: 8, bottom: 4 })
          }

          Column() {
            this.shotPageBody(this.shotPlans[this.shotPageIndex])
          }
          .id('shot_page')
          .layoutWeight(this.shotFullscreen ? 1 : 0)
          .width('100%')
          .height(this.shotFullscreen ? undefined : 1)
          .opacity(this.shotFullscreen ? 1 : 0)

          if (this.shotFullscreen) {
            this.shotPagerBar()
          }
        }
        .height(this.shotFullscreen ? '100%' : 1)
        .width('100%')
        .padding(this.shotFullscreen ? { left: 12, right: 12, bottom: 12 } : { left: 0, right: 0, bottom: 0 })
        .backgroundColor(this.shotFullscreen ? Color.White : Color.Transparent)
      }
    }
    .width('100%')
    .height('100%')
  }
}