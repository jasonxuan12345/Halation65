export interface ProfileRow {
  kind: string
  format: string
  width: number
  height: number
  fpsMin: number
  fpsMax: number
}

export interface LensPeakSummary {
  maxPhoto: string
  maxVideo: string
  maxP010: string
  maxRaw: string
}

export interface LensDeviceMeta {
  hostDeviceType: string
  lensEquivalentFocalLength: string
  lensFocalLength: number
  minimumFocusDistance: number
  lensDistortion: string
  lensIntrinsicCalibration: string
  sensorPhysicalSize: string
  sensorPixelArraySize: string
  sensorColorFilterArrangement: string
  automotiveCameraPosition: string
}

export interface ModeProbeResult {
  modeName: string
  modeValue: number
  profiles: ProfileRow[]
  metadataTypes: string[]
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
  hostDeviceType: string
  lensEquivalentFocalLength: string
  lensFocalLength: number
  minimumFocusDistance: number
  lensDistortion: string
  lensIntrinsicCalibration: string
  sensorPhysicalSize: string
  sensorPixelArraySize: string
  sensorColorFilterArrangement: string
  automotiveCameraPosition: string
  peak: LensPeakSummary
  lensError: string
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