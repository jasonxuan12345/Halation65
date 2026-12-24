export interface ProfileRow {
  kind: string
  format: string
  width: number
  height: number
  fpsMin: number
  fpsMax: number
}

export interface ModeProbeResult {
  modeName: string
  modeValue: number
  profiles: ProfileRow[]
  error: string
}

export interface LensProbeResult {
  cameraId: string
  position: string
  lensType: string
  connection: string
  isLogical: boolean
  constituentIds: string[]
  orientation: number
  hostDevice: string
  modes: ModeProbeResult[]
}

export interface CameraProbeReport {
  productModel: string
  displayVersion: string
  sdkApiVersion: number
  probedAt: string
  logicalLenses: LensProbeResult[]
  physicalLenses: LensProbeResult[]
  warnings: string[]
}

export interface ScreenshotPagePlan {
  lensLabel: string
  modeLabel: string
  pageIndex: number
  pageTotal: number
  title: string
  lines: string[]
}