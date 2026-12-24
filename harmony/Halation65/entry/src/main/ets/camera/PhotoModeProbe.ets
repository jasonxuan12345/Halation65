import { camera } from '@kit.CameraKit'
import { colorSpaceManager } from '@kit.ArkGraphics2D'
import { deviceInfo } from '@kit.BasicServicesKit'

export interface PhotoModeProbeResult {
  p010ProfileSummary: string
  hlgListed: boolean
  stageError: string
}

const P010_FORMATS: camera.CameraFormat[] = [
  camera.CameraFormat.CAMERA_FORMAT_YCBCR_P010,
  camera.CameraFormat.CAMERA_FORMAT_YCRCB_P010
]

export class PhotoModeProbe {
  static probe(manager: camera.CameraManager): PhotoModeProbeResult {
    const result: PhotoModeProbeResult = {
      p010ProfileSummary: '未枚举',
      hlgListed: false,
      stageError: ''
    }
    const all = manager.getSupportedCameras()
    const back = all.find((d: camera.CameraDevice) =>
      d.cameraPosition === camera.CameraPosition.CAMERA_POSITION_BACK)
    const device = back !== undefined ? back : (all.length > 0 ? all[0] : undefined)
    if (device === undefined) {
      result.stageError = '拍照探测：无可用镜头'
      return result
    }
    const mode = camera.SceneMode.NORMAL_PHOTO
    let capability: camera.CameraOutputCapability
    if (deviceInfo.sdkApiVersion >= 23) {
      capability = manager.getSupportedFullOutputCapability(device, mode)
    } else {
      capability = manager.getSupportedOutputCapability(device, mode)
    }
    const profiles = capability.previewProfiles.filter((p: camera.Profile) =>
      P010_FORMATS.includes(p.format) && Math.abs(p.size.width * 9 - p.size.height * 16) <= 2)
    if (profiles.length === 0) {
      result.p010ProfileSummary = '普通拍照无 16:9 P010 预览档'
    } else {
      const peak = profiles.reduce((a: camera.Profile, b: camera.Profile) =>
        (a.size.width * a.size.height) > (b.size.width * b.size.height) ? a : b)
      result.p010ProfileSummary = `P010 ${peak.size.width}x${peak.size.height}（共${profiles.length}档）`
    }
    const session = manager.createSession(mode) as camera.PhotoSession
    session.beginConfig()
    const spaces = session.getSupportedColorSpaces()
    result.hlgListed = spaces.indexOf(colorSpaceManager.ColorSpace.BT2020_HLG_LIMIT) >= 0 ||
      spaces.indexOf(colorSpaceManager.ColorSpace.BT2020_HLG) >= 0
    return result
  }
}