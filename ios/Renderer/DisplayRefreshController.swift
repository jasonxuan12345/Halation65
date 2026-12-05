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
        link?.preferredFrameRateRange = limited
            ? CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
            : CAFrameRateRange(minimum: Float(min(24, captureFPS)), maximum: Float(captureFPS), preferred: Float(captureFPS))
    }
    deinit { link?.invalidate() }
}
