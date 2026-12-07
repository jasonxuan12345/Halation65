import Foundation

// Epoch prevents late VT/import/stop completions from mutating the next take.
// The coordinator calls these value transitions under its short control lock.
struct RecordingLifecycle {
    enum State: String, Codable { case idle, waitingFirstIDR, recording, waitingNextIDR, finalizing }
    private(set) var state: State = .idle
    private(set) var epoch: UUID?
    private(set) var stopReason: String?
    mutating func start() -> UUID? {
        guard state == .idle else { return nil }
        let id = UUID(); epoch = id; stopReason = nil; state = .waitingFirstIDR; return id
    }
    mutating func firstIDR(_ id: UUID) {
        if epoch == id, state == .waitingFirstIDR || state == .waitingNextIDR { state = .recording }
    }
    mutating func encodedGap(_ id: UUID) {
        if epoch == id, state == .recording { state = .waitingNextIDR }
    }
    mutating func stop(_ reason: String) -> UUID? {
        guard state == .waitingFirstIDR || state == .recording || state == .waitingNextIDR else { return nil }
        state = .finalizing; stopReason = reason; return epoch
    }
    mutating func finish(_ id: UUID) -> Bool {
        guard epoch == id, state == .finalizing else { return false }
        state = .idle; epoch = nil; return true
    }
}

// One owner covers an active writer, recovery inspection, or Photos import.
// Claims are atomic with directory enumeration so a fast new start cannot be
// mistaken for an orphan between a scan and an asynchronous asset inspection.
final class PendingRecordingRegistry: @unchecked Sendable {
    let directory: URL
    private let lock = NSLock()
    private var active: Set<URL> = []
    private var claimed: Set<URL> = []
    init(directory: URL) throws {
        self.directory = directory.standardizedFileURL
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        var url = self.directory
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }
    func reserve() -> URL {
        lock.lock(); defer { lock.unlock() }
        let url = directory.appendingPathComponent("recording_\(UUID().uuidString).mov")
        active.insert(url); return url
    }
    func handoffClosed(_ url: URL) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard active.remove(url) != nil else { return false }
        claimed.insert(url); return true
    }
    func releaseClaim(_ url: URL) { lock.lock(); claimed.remove(url); lock.unlock() }
    func candidates() throws -> [URL] {
        lock.lock(); defer { lock.unlock() }
        let urls = try FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
        var result: [URL] = []
        for url in urls where url.pathExtension.lowercased() == "mov" {
            let canonical = url.standardizedFileURL
            guard canonical.deletingLastPathComponent() == directory,
                  !active.contains(canonical), !claimed.contains(canonical),
                  let values = try? canonical.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            claimed.insert(canonical); result.append(canonical)
        }
        return result
    }
    func pendingFiles() -> [URL] {
        lock.lock(); defer { lock.unlock() }
        return ((try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []).filter {
                $0.pathExtension.lowercased() == "mov" && !active.contains($0.standardizedFileURL)
            }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    func counts() -> (active: Int, claimed: Int) {
        lock.lock(); defer { lock.unlock() }; return (active.count, claimed.count)
    }
}
