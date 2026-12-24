import { camera } from '@kit.CameraKit'
import { PhotoModeProbeResult } from './PhotoModeProbe'

export interface PreviewSessionSnapshot {
  running: boolean
  hlgSetOk: boolean
  hlgAfterStartOk: boolean
  negotiatedWidth: number
  negotiatedHeight: number
  negotiatedFormat: string
  activeColorSpace: string
  activeColorSpaceAfterStart: string
  activeFrameRateMin: number
  activeFrameRateMax: number
  targetFps: number
  observedFps: number
  meanFpsSinceFirstFrame: number
  previewSeconds: number
  elapsedSinceFirstFrameSec: number
  frameCount: number
  previewFramesOk: boolean
  stallLatched: boolean
  g1bTenMinGateOk: boolean
  sessionStartError: string
  permissionError: string
  appVersionName: string
  sceneMode: string
  cameraId: string
  profilePickReason: string
  gradient10bitOk: boolean
  gradientUniqueSteps: number
  gradientEgl8Steps: number
  gradientEgl8Detail: string
  gradientP010Detail: string
  colorEngineLinked: boolean
  nativeLoadError: string
  photoProbe: PhotoModeProbeResult
  warnings: string[]
  lastError: string
  productModel: string
  displayVersion: string
  sdkApiVersion: number
}

export interface PreviewProfilePick {
  profile: camera.Profile
  pickReason: string
}

export interface ColorEnginePingResult {
  linked: boolean
  sampleHlg: string
}

export interface GradientProbeResult {
  ok: boolean
  uniqueSteps: number
  minValue: number
  maxValue: number
  detail: string
  egl8UniqueSteps: number
  egl8Detail: string
}