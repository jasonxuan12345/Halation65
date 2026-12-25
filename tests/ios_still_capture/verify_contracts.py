"""Static contracts for async still capture / shutter release decoupling."""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
checks = 0


def read(path: str) -> str:
    return (ROOT / path).read_text(encoding="utf-8")


def check(cond: bool, msg: str) -> None:
    global checks
    checks += 1
    assert cond, msg


def between(text: str, start: str, end: str) -> str:
    body = text.split(start, 1)[1]
    if end in body:
        body = body.split(end, 1)[0]
    return body


types = read("ios/UI/Domain/CameraUITypes.swift")
model = read("ios/UI/Domain/CameraUIModel.swift")
transport = read("ios/App/M5Live/LiveCameraTransport.swift")
renderer = read("ios/App/M0Harness/M0ProbeRenderer.swift")
live = read("ios/Media/LivePhotoRecorder.swift")
encoder = read("ios/Media/StillPhotoEncoder.swift")
tests = read("ios/Tests/CameraUIModelTests/CameraUIModelTests.swift")

check("case photoShutterReleased(UInt64" in types, "shutter release event")
check("case photoExportFailed(UInt64, String)" in types, "generation-scoped export failure")
check("photoCaptureGeneration" in model and "photoShutterReleased" in model, "UI unlocks on shutter release")
check("photoExportFailed" in model and "isCapturingPhoto = false" not in model.split("photoCaptured")[1].split("case")[0],
      "photoCaptured does not clear capturing flag")

capture = between(transport, "private func enqueueStillFinish", "private func s9Aspect")
check("photoShutterReleased(generation" in capture, "transport emits shutter release")
check("StillExportSlotGate" not in transport,
      "obsolete still export slot gate removed")
check("stillExportSemaphore" not in transport,
      "obsolete still export semaphore removed")
check("capturePhoto(let generation)" in transport, "transport uses UI photo generation")
check("stillExportTask" in transport and "await previous?.value" in capture,
      "still export serializes via prior task chain")
check("burstExportGeneration" in transport and "latestPhotoGeneration &+=" not in transport,
      "burst export generation does not advance UI photo generation")
check("grabSeconds:" in transport, "per-shot grab timing captured locally")
check("lastStillCaptureSegments" not in transport, "still segment log not shared across shots")
check("nonisolated private static func exportLutStillGrab" in transport, "LUT still export callable from sendable work")
hq = transport.split("captureHighQualityPhoto", 1)[1].split("reportStillCaptureFailure", 1)[0]
check(hq.index("ring.acquire()") < hq.index("scheduleStillExport"), "LUT lease acquired before still export scheduled")
check("defer { lutRing.release(lease) }" in transport, "LUT lease released in export defer")
check("deferredExportNotice" in model, "pending export notice binding does not shadow property")
check("finishPendingIfNeeded(id:" in live, "live photo timeout scoped by capture id")
check("makeLivePairTask" in capture and "enqueueStillFinish" in capture, "live pair starts before export pipeline")
check("reportStillCaptureFailure" in transport, "stale failures routed to photoExportFailed")

check("burstRingKey = nil" in renderer, "burst ring key reset with buffer")
check("struct StillPhotoPendingExport" in renderer and "struct S9StillPhotoPendingExport" in renderer,
      "GPU grab decoupled from file export")
check("S9StillPhotoExporter.exportToFile" not in between(renderer, "func captureS9StillBurst", "func captureStillPhoto"),
      "S9 burst export moved out of renderer hot path")

check("pendingCaptures" in live and "teardownWhenIdle" in live, "live photo pairing queue")
check("UUID().uuidString.prefix(8)" in encoder, "unique still filenames")

check("testPhotoShutterSendsCapturePhotoAndRestores" in tests and "photoShutterReleased(1," in tests,
      "UI regression covers shutter release")
check("func testStalePhotoExportFailureDoesNotClearActiveShutter(" in tests,
      "concurrency generation regression test")

probe = read("ios/Camera/CapabilityProbe.swift")
session = read("ios/Camera/CameraSessionManager.swift")
check("runForLive" in probe and "runDiagnostic" in probe and "probeProResEncoders" in probe,
      "live vs diagnostic capability probe split")
check("useCache ? CapabilityProbe.runForLive() : CapabilityProbe.runDiagnostic()" in session,
      "cached live probe skips ProRes on miss")
check("lastPhotoThumbnailGeneration" not in model, "thumbnail uses FIFO last URL not generation filter")
check("pendingPhotoExportNotice" in model, "stale export errors surfaced on next shutter")
complete = between(transport, "private func completeStillExportJob", "private func enqueueStillFinish")
check("previous == stillExportLimit" in complete and "stillExportLimit - 1" in complete,
      "export backlog clears only when limit drops by one")
check("H65 still capture gen=" in transport, "still segment timings logged")
check("H65 startup probe=" in transport, "startup probe and first frame timings logged")

print(f"still capture contracts PASS {checks} checks")