import { common } from '@kit.AbilityKit'
import { camera } from '@kit.CameraKit'
import { deviceInfo } from '@kit.BasicServicesKit'
import {
  CameraProbeReport,
  LensProbeResult,
  ModeProbeResult,
  ProfileRow
} from '../model/ProbeTypes'

export class CameraCapabilityProbe {
  static run(context: common.UIAbilityContext): CameraProbeReport {
    const manager = camera.getCameraManager(context)
    const all = manager.getSupportedCameras()
    const physicalMap: Map<string, camera.CameraDevice> = new Map()
    const logicalDevices: camera.CameraDevice[] = []
    const warnings: string[] = []

    all.forEach((dev: camera.CameraDevice) => {
      const logical = dev.isLogicalCamera === true
      if (logical) {
        logicalDevices.push(dev)
        const parts = dev.constituentCameraDevices
        if (parts !== undefined) {
          parts.forEach((p: camera.CameraDevice) => {
            physicalMap.set(p.cameraId, p)
          })
        }
        return
      }
      physicalMap.set(dev.cameraId, dev)
    })

    all.forEach((dev: camera.CameraDevice) => {
      if (dev.isLogicalCamera === true) {
        return
      }
      if (!physicalMap.has(dev.cameraId)) {
        physicalMap.set(dev.cameraId, dev)
      }
    })

    const physicalDevices: camera.CameraDevice[] = []
    physicalMap.forEach((v: camera.CameraDevice) => {
      physicalDevices.push(v)
    })

    const logicalLenses = logicalDevices.map((dev: camera.CameraDevice) =>
    CameraCapabilityProbe.probeLens(manager, dev, warnings))
    const physicalLenses = physicalDevices.map((dev: camera.CameraDevice) =>
    CameraCapabilityProbe.probeLens(manager, dev, warnings))

    return {
      productModel: deviceInfo.productModel,
      displayVersion: deviceInfo.displayVersion,
      sdkApiVersion: deviceInfo.sdkApiVersion,
      probedAt: new Date().toISOString(),
      logicalLenses,
      physicalLenses,
      warnings
    }
  }

  private static probeLens(manager: camera.CameraManager, dev: camera.CameraDevice,
    warnings: string[]): LensProbeResult {
    const constituentIds: string[] = []
    const parts = dev.constituentCameraDevices
    if (parts !== undefined) {
      parts.forEach((p: camera.CameraDevice) => {
        constituentIds.push(p.cameraId)
      })
    }
    const modes: ModeProbeResult[] = []
    const sceneModes = manager.getSupportedSceneModes(dev)
    sceneModes.forEach((mode: camera.SceneMode) => {
      modes.push(CameraCapabilityProbe.probeMode(manager, dev, mode, warnings))
    })
    if (modes.length === 0) {
      warnings.push(`镜头 ${dev.cameraId} 无可用场景模式`)
    }
    return {
      cameraId: dev.cameraId,
      position: CameraCapabilityProbe.positionLabel(dev.cameraPosition),
      lensType: CameraCapabilityProbe.typeLabel(dev.cameraType),
      connection: CameraCapabilityProbe.connectionLabel(dev.connectionType),
      isLogical: dev.isLogicalCamera === true,
      constituentIds,
      orientation: dev.cameraOrientation,
      hostDevice: dev.hostDeviceName.length > 0 ? dev.hostDeviceName : '未知',
      modes
    }
  }

  private static probeMode(manager: camera.CameraManager, dev: camera.CameraDevice,
    mode: camera.SceneMode, warnings: string[]): ModeProbeResult {
    let cap: camera.CameraOutputCapability | undefined = undefined
    let error = ''
    try {
      cap = manager.getSupportedFullOutputCapability(dev, mode)
    } catch (e) {
      error = `全量能力查询失败: ${JSON.stringify(e)}`
      try {
        cap = manager.getSupportedOutputCapability(dev, mode)
      } catch (inner) {
        error = `${error}; 常规能力查询失败: ${JSON.stringify(inner)}`
        warnings.push(`镜头 ${dev.cameraId} 模式 ${mode} 枚举失败`)
      }
    }
    const profiles: ProfileRow[] = []
    if (cap !== undefined) {
      cap.previewProfiles.forEach((p: camera.Profile) => {
        profiles.push(CameraCapabilityProbe.toProfileRow('预览', p))
      })
      cap.photoProfiles.forEach((p: camera.Profile) => {
        profiles.push(CameraCapabilityProbe.toProfileRow('拍照', p))
      })
      cap.videoProfiles.forEach((p: camera.VideoProfile) => {
        profiles.push(CameraCapabilityProbe.toVideoRow('录像', p))
      })
    }
    return {
      modeName: CameraCapabilityProbe.modeLabel(mode),
      modeValue: mode,
      profiles,
      error: error.length > 0 ? error : (profiles.length === 0 ? '未知（无静态配置）' : '')
    }
  }

  private static toProfileRow(kind: string, p: camera.Profile): ProfileRow {
    return {
      kind,
      format: CameraCapabilityProbe.formatLabel(p.format),
      width: p.size.width,
      height: p.size.height,
      fpsMin: 0,
      fpsMax: 0
    }
  }

  private static toVideoRow(kind: string, p: camera.VideoProfile): ProfileRow {
    return {
      kind,
      format: CameraCapabilityProbe.formatLabel(p.format),
      width: p.size.width,
      height: p.size.height,
      fpsMin: p.frameRateRange.min,
      fpsMax: p.frameRateRange.max
    }
  }

  static positionLabel(pos: camera.CameraPosition): string {
    switch (pos) {
      case camera.CameraPosition.CAMERA_POSITION_BACK:
        return '后置'
      case camera.CameraPosition.CAMERA_POSITION_FRONT:
        return '前置'
      case camera.CameraPosition.CAMERA_POSITION_FOLD_INNER:
        return '折叠内屏'
      default:
        return `未知(${pos})`
    }
  }

  static typeLabel(type: camera.CameraType): string {
    switch (type) {
      case camera.CameraType.CAMERA_TYPE_WIDE_ANGLE:
        return '广角'
      case camera.CameraType.CAMERA_TYPE_ULTRA_WIDE:
        return '超广角'
      case camera.CameraType.CAMERA_TYPE_TELEPHOTO:
        return '长焦'
      case camera.CameraType.CAMERA_TYPE_TRUE_DEPTH:
        return '景深'
      case camera.CameraType.CAMERA_TYPE_DEFAULT:
        return '默认'
      default:
        return `未知(${type})`
    }
  }

  static connectionLabel(ct: camera.ConnectionType): string {
    switch (ct) {
      case camera.ConnectionType.CAMERA_CONNECTION_BUILT_IN:
        return '内置'
      case camera.ConnectionType.CAMERA_CONNECTION_USB_PLUGIN:
        return 'USB'
      default:
        return `未知(${ct})`
    }
  }

  static modeLabel(mode: camera.SceneMode): string {
    switch (mode) {
      case camera.SceneMode.NORMAL_PHOTO:
        return '普通拍照'
      case camera.SceneMode.NORMAL_VIDEO:
        return '普通录像'
      case camera.SceneMode.SECURE_PHOTO:
        return '安全拍照'
      default:
        return `未知(${mode})`
    }
  }

  static formatLabel(fmt: camera.CameraFormat): string {
    switch (fmt) {
      case camera.CameraFormat.CAMERA_FORMAT_RGBA_8888:
        return 'RGBA_8888'
      case camera.CameraFormat.CAMERA_FORMAT_DNG:
        return 'DNG'
      case camera.CameraFormat.CAMERA_FORMAT_YUV_420_SP:
        return 'YUV_420_SP'
      case camera.CameraFormat.CAMERA_FORMAT_JPEG:
        return 'JPEG'
      case camera.CameraFormat.CAMERA_FORMAT_YCBCR_P010:
        return 'YCBCR_P010'
      default:
        return `未知(${fmt})`
    }
  }
}