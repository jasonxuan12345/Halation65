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
const ODT_SDR_REC709: number = 0

@Entry
@Component
struct ColorH1 {
  @State statusText: string = 'H1 离线分轨验收（不依赖 H0 预览）'
  @State reportText: string = ''
  @State baking: boolean = false
  @State pingLinked: boolean = false
  @State sampleHlg: string = ''
  @State regression: ColorRegressionResult | undefined = undefined
  @State lastHlgBake: H1BakeSummary | undefined = undefined
  @State lastRec709Bake: H1BakeSummary | undefined = undefined
  @State baseName: string = ''
  @State lookName: string = ''
  @State baseCubeText: string = ''
  @State lookCubeText: string = ''
  @State useBuiltinReference: boolean = true
  @State baseOpacity: number = 1.0
  @State lookOpacity: number = 1.0
  @State skinProtect: number = 0.75
  @State density: number = 0.25
  private hostContext: common.UIAbilityContext | undefined = undefined

  aboutToAppear(): void {
    this.hostContext = this.getUIContext().getHostContext() as common.UIAbilityContext
    this.runSelfCheck()
  }

  private refreshReport(extra: string = ''): void {
    this.reportText = ColorH1Report.build(
      deviceInfo.productModel,
      deviceInfo.sdkApiVersion,
      deviceInfo.displayVersion,
      this.pingLinked,
      this.sampleHlg,
      this.regression,
      this.lastHlgBake,
      this.lastRec709Bake,
      this.baseName,
      this.lookName,
      this.useBuiltinReference,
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
    this.statusText = this.regression.ok ? '中性 HLG 回归通过，可运行分轨测试' :
      `中性回归失败（${this.regression.failures.length} 条）`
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
    this.useBuiltinReference = false
    if (slot === 'base') {
      this.baseCubeText = text
      this.baseName = name
    } else {
      this.lookCubeText = text
      this.lookName = name
    }
    this.lastRec709Bake = undefined
    this.statusText = `已选 ${slot}：${name}（测试 B 专用）`
    this.refreshReport()
  }

  private useBuiltinLuts(): void {
    this.useBuiltinReference = true
    this.baseCubeText = ''
    this.lookCubeText = ''
    this.baseName = 'h1_builtin_lumix_ref'
    this.lookName = 'h1_builtin_fuji_ref'
    this.lastRec709Bake = undefined
    this.statusText = '已切换内置参考 LUT（测试 B）'
    this.refreshReport()
  }

  private sharedRecipeFields(): BakeDualLutOptions {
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
      baseCubeText: '',
      lookCubeText: '',
      baseFileName: '',
      lookFileName: '',
      useBuiltinReference: false
    }
  }

  private summaryFromResult(result: BakeDualLutResult, kind: string, odtMode: number,
    baseOp: number, lookOp: number): H1BakeSummary {
    return {
      testKind: kind,
      status: result.status,
      bakeMs: result.bakeMs,
      baseParseStatus: result.baseParseStatus,
      lookParseStatus: result.lookParseStatus,
      baseParseDetail: result.baseParseDetail,
      lookParseDetail: result.lookParseDetail,
      byteLength: result.byteLength,
      midSample: result.midSample,
      baseOpacity: baseOp,
      lookOpacity: lookOp,
      odtMode: odtMode
    }
  }

  private async runNeutralHlgBake(): Promise<void> {
    if (this.baking) {
      return
    }
    this.baking = true
    this.statusText = '测试 A：HLG 中性烘焙…'
    const opts = this.sharedRecipeFields()
    opts.odtMode = ODT_HDR_HLG
    opts.baseOpacity = 0
    opts.lookOpacity = 0
    try {
      const result = await nativeBridge.bakeDualLutAsync(opts) as BakeDualLutResult
      this.lastHlgBake = this.summaryFromResult(result, 'HLG 中性出片', ODT_HDR_HLG, 0, 0)
      this.statusText = result.status === 0 ?
        `测试 A 完成 · ${result.bakeMs.toFixed(3)} ms` : `测试 A 失败 status=${result.status}`
    } catch (err) {
      this.statusText = `测试 A 异常: ${JSON.stringify(err)}`
      this.refreshReport(String(err))
      this.baking = false
      return
    }
    this.baking = false
    this.refreshReport()
  }

  private async runRec709DiagnosticBake(): Promise<void> {
    if (this.baking) {
      return
    }
    this.baking = true
    this.statusText = '测试 B：Rec709 双 LUT 诊断烘焙…'
    const opts = this.sharedRecipeFields()
    opts.odtMode = ODT_SDR_REC709
    opts.baseOpacity = this.baseOpacity
    opts.lookOpacity = this.lookOpacity
    opts.useBuiltinReference = this.useBuiltinReference
    if (!this.useBuiltinReference) {
      opts.baseCubeText = this.baseCubeText
      opts.lookCubeText = this.lookCubeText
      opts.baseFileName = this.baseName
      opts.lookFileName = this.lookName
    }
    try {
      const result = await nativeBridge.bakeDualLutAsync(opts) as BakeDualLutResult
      this.lastRec709Bake = this.summaryFromResult(result, 'Rec709 双 LUT 诊断', ODT_SDR_REC709,
        this.baseOpacity, this.lookOpacity)
      this.statusText = result.status === 0 ?
        `测试 B 完成 · ${result.bakeMs.toFixed(3)} ms` : `测试 B 失败 status=${result.status}`
    } catch (err) {
      this.statusText = `测试 B 异常: ${JSON.stringify(err)}`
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

      Text('测试 A · HLG 中性出片（无 Base/Look 创意 LUT，强度 0）')
        .fontSize(12)
        .fontColor('#A8D4FF')
        .padding({ left: 12, right: 12 })
      Row({ space: 8 }) {
        Button(this.baking ? '…' : '运行测试 A')
          .enabled(!this.baking)
          .onClick(() => { this.runNeutralHlgBake() })
      }
      .padding({ left: 12, right: 12 })

      Text('测试 B · Rec709 域 RGBA16F 双 LUT 诊断（非 HLG 成片 / 非 HEVC 退路）')
        .fontSize(12)
        .fontColor('#FFD4A8')
        .padding({ left: 12, right: 12 })
      Row({ space: 8 }) {
        Button('内置参考 LUT')
          .onClick(() => { this.useBuiltinLuts() })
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

      Text(`Base 强度 ${this.baseOpacity.toFixed(2)}（仅测试 B）`)
        .fontSize(12)
        .fontColor('#CCC')
        .padding({ left: 12 })
      Slider({ value: this.baseOpacity, min: 0, max: 1, step: 0.01 })
        .onChange((v: number) => {
          this.baseOpacity = v
          this.lastRec709Bake = undefined
          this.refreshReport()
        })
        .padding({ left: 12, right: 12 })

      Text(`Look 强度 ${this.lookOpacity.toFixed(2)}（仅测试 B）`)
        .fontSize(12)
        .fontColor('#CCC')
        .padding({ left: 12 })
      Slider({ value: this.lookOpacity, min: 0, max: 1, step: 0.01 })
        .onChange((v: number) => {
          this.lookOpacity = v
          this.lastRec709Bake = undefined
          this.refreshReport()
        })
        .padding({ left: 12, right: 12 })

      Row({ space: 12 }) {
        Button('重新中性回归')
          .onClick(() => { this.runSelfCheck() })
        Button(this.baking ? '烘焙中…' : '运行测试 B')
          .enabled(!this.baking)
          .onClick(() => { this.runRec709DiagnosticBake() })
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