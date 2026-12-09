"""Source integration contracts for M5.5 v1.1; not Swift compilation or device evidence."""
from pathlib import Path
import math
import re

ROOT = Path(__file__).resolve().parents[2]
checks = 0


def read(path):
    return (ROOT / path).read_text(encoding="utf-8")


def check(condition, message):
    global checks
    checks += 1
    assert condition, message


def function_body(text, marker):
    start = text.index(marker)
    match = re.search(r"\n    (?:private |static |func )", text[start + len(marker):])
    end = len(text) if match is None else start + len(marker) + match.start()
    return text[start:end]


def between(text, start, end):
    body = text.split(start, 1)[1]
    return body.split(end, 1)[0]


def row_sum(row):
    return sum(row)


photo = read("ios/Camera/PhotoCaptureOutputController.swift")
session = read("ios/Camera/CameraSessionManager.swift")
policy = read("ios/Camera/DeviceTierPolicy.swift")
uniforms = read("ios/Renderer/Shaders/CommonUniforms.h")
still_shader = read("ios/Renderer/Shaders/PassStillPhoto24MP.metal")
pass1 = read("ios/Renderer/Shaders/Pass1MainOptical.metal")
pass0 = read("ios/Renderer/Shaders/Pass0PyramidAndHist.metal")
pipeline = read("ios/Renderer/StillPhotoMetalPipeline.swift")
encoder = read("ios/Media/IsoHdrHeicEncoder.swift")
still_encoder = read("ios/Media/StillPhotoEncoder.swift")
transport = read("ios/App/M5Live/LiveCameraTransport.swift")
project = read("ios/project.yml")
tests = read("ios/Tests/MediaPipelineTests/StillPhotoHdrPipelineTests.swift")

check("dims.width >= 1920" in photo, "photo preview width is at least 1920")
check("maxPhotoW >= 4032" in photo and ">= 4032" in photo, "photo format requires at least 12MP")
check("prefer48MP ? 8064 : 5712" in photo, "24MP cap is 5712 and 48MP cap is 8064")
check("CMVideoDimensions(width: 4032, height: 3024)" in photo, "12MP fallback dimensions")
check("4.0 / 3.0" in photo and ".P3_D65" in photo, "4:3 Display P3 photo format")
check("supports30fps" in photo and "$0.maxFrameRate >= 30.0" in photo, "photo format requires 30 fps")
check("a.isVideoBinned && !b.isVideoBinned" in photo, "non-binned preview wins equal pixel count")
check("photoOutput.maxPhotoQualityPrioritization = .quality" in photo, "output quality ceiling")
check("isResponsiveCaptureEnabled = true" in photo, "responsive capture stays on")
check("isFastCapturePrioritizationEnabled = true" in photo, "fast capture prioritization stays on")
check("settings.photoQualityPrioritization = .balanced" in photo, "Deep Fusion balanced capture")
check("AVVideoCodecType.hevc" in photo, "HEIC/HEVC photo codec")
check("supports24MP: Bool { maxPhotoWidth >= 5712 }" in policy, "24MP capability is 5712 wide")
check("supports12MP: Bool { maxPhotoWidth >= 4032 }" in policy, "12MP capability is 4032 wide")
check("PhotoCaptureOutputController.selectBestPhotoFormat" in policy, "tier policy reuses the photo format picker")

switch_body = function_body(session, "func switchCaptureModality")
photo_body, video_body = switch_body.split("mode == .video", 1)
check("onModalityTransitionMask?(true)" in photo_body and "drainLookaheadQueueSynchronously()" in photo_body,
      "photo switch raises the mask and drains lookahead")
check(photo_body.index("drainLookaheadQueueSynchronously()") < photo_body.index("selectBestPhotoFormat"),
      "lookahead drain precedes the photo format")
order = (
    "d.activeFormat = photoFormat",
    "d.automaticallyAdjustsVideoHDREnabled = true",
    "d.activeColorSpace = .P3_D65",
    "d.exposureMode = .continuousAutoExposure",
    "d.setExposureTargetBias(userBiasEV, completionHandler: nil)",
    "d.whiteBalanceMode = .continuousAutoWhiteBalance",
    "d.isSmoothAutoFocusEnabled = false",
    "self.photoController.configureInSession(self.session, activeFormat: photoFormat)",
    "self.colorController.configure(mode: .appleLog)",
)
cursor = 0
for marker in order:
    found = photo_body.index(marker)
    check(found >= cursor, f"photo modality order keeps {marker}")
    cursor = found
check("activeColorSpace = .appleLog" not in photo_body, "photo capture color space is not Apple Log")
check("setExposureModeCustom" not in photo_body and "headroomBiasEV" not in photo_body,
      "photo mode does not force custom exposure or LUT headroom bias")
check(".custom" not in photo_body, "photo mode does not open custom exposure")
check("automaticallyAdjustsVideoHDREnabled = false" in video_body, "video restores manual HDR control")
check("modalityMaskFramesRemaining = 2" in switch_body, "mask clears on the second preview frame")
check("photoController.capture24MPPhoto" in session, "high quality shutter uses the 24MP controller")

still_struct = between(uniforms, "typedef struct H65_ALIGN16 StillPhotoUniforms", "} StillPhotoUniforms;")
check("invLtmStrength" not in still_struct, "StillPhotoUniforms drops invLtmStrength")
check("_pad0" in still_struct and "filmMaxHeadroomLog2" in still_struct and "grainPhaseOffset" in still_struct,
      "still uniform keeps headroom, pad, and grain phase")
for field, offset in (
    ("srcWidth", 0), ("srcHeight", 4), ("outWidth", 8), ("outHeight", 12),
    ("cropOriginUV", 16), ("cropSpanUV", 24), ("opticalScale", 32), ("ispInvSExponent", 36),
    ("inGainMapMinLog2", 40), ("inGainMapMaxLog2", 44), ("inGainMapGamma", 48),
    ("inOffsetSDR", 52), ("inOffsetHDR", 56), ("hasInputGainMap", 60),
    ("deDeepFusionDering", 64), ("halationStrength", 68), ("vignetteStrength", 72),
    ("grainSigma", 76), ("filmMaxHeadroomLog2", 80), ("_pad0", 84), ("grainPhaseOffset", 88),
):
    check(f"H65_CHECK_STILL({field}, {offset})" in uniforms, f"StillPhotoUniforms.{field} at {offset}")
check("sizeof(StillPhotoUniforms) == 96" in uniforms and "alignof(StillPhotoUniforms) == 16" in uniforms,
      "StillPhotoUniforms is 96 bytes and 16-aligned")
check("MemoryLayout<StillPhotoUniforms>.size == 96" in pipeline
      and "MemoryLayout<StillPhotoUniforms>.alignment == 16" in pipeline
      and "offset(of: \\StillPhotoUniforms.cropOriginUV) == Optional(16)" in pipeline
      and "offset(of: \\StillPhotoUniforms.grainPhaseOffset) == Optional(88)" in pipeline,
      "Swift still-uniform ABI matches the header")

p3_to_2020 = (
    (0.753833, 0.198597, 0.047570),
    (0.045744, 0.941777, 0.012479),
    (-0.001210, 0.017602, 0.983609),
)
bt709_to_p3 = (
    (0.822462, 0.177538, 0.000000),
    (0.033194, 0.966806, 0.000000),
    (0.017083, 0.072397, 0.910520),
)
for row in p3_to_2020:
    text = ", ".join(f"{value:.6f}f" for value in row)
    check(text in still_shader and text in pass1, f"P3 to BT.2020 row {text}")
    check(math.isclose(row_sum(row), 1.0, abs_tol=2e-6), f"P3 to BT.2020 row sums to 1: {row}")
for row in bt709_to_p3:
    text = ", ".join(f"{value:.6f}f" for value in row)
    check(text in still_shader, f"BT.709 to P3 row {text}")
    check(math.isclose(row_sum(row), 1.0, abs_tol=2e-6), f"BT.709 to P3 row sums to 1: {row}")
for token in (
    "0.18f * pow(ySafe * (1.0f / 0.18f), u.ispInvSExponent)",
    "max(yDisp, 0.002f)",
    "float3(0.2290f, 0.6917f, 0.0793f)",
    "abs(lap) - 0.020f",
    "smoothstep(0.02f, 0.08f, peakDisp)",
    "smoothstep(0.65f, 0.96f, peakDisp)",
    "ySceneLin > 0.78f",
    "smoothstep(0.72f, 0.95f, ySdrLin)",
    "(1.0f / 2.20f)",
    "1.0f / 64.0f",
    "quad_shuffle_xor",
    "encodeLinear2020ToAppleLog",
    "kernelStillPhoto24MPDualOut",
    "-0.05641088f",
    "0.08550479f",
    "0.69336945f",
):
    check(token in still_shader, f"still shader locks {token}")
check("0.18f * pow(ySafe * (1.0f / 0.18f), 0.82f)" in pass1, "photo preview uses the same 0.18 / 0.82 bridge")
check("kIsPhotoPreviewP3" in pass1 and "kFC_IsPhotoPreviewP3" in uniforms, "photo preview function constant is wired")
check("powr(max(y, 1e-6f), 2.2f) * 1.283f" in pass0, "Pass0 pyramid curve anchor is unchanged")
check("rgba16Float" not in pipeline and "rgba16Float" not in still_shader, "still path does not allocate RGBA16F")
check("Float(max(srcWidth, srcHeight)) / Float(3840)" in pipeline, "optical scale is referenced to 3840")
check(math.isclose(5712 / 3840, 1.4875) and math.isclose(8064 / 3840, 2.1), "24MP and 48MP optical scales")
check("ispInvSExponent: 0.82" in pipeline and "deDeepFusionDering: 0.58" in pipeline, "inverse-S and dering constants")
check("inOffsetSDR: Float(1) / Float(64)" in pipeline and "inOffsetHDR: Float(1) / Float(64)" in pipeline,
      "gain-map offsets are 1/64")
check("hdrEnabled ? log2f(2.45) : 0" in pipeline, "film headroom is log2(2.45), off is zero")
check(math.isclose(math.log2(2.45), 1.292782, abs_tol=1e-5), "log2(2.45) is 1.29278")
check("DispatchSemaphore(value: 2)" in pipeline and "DispatchSemaphore(value: 1)" in pipeline,
      "in-flight cap is 2 and 48MP cap is 1")
check("max(primaryCGImage.width, primaryCGImage.height) > 5712" in pipeline, "48MP gate starts above 5712")
check("kCVPixelFormatType_32BGRA" in pipeline and "kCVPixelFormatType_OneComponent8" in pipeline,
      "SDR is BGRA8 and the gain map is R8")
check(".bgra8Unorm" in pipeline and ".r8Unorm" in pipeline, "output textures match the pixel buffers")
check("rawOutW & ~3" in pipeline and "rawOutH & ~3" in pipeline, "still crop aligns to multiples of 4")
check("65.0 / 24.0" in pipeline and "xpan24MPAspect = 65.0 / 24.0" in still_encoder, "XPAN aspect is 65:24")
check("rawOutW & ~3" in still_encoder and "rawOutH & ~3" in still_encoder, "encoder crop aligns to multiples of 4")
raw_h = int(5712 * 24.0 / 65.0)
check((raw_h & ~3) == 2108 and 5712 % 4 == 0 and 2108 % 4 == 0, "XPAN 24MP output is 5712x2108")
check((5712 // 2) == 2856 and (2108 // 2) == 1054 and 2856 % 2 == 0 and 1054 % 2 == 0,
      "XPAN gain map is 2856x1054")
check("width: 960, height: 720" in pipeline and ".rg11b10Float" in pipeline and ".r16Float" in pipeline,
      "pyramid stays at 960x720 and below")

check("kCGImageSourceThumbnailMaxPixelSize: max(pixelW, pixelH)" in encoder, "full-resolution thumbnail decode")
check("kCGImageSourceCreateThumbnailWithTransform: true" in encoder, "thumbnail applies EXIF orientation")
check('rawProps[kCGImagePropertyOrientation as String] = 1' in encoder, "sanitized orientation is 1")
check("kCGImageAuxiliaryDataTypeHDRGainMap" in encoder, "HDR gain map auxiliary type")
check('setTag("GainMapMin", "0.00000")' in encoder, "GainMapMin is 0")
check('setTag("Gamma", "1.00000")' in encoder, "Gain map gamma is 1")
check('setTag("OffsetSDR", "0.015625")' in encoder and 'setTag("OffsetHDR", "0.015625")' in encoder,
      "HDR offsets are 1/64")
check('setTag("BaseRenditionIsHDR", "False")' in encoder, "base rendition stays SDR")
check('makerApple["33"]' in encoder and "powf(2.0, filmMaxHeadroomLog2)" in encoder, "MakerApple headroom calibration")
check("kCGImageAuxiliaryDataTypeISOGainMap" in encoder and "kCGImageAuxiliaryDataTypeHDRGainMap" in encoder,
      "decode accepts ISO then locks the write path to HDRGainMap")
check(encoder.index("kCGImageAuxiliaryDataTypeISOGainMap") < encoder.index("kCGImageAuxiliaryDataTypeHDRGainMap"),
      "ISO gain map is only the decode fallback before HDRGainMap")

capture = between(transport, "private func captureStill()", "private func ")
check("captureMode == .photo" in capture and "stillPhotoPipeline" in capture, "photo shutter uses the still pipeline")
check("IsoHdrHeicEncoder.decodeCapturedPackage" in capture, "capture decodes the raw package")
check("pipeline.render(" in capture and "hdrEnabled: true" in capture, "capture renders with HDR on")
check("IsoHdrHeicEncoder.encodeFilmHdrHeic" in capture and "log2f(2.45)" in capture, "capture writes film headroom")
check("StillPhotoEncoder.saveHeicData" in capture, "capture stores HEIC bytes")
check("setPhotoPreviewP3(true)" in transport and "switchCaptureModality(.photo)" in transport,
      "entering photo mode switches the session and the preview bridge")

check("deploymentTarget: \"17.0\"" in project and 'SWIFT_VERSION: "5.0"' in project, "iOS 17 and Swift 5")
check("Tests/MediaPipelineTests" in project and "SWIFT_TREAT_WARNINGS_AS_ERRORS: YES" in project,
      "still-photo tests compile in MetalPipelineTests with warnings as errors")
check("@testable import Halation65M0" in tests, "tests see internal still-photo symbols")
for name in (
    "testMiddleGrayZeroShiftAcrossP3ToAppleLogBridge",
    "testHighlightRecoveryAndFilmGainMapRoundTrip",
    "testExifOrientationAndMetadataPreservation",
    "testXpan24MPCropExactGeometry",
    "testRapidBurst20PhotosBoundedMemory",
):
    check(f"func {name}(" in tests, f"phase 4 test present: {name}")
for token in (
    "0.4618", "0.18", "0.004", "abs(log2(yOut / 0.18))", "0.01",
    "0.98", "2.2", "210", "255", "log2f(2.45)", "1e-3",
    "kCGImagePropertyOrientation", "FocalLength", "FNumber", "ISOSpeedRatings", "ExposureTime",
    "5712", "2108", "2856", "1054",
    "withThrowingTaskGroup", "physicalFootprintBytes", "165 * 1024 * 1024",
    "LutEngineBridge.defaultRecipe(mode: 2)", "recipe.odtMode = 0",
    "xpan: true", "hdrEnabled: true",
):
    check(token in tests, f"phase 4 assertion locks {token}")
check(tests.count("func test") == 5, "phase 4 adds exactly the five required tests")

print(f"M5.5 integration contracts PASS {checks} checks (not Swift compilation/device evidence)")
