import { PreviewSessionSnapshot } from './PreviewTypes'

export class DiagnosticReport {
  static build(snapshot: PreviewSessionSnapshot): string {
    const lines: string[] = []
    lines.push('=== Halation65 H0 诊断 ===')
    lines.push(`构建: ${snapshot.appVersionName || '—'} bundle com.halation65.app`)
    lines.push(`机型: ${snapshot.productModel || '（未采集）'}`)
    lines.push(`系统: ${snapshot.displayVersion || '—'} API${snapshot.sdkApiVersion || '—'}`)
    if (snapshot.nativeLoadError.length > 0) {
      lines.push(`原生库: ${snapshot.nativeLoadError}`)
    } else if (snapshot.colorEngineLinked) {
      lines.push('原生库: libhalation65_native 已加载')
    } else {
      lines.push('原生库: 未加载或色彩链未连通')
    }
    if (snapshot.permissionError.length > 0) {
      lines.push(`相机权限: ${snapshot.permissionError}`)
    } else {
      lines.push('相机权限: 无拒绝记录（开流前须授予 CAMERA）')
    }
    lines.push(`场景: ${snapshot.sceneMode || '未开流'}`)
    lines.push(`预览: ${snapshot.running ? '运行中' : '已停止'}`)
    lines.push(`G1 HLG 配置: ${snapshot.hlgSetOk ? '成功' : '失败'}`)
    lines.push(`G1 HLG 开流回读: ${snapshot.hlgAfterStartOk ? '成功' : '失败'} (${snapshot.activeColorSpaceAfterStart || '—'})`)
    lines.push(`协商: ${snapshot.negotiatedFormat || '—'} ${snapshot.negotiatedWidth}x${snapshot.negotiatedHeight}`)
    lines.push(`配置期色彩: ${snapshot.activeColorSpace || '—'}`)
    lines.push(`档位列: ${snapshot.profilePickReason || '—'}`)
    lines.push(`目标帧率: ${snapshot.targetFps} 配置=${snapshot.activeFrameRateMin}..${snapshot.activeFrameRateMax} ` +
      `瞬时≈${snapshot.observedFps.toFixed(1)} 均值≈${snapshot.meanFpsSinceFirstFrame.toFixed(2)} fps`)
    lines.push(`计帧: 开流 ${snapshot.previewSeconds}s / 首帧起 ${snapshot.elapsedSinceFirstFrameSec}s / ` +
      `${snapshot.frameCount} 帧 → ${snapshot.previewFramesOk ? '流动' : '停滞或未出帧'}` +
      (snapshot.stallLatched ? ' [停滞已锁存]' : ''))
    let g1bGate = '无首帧，不可计'
    if (snapshot.frameCount > 0) {
      if (snapshot.g1bTenMinGateOk) {
        g1bGate = '通过（600s 无错、3840×2160、HLG_LIMIT、均值 29–31fps）'
      } else if (snapshot.stallLatched || !snapshot.previewFramesOk) {
        g1bGate = '未通过（停滞或帧率/出帧不达标）'
      } else if (snapshot.negotiatedWidth !== 3840 || snapshot.negotiatedHeight !== 2160) {
        g1bGate = `未通过（协商非 4K：${snapshot.negotiatedWidth}×${snapshot.negotiatedHeight}）`
      } else if (!snapshot.hlgAfterStartOk) {
        g1bGate = '未通过（开流回读非 BT2020 HLG Limited）'
      } else if (snapshot.elapsedSinceFirstFrameSec < 600) {
        const remain = 600 - snapshot.elapsedSinceFirstFrameSec
        g1bGate = `待定（首帧起 ${snapshot.elapsedSinceFirstFrameSec}s，剩余约 ${remain}s；须保持 29–31fps）`
      } else {
        g1bGate = `未通过（已满600s 但均值 ${snapshot.meanFpsSinceFirstFrame.toFixed(2)}fps 或存在会话错误）`
      }
    }
    lines.push(`G1b 真机预览: ${g1bGate}`)
    const g1c = snapshot.gradient10bitOk ? '通过' : '未通过'
    lines.push(`G1c 合成自测 P010 1024码 GPU: ${g1c} (匹配 ${snapshot.gradientUniqueSteps}/1024，不代表相机位深)`)
    if (snapshot.gradientP010Detail.length > 0) {
      lines.push(`  G1c 详情: ${snapshot.gradientP010Detail}`)
    }
    lines.push(`对照 EGL8位离屏FBO: ${snapshot.gradientEgl8Steps} 阶（独立标注，不可替代 G1c）`)
    if (snapshot.gradientEgl8Detail.length > 0) {
      lines.push(`  ${snapshot.gradientEgl8Detail}`)
    }
    lines.push(`core/color NAPI: ${snapshot.colorEngineLinked ? '已加载' : '未加载'}`)
    lines.push('--- 普通拍照模式（静态探测，未开预览流）---')
    lines.push(`拍照 P010: ${snapshot.photoProbe.p010ProfileSummary}`)
    lines.push(`拍照 HLG 枚举: 未测（H0 不创建 PhotoSession；仅静态 P010 档位）`)
    if (snapshot.photoProbe.stageError.length > 0) {
      lines.push(`拍照探测: ${snapshot.photoProbe.stageError}`)
    }
    const cameraPathOk = snapshot.hlgSetOk && snapshot.hlgAfterStartOk && snapshot.previewFramesOk &&
      snapshot.frameCount > 0 && !snapshot.stallLatched
    const synthOk = snapshot.gradient10bitOk && snapshot.colorEngineLinked
    const nativeOk = snapshot.nativeLoadError.length === 0 && snapshot.colorEngineLinked
    const baselineOk = cameraPathOk && synthOk && snapshot.running && nativeOk
    const h0ArchiveOk = snapshot.g1bTenMinGateOk && synthOk && snapshot.hlgSetOk && snapshot.hlgAfterStartOk && nativeOk
    let h0Line = '未通过，勿判成功'
    if (h0ArchiveOk) {
      h0Line = 'H0 归档通过（G1+G1b+G1c 全绿，可复制报告）'
    } else if (!synthOk) {
      h0Line = `未通过（G1c/NAPI 未达标：G1c=${g1c}，NAPI=${snapshot.colorEngineLinked ? 'OK' : '缺失'}）`
    } else if (baselineOk) {
      h0Line = '运行中基线 OK，G1b 真机长测待定或未达标'
    } else if (snapshot.frameCount === 0 && snapshot.previewSeconds >= 2) {
      h0Line = '未通过（超时仍无首帧，勿判成功）'
    }
    lines.push(`H0 阶段结论: ${h0Line}`)
    if (snapshot.sessionStartError.length > 0) {
      lines.push(`开流阶段: ${snapshot.sessionStartError}`)
    }
    if (snapshot.lastError.length > 0) {
      lines.push(`最近错误: ${snapshot.lastError}`)
    }
    if (snapshot.warnings.length > 0) {
      lines.push('警告:')
      snapshot.warnings.forEach((w: string) => lines.push(`- ${w}`))
    }
    const testedParts: string[] = [
      'HLG 配置/回读', 'P010 协商', '预览出帧与停滞看门狗', '合成 G1c', 'NAPI 链', '拍照档静态枚举'
    ]
    if (snapshot.g1bTenMinGateOk) {
      testedParts.push('真机 G1b≥600s')
    }
    lines.push(`已测: ${testedParts.join('、')}。`)
    const untestedParts: string[] = []
    if (!snapshot.g1bTenMinGateOk) {
      untestedParts.push('真机 G1b≥600s')
    }
    untestedParts.push('录像', '拍照成片', 'LUT', 'HEIC/Main10')
    lines.push(`未测: ${untestedParts.join('、')}。`)
    return lines.join('\n')
  }
}