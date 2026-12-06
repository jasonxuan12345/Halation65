import UIKit

@MainActor
final class IdleTimerCoordinator {
    // Legacy validation harnesses also route every write through this owner.
    static var validationIdleDisabled: Bool {
        get { UIApplication.shared.isIdleTimerDisabled }
        set { UIApplication.shared.isIdleTimerDisabled = UIApplication.shared.applicationState != .background && newValue }
    }
    func update(activePreview: Bool, recording: Bool, background: Bool, deepSleep: Bool) {
        UIApplication.shared.isIdleTimerDisabled = !background && !deepSleep && (activePreview || recording)
    }
}
