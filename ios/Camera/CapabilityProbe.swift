import AVFoundation
import VideoToolbox

struct FormatCapability: Codable {
    let formatIndex: Int
    let nativeSubtype: String
    let width: Int32
    let height: Int32
    let fps: Int
    let colorSpace: String
    let outputPixelFormats: [OSType]
    let outputPixelFormatNames: [String]
    let standardStabilization: Bool
    let error: String?
    // Defaults keep existing synthetic format fixtures source compatible.
    var videoFieldOfView: Float = 0
    var maxZoomFactor: Double = 1
    var isVideoBinned: Bool = false
}

struct LensCapability: Codable, Identifiable {
    let id: String
    let name: String
    let type: String
    let position: String
    let isVirtual: Bool
    let formats: [FormatCapability]
    let supportsCameraControl: Bool
    let error: String?
    var supportedRoutes: [CaptureSelection] {
        CaptureResolution.allCases.flatMap { resolution in
            [24, 30, 60].flatMap { fps in
                CaptureTier.allCases.compactMap {
                    DeviceTierPolicy.select(lens: self, fps: fps, requested: $0, resolution: resolution)
                }
            }
        }
    }
}

struct EncoderCapability: Codable {
    let codec: String
    let fps: Int
    let width: Int
    let height: Int
    let createStatus: OSStatus
    let frameRateStatus: OSStatus?
    let prepareStatus: OSStatus?
    let hardwareQueryStatus: OSStatus?
    let usingHardware: Bool
    var supported: Bool {
        createStatus == noErr && frameRateStatus == noErr && prepareStatus == noErr && usingHardware
    }
}

struct CapabilityReport: Codable {
    let lenses: [LensCapability]
    let proResHardware: [EncoderCapability]
    let enumerationScope: String
}

enum CapabilityProbe {
    static var physicalDevices: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera,
            .builtInUltraWideCamera, .builtInTelephotoCamera], mediaType: .video,
            position: .unspecified).devices.filter { !$0.isVirtualDevice }
    }

    // Run before live capture. TN3121: availableVideoPixelFormatTypes is dynamic.
    static func run() -> CapabilityReport {
        let lenses = physicalDevices.map(probe)
        let codecs: [(String, CMVideoCodecType)] = [
            ("ProRes422LT", kCMVideoCodecType_AppleProRes422LT),
            ("ProRes422", kCMVideoCodecType_AppleProRes422)]
        let encoders = codecs.flatMap { name, codec in
            [24, 30, 60].map { probeEncoder(name: name, codec: codec, fps: $0) }
        }
        return CapabilityReport(lenses: lenses, proResHardware: encoders,
            enumerationScope: "physical wide/ultraWide/telephoto; front and back; UHD 3840x2160 and FHD 1920x1080; 24/30/60")
    }

    private static func probe(_ device: AVCaptureDevice) -> LensCapability {
        let session = AVCaptureSession()
        session.automaticallyConfiguresCaptureDeviceForWideColor = false
        let output = AVCaptureVideoDataOutput()
        var rows: [FormatCapability] = []
        var probeError: String?
        var controls = false
        do {
            let input = try AVCaptureDeviceInput(device: device)
            session.beginConfiguration()
            guard session.canAddInput(input), session.canAddOutput(output) else {
                session.commitConfiguration()
                throw CameraSessionManager.SetupError.connectionRejected
            }
            session.addInput(input)
            session.addOutput(output)
            session.sessionPreset = .inputPriority
            session.commitConfiguration()
            if #available(iOS 18.0, *) { controls = session.supportsControls }
            let savedFormat = device.activeFormat
            let savedColor = device.activeColorSpace
            let savedMin = device.activeVideoMinFrameDuration
            let savedMax = device.activeVideoMaxFrameDuration
            let savedAutomaticHDR = device.automaticallyAdjustsVideoHDREnabled
            let savedVideoHDR = device.isVideoHDREnabled
            try device.lockForConfiguration()
            defer {
                device.activeFormat = savedFormat
                device.automaticallyAdjustsVideoHDREnabled = savedAutomaticHDR
                if !savedAutomaticHDR && savedFormat.isVideoHDRSupported {
                    device.isVideoHDREnabled = savedVideoHDR
                }
                device.activeColorSpace = savedColor
                device.activeVideoMinFrameDuration = savedMin
                device.activeVideoMaxFrameDuration = savedMax
                device.unlockForConfiguration()
            }
            for (index, format) in device.formats.enumerated() {
                let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                guard (size.width == 3840 && size.height == 2160)
                        || (size.width == 1920 && size.height == 1080) else { continue }
                for fps in [24, 30, 60] {
                    guard format.videoSupportedFrameRateRanges.contains(where: {
                        $0.minFrameRate <= Double(fps) && $0.maxFrameRate >= Double(fps)
                    }) else { continue }
                    for tier in CaptureTier.allCases {
                        let supported = format.supportedColorSpaces.contains(tier.colorSpace)
                        var pixels: [OSType] = []
                        var rowError: String? = supported ? nil : "colorSpace unsupported"
                        if supported {
                            device.activeFormat = format
                            device.automaticallyAdjustsVideoHDREnabled = false
                            if format.isVideoHDRSupported {
                                device.isVideoHDREnabled = false
                            }
                            device.activeColorSpace = tier.colorSpace
                            if device.activeColorSpace != tier.colorSpace {
                                rowError = "colorSpace silent fallback \(device.activeColorSpace)"
                            } else {
                                pixels = output.availableVideoPixelFormatTypes
                            }
                            device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: Int32(fps))
                            device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: Int32(fps))
                        }
                        rows.append(FormatCapability(formatIndex: index,
                            nativeSubtype: fourCC(CMFormatDescriptionGetMediaSubType(format.formatDescription)),
                            width: size.width, height: size.height, fps: fps, colorSpace: tier.rawValue,
                            outputPixelFormats: pixels, outputPixelFormatNames: pixels.map(fourCC),
                            standardStabilization: format.isVideoStabilizationModeSupported(.standard),
                            error: rowError,
                            videoFieldOfView: format.videoFieldOfView,
                            maxZoomFactor: Double(format.videoMaxZoomFactor),
                            isVideoBinned: format.isVideoBinned))
                    }
                }
            }
            session.beginConfiguration()
            session.removeOutput(output)
            session.removeInput(input)
            session.commitConfiguration()
        } catch { probeError = error.localizedDescription }
        return LensCapability(id: device.uniqueID, name: device.localizedName,
            type: device.deviceType.rawValue, position: device.position == .back ? "back" : "front",
            isVirtual: device.isVirtualDevice, formats: rows, supportsCameraControl: controls,
            error: probeError)
    }

    private static func probeEncoder(name: String, codec: CMVideoCodecType, fps: Int) -> EncoderCapability {
        var encoder: VTCompressionSession?
        var specification: CFDictionary?
        if #available(iOS 17.4, *) {
            specification = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary
        }
        let status = VTCompressionSessionCreate(allocator: kCFAllocatorDefault,
            width: 3840, height: 2160, codecType: codec, encoderSpecification: specification,
            imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil,
            refcon: nil, compressionSessionOut: &encoder)
        var rateStatus: OSStatus?
        var prepareStatus: OSStatus?
        var queryStatus: OSStatus?
        var hardware = false
        if status == noErr, let encoder {
            rateStatus = VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_ExpectedFrameRate,
                                             value: NSNumber(value: fps))
            prepareStatus = VTCompressionSessionPrepareToEncodeFrames(encoder)
            if #available(iOS 17.4, *) {
                // This C API has a void* out parameter. Use an unmanaged CF slot
                // and consume its Copy ownership explicitly (no raw pointer to ARC storage).
                var value: Unmanaged<CFTypeRef>?
                queryStatus = VTSessionCopyProperty(encoder, key: kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder,
                                                   allocator: kCFAllocatorDefault, valueOut: &value)
                let copiedValue = value?.takeRetainedValue()
                hardware = queryStatus == noErr && (copiedValue as? NSNumber)?.boolValue == true
            }
            VTCompressionSessionInvalidate(encoder)
        }
        return EncoderCapability(codec: name, fps: fps, width: 3840, height: 2160,
            createStatus: status, frameRateStatus: rateStatus, prepareStatus: prepareStatus,
            hardwareQueryStatus: queryStatus, usingHardware: hardware)
    }
}

func fourCC(_ value: OSType) -> String {
    String(bytes: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }, encoding: .ascii)
        ?? String(value)
}
