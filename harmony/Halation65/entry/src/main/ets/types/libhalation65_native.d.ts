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
}

declare namespace halation65Native {
  function colorEnginePing(): ColorEnginePingResult
  function runGradientReadback(width: number, height: number): GradientReadbackResult
}

export default halation65Native