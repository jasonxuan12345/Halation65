import { common, abilityAccessCtrl, Permissions } from '@kit.AbilityKit'
import { router } from '@kit.ArkUI'
import { window } from '@kit.ArkUI'
import { pasteboard } from '@kit.BasicServicesKit'
import { deviceInfo } from '@kit.BasicServicesKit'
import { bundleManager } from '@kit.AbilityKit'
import { camera } from '@kit.CameraKit'
import { PreviewSession } from '../camera/PreviewSession'
import { DiagnosticReport } from '../camera/DiagnosticReport'
import { PhotoModeProbe, PhotoModeProbeResult } from '../camera/PhotoModeProbe'
import { ColorEnginePingResult, GradientProbeResult, PreviewSessionSnapshot } from '../camera/PreviewTypes'
import nativeBridge from 'libhalation65_native.so'

const FOREGROUND_KEY: string = 'halation65ForegroundTick'
const BACKGROUND_KEY: string = 'halation65BackgroundTick'
const APP_VERSION_NAME: string = '1.0.0'

@Entry
@Component
struct Index {
  @StorageLink(FOREGROUND_KEY) @Watch('onForegroundTick') foregroundTick: number = 0
  @StorageLink(BACKGROUND_KEY) @Watch('onBackgroundTick') backgroundTick: number = 0
  @State statusText: string = 'H0 纯预览：授予相机权限后点「开始预览」'
  @State reportText: string = ''
  @State previewOn: boolean = false
  @State gradientOk: boolean = false
  @State gradientSteps: number = 0
  @State gradientEgl8Steps: number = 0
  @State gradientEgl8Detail: string = ''
  @State gradientP010Detail: string = ''
  @State colorLinked: boolean = false
  @State nativeLoadError: string = ''
  @State permissionError: string = ''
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
    this.resolveAppVersion()
    this.bootstrapNative()
    this.runPhotoProbe()
    this.startUiRefresh()
  }

  aboutToDisappear(): void {
    this.stopUiRefresh()
    this.setKeepScreenOn(false)
    this.stopPreview()
  }

  onForegroundTick(): void {
    if (this.wantResumeHint && !this.previewOn) {
      this.statusText = '已回到前台：若预览中断请重新点「开始预览」'
    }
    this.wantResumeHint = false
    if (this.previewOn) {
      this.setKeepScreenOn(true)
    }
    this.refreshReport()
  }

  onBackgroundTick(): void {
    this.setKeepScreenOn(false)
    if (this.previewOn) {
      this.statusText = '应用进入后台：预览可能被系统暂停，回前台后请检查报告'
      this.refreshReport()
    }
  }

  private setKeepScreenOn(keep: boolean): void {
    const ctx = this.hostContext
    if (ctx === undefined) {
      return
    }
    window.getLastWindow(ctx).then((win: window.Window) => {
      win.setWindowKeepScreenOn(keep)
    }).catch(() => {
      // 忽略无窗口时的失败
    })
  }

  private resolveAppVersion(): void {
    const ctx = this.hostContext
    if (ctx === undefined) {
      return
    }
    bundleManager.getBundleInfoForSelf(bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION)
      .then((info: bundleManager.BundleInfo) => {
        if (info.versionName.length > 0) {
          AppStorage.setOrCreate('halation65VersionName', info.versionName)
        }
      })
  }

  private appVersionLabel(): string {
    const v = AppStorage.get<string>('halation65VersionName')
    return v !== undefined && v.length > 0 ? v : APP_VERSION_NAME
  }

  private bootstrapNative(): void {
    try {
      const ping = nativeBridge.colorEnginePing() as ColorEnginePingResult
      this.colorLinked = ping.linked === true
      const gradient = nativeBridge.runGradientReadback(1024, 1) as GradientProbeResult
      this.gradientOk = gradient.ok === true
      this.gradientSteps = gradient.uniqueSteps
      this.gradientEgl8Steps = gradient.egl8UniqueSteps
      this.gradientEgl8Detail = gradient.egl8Detail
      this.gradientP010Detail = gradient.detail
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
      meanFpsSinceFirstFrame: 0,
      previewSeconds: 0,
      elapsedSinceFirstFrameSec: 0,
      frameCount: 0,
      previewFramesOk: true,
      stallLatched: false,
      g1bTenMinGateOk: false,
      sessionStartError: '',
      permissionError: this.permissionError,
      appVersionName: this.appVersionLabel(),
      sceneMode: '',
      cameraId: '',
      profilePickReason: '',
      gradient10bitOk: this.gradientOk,
      gradientUniqueSteps: this.gradientSteps,
      gradientEgl8Steps: this.gradientEgl8Steps,
      gradientEgl8Detail: this.gradientEgl8Detail,
      gradientP010Detail: this.gradientP010Detail,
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
    const session = this.previewSession
    if (session === undefined) {
      this.reportText = DiagnosticReport.build(this.emptySnapshot())
      return
    }
    const snap = session.getSnapshot(this.gradientOk, this.gradientSteps, this.gradientEgl8Steps,
      this.gradientEgl8Detail, this.gradientP010Detail, this.colorLinked, this.nativeLoadError, this.permissionError,
      this.appVersionLabel())
    this.reportText = DiagnosticReport.build(snap)
  }

  private async ensureCameraPermission(): Promise<boolean> {
    this.permissionError = ''
    const ctx = this.hostContext as common.UIAbilityContext
    const atManager = abilityAccessCtrl.createAtManager()
    const grant = await atManager.requestPermissionsFromUser(ctx, ['ohos.permission.CAMERA' as Permissions])
    const token = grant.authResults[0]
    if (token === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
      return true
    }
    if (grant.authResults[0] === abilityAccessCtrl.GrantStatus.PERMISSION_DENIED) {
      this.permissionError = '用户拒绝 CAMERA'
      this.statusText = '用户拒绝相机权限，无法开 P010 预览'
    } else {
      this.permissionError = 'CAMERA 未授予（可能永久拒绝）'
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
    if (this.previewSession !== undefined && this.previewSession.isStoppedWithSnapshot()) {
      this.previewSession = undefined
    }
    this.previewSession = new PreviewSession(ctx, this.photoProbe)
    try {
      await this.previewSession.start(this.surfaceId)
      this.previewOn = true
      this.setKeepScreenOn(true)
      this.statusText = '预览运行中（NORMAL_VIDEO / P010+HLG_LIMIT / 30fps，无录像；长测勿熄屏）'
    } catch (err) {
      const msg = JSON.stringify(err)
      if (this.previewSession !== undefined) {
        await this.previewSession.stop()
      }
      this.previewSession = undefined
      this.setKeepScreenOn(false)
      this.statusText = `开流失败: ${msg}`
      const failSnap = this.emptySnapshot()
      failSnap.sessionStartError = msg
      failSnap.previewFramesOk = false
      this.reportText = DiagnosticReport.build(failSnap)
    }
    this.refreshReport()
  }

  private async stopPreview(): Promise<void> {
    if (this.previewSession === undefined) {
      return
    }
    await this.previewSession.stop()
    this.setKeepScreenOn(false)
    this.previewOn = false
    this.wantResumeHint = true
    this.statusText = '预览已停止（报告保留上次计帧结果）'
    this.refreshReport()
  }

  private copyReport(): void {
    const pasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.reportText)
    const systemBoard = pasteboard.getSystemPasteboard()
    systemBoard.setData(pasteData).then(() => {
      this.statusText = '诊断报告已复制到剪贴板'
    }).catch((err: Object) => {
      const msg = JSON.stringify(err)
      this.statusText = `剪贴板写入失败: ${msg}`
      this.permissionError = this.permissionError.length > 0 ?
        `${this.permissionError}; 剪贴板:${msg}` : `剪贴板:${msg}`
      this.refreshReport()
    })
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
        Button('H1 色彩')
          .onClick(() => router.pushUrl({ url: 'pages/ColorH1' }))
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