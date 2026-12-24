import { common, abilityAccessCtrl, Permissions } from '@kit.AbilityKit'
import { pasteboard } from '@kit.BasicServicesKit'
import { PreviewSession } from '../camera/PreviewSession'
import { DiagnosticReport } from '../camera/DiagnosticReport'
import { ColorEnginePingResult, GradientProbeResult, PreviewSessionSnapshot } from '../camera/PreviewTypes'
import nativeBridge from 'libhalation65_native.so'

@Entry
@Component
struct Index {
  @State statusText: string = 'H0 纯预览：请求相机权限后可开流'
  @State reportText: string = ''
  @State previewOn: boolean = false
  @State gradientOk: boolean = false
  @State gradientSteps: number = 0
  @State colorLinked: boolean = false
  private hostContext: common.UIAbilityContext | undefined = undefined
  private previewSession: PreviewSession | undefined = undefined
  private surfaceId: string = ''
  private xComponentController: XComponentController = new XComponentController()
  private refreshTimer: number = -1

  aboutToAppear(): void {
    this.hostContext = this.getUIContext().getHostContext() as common.UIAbilityContext
    this.bootstrapNative()
    this.startUiRefresh()
  }

  aboutToDisappear(): void {
    this.stopUiRefresh()
    this.stopPreview()
  }

  private bootstrapNative(): void {
    const ping = nativeBridge.colorEnginePing() as ColorEnginePingResult
    this.colorLinked = ping.linked === true
    const gradient = nativeBridge.runGradientReadback(320, 180) as GradientProbeResult
    this.gradientOk = gradient.ok === true
    this.gradientSteps = gradient.uniqueSteps
    this.refreshReport()
  }

  private startUiRefresh(): void {
    this.refreshTimer = setInterval(() => {
      this.refreshReport()
    }, 1000)
  }

  private stopUiRefresh(): void {
    if (this.refreshTimer >= 0) {
      clearInterval(this.refreshTimer)
      this.refreshTimer = -1
    }
  }

  private refreshReport(): void {
    if (this.previewSession === undefined) {
      const stub: PreviewSessionSnapshot = {
        running: false,
        hlgSetOk: false,
        negotiatedWidth: 0,
        negotiatedHeight: 0,
        negotiatedFormat: '',
        activeColorSpace: '',
        targetFps: 30,
        observedFps: 0,
        previewSeconds: 0,
        frameCount: 0,
        sceneMode: '',
        cameraId: '',
        profilePickReason: '',
        gradient10bitOk: this.gradientOk,
        gradientUniqueSteps: this.gradientSteps,
        colorEngineLinked: this.colorLinked,
        warnings: [],
        lastError: '',
        productModel: '',
        displayVersion: '',
        sdkApiVersion: 0
      }
      this.reportText = DiagnosticReport.build(stub)
      return
    }
    const snap = this.previewSession.getSnapshot(this.gradientOk, this.gradientSteps, this.colorLinked)
    this.reportText = DiagnosticReport.build(snap)
  }

  private async ensureCameraPermission(): Promise<boolean> {
    const ctx = this.hostContext as common.UIAbilityContext
    const atManager = abilityAccessCtrl.createAtManager()
    const grant = await atManager.requestPermissionsFromUser(ctx, ['ohos.permission.CAMERA' as Permissions])
    const token = grant.authResults[0]
    return token === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED
  }

  private async startPreview(): Promise<void> {
    if (this.previewOn) {
      return
    }
    const granted = await this.ensureCameraPermission()
    if (!granted) {
      this.statusText = '未授予相机权限'
      return
    }
    if (this.surfaceId.length === 0) {
      this.statusText = '预览面尚未就绪，请稍候'
      return
    }
    const ctx = this.hostContext as common.UIAbilityContext
    this.previewSession = new PreviewSession(ctx)
    try {
      await this.previewSession.start(this.surfaceId)
      this.previewOn = true
      this.statusText = '预览运行中（仅 P010+HLG，无拍照/录像）'
    } catch (err) {
      this.statusText = `开流失败: ${JSON.stringify(err)}`
    }
    this.refreshReport()
  }

  private async stopPreview(): Promise<void> {
    if (this.previewSession === undefined) {
      return
    }
    await this.previewSession.stop()
    this.previewSession = undefined
    this.previewOn = false
    this.statusText = '预览已停止'
    this.refreshReport()
  }

  private copyReport(): void {
    const pasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.reportText)
    const systemBoard = pasteboard.getSystemPasteboard()
    systemBoard.setData(pasteData)
    this.statusText = '诊断报告已复制'
  }

  build() {
    Column() {
      Text(this.statusText)
        .fontSize(14)
        .fontColor('#EEEEEE')
        .width('100%')
        .padding({ left: 12, right: 12, top: 8, bottom: 4 })
      XComponent({
        id: 'h0_preview_surface',
        type: XComponentType.SURFACE,
        controller: this.xComponentController
      })
        .width('100%')
        .layoutWeight(1)
        .backgroundColor('#000000')
        .onLoad(() => {
          this.surfaceId = this.xComponentController.getXComponentSurfaceId()
        })
      Row({ space: 12 }) {
        Button(this.previewOn ? '停止预览' : '开始预览')
          .onClick(() => {
            if (this.previewOn) {
              this.stopPreview()
            } else {
              this.startPreview()
            }
          })
        Button('复制报告')
          .onClick(() => this.copyReport())
      }
      .width('100%')
      .padding(12)
      .justifyContent(FlexAlign.Center)
      Scroll() {
        Text(this.reportText)
          .fontSize(12)
          .fontColor('#CFCFCF')
          .width('100%')
      }
      .height(180)
      .width('100%')
      .padding({ left: 12, right: 12, bottom: 12 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#111111')
  }
}