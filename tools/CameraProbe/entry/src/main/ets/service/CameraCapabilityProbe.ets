import { common } from '@kit.AbilityKit'
import { camera } from '@kit.CameraKit'
import { deviceInfo } from '@kit.BasicServicesKit'
import {
  CameraProbeReport,
  LensDeviceMeta,
  LensPeakSummary,
  LensProbeResult,
  ModeProbeResult,
  ProfileRow
} from '../model/ProbeTypes'

export class CameraCapabilityProbe {
  static run(context: common.UIAbilityContext): CameraProbeReport {
    const apiVersion = deviceInfo.sdkApiVersion
    const manager = camera.getCameraManager(context)
    const warnings: string[] = []
    const deviceMap = CameraCapabilityProbe.collectDevices(manager, apiVersion, warnings)
    const logicalDevices: camera.CameraDevice[] = []
    const physicalMap: Map<string, camera.CameraDevice> = new Map()

    deviceMap.forEach((dev: camera.CameraDevice) => {
      if (dev.isLogicalCamera === true) {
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

    deviceMap.forEach((dev: camera.CameraDevice) => {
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

    const logicalLenses: LensProbeResult[] = []
    logicalDevices.forEach((dev: camera.CameraDevice) => {
      logicalLenses.push(CameraCapabilityProbe.probeLensSafe(manager, dev, apiVersion, warnings))
    })
    const physicalLenses: LensProbeResult[] = []
    physicalDevices.forEach((dev: camera.CameraDevice) => {
      physicalLenses.push(CameraCapabilityProbe.probeLensSafe(manager, dev, apiVersion, warnings))
    })

    return {
      productModel: deviceInfo.productModel,
      displayVersion: deviceInfo.displayVersion,
      sdkApiVersion: apiVersion,
      probedAt: new Date().toISOString(),
      logicalLenses,
      physicalLenses,
      warnings
    }
  }

  private static collectDevices(manager: camera.CameraManager, apiVersion: number,
    warnings: string[]):
    Map<string, camera.CameraDevice> {
    const deviceMap: Map<string, camera.CameraDevice> = new Map()
    manager.getSupportedCameras().forEach((dev: camera.CameraDevice) => {
      deviceMap.set(dev.cameraId, dev)
    })

    if (apiVersion >= 23) {
      const positions: camera.CameraPosition[] = [
        camera.CameraPosition.CAMERA_POSITION_UNSPECIFIED,
        camera.CameraPosition.CAMERA_POSITION_BACK,
        camera.CameraPosition.CAMERA_POSITION_FRONT,
        camera.CameraPosition.CAMERA_POSITION_FOLD_INNER
      ]
      const types: camera.CameraType[] = [
        camera.CameraType.CAMERA_TYPE_DEFAULT,
        camera.CameraType.CAMERA_TYPE_WIDE_ANGLE,
        camera.CameraType.CAMERA_TYPE_ULTRA_WIDE,
        camera.CameraType.CAMERA_TYPE_TELEPHOTO,
        camera.CameraType.CAMERA_TYPE_TRUE_DEPTH
      ]
      const connections: camera.ConnectionType[] = [
        camera.ConnectionType.CAMERA_CONNECTION_BUILT_IN,
        camera.ConnectionType.CAMERA_CONNECTION_USB_PLUGIN,
        camera.ConnectionType.CAMERA_CONNECTION_REMOTE
      ]
      positions.forEach((position: camera.CameraPosition) => {
        types.forEach((type: camera.CameraType) => {
          connections.forEach((connectType: camera.ConnectionType) => {
            try {
              const found = manager.getCameraDevices(position, [type], connectType)
              found.forEach((dev: camera.CameraDevice) => {
                if (!deviceMap.has(dev.cameraId)) {
                  deviceMap.set(dev.cameraId, dev)
                }
              })
            } catch (e) {
              warnings.push(`getCameraDevices 失败 pos=${position} type=${type} conn=${connectType}: ${JSON.stringify(e)}`)
            }
          })
        })
      })
    }

    return deviceMap
  }

  private static probeLensSafe(manager: camera.CameraManager, dev: camera.CameraDevice,
    apiVersion: number, warnings: string[]): LensProbeResult {
    try {
      return CameraCapabilityProbe.probeLens(manager, dev, apiVersion, warnings)
    } catch (e) {
      const msg = `镜头 ${dev.cameraId} 探测异常: ${JSON.stringify(e)}`
      warnings.push(msg)
      return CameraCapabilityProbe.failedLens(dev, msg)
    }
  }

  private static failedLens(dev: camera.CameraDevice, lensError: string): LensProbeResult {
    return {
      cameraId: dev.cameraId,
      position: CameraCapabilityProbe.positionLabel(dev.cameraPosition),
      lensType: CameraCapabilityProbe.typeLabel(dev.cameraType),
      connection: CameraCapabilityProbe.connectionLabel(dev.connectionType),
      isLogical: dev.isLogicalCamera === true,
      constituentIds: [],
      orientation: dev.cameraOrientation,
      hostDevice: dev.hostDeviceName.length > 0 ? dev.hostDeviceName : '未知',
      hostDeviceType: '未探测',
      lensEquivalentFocalLength: '',
      lensFocalLength: -1,
      minimumFocusDistance: -1,
      lensDistortion: '',
      lensIntrinsicCalibration: '',
      sensorPhysicalSize: '',
      sensorPixelArraySize: '',
      sensorColorFilterArrangement: '',
      automotiveCameraPosition: '',
      peak: CameraCapabilityProbe.emptyPeak(),
      lensError,
      modes: []
    }
  }

  private static probeLens(manager: camera.CameraManager, dev: camera.CameraDevice,
    apiVersion: number, warnings: string[]): LensProbeResult {
    const constituentIds: string[] = []
    const parts = dev.constituentCameraDevices
    if (parts !== undefined) {
      parts.forEach((p: camera.CameraDevice) => {
        constituentIds.push(p.cameraId)
      })
    }
    const modes: ModeProbeResult[] = []
    if (apiVersion >= 11) {
      const sceneModes = manager.getSupportedSceneModes(dev)
      sceneModes.forEach((mode: camera.SceneMode) => {
        modes.push(CameraCapabilityProbe.probeMode(manager, dev, mode, apiVersion, warnings))
      })
      if (sceneModes.length === 0) {
        warnings.push(`镜头 ${dev.cameraId} 无可用场景模式`)
      }
    } else {
      warnings.push(`镜头 ${dev.cameraId} API<11 无法枚举场景模式`)
    }

    const meta = CameraCapabilityProbe.readDeviceMeta(dev, apiVersion)
    return {
      cameraId: dev.cameraId,
      position: CameraCapabilityProbe.positionLabel(dev.cameraPosition),
      lensType: CameraCapabilityProbe.typeLabel(dev.cameraType),
      connection: CameraCapabilityProbe.connectionLabel(dev.connectionType),
      isLogical: dev.isLogicalCamera === true,
      constituentIds,
      orientation: dev.cameraOrientation,
      hostDevice: dev.hostDeviceName.length > 0 ? dev.hostDeviceName : '未知',
      hostDeviceType: meta.hostDeviceType,
      lensEquivalentFocalLength: meta.lensEquivalentFocalLength,
      lensFocalLength: meta.lensFocalLength,
      minimumFocusDistance: meta.minimumFocusDistance,
      lensDistortion: meta.lensDistortion,
      lensIntrinsicCalibration: meta.lensIntrinsicCalibration,
      sensorPhysicalSize: meta.sensorPhysicalSize,
      sensorPixelArraySize: meta.sensorPixelArraySize,
      sensorColorFilterArrangement: meta.sensorColorFilterArrangement,
      automotiveCameraPosition: meta.automotiveCameraPosition,
      peak: CameraCapabilityProbe.computePeak(modes),
      lensError: '',
      modes
    }
  }

  private static readDeviceMeta(dev: camera.CameraDevice, apiVersion: number): LensDeviceMeta {
    let hostDeviceType = '未知'
    if (apiVersion >= 15) {
      hostDeviceType = CameraCapabilityProbe.hostDeviceTypeLabel(dev.hostDeviceType)
    }
    let lensEquivalentFocalLength = ''
    let lensFocalLength = -1
    let minimumFocusDistance = -1
    let lensDistortion = ''
    let lensIntrinsicCalibration = ''
    let sensorPhysicalSize = ''
    let sensorPixelArraySize = ''
    let sensorColorFilterArrangement = ''
    let automotiveCameraPosition = ''
    if (apiVersion >= 24) {
      if (dev.lensEquivalentFocalLength !== undefined) {
        lensEquivalentFocalLength = dev.lensEquivalentFocalLength.join(',')
      }
      if (dev.lensFocalLength !== undefined) {
        lensFocalLength = dev.lensFocalLength
      }
      if (dev.minimumFocusDistance !== undefined) {
        minimumFocusDistance = dev.minimumFocusDistance
      }
      if (dev.lensDistortion !== undefined) {
        lensDistortion = dev.lensDistortion.join(',')
      }
      if (dev.lensIntrinsicCalibration !== undefined) {
        lensIntrinsicCalibration = dev.lensIntrinsicCalibration.join(',')
      }
      if (dev.sensorPhysicalSize !== undefined) {
        sensorPhysicalSize = dev.sensorPhysicalSize.join('x')
      }
      if (dev.sensorPixelArraySize !== undefined) {
        sensorPixelArraySize = dev.sensorPixelArraySize.join('x')
      }
      if (dev.sensorColorFilterArrangement !== undefined) {
        sensorColorFilterArrangement =
          CameraCapabilityProbe.cfaLabel(dev.sensorColorFilterArrangement)
      }
    }
    if (apiVersion >= 26 && dev.automotiveCameraPosition !== undefined) {
      automotiveCameraPosition = CameraCapabilityProbe.automotivePositionLabel(dev.automotiveCameraPosition)
    }
    return {
      hostDeviceType,
      lensEquivalentFocalLength,
      lensFocalLength,
      minimumFocusDistance,
      lensDistortion,
      lensIntrinsicCalibration,
      sensorPhysicalSize,
      sensorPixelArraySize,
      sensorColorFilterArrangement,
      automotiveCameraPosition
    }
  }

  private static probeMode(manager: camera.CameraManager, dev: camera.CameraDevice,
    mode: camera.SceneMode, apiVersion: number, warnings: string[]): ModeProbeResult {
    let cap: camera.CameraOutputCapability | undefined = undefined
    let error = ''
    if (apiVersion >= 23) {
      try {
        cap = manager.getSupportedFullOutputCapability(dev, mode)
      } catch (e) {
        error = `全量能力查询失败: ${JSON.stringify(e)}`
      }
    }
    if (cap === undefined) {
      if (apiVersion >= 11) {
        try {
          cap = manager.getSupportedOutputCapability(dev, mode)
        } catch (inner) {
          error = error.length > 0 ?
            `${error}; 常规能力查询失败: ${JSON.stringify(inner)}` :
            `常规能力查询失败: ${JSON.stringify(inner)}`
          warnings.push(`镜头 ${dev.cameraId} 模式 ${mode} 枚举失败`)
        }
      } else {
        error = 'API<11 无法查询输出能力'
        warnings.push(`镜头 ${dev.cameraId} 模式 ${mode} API过低`)
      }
    }
    const profiles: ProfileRow[] = []
    const metadataTypes: string[] = []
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
      cap.supportedMetadataObjectTypes.forEach((t: camera.MetadataObjectType) => {
        metadataTypes.push(`${t}`)
      })
    }
    return {
      modeName: CameraCapabilityProbe.modeLabel(mode),
      modeValue: mode,
      profiles,
      metadataTypes,
      error: error.length > 0 ? error : (profiles.length === 0 ? '未知（无静态配置）' : '')
    }
  }

  private static emptyPeak(): LensPeakSummary {
    return {
      maxPhoto: '无',
      maxVideo: '无',
      maxP010: '无',
      maxRaw: '无'
    }
  }

  private static computePeak(modes: ModeProbeResult[]): LensPeakSummary {
    let maxPhotoArea = 0
    let maxPhoto = '无'
    let maxVideoArea = 0
    let maxVideo = '无'
    let maxP010Area = 0
    let maxP010 = '无'
    let maxRawArea = 0
    let maxRaw = '无'

    modes.forEach((mode: ModeProbeResult) => {
      mode.profiles.forEach((p: ProfileRow) => {
        const area = p.width * p.height
        if (p.kind === '拍照' && (p.format === 'JPEG' || p.format === 'HEIC')) {
          if (area > maxPhotoArea) {
            maxPhotoArea = area
            maxPhoto = `${p.format} ${p.width}x${p.height}`
          }
        }
        if (p.kind === '录像') {
          if (area > maxVideoArea) {
            maxVideoArea = area
            const fps = p.fpsMax > 0 ? ` ${p.fpsMin}-${p.fpsMax}fps` : ''
            maxVideo = `${p.format} ${p.width}x${p.height}${fps}`
          }
        }
        if (p.format === 'YCBCR_P010' || p.format === 'YCRCB_P010') {
          if (area > maxP010Area) {
            maxP010Area = area
            maxP010 = `${p.format} ${p.width}x${p.height}`
          }
        }
        if (p.format === 'DNG' || p.format === 'DNG_XDRAW') {
          if (area > maxRawArea) {
            maxRawArea = area
            maxRaw = `${p.format} ${p.width}x${p.height}`
          }
        }
      })
    })

    return { maxPhoto, maxVideo, maxP010, maxRaw }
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
      case camera.CameraPosition.CAMERA_POSITION_UNSPECIFIED:
        return '未指定'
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
      case camera.ConnectionType.CAMERA_CONNECTION_REMOTE:
        return '远程'
      default:
        return `未知(${ct})`
    }
  }

  static hostDeviceTypeLabel(t: camera.HostDeviceType): string {
    switch (t) {
      case camera.HostDeviceType.UNKNOWN_TYPE:
        return '未知远端'
      case camera.HostDeviceType.PHONE:
        return '手机'
      case camera.HostDeviceType.TABLET:
        return '平板'
      default:
        return `远端类型(${t})`
    }
  }

  static cfaLabel(cfa: camera.SensorColorFilterArrangement): string {
    switch (cfa) {
      case camera.SensorColorFilterArrangement.BGGR:
        return 'BGGR'
      case camera.SensorColorFilterArrangement.GBRG:
        return 'GBRG'
      case camera.SensorColorFilterArrangement.GRBG:
        return 'GRBG'
      case camera.SensorColorFilterArrangement.RGGB:
        return 'RGGB'
      default:
        return `未知(${cfa})`
    }
  }

  static automotivePositionLabel(pos: camera.AutomotiveCameraPosition): string {
    switch (pos) {
      case camera.AutomotiveCameraPosition.AUTOMOTIVE_CAMERA_POSITION_EXTERIOR_FRONT:
        return '车外前'
      case camera.AutomotiveCameraPosition.AUTOMOTIVE_CAMERA_POSITION_EXTERIOR_REAR:
        return '车外后'
      case camera.AutomotiveCameraPosition.AUTOMOTIVE_CAMERA_POSITION_EXTERIOR_LEFT:
        return '车外左'
      case camera.AutomotiveCameraPosition.AUTOMOTIVE_CAMERA_POSITION_EXTERIOR_RIGHT:
        return '车外右'
      case camera.AutomotiveCameraPosition.AUTOMOTIVE_CAMERA_POSITION_EXTERIOR_OTHER:
        return '车外其他'
      default:
        return `车载(${pos})`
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
      case camera.CameraFormat.CAMERA_FORMAT_YCRCB_P010:
        return 'YCRCB_P010'
      case camera.CameraFormat.CAMERA_FORMAT_HEIC:
        return 'HEIC'
      case camera.CameraFormat.CAMERA_FORMAT_DNG_XDRAW:
        return 'DNG_XDRAW'
      default:
        return `未知(${fmt})`
    }
  }
}