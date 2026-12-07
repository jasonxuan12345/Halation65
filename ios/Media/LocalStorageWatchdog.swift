import Foundation

final class LocalStorageWatchdog: @unchecked Sendable {
    static let minimumBytes: Int64 = 2_000_000_000
    enum Status: Equatable { case sufficient(Int64), insufficient(Int64), unavailable }
    static func classify(_ bytes: Int64?) -> Status {
        guard let bytes, bytes >= 0 else { return .unavailable }
        return bytes < minimumBytes ? .insufficient(bytes) : .sufficient(bytes)
    }
    static func actualAvailableBytes(at url: URL) -> Int64? {
        // Deliberately excludes purgeable capacity (ImportantUsageKey).
        guard let bytes = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity else { return nil }
        return Int64(bytes)
    }
    private let queue = DispatchQueue(label: "com.halation65.storage.health", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var simulatedBytes: Int64? // health queue only, diagnostic injection
    init(url: URL, read: @escaping (URL) -> Int64? = LocalStorageWatchdog.actualAvailableBytes,
         onFailure: @escaping (String) -> Void) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .seconds(1))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            switch Self.classify(self.simulatedBytes ?? read(url)) {
            case .sufficient: break
            case .insufficient: onFailure("insufficientStorage")
            case .unavailable: onFailure("storageCapacityUnavailable")
            }
        }
        self.timer = timer; timer.resume()
    }
    func simulateInsufficientStorage() { queue.async { self.simulatedBytes = 1_999_999_999 } }
    func cancel() { timer?.setEventHandler {}; timer?.cancel() }
    deinit { cancel() }
}
