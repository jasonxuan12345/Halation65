export interface ColorEnginePingResult {
  linked: boolean
  sampleHlg: string
}

export interface GradientReadbackResult {
  ok: boolean
  uniqueSteps: number
  minValue: number
  maxValue: number
  detail: string
  egl8UniqueSteps?: number
  egl8Detail?: string
}

export interface ColorRegressionResult {
  ok: boolean
  bakeMs: number
  xorMix64: number
  failures: string[]
}

export interface BakeMidSample {
  r: number
  g: number
  b: number
}

export interface BakeDualLutResult {
  status: number
  bakeMs: number
  baseParseStatus: number
  lookParseStatus: number
  baseParseDetail?: string
  lookParseDetail?: string
  rgba16f: ArrayBuffer
  byteLength: number
  midSample: BakeMidSample
}

export interface BakeDualLutOptions {
  idtMode: number
  odtMode: number
  baseOpacity: number
  lookOpacity: number
  wbAb: number
  wbGm: number
  ambientCctKelvin: number
  skinProtect: number
  density: number
  highlightKnee: number
  highlightDesat: number
  baseCubeText: string
  lookCubeText: string
  baseFileName: string
  lookFileName: string
  useBuiltinReference?: boolean
}

declare namespace halation65Native {
  function colorEnginePing(): ColorEnginePingResult
  function runGradientReadback(width: number, height: number): GradientReadbackResult
  function runColorRegression(): ColorRegressionResult
  function bakeDualLutAsync(options: BakeDualLutOptions): Promise<BakeDualLutResult>
}

export default halation65Native