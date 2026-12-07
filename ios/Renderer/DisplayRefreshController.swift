import UIKit
import QuartzCore

// Main-thread owner of ProMotion hints. Capture still drives encoding; this
// display link never acquires a drawable or submits a duplicate camera frame.
final class DisplayRefreshController: NSObject {
    private var link: CADisplayLink?
    private final class Target: NSObject {
        @objc func tick(_ link: CADisplayLink) {}
    }
    private let target = Target()

    override init() {
        super.init()
        link = CADisplayLink(target: target, selector: #selector(Target.tick(_:)))
        link?.add(to: .main, forMode: .common)
    }
    func update(limited: Bool, captureFPS: Int) {
        // GPU admission and afterMinimumDuration own M4 cadence. No display
        // refresh range can request a cross-frequency rate from the panel.
        link?.isPaused = true
    }
    deinit { link?.invalidate() }
}
