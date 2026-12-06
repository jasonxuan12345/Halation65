import AVFoundation
import Photos
import Darwin

protocol RecordingPhotoImporter: AnyObject {
    func importMovie(_ url: URL, completion: @escaping (Bool, String) -> Void)
}
final class SystemRecordingPhotoImporter: RecordingPhotoImporter {
    func importMovie(_ url: URL, completion: @escaping (Bool, String) -> Void) {
        let permission = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        guard permission == .authorized || permission == .limited else {
            completion(false, "photoPermissionUnavailable"); return
        }
        PHPhotoLibrary.shared().performChanges({
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = true
            request.addResource(with: .video, fileURL: url, options: options)
        }, completionHandler: { ok, error in completion(ok, error?.localizedDescription ?? (ok ? "imported" : "importFailed")) })
    }
}

final class PendingRecordingRecovery: @unchecked Sendable {
    struct Event: Codable { let file: String; let result: String; var elapsedMS: Double? = nil }
    let registry: PendingRecordingRegistry
    private let importer: RecordingPhotoImporter
    private let diagnosticExportDirectory: URL?
    private let queue = DispatchQueue(label: "com.halation65.photos.import", qos: .utility)
    private let lock = NSLock()
    private var events: [Event] = []
    init(directory: URL? = nil, exportDirectory: URL? = nil, importer: RecordingPhotoImporter = SystemRecordingPhotoImporter()) throws {
        let root: URL
        if let directory { root = directory }
        else {
            root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                appropriateFor: nil, create: true).appendingPathComponent("PendingRecordings", isDirectory: true)
        }
        registry = try PendingRecordingRegistry(directory: root); self.importer = importer
        diagnosticExportDirectory = exportDirectory
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: root.path)
        #endif
    }
    private func note(_ url: URL, _ result: String, elapsedMS: Double? = nil) {
        lock.lock(); defer { lock.unlock() }
        events.append(Event(file: url.lastPathComponent, result: result, elapsedMS: elapsedMS))
        if events.count > 256 { events.removeFirst(events.count - 256) }
    }
    func audit() -> [Event] { lock.lock(); defer { lock.unlock() }; return events }

    // Called after writer has finished, before lifecycle becomes idle. This is
    // just an atomic registry handoff; Photos IPC is started separately later.
    func claimClosed(_ url: URL) -> Bool { registry.handoffClosed(url) }

    func importClosed(_ url: URL, exportDirectory: URL? = nil, completion: @escaping () -> Void) {
        queue.async {
            let exportDirectory = exportDirectory ?? self.diagnosticExportDirectory
            if let exportDirectory, FileManager.default.fileExists(atPath: url.path) {
                // APFS clone has its own inode. Photos shouldMoveFile rejects
                // hard links; never create one to export a pending recording.
                do {
                    try FileManager.default.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
                    let link = exportDirectory.appendingPathComponent(url.lastPathComponent)
                    if !FileManager.default.fileExists(atPath: link.path) {
                        try Self.cloneForExport(url, to: link)
                    }
                } catch { self.note(url, "exportLinkFailed:\(error)") }
            }
            let started = DispatchTime.now().uptimeNanoseconds
            self.importer.importMovie(url) { ok, detail in
                // A failure, denied permission or slow IPC never unlinks media.
                if ok, FileManager.default.fileExists(atPath: url.path) {
                    do { try FileManager.default.removeItem(at: url) }
                    catch { self.note(url, "importedResidualCleanupFailed:\(error)") }
                }
                self.note(url, detail, elapsedMS: Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
                self.registry.releaseClaim(url); completion()
            }
        }
    }
    static func cloneForExport(_ source: URL, to destination: URL) throws {
        let status = source.withUnsafeFileSystemRepresentation { src in
            destination.withUnsafeFileSystemRepresentation { dst in clonefile(src!, dst!, 0) }
        }
        if status != 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }
    private func isPlayableMovie(_ url: URL) async throws -> Bool {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
        let (playable, duration) = try await asset.load(.isPlayable, .duration)
        return playable && duration.isNumeric && duration.seconds > 0.1
    }
    // No unconditional deletion defer. Nonzero unplayable fragments are retained
    // for export/repair; only confirmed zero-byte debris is removed.
    func scan() async -> [Event] {
        let candidates: [URL]
        do { candidates = try registry.candidates() }
        catch { return [Event(file: "PendingRecordings", result: "scanFailed:\(error)")] }
        for url in candidates {
            do {
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1
                if size == 0 {
                    try FileManager.default.removeItem(at: url)
                    note(url, "removedZeroByteDebris"); registry.releaseClaim(url); continue
                }
                guard try await isPlayableMovie(url) else {
                    note(url, "retainedUnplayableNonzero"); registry.releaseClaim(url); continue
                }
                await withCheckedContinuation { c in importClosed(url) { c.resume() } }
            } catch {
                note(url, "retainedInspectionError:\(error)"); registry.releaseClaim(url)
            }
        }
        return audit()
    }
}
