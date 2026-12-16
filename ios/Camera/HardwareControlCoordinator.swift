import AVFoundation
import AVKit
import UIKit

// The shutter interaction lives on the view. The slider belongs to sessionQueue.
@MainActor
final class HardwareControlCoordinator {
    private var interaction: AnyObject?
    private var gate = ShutterButtonGate()
    var onShutter: ((Double) -> Void)?
    var onWake: (() -> Void)?
    var directStop = false
    var dimmed = false
    func attach(to view: UIView) {
        #if H65_LIVE_UI
        if #available(iOS 17.2, *), let old = interaction as? AVCaptureEventInteraction, old.view !== view {
            old.view?.removeInteraction(old); interaction = nil
        }
        #endif
        if #available(iOS 17.2, *), interaction == nil {
            let bridge = AVCaptureEventInteraction { [weak self] event in
                guard event.phase == .ended else { return }
                let now = ProcessInfo.processInfo.systemUptime
                Task { @MainActor in _ = self?.ended(at: now) }
            }
            view.addInteraction(bridge); interaction = bridge
        }
    }
    func setEnabled(_ enabled: Bool) {
        if #available(iOS 17.2, *) { (interaction as? AVCaptureEventInteraction)?.isEnabled = enabled }
    }
    var isEnabled: Bool {
        if #available(iOS 17.2, *) { return (interaction as? AVCaptureEventInteraction)?.isEnabled ?? false }
        return false
    }
    @discardableResult func ended(at now: Double) -> ShutterButtonGate.Decision {
        let decision = gate.ended(at: now, dimmed: dimmed, directStop: directStop)
        switch decision {
        case .wake: UIImpactFeedbackGenerator(style: .light).impactOccurred(); onWake?()
        case .trigger: onShutter?(now)
        case .ignored: break
        }
        return decision
    }
}

@available(iOS 18.0, *)
final class CameraControlSliderBridge: NSObject, AVCaptureSessionControlsDelegate, @unchecked Sendable {
    private var slider: AVCaptureSlider?
    var onOverlay: ((Bool) -> Void)?
    var onEV: ((Float) -> Void)?
    // Called only on CameraSessionManager.queue, after capture configuration.
    func install(session: AVCaptureSession, queue: DispatchQueue) -> Bool {
        guard session.supportsControls else { return false }
        if slider != nil { return true }
        let value = AVCaptureSlider("曝光补偿", symbolName: "plusminus", in: -2...2, step: 1.0 / 3.0)
        value.value = 0
        value.setActionQueue(queue) { [weak self] in self?.onEV?($0) }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard session.canAddControl(value) else { return false }
        session.setControlsDelegate(self, queue: queue)
        session.addControl(value); slider = value
        return true
    }
    func setValue(_ ev: Float) {
        guard ev.isFinite else { return }
        slider?.value = min(2, max(-2, ev))
    }
    func setEnabled(_ enabled: Bool) { slider?.isEnabled = enabled }
    var isEnabled: Bool? { slider?.isEnabled }
    func sessionControlsDidBecomeActive(_ session: AVCaptureSession) { onOverlay?(true) }
    func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) { onOverlay?(true) }
    func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) { onOverlay?(false) }
    func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) { onOverlay?(false) }
}
