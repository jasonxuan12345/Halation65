import { common, abilityAccessCtrl, Permissions } from '@kit.AbilityKit'
import { pasteboard } from '@kit.BasicServicesKit'
import { deviceInfo } from '@kit.BasicServicesKit'
import { camera } from '@kit.CameraKit'
import { PreviewSession } from '../camera/PreviewSession'
import { DiagnosticReport } from '../camera/DiagnosticReport'
import { PhotoModeProbe, PhotoModeProbeResult } from '../camera/PhotoModeProbe'
import { ColorEnginePingResult, GradientProbeResult, PreviewSessionSnapshot } from '../camera/PreviewTypes'
import nativeBridge from 'libhalation65_native.so'

const FOREGROUND_KEY: string = 'halation65ForegroundTick'

@Entry
@Component
struct Index {
  @StorageLink(FOREGROUND_KEY) @Watch('onForegroundTick') foregroundTick: number = 0
  @State statusText: string = 'H0 纯预览：授予相机权限后点「开始预览」'
  @State reportText: string = ''
  @State previewOn: boolean = false
  @State gradientOk: boolean = false
  @State gradientSteps: number = 0
  @State gradientEgl8Steps: number = 0
  @State gradientEgl8Detail: string = ''
  @State colorLinked: boolean = false
  @State nativeLoadError: string = ''
  @State photoProbe: PhotoModeProbeResult = {
    p010ProfileSummary: '未探测',
    hlgListed: false,
    stageError: ''
  }
  private hostContext: common.UIAbilityContext | undefined = undefined
  private previewSession: PreviewSession | undefined = undefined
  private surfaceId: string = ''
  private xComponentController: XComponentController = new XComponentController()
  private refreshTimer: number = -1
  private wantResumeHint: boolean = false

  aboutToAppear(): void {
    this.hostContext = this.getUIContext().getHostContext() as common.UIAbilityContext
    this.bootstrapNative()
    this.runPhotoProbe()
    this.startUiRefresh()
  }

  aboutToDisappear(): void {
    this.stopUiRefresh()
    this.stopPreview()
  }

  onForegroundTick(): void {
    if (this.wantResumeHint && !this.previewOn) {
      this.statusText = '已回到前台：若预览中断请重新点「开始预览」'
    }
    this.wantResumeHint = false
    this.refreshReport()
  }

  private bootstrapNative(): void {
    try {
      const ping = nativeBridge.colorEnginePing() as ColorEnginePingResult
      this.colorLinked = ping.linked === true
      const gradient = nativeBridge.runGradientReadback(320, 180) as GradientProbeResult
      this.gradientOk = gradient.ok === true
      this.gradientSteps = gradient.uniqueSteps
      this.gradientEgl8Steps = gradient.egl8UniqueSteps
      this.gradientEgl8Detail = gradient.egl8Detail
      this.nativeLoadError = ''
    } catch (err) {
      this.colorLinked = false
      this.gradientOk = false
      this.nativeLoadError = `libhalation65_native 未加载: ${JSON.stringify(err)}`
    }
    this.refreshReport()
  }

  private runPhotoProbe(): void {
    const ctx = this.hostContext
    if (ctx === undefined) {
      return
    }
    try {
      const manager = camera.getCameraManager(ctx)
      this.photoProbe = PhotoModeProbe.probe(manager)
    } catch (err) {
      this.photoProbe = {
        p010ProfileSummary: '—',
        hlgListed: false,
        stageError: `拍照模式探测失败: ${JSON.stringify(err)}`
      }
    }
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

  private emptySnapshot(): PreviewSessionSnapshot {
    return {
      running: false,
      hlgSetOk: false,
      hlgAfterStartOk: false,
      negotiatedWidth: 0,
      negotiatedHeight: 0,
      negotiatedFormat: '',
      activeColorSpace: '',
      activeColorSpaceAfterStart: '',
      activeFrameRateMin: 0,
      activeFrameRateMax: 0,
      targetFps: 30,
      observedFps: 0,
      previewSeconds: 0,
      frameCount: 0,
      previewFramesOk: true,
      sceneMode: '',
      cameraId: '',
      profilePickReason: '',
      gradient10bitOk: this.gradientOk,
      gradientUniqueSteps: this.gradientSteps,
      gradientEgl8Steps: this.gradientEgl8Steps,
      gradientEgl8Detail: this.gradientEgl8Detail,
      colorEngineLinked: this.colorLinked,
      nativeLoadError: this.nativeLoadError,
      photoProbe: this.photoProbe,
      warnings: [],
      lastError: '',
      productModel: deviceInfo.productModel,
      displayVersion: deviceInfo.displayVersion,
      sdkApiVersion: deviceInfo.sdkApiVersion
    }
  }

  private refreshReport(): void {
    if (this.previewSession === undefined) {
      this.reportText = DiagnosticReport.build(this.emptySnapshot())
      return
    }
    const snap = this.previewSession.getSnapshot(this.gradientOk, this.gradientSteps, this.gradientEgl8Steps,
      this.gradientEgl8Detail, this.colorLinked, this.nativeLoadError)
    this.reportText = DiagnosticReport.build(snap)
  }

  private async ensureCameraPermission(): Promise<boolean> {
    const ctx = this.hostContext as common.UIAbilityContext
    const atManager = abilityAccessCtrl.createAtManager()
    const grant = await atManager.requestPermissionsFromUser(ctx, ['ohos.permission.CAMERA' as Permissions])
    const token = grant.authResults[0]
    if (token === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
      return true
    }
    if (grant.authResults[0] === abilityAccessCtrl.GrantStatus.PERMISSION_DENIED) {
      this.statusText = '用户拒绝相机权限，无法开 P010 预览'
    } else {
      this.statusText = '相机权限未授予（可能永久拒绝，请到系统设置开启）'
    }
    return false
  }

  private async startPreview(): Promise<void> {
    if (this.previewOn) {
      return
    }
    if (!this.colorLinked) {
      this.statusText = '原生色彩库未加载，先修 NAPI 再开相机'
      this.refreshReport()
      return
    }
    const granted = await this.ensureCameraPermission()
    if (!granted) {
      this.refreshReport()
      return
    }
    if (this.surfaceId.length === 0) {
      this.statusText = '预览面尚未就绪，请稍候再点'
      return
    }
    const ctx = this.hostContext as common.UIAbilityContext
    this.previewSession = new PreviewSession(ctx, this.photoProbe)
    try {
      await this.previewSession.start(this.surfaceId)
      this.previewOn = true
      this.statusText = '预览运行中（NORMAL_VIDEO / P010+HLG / 30fps，无录像）'
    } catch (err) {
      this.previewSession = undefined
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
    this.wantResumeHint = true
    this.statusText = '预览已停止'
    this.refreshReport()
  }

  private copyReport(): void {
    const pasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.reportText)
    const systemBoard = pasteboard.getSystemPasteboard()
    systemBoard.setData(pasteData)
    this.statusText = '诊断报告已复制到剪贴板'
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