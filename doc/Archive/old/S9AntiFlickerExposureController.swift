import AVFoundation
import Foundation
import os

struct S9AntiFlickerExposureSolution: Equatable, Sendable {
    let shutterSeconds: Double
    let iso: Double
    let harmonicK: Int
    let isOutdoorUnlocked: Bool
}

final class S9AntiFlickerExposureController: @unchecked Sendable {
    static func defaultMainsFrequency(forRegionIdentifier region: String?) -> Double {
        let sixtyHzRegions: Set<String> = ["US", "CA", "MX", "KR", "TW", "PH", "BR"]
        return sixtyHzRegions.contains(region ?? "CN") ? 60.0 : 50.0
    }

    static var defaultMainsFrequency: Double {
        defaultMainsFrequency(forRegionIdentifier: Locale.current.region?.identifier)
    }

    var mainsFrequencyHz: Double

    // 状态机记忆变量
    private(set) var currentHarmonicK: Int = 1
    private(set) var isOutdoorUnlocked: Bool = false
    private(set) var smoothedLog2Exposure: Double?
    private(set) var framesSinceLastApply: Int = 0
    private let applyingStateLock = OSAllocatedUnfairLock(initialState: false)

    var isApplyingExposure: Bool {
        applyingStateLock.withLock { $0 }
    }

    // 迟滞回差：±0.35 EV (降档阈值 1.27x，升档阈值 0.78x)
    private let hysteresisUpFactor: Double = 1.27
    private let hysteresisDownFactor: Double = 0.78
    private let evFilterAlpha: Double = 0.15

    init(mainsFrequencyHz: Double = S9AntiFlickerExposureController.defaultMainsFrequency) {
        self.mainsFrequencyHz = mainsFrequencyHz
    }

    func reset() {
        currentHarmonicK = 1
        isOutdoorUnlocked = false
        smoothedLog2Exposure = nil
        framesSinceLastApply = 0
        applyingStateLock.withLock { $0 = false }
    }

    @discardableResult
    func updateExposureIfNeeded(
        rawTargetExposureSecondsTimesISO: Double,
        minISO: Double,
        maxISO: Double,
        isPhotoTab: Bool,
        apply: (S9AntiFlickerExposureSolution, @escaping () -> Void) -> Void
    ) -> S9AntiFlickerExposureSolution? {
        framesSinceLastApply += 1
        guard !isApplyingExposure && framesSinceLastApply >= 2 else { return nil }

        // 1. EV 对数域一阶低通滤波，滤除画面微动引起的 AE 抽搐
        let rawEV = log2(max(rawTargetExposureSecondsTimesISO, 1e-6))
        let filteredEV: Double
        if let prevEV = smoothedLog2Exposure {
            filteredEV = prevEV + evFilterAlpha * (rawEV - prevEV)
        } else {
            filteredEV = rawEV
        }
        smoothedLog2Exposure = filteredEV
        let smoothedExposure = pow(2.0, filteredEV)

        // 2. 带迟滞回差的槽位状态机求解
        let basePeriodT: Double = (mainsFrequencyHz == 60.0) ? (1.0 / 120.0) : (1.0 / 100.0)
        let fastestSafeShutter = basePeriodT * 1.0

        let targetShutter: Double
        let targetISO: Double

        // 室外强光解锁迟滞判断
        let unlockThreshold = isOutdoorUnlocked
            ? fastestSafeShutter * minISO * hysteresisUpFactor
            : fastestSafeShutter * minISO * hysteresisDownFactor

        if smoothedExposure < unlockThreshold {
            isOutdoorUnlocked = true
            targetShutter = max(smoothedExposure / minISO, 1.0 / 10000.0)
            targetISO = minISO
        } else {
            isOutdoorUnlocked = false
            let allowedKs = isPhotoTab ? [1, 2, 3, 4] : [2, 1, 3, 4]
            if !allowedKs.contains(currentHarmonicK) {
                currentHarmonicK = allowedKs[0]
            }

            // 检查当前槽位是否越过迟滞边界
            let curShutter = basePeriodT * Double(currentHarmonicK)
            let curReqISO = smoothedExposure / curShutter
            let curCeiling = min(maxISO, 450.0 * Double(currentHarmonicK))

            if curReqISO > curCeiling * hysteresisUpFactor && currentHarmonicK < 4 {
                currentHarmonicK += 1
            } else if currentHarmonicK > 1 {
                let fasterShutter = basePeriodT * Double(currentHarmonicK - 1)
                let fasterCeiling = min(maxISO, 450.0 * Double(currentHarmonicK - 1))
                if (smoothedExposure / fasterShutter) < fasterCeiling * hysteresisDownFactor {
                    currentHarmonicK -= 1
                }
            }

            targetShutter = basePeriodT * Double(currentHarmonicK)
            targetISO = min(max(smoothedExposure / targetShutter, minISO), maxISO)
        }

        let solution = S9AntiFlickerExposureSolution(
            shutterSeconds: targetShutter,
            iso: targetISO,
            harmonicK: currentHarmonicK,
            isOutdoorUnlocked: isOutdoorUnlocked
        )

        // 3. 硬件原子提交（等待 completion 回调后再允许下次下发）
        applyingStateLock.withLock { $0 = true }
        framesSinceLastApply = 0
        apply(solution) { [weak self] in
            self?.applyingStateLock.withLock { $0 = false }
        }
        return solution
    }

    /// 求解并安全下发硬件曝光（同一 VSync 周期原子生效，防积压错位）
    func updateExposureIfNeeded(
        device: AVCaptureDevice,
        rawTargetExposureSecondsTimesISO: Double,
        isPhotoTab: Bool
    ) {
        updateExposureIfNeeded(
            rawTargetExposureSecondsTimesISO: rawTargetExposureSecondsTimesISO,
            minISO: Double(device.activeFormat.minISO),
            maxISO: Double(device.activeFormat.maxISO),
            isPhotoTab: isPhotoTab
        ) { solution, completion in
            var duration = CMTimeMakeWithSeconds(solution.shutterSeconds, preferredTimescale: 1_000_000)
            if CMTimeCompare(duration, device.activeFormat.minExposureDuration) < 0 {
                duration = device.activeFormat.minExposureDuration
            }
            let maxDuration = device.activeVideoMinFrameDuration.isValid && device.activeVideoMinFrameDuration.seconds > 0
                ? CMTimeMinimum(device.activeFormat.maxExposureDuration, device.activeVideoMinFrameDuration)
                : device.activeFormat.maxExposureDuration
            if CMTimeCompare(duration, maxDuration) > 0 {
                duration = maxDuration
            }
            let isoFloat = CameraControlLimits.clamp(
                Float(solution.iso),
                lower: device.activeFormat.minISO,
                upper: device.activeFormat.maxISO
            )

            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                device.setExposureModeCustom(duration: duration, iso: isoFloat) { _ in
                    completion()
                }
            } catch {
                completion()
            }
        }
    }
}
