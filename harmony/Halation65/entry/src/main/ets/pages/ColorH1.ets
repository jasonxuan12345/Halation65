import { common } from '@kit.AbilityKit'
import { pasteboard, deviceInfo } from '@kit.BasicServicesKit'
import { fileIo, picker } from '@kit.CoreFileKit'
import { router } from '@kit.ArkUI'
import { util } from '@kit.ArkTS'
import { ColorH1Report, H1BakeSummary } from '../color/ColorH1Report'
import {
  BakeDualLutOptions,
  BakeDualLutResult,
  ColorEnginePingResult,
  ColorRegressionResult
} from '../types/libhalation65_native'
import nativeBridge from 'libhalation65_native.so'

const IDT_HLG: number = 0
const ODT_HDR_HLG: number = 1

@Entry
@Component
struct ColorH1 {
  @State statusText: string = 'H1 离线：选 cube 后点烘焙（不依赖 H0 预览）'
  @State reportText: string = ''
  @State baking: boolean = false
  @State pingLinked: boolean = false
  @State sampleHlg: string = ''
  @State regression: ColorRegressionResult | undefined = undefined
  @State lastBake: H1BakeSummary | undefined = undefined
  @State baseName: string = ''
  @State lookName: string = ''
  @State baseCubeText: string = ''
  @State lookCubeText: string = ''
  @State baseOpacity: number = 1.0
  @State lookOpacity: number = 1.0
  @State skinProtect: number = 0.75
  @State density: number = 0.25
  private hostContext: common.UIAbilityContext | undefined = undefined

  aboutToAppear(): void {
    this.hostContext = this.getUIContext().getHostContext() as common.UIAbilityContext
    this.runSelfCheck()
  }

  private invalidateBake(): void {
    this.lastBake = undefined
  }

  private refreshReport(extra: string = ''): void {
    this.reportText = ColorH1Report.build(
      deviceInfo.productModel,
      deviceInfo.sdkApiVersion,
      deviceInfo.displayVersion,
      this.pingLinked,
      this.sampleHlg,
      this.regression,
      this.lastBake,
      this.baseName,
      this.lookName,
      this.baseOpacity,
      this.lookOpacity,
      extra
    )
  }

  private runSelfCheck(): void {
    const ping = nativeBridge.colorEnginePing() as ColorEnginePingResult
    this.pingLinked = ping.linked === true
    this.sampleHlg = ping.sampleHlg
    this.regression = nativeBridge.runColorRegression() as ColorRegressionResult
    this.statusText = this.regression.ok ? '自检通过，可导入 cube 烘焙' :
      `自检失败，见报告（${this.regression.failures.length} 条）`
    this.refreshReport()
  }

  private readUriText(uri: string): string {
    const file = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY)
    const stat = fileIo.statSync(uri)
    const buf = new ArrayBuffer(stat.size)
    fileIo.readSync(file.fd, buf)
    fileIo.closeSync(file.fd)
    const decoder = new util.TextDecoder('utf-8', { ignoreBOM: true })
    return decoder.decode(new Uint8Array(buf))
  }

  private baseNameFromUri(uri: string): string {
    const slash = uri.lastIndexOf('/')
    return slash >= 0 ? uri.substring(slash + 1) : uri
  }

  private async pickCube(slot: string): Promise<void> {
    const ctx = this.hostContext
    if (ctx === undefined) {
      this.statusText = '上下文未就绪'
      return
    }
    const docPicker = new picker.DocumentViewPicker(ctx)
    const opts = new picker.DocumentSelectOptions()
    opts.maxSelectNumber = 1
    const uris = await docPicker.select(opts)
    if (uris.length === 0) {
      return
    }
    const text = this.readUriText(uris[0])
    const name = this.baseNameFromUri(uris[0])
    if (slot === 'base') {
      this.baseCubeText = text
      this.baseName = name
    } else {
      this.lookCubeText = text
      this.lookName = name
    }
    this.invalidateBake()
    this.statusText = `已选 ${slot}：${name}`
    this.refreshReport()
  }

  private buildOptions(): BakeDualLutOptions {
    return {
      idtMode: IDT_HLG,
      odtMode: ODT_HDR_HLG,
      baseOpacity: this.baseOpacity,
      lookOpacity: this.lookOpacity,
      wbAb: 0,
      wbGm: 0,
      ambientCctKelvin: 5500,
      skinProtect: this.skinProtect,
      density: this.density,
      highlightKnee: 0.82,
      highlightDesat: 0.65,
      baseCubeText: this.baseCubeText,
      lookCubeText: this.lookCubeText,
      baseFileName: this.baseName,
      lookFileName: this.lookName
    }
  }

  private summaryFromResult(result: BakeDualLutResult): H1BakeSummary {
    return {
      status: result.status,
      bakeMs: result.bakeMs,
      baseParseStatus: result.baseParseStatus,
      lookParseStatus: result.lookParseStatus,
      baseParseDetail: result.baseParseDetail,
      lookParseDetail: result.lookParseDetail,
      byteLength: result.byteLength,
      midSample: result.midSample,
      baseOpacity: this.baseOpacity,
      lookOpacity: this.lookOpacity
    }
  }

  private async runBake(): Promise<void> {
    if (this.baking) {
      return
    }
    this.baking = true
    this.statusText = '烘焙中（原生线程）…'
    try {
      const result = await nativeBridge.bakeDualLutAsync(this.buildOptions()) as BakeDualLutResult
      this.lastBake = this.summaryFromResult(result)
      if (result.status === 0) {
        this.statusText = `烘焙完成 · ${result.bakeMs.toFixed(3)} ms · ${result.byteLength} 字节 RGBA16F`
      } else {
        this.statusText = `烘焙失败 status=${result.status}`
      }
    } catch (err) {
      this.statusText = `烘焙异常: ${JSON.stringify(err)}`
      this.refreshReport(String(err))
      this.baking = false
      return
    }
    this.baking = false
    this.refreshReport()
  }

  private copyReport(): void {
    const pasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.reportText)
    pasteboard.getSystemPasteboard().setData(pasteData).then(() => {
      this.statusText = 'H1 报告已复制'
    }).catch((err: Object) => {
      this.statusText = `剪贴板失败: ${JSON.stringify(err)}`
    })
  }

  build() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Button('← H0')
          .onClick(() => router.back())
        Text(this.statusText)
          .fontSize(13)
          .fontColor('#EEEEEE')
          .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 8 })

      Row({ space: 8 }) {
        Button('选 Base .cube')
          .onClick(() => { this.pickCube('base') })
        Button('选 Look .cube')
          .onClick(() => { this.pickCube('look') })
      }
      .padding({ left: 12, right: 12 })

      Text(`Base: ${this.baseName || '—'}  ·  Look: ${this.lookName || '—'}`)
        .fontSize(12)
        .fontColor('#BBBBBB')
        .padding({ left: 12, right: 12 })

      Text('采集与输出：固定 BT.2020 HLG（无 Apple Log / SDR 开关）')
        .fontSize(11)
        .fontColor('#888888')
        .padding({ left: 12, right: 12 })

      Text(`Base 强度 ${this.baseOpacity.toFixed(2)}`)
        .fontSize(12)
        .fontColor('#CCC')
        .padding({ left: 12 })
      Slider({ value: this.baseOpacity, min: 0, max: 1, step: 0.01 })
        .onChange((v: number) => {
          this.baseOpacity = v
          this.invalidateBake()
          this.refreshReport()
        })
        .padding({ left: 12, right: 12 })

      Text(`Look 强度 ${this.lookOpacity.toFixed(2)}`)
        .fontSize(12)
        .fontColor('#CCC')
        .padding({ left: 12 })
      Slider({ value: this.lookOpacity, min: 0, max: 1, step: 0.01 })
        .onChange((v: number) => {
          this.lookOpacity = v
          this.invalidateBake()
          this.refreshReport()
        })
        .padding({ left: 12, right: 12 })

      Row({ space: 12 }) {
        Button('重新自检')
          .onClick(() => { this.runSelfCheck() })
        Button(this.baking ? '烘焙中…' : '烘焙 LUT')
          .enabled(!this.baking)
          .onClick(() => { this.runBake() })
        Button('复制报告')
          .onClick(() => { this.copyReport() })
      }
      .padding(12)
      .justifyContent(FlexAlign.Center)

      Scroll() {
        Text(this.reportText)
          .fontSize(12)
          .fontColor('#CFCFCF')
          .width('100%')
      }
      .layoutWeight(1)
      .width('100%')
      .padding({ left: 12, right: 12, bottom: 12 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#111111')
  }
}