$ErrorActionPreference = "Stop"
$Root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$checks = 0

function Read-Text([string]$rel) {
    Get-Content -Raw -Encoding UTF8 (Join-Path $Root $rel)
}

function Assert([bool]$cond, [string]$msg) {
    $script:checks++
    if (-not $cond) { throw $msg }
}

function Between([string]$text, [string]$start, [string]$end) {
    $body = ($text -split [regex]::Escape($start), 2)[1]
    if ($body -match [regex]::Escape($end)) {
        $body = ($body -split [regex]::Escape($end), 2)[0]
    }
    return $body
}

$types = Read-Text "ios/UI/Domain/CameraUITypes.swift"
$model = Read-Text "ios/UI/Domain/CameraUIModel.swift"
$transport = Read-Text "ios/App/M5Live/LiveCameraTransport.swift"
$renderer = Read-Text "ios/App/M0Harness/M0ProbeRenderer.swift"
$live = Read-Text "ios/Media/LivePhotoRecorder.swift"
$encoder = Read-Text "ios/Media/StillPhotoEncoder.swift"
$tests = Read-Text "ios/Tests/CameraUIModelTests/CameraUIModelTests.swift"

Assert ($types -match "case photoShutterReleased\(UInt64") "shutter release event"
Assert ($types -match "case photoExportFailed\(UInt64, String\)") "generation-scoped export failure"
Assert ($model -match "photoCaptureGeneration" -and $model -match "photoShutterReleased") "UI unlocks on shutter release"
$capturedChunk = ($model -split "photoCaptured", 2)[1] -split "case", 2 | Select-Object -First 1
Assert ($model -match "photoExportFailed" -and $capturedChunk -notmatch "isCapturingPhoto = false") "photoCaptured does not clear capturing flag"

$capture = Between $transport "private func enqueueStillFinish" "private func s9Aspect"
Assert ($capture -match "photoShutterReleased\(generation") "transport emits shutter release"
Assert ($transport -notmatch "StillExportSlotGate") "obsolete still export slot gate removed"
Assert ($transport -notmatch "stillExportSemaphore") "obsolete still export semaphore removed"
Assert ($transport -match "capturePhoto\(let generation\)") "transport uses UI photo generation"
Assert ($transport -match "stillExportTask" -and $capture -match "await previous\?\.value") "still export serializes via prior task chain"
Assert ($transport -match "burstExportGeneration" -and $transport -notmatch "latestPhotoGeneration &\+=") "burst export generation does not advance UI photo generation"
Assert ($transport -match "grabSeconds:") "per-shot grab timing captured locally"
Assert ($transport -notmatch "lastStillCaptureSegments") "still segment log not shared across shots"
Assert ($transport -match "nonisolated private static func exportLutStillGrab") "LUT still export callable from sendable work"
$hq = ($transport -split "captureHighQualityPhoto", 2)[1] -split "reportStillCaptureFailure", 2 | Select-Object -First 1
Assert ($hq.IndexOf("ring.acquire()") -lt $hq.IndexOf("scheduleStillExport")) "LUT lease acquired before still export scheduled"
Assert ($transport -match "defer \{ lutRing\.release\(lease\) \}") "LUT lease released in export defer"
Assert ($capture -match "makeLivePairTask" -and $capture -match "enqueueStillFinish") "live pair starts before export pipeline"
Assert ($transport -match "reportStillCaptureFailure") "stale failures routed to photoExportFailed"

Assert ($renderer -match "burstRingKey = nil") "burst ring key reset with buffer"
Assert ($renderer -match "struct StillPhotoPendingExport" -and $renderer -match "struct S9StillPhotoPendingExport") "GPU grab decoupled from file export"
$burstBlock = Between $renderer "func captureS9StillBurst" "func captureStillPhoto"
Assert ($burstBlock -notmatch "S9StillPhotoExporter.exportToFile") "S9 burst export moved out of renderer hot path"

Assert ($live -match "pendingCaptures" -and $live -match "teardownWhenIdle") "live photo pairing queue"
Assert ($encoder -match "UUID\(\)\.uuidString\.prefix\(8\)") "unique still filenames"
Assert ($live -match "finishPendingIfNeeded\(id:") "live photo timeout scoped by capture id"

Assert ($tests -match "testPhotoShutterSendsCapturePhotoAndRestores" -and $tests -match "photoShutterReleased\(1,") "UI regression covers shutter release"
Assert ($tests -match "func testStalePhotoExportFailureDoesNotClearActiveShutter\(") "concurrency generation regression test"

$probe = Read-Text "ios/Camera/CapabilityProbe.swift"
$session = Read-Text "ios/Camera/CameraSessionManager.swift"
Assert ($probe -match "runForLive" -and $probe -match "runDiagnostic" -and $probe -match "probeProResEncoders") "live vs diagnostic capability probe split"
Assert ($session -match "useCache \? CapabilityProbe\.runForLive\(\) : CapabilityProbe\.runDiagnostic\(\)") "cached live probe skips ProRes on miss"
Assert ($model -notmatch "lastPhotoThumbnailGeneration") "thumbnail uses FIFO last URL not generation filter"
Assert ($model -match "pendingPhotoExportNotice") "stale export errors surfaced on next shutter"
Assert ($model -match "deferredExportNotice") "pending export notice binding does not shadow property"
$complete = Between $transport "private func completeStillExportJob" "private func enqueueStillFinish"
Assert ($complete -match "previous == stillExportLimit" -and $complete -match "stillExportLimit - 1") "export backlog clears only when limit drops by one"
Assert ($transport -match "H65 still capture gen=") "still segment timings logged"
Assert ($transport -match "H65 startup probe=") "startup probe and first frame timings logged"

Write-Output "still capture contracts PASS $checks checks"