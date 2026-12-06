import Foundation
import AVFoundation
import Darwin
setbuf(stdout, nil)

func require(_ ok: Bool, _ message: String) {
    guard ok else { fatalError("FAIL Step4 \(message)") }
}
func wait(_ condition: () -> Bool, seconds: Double = 10) {
    let end = Date().addingTimeInterval(seconds)
    while !condition() && Date() < end { Thread.sleep(forTimeInterval: 0.002) }
    require(condition(), "bounded wait")
}
func waitSemaphore(_ value: DispatchSemaphore, _ seconds: Int) -> Bool { value.wait(timeout: .now() + .seconds(seconds)) == .success }
func waitGroup(_ value: DispatchGroup, _ seconds: Int) -> Bool { value.wait(timeout: .now() + .seconds(seconds)) == .success }
func finishEmpty(_ movie: M3MovieProbeBridge) {
    let done = DispatchSemaphore(value: 0)
    movie.finish { result in require(result["result"] as? String == "NO_IDR", "fast no-IDR finish"); done.signal() }
    require(waitSemaphore(done, 2), "no-IDR nonblocking")
}
func frames(_ url: URL) async throws -> [CMSampleBuffer] {
    let asset = AVURLAsset(url: url)
    let tracks = try await asset.loadTracks(withMediaType: .video)
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: tracks[0], outputSettings: nil)
    reader.add(output); require(reader.startReading(), "read fixture")
    var samples: [CMSampleBuffer] = []
    while let sample = output.copyNextSampleBuffer() {
        // Passthrough AVAssetReader may batch several compressed frames in one
        // CMSampleBuffer. VT production callbacks carry exactly one frame.
        let count = CMSampleBufferGetNumSamples(sample)
        if count == 1 { samples.append(sample) }
        else {
            for index in 0..<count {
                var single: CMSampleBuffer?
                require(CMSampleBufferCopySampleBufferForRange(allocator: kCFAllocatorDefault, sampleBuffer: sample,
                    sampleRange: CFRange(location: index, length: 1), sampleBufferOut: &single) == noErr, "split reader batch")
                samples.append(single!)
            }
        }
    }
    require(reader.status == .completed && !samples.isEmpty, "complete passthrough read")
    return samples
}
func write(_ samples: [CMSampleBuffer], to url: URL, count: Int, finish: Bool) throws {
    let movie = try M3MovieProbeBridge(url: url, transform: .identity, audioSettings: nil, fragmented: true)
    for index in 0..<count {
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: CMTime(value: Int64(index), timescale: 30), decodeTimeStamp: CMTime(value: Int64(index), timescale: 30))
        var retimed: CMSampleBuffer?
        require(CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault,
            sampleBuffer: samples[index % samples.count], sampleTimingEntryCount: 1,
            sampleTimingArray: &timing, sampleBufferOut: &retimed) == noErr, "retime fixture")
        wait({ movie.readyForVideo() })
        try movie.append(retimed!, isIDR: index % 30 == 0)
    }
    if !finish {
        try Data("ready".utf8).write(to: url.appendingPathExtension("ready"))
        // Parent sends real SIGKILL here; neither seal nor deinit may run.
        while true { Thread.sleep(forTimeInterval: 1); withExtendedLifetime(movie) {} }
    }
    movie.seal()
    let done = DispatchSemaphore(value: 0)
    movie.finish { result in require(result["result"] as? String == "COMPLETED", "MOV finished"); done.signal() }
    require(done.wait(timeout: .now() + 10) == .success, "finish on caller queue, not writer")
    movie.releaseClosedFile()
}

if CommandLine.arguments.count > 1 && CommandLine.arguments[1] == "--crash-child" {
    let samples = try await frames(URL(fileURLWithPath: CommandLine.arguments[2]))
    try write(samples, to: URL(fileURLWithPath: CommandLine.arguments[3]), count: 900, finish: false)
    exit(2)
}

let root = FileManager.default.temporaryDirectory.appendingPathComponent("m3-step4-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
let fixture = URL(fileURLWithPath: CommandLine.arguments[1])
var lifecycle = RecordingLifecycle()
for _ in 0..<10_000 {
    let id = lifecycle.start()!
    require(lifecycle.start() == nil, "reject overlapping start")
    lifecycle.firstIDR(UUID()); require(lifecycle.state == .waitingFirstIDR, "stale first IDR ignored")
    lifecycle.firstIDR(id); require(lifecycle.state == .recording, "first actual IDR")
    lifecycle.encodedGap(id); require(lifecycle.state == .waitingNextIDR, "overflow waits for complete next GoP")
    lifecycle.firstIDR(id); require(lifecycle.state == .recording, "accepted next IDR resumes")
    require(lifecycle.stop("user") == id && lifecycle.stop("duplicate") == nil, "stop idempotent")
    lifecycle.firstIDR(id); require(lifecycle.state == .finalizing, "late IDR cannot resurrect")
    require(!lifecycle.finish(UUID()) && lifecycle.finish(id), "epoch ownership")
}
let fence = RecordingCommitFence(), producers = DispatchGroup(), began = DispatchSemaphore(value: 0)
final class Counter: @unchecked Sendable { var value = 0 } // protected by submission fence
let count = Counter()
for _ in 0..<1000 {
    producers.enter()
    DispatchQueue.global().async {
        if fence.beginSubmission() { count.value += 1; began.signal(); fence.endSubmission() }
        producers.leave()
    }
}
require(waitSemaphore(began, 2), "producer entered")
fence.block(); let atStop = count.value
require(waitGroup(producers, 10) && count.value == atStop, "zero CPU submissions after stop returns")
require(!fence.beginSubmission(), "queued callback blocked")
fence.resume(); require(fence.beginSubmission(), "next recording resumes"); fence.endSubmission()
require(LocalStorageWatchdog.classify(1_999_999_999) == .insufficient(1_999_999_999), "actual storage threshold below2GB")
require(LocalStorageWatchdog.classify(2_000_000_000) == .sufficient(2_000_000_000), "boundary2GB")
require(LocalStorageWatchdog.classify(nil) == .unavailable, "missing capacity cannot pass")
let actual = LocalStorageWatchdog.actualAvailableBytes(at: root)
require(actual != nil && actual! > 0, "actual capacity key readable")
print("PASS 10000 epoch/idempotence cycles, 1000 commit-fence races, exact2GB boundary and actual capacity read")

let samples = try await frames(fixture)
for round in 0..<30 {
    let url = root.appendingPathComponent("rapid_\(round).mov")
    try write(samples, to: url, count: 9, finish: true)
    let recovered = try await frames(url)
    require(recovered.count == 9, "all nine tail frames preserved; actual=\(recovered.count), fixture=\(samples.count), path=\(url.path)")
}
let emptyURL = root.appendingPathComponent("noIDR.mov")
let empty = try M3MovieProbeBridge(url: emptyURL, transform: .identity, audioSettings: nil, fragmented: true)
require(!FileManager.default.fileExists(atPath: emptyURL.path) && !empty.hasStarted(), "writer lazy until IDR")
empty.seal()
finishEmpty(empty)
print("PASS actual fragmented AVAssetWriter 30x0.3s, 270/270 passthrough tail frames, no-IDR lazy file")

// Abrupt process death, not a clean finish or a hand-truncated mock file.
let crashDirectory = root.appendingPathComponent("PendingRecordings")
let registry = try PendingRecordingRegistry(directory: crashDirectory)
let crashed = crashDirectory.appendingPathComponent("crashed.mov")
let child = Process(); child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
child.arguments = ["--crash-child",fixture.path,crashed.path]
let log = root.appendingPathComponent("child.log")
_ = FileManager.default.createFile(atPath: log.path, contents: nil)
let logHandle = try FileHandle(forWritingTo: log)
child.standardOutput = logHandle; child.standardError = logHandle
try child.run()
wait({ FileManager.default.fileExists(atPath: crashed.appendingPathExtension("ready").path) || !child.isRunning }, seconds: 20)
require(child.isRunning, "child writer reached fragmented checkpoint")
require(kill(child.processIdentifier, SIGKILL) == 0, "kill unfinished writer")
child.waitUntilExit()
require(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL, "real SIGKILL confirmed")
let data = try Data(contentsOf: crashed)
require(data.range(of: Data("moof".utf8)) != nil, "actual moof fragment committed")
let asset = AVURLAsset(url: crashed)
let (playable, duration) = try await asset.load(.isPlayable,.duration)
require(playable && duration.seconds >= 10, "unfinished fragment playable after death")
print("PASS real SIGKILL child, recovered unfinished MOV seconds=\(duration.seconds)")

final class FakeImporter: RecordingPhotoImporter {
    private let lock = NSLock()
    private var calls = 0
    var succeed = false
    func importMovie(_ url: URL, completion: @escaping (Bool,String) -> Void) {
        lock.lock(); calls += 1; lock.unlock()
        completion(succeed, succeed ? "importedFake" : "permissionDeniedFake")
    }
    var count: Int { lock.lock(); defer { lock.unlock() }; return calls }
}
let fake = FakeImporter()
let recovery = try PendingRecordingRecovery(directory: crashDirectory, importer: fake)
let active = recovery.registry.reserve()
try Data().write(to: active)
let debris = crashDirectory.appendingPathComponent("zero.mov"); try Data().write(to: debris)
let bad = crashDirectory.appendingPathComponent("nonzero_bad.mov"); try Data([1,2,3]).write(to: bad)
_ = await recovery.scan()
require(FileManager.default.fileExists(atPath: active.path), "active file never scanned/deleted")
require(!FileManager.default.fileExists(atPath: debris.path), "zero-byte orphan cleaned")
require(FileManager.default.fileExists(atPath: bad.path), "nonzero unplayable retained")
require(FileManager.default.fileExists(atPath: crashed.path) && fake.count == 1, "denied import preserves playable original")
let leases = try recovery.registry.candidates()
_ = await recovery.scan()
require(fake.count == 1, "already claimed import/inspection skipped")
for url in leases { recovery.registry.releaseClaim(url) }
let export = root.appendingPathComponent("export.mov")
try PendingRecordingRecovery.cloneForExport(crashed, to: export)
let attrs = try FileManager.default.attributesOfItem(atPath: crashed.path)
require((attrs[.referenceCount] as? NSNumber)?.intValue == 1, "export does not add hard link rejected by Photos")
require(try Data(contentsOf: export) == Data(contentsOf: crashed), "APFS clone contents")
fake.succeed = true
_ = await recovery.scan()
require(!FileManager.default.fileExists(atPath: crashed.path) && FileManager.default.fileExists(atPath: export.path), "success-only cleanup, export survives")
require(recovery.registry.counts().claimed == 0, "all recovery claims released")
print("PASS active/claimed exclusion, zero-only cleanup, denied import retention, APFS clone with nlink1 and success-only unlink")
try FileManager.default.removeItem(at: root)
