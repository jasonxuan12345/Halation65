import { common } from '@kit.AbilityKit'
import { camera } from '@kit.CameraKit'
import { colorSpaceManager } from '@kit.ArkGraphics2D'
import { deviceInfo } from '@kit.BasicServicesKit'
import { BusinessError } from '@kit.BasicServicesKit'
import { PreviewProfilePick, PreviewSessionSnapshot } from './PreviewTypes'
import { PhotoModeProbeResult } from './PhotoModeProbe'

const P010_FORMATS: camera.CameraFormat[] = [
  camera.CameraFormat.CAMERA_FORMAT_YCBCR_P010,
  camera.CameraFormat.CAMERA_FORMAT_YCRCB_P010
]

const TARGET_WIDTH: number = 3840
const TARGET_HEIGHT: number = 2160
const TARGET_FPS: number = 30
const G1B_GATE_SEC: number = 600
const G1B_FPS_MIN: number = 29
const G1B_FPS_MAX: number = 31
const NO_FRAME_LATCH_MS: number = 5000
const STALL_LATCH_MS: number = 3000

export class PreviewSession {
  private context: common.UIAbilityContext
  private warnings: string[] = []
  private cameraManager: camera.CameraManager
  private cameraDevice: camera.CameraDevice | undefined = undefined
  private captureSession: camera.VideoSession | undefined = undefined
  private previewOutput: camera.PreviewOutput | undefined = undefined
  private inputHandle: camera.CameraInput | undefined = undefined
  private hlgSetOk: boolean = false
  private hlgAfterStartOk: boolean = false
  private negotiatedFormat: string = ''
  private negotiatedWidth: number = 0
  private negotiatedHeight: number = 0
  private activeColorSpace: string = ''
  private activeColorSpaceAfterStart: string = ''
  private activeFrameRateMin: number = 0
  private activeFrameRateMax: number = 0
  private profilePickReason: string = ''
  private sceneModeLabel: string = ''
  private lastError: string = ''
  private sessionStartError: string = ''
  private frameCount: number = 0
  private sessionStartedAt: number = 0
  private firstFrameAt: number = 0
  private lastFrameWallMs: number = 0
  private observedFps: number = 0
  private meanFpsSinceFirstFrame: number = 0
  private stallLatched: boolean = false
  private running: boolean = false
  private stopped: boolean = false
  private photoProbe: PhotoModeProbeResult
  private watchdogTimerId: number = -1
  private stoppedAt: number = 0

  constructor(context: common.UIAbilityContext, photoProbe: PhotoModeProbeResult) {
    this.context = context
    this.cameraManager = camera.getCameraManager(context)
    this.photoProbe = photoProbe
  }

  isStoppedWithSnapshot(): boolean {
    return this.stopped
  }

  getSnapshot(gradient10bitOk: boolean, gradientUniqueSteps: number, gradientEgl8Steps: number,
    gradientEgl8Detail: string, gradientP010Detail: string, colorEngineLinked: boolean, nativeLoadError: string,
    permissionError: string, appVersionName: string): PreviewSessionSnapshot {
    const now = this.stopped ? this.stoppedAt : Date.now()
    const previewSeconds = this.sessionStartedAt > 0 ? Math.floor((now - this.sessionStartedAt) / 1000) : 0
    const elapsedSinceFirstFrameSec =
      this.firstFrameAt > 0 ? Math.floor((now - this.firstFrameAt) / 1000) : 0
    if (this.firstFrameAt > 0 && elapsedSinceFirstFrameSec > 0) {
      this.meanFpsSinceFirstFrame = this.frameCount / elapsedSinceFirstFrameSec
    }
    let previewFramesOk = true
    if (this.running || this.stopped) {
      if (!this.stallLatched && previewSeconds >= 2 && this.frameCount === 0) {
        previewFramesOk = false
      }
      if (!this.stallLatched && this.firstFrameAt > 0 && elapsedSinceFirstFrameSec >= 5 &&
        (this.meanFpsSinceFirstFrame < G1B_FPS_MIN || this.meanFpsSinceFirstFrame > G1B_FPS_MAX)) {
        previewFramesOk = false
      }
      if (this.stallLatched) {
        previewFramesOk = false
      }
    }
    const is4k = this.negotiatedWidth === TARGET_WIDTH && this.negotiatedHeight === TARGET_HEIGHT
    const fpsInGate = this.meanFpsSinceFirstFrame >= G1B_FPS_MIN && this.meanFpsSinceFirstFrame <= G1B_FPS_MAX
    const g1bTenMinGateOk = !this.stallLatched && this.frameCount > 0 && this.hlgAfterStartOk &&
      is4k && elapsedSinceFirstFrameSec >= G1B_GATE_SEC && fpsInGate &&
      this.lastError.length === 0 && this.sessionStartError.length === 0
    return {
      running: this.running,
      hlgSetOk: this.hlgSetOk,
      hlgAfterStartOk: this.hlgAfterStartOk,
      negotiatedWidth: this.negotiatedWidth,
      negotiatedHeight: this.negotiatedHeight,
      negotiatedFormat: this.negotiatedFormat,
      activeColorSpace: this.activeColorSpace,
      activeColorSpaceAfterStart: this.activeColorSpaceAfterStart,
      activeFrameRateMin: this.activeFrameRateMin,
      activeFrameRateMax: this.activeFrameRateMax,
      targetFps: TARGET_FPS,
      observedFps: this.observedFps,
      meanFpsSinceFirstFrame: this.meanFpsSinceFirstFrame,
      previewSeconds,
      elapsedSinceFirstFrameSec,
      frameCount: this.frameCount,
      previewFramesOk,
      stallLatched: this.stallLatched,
      g1bTenMinGateOk,
      sessionStartError: this.sessionStartError,
      permissionError,
      appVersionName,
      sceneMode: this.sceneModeLabel,
      cameraId: this.cameraDevice !== undefined ? this.cameraDevice.cameraId : '',
      profilePickReason: this.profilePickReason,
      gradient10bitOk,
      gradientUniqueSteps,
      gradientEgl8Steps,
      gradientEgl8Detail,
      gradientP010Detail,
      colorEngineLinked,
      nativeLoadError,
      photoProbe: this.photoProbe,
      warnings: [...this.warnings],
      lastError: this.lastError,
      productModel: deviceInfo.productModel,
      displayVersion: deviceInfo.displayVersion,
      sdkApiVersion: deviceInfo.sdkApiVersion
    }
  }

  async start(surfaceId: string): Promise<void> {
    if (this.running) {
      return
    }
    this.stopped = false
    this.stoppedAt = 0
    this.warnings = []
    this.lastError = ''
    this.sessionStartError = ''
    this.frameCount = 0
    this.observedFps = 0
    this.meanFpsSinceFirstFrame = 0
    this.sessionStartedAt = Date.now()
    this.firstFrameAt = 0
    this.lastFrameWallMs = 0
    this.stallLatched = false
    this.hlgAfterStartOk = false
    this.activeColorSpaceAfterStart = ''
    this.activeFrameRateMin = 0
    this.activeFrameRateMax = 0
    const device = PreviewSession.pickBackCamera(this.cameraManager)
    this.cameraDevice = device
    const mode = camera.SceneMode.NORMAL_VIDEO
    this.sceneModeLabel = '普通录像预览（H0 仅开预览、不录制）'
    const capability = PreviewSession.loadCapability(this.cameraManager, device, mode, this.warnings)
    const profile = PreviewSession.pickPreviewProfile(capability.previewProfiles)
    if (profile === undefined) {
      throw new Error('本机普通录像模式无 16:9 P010 预览规格')
    }
    this.negotiatedWidth = profile.profile.size.width
    this.negotiatedHeight = profile.profile.size.height
    this.negotiatedFormat = PreviewSession.formatLabel(profile.profile.format)
    this.profilePickReason = profile.pickReason

    let session: camera.VideoSession | undefined = undefined
    let input: camera.CameraInput | undefined = undefined
    let previewOutput: camera.PreviewOutput | undefined = undefined
    try {
    session = this.cameraManager.createSession(mode) as camera.VideoSession
    this.captureSession = session
    session.on('error', (err: BusinessError) => {
      this.warnings.push(`会话 onError code=${err.code} msg=${err.message}`)
      this.lastError = `会话错误 ${err.code}: ${err.message}`
    })

    session.beginConfig()
    input = this.cameraManager.createCameraInput(device)
    this.inputHandle = input
    await input.open()
    session.addInput(input)

    previewOutput = this.cameraManager.createPreviewOutput(profile.profile, surfaceId)
    this.previewOutput = previewOutput
    previewOutput.on('frameStart', () => {
      const now = Date.now()
      this.frameCount++
      if (this.firstFrameAt === 0) {
        this.firstFrameAt = now
      }
      if (this.lastFrameWallMs > 0) {
        const delta = now - this.lastFrameWallMs
        if (delta > 0) {
          this.observedFps = 1000 / delta
        }
      }
      this.lastFrameWallMs = now
      const elapsedMs = now - this.firstFrameAt
      if (elapsedMs > 0) {
        this.meanFpsSinceFirstFrame = this.frameCount / (elapsedMs / 1000)
      }
    })
    previewOutput.on('error', (err: BusinessError) => {
      this.warnings.push(`预览 onError code=${err.code} msg=${err.message}`)
      this.lastError = `预览错误 ${err.code}: ${err.message}`
    })
    session.addOutput(previewOutput)

    const hlgSpaces: colorSpaceManager.ColorSpace[] = [
      colorSpaceManager.ColorSpace.BT2020_HLG_LIMIT
    ]
    this.hlgSetOk = PreviewSession.applyHlg(session, hlgSpaces, this.warnings)
    this.activeColorSpace = `${session.getActiveColorSpace()}`

    await session.commitConfig()

    const fpsRanges = previewOutput.getSupportedFrameRates()
    if (fpsRanges.length === 0) {
      this.warnings.push('预览输出未返回帧率档（commit 后查询）')
    }
    previewOutput.setFrameRate(TARGET_FPS, TARGET_FPS)

    await session.start()

    const activeFps = previewOutput.getActiveFrameRate()
    this.activeFrameRateMin = activeFps.min
    this.activeFrameRateMax = activeFps.max
    this.activeColorSpaceAfterStart = `${session.getActiveColorSpace()}`
    this.hlgAfterStartOk =
      session.getActiveColorSpace() === colorSpaceManager.ColorSpace.BT2020_HLG_LIMIT
    if (!this.hlgAfterStartOk) {
      this.warnings.push(`开流后色彩回读非 HLG：${this.activeColorSpaceAfterStart}`)
    }
    if (this.activeFrameRateMin !== TARGET_FPS || this.activeFrameRateMax !== TARGET_FPS) {
      this.warnings.push(
        `开流后帧率档 ${this.activeFrameRateMin}..${this.activeFrameRateMax} 与目标 ${TARGET_FPS} 不一致`)
    }
    this.running = true
    this.armNoFrameWatchdog()
    } catch (err) {
      const msg = JSON.stringify(err)
      this.sessionStartError = msg
      await this.releaseCameraHandles(false)
      throw new Error(msg)
    }
  }

  async stop(): Promise<void> {
    await this.releaseCameraHandles(true)
  }

  private async releaseCameraHandles(markStopped: boolean): Promise<void> {
    this.disarmNoFrameWatchdog()
    const hadSession = this.captureSession !== undefined || this.previewOutput !== undefined ||
      this.inputHandle !== undefined
    if (!hadSession && !this.running && !markStopped) {
      return
    }
    if (this.captureSession !== undefined && this.running) {
      await this.captureSession.stop()
    }
    if (this.previewOutput !== undefined) {
      await this.previewOutput.release()
      this.previewOutput = undefined
    }
    if (this.inputHandle !== undefined) {
      await this.inputHandle.close()
      this.inputHandle = undefined
    }
    if (this.captureSession !== undefined) {
      await this.captureSession.release()
      this.captureSession = undefined
    }
    if (markStopped) {
      this.stoppedAt = Date.now()
      this.stopped = true
    }
    this.running = false
  }

  private armNoFrameWatchdog(): void {
    this.disarmNoFrameWatchdog()
    this.watchdogTimerId = setInterval(() => {
      if (!this.running) {
        return
      }
      const now = Date.now()
      if (this.frameCount === 0) {
        if (now - this.sessionStartedAt >= NO_FRAME_LATCH_MS) {
          this.stallLatched = true
          this.warnings.push(`G1b 看门狗：开流后 ${NO_FRAME_LATCH_MS / 1000}s 仍无首帧`)
        }
        return
      }
      if (this.lastFrameWallMs > 0 && now - this.lastFrameWallMs >= STALL_LATCH_MS) {
        if (!this.stallLatched) {
          this.stallLatched = true
          this.warnings.push(`G1b 看门狗：${STALL_LATCH_MS / 1000}s 无新帧，停滞锁存`)
        }
      }
    }, 1000)
  }

  private disarmNoFrameWatchdog(): void {
    if (this.watchdogTimerId >= 0) {
      clearInterval(this.watchdogTimerId)
      this.watchdogTimerId = -1
    }
  }

  private static pickBackCamera(manager: camera.CameraManager): camera.CameraDevice {
    const all = manager.getSupportedCameras()
    const back = all.find((d: camera.CameraDevice) => d.cameraPosition === camera.CameraPosition.CAMERA_POSITION_BACK)
    if (back !== undefined) {
      return back
    }
    if (all.length === 0) {
      throw new Error('无可用镜头')
    }
    return all[0]
  }

  private static loadCapability(manager: camera.CameraManager, device: camera.CameraDevice, mode: camera.SceneMode,
    warnings: string[]): camera.CameraOutputCapability {
    if (deviceInfo.sdkApiVersion >= 23) {
      return manager.getSupportedFullOutputCapability(device, mode)
    }
    warnings.push('API<23 使用常规能力枚举')
    return manager.getSupportedOutputCapability(device, mode)
  }

  private static isP010(format: camera.CameraFormat): boolean {
    return P010_FORMATS.includes(format)
  }

  private static is169(width: number, height: number): boolean {
    return Math.abs(width * 9 - height * 16) <= 2
  }

  private static pickPreviewProfile(profiles: camera.Profile[]): PreviewProfilePick | undefined {
    const candidates = profiles.filter((p: camera.Profile) =>
      PreviewSession.isP010(p.format) && PreviewSession.is169(p.size.width, p.size.height))
    if (candidates.length === 0) {
      return undefined
    }
    const exact4k = candidates.find((p: camera.Profile) =>
      p.size.width === TARGET_WIDTH && p.size.height === TARGET_HEIGHT)
    if (exact4k !== undefined) {
      return { profile: exact4k, pickReason: '优先 3840x2160 P010 16:9' }
    }
    let best = candidates[0]
    let bestArea = best.size.width * best.size.height
    candidates.forEach((p: camera.Profile) => {
      const area = p.size.width * p.size.height
      if (area > bestArea) {
        best = p
        bestArea = area
      }
    })
    return {
      profile: best,
      pickReason: `本机最大 16:9 P010 ${best.size.width}x${best.size.height}`
    }
  }

  private static applyHlg(session: camera.VideoSession, candidates: colorSpaceManager.ColorSpace[],
    warnings: string[]): boolean {
    const supported = session.getSupportedColorSpaces()
    for (let i = 0; i < candidates.length; i++) {
      const cs = candidates[i]
      if (supported.indexOf(cs) < 0) {
        warnings.push(`色彩空间不支持: ${cs}`)
        continue
      }
      session.setColorSpace(cs)
      const active = session.getActiveColorSpace()
      if (active === cs) {
        return true
      }
      warnings.push(`setColorSpace 未生效: 期望 ${cs} 实际 ${active}`)
    }
    return false
  }

  private static formatLabel(fmt: camera.CameraFormat): string {
    if (fmt === camera.CameraFormat.CAMERA_FORMAT_YCBCR_P010) {
      return 'YCBCR_P010'
    }
    if (fmt === camera.CameraFormat.CAMERA_FORMAT_YCRCB_P010) {
      return 'YCRCB_P010'
    }
    return `${fmt}`
  }
}