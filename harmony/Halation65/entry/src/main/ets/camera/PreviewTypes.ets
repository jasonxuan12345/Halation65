import { camera } from '@kit.CameraKit'

export interface PreviewSessionSnapshot {
  running: boolean
  hlgSetOk: boolean
  negotiatedWidth: number
  negotiatedHeight: number
  negotiatedFormat: string
  activeColorSpace: string
  targetFps: number
  observedFps: number
  previewSeconds: number
  frameCount: number
  sceneMode: string
  cameraId: string
  profilePickReason: string
  gradient10bitOk: boolean
  gradientUniqueSteps: number
  colorEngineLinked: boolean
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
}