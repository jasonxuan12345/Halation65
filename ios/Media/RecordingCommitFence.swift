import Foundation

// Covers CPU encoding through command.commit(), never a GPU completion wait.
// block() linearizes against that interval so queued camera callbacks cannot
// commit another preview OR recording command after a background stop.
final class RecordingCommitFence: @unchecked Sendable {
    private let lock = NSLock()
    private var blocked = false
    func beginSubmission() -> Bool {
        lock.lock()
        if blocked { lock.unlock(); return false }; return true
    }
    func endSubmission() { lock.unlock() }
    func block() { lock.lock(); blocked = true; lock.unlock() }
    func resume() { lock.lock(); blocked = false; lock.unlock() }
}
