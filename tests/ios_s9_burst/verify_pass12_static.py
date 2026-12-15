"""Pass12 burst merge static contracts (no Swift/Metal compile on host)."""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
checks = 0


def read(path: str) -> str:
    return (ROOT / path).read_text(encoding="utf-8")


def check(cond: bool, msg: str) -> None:
    global checks
    checks += 1
    assert cond, msg


metal = read("ios/Renderer/Shaders/S9BurstMergePass12.metal")
header = read("ios/Renderer/Shaders/S9BurstMergePass12.h")
crop = read("ios/Renderer/Shaders/S9CropAndHomography.h")
swift = read("ios/Renderer/S9BurstMergePass12Pipeline.swift")
entry = read("ios/Renderer/S9StillBurstPipelineEntry.swift")
ring = read("ios/Renderer/PrivateBurstTextureRingBuffer.swift")
uniforms = read("ios/Renderer/Shaders/S9StillBurstUniforms.h")
entry_tests = read("ios/Tests/MetalPipelineTests/S9StillBurstPipelineEntryTests.swift")
pass12_tests = read("ios/Tests/MetalPipelineTests/S9BurstMergePass12Tests.swift")

check("s9BurstLumaSharpnessProbe" in metal, "sharpness probe kernel")
check("refine_src_uv_coarse_fine_block" in header, "coarse-fine block match helper")
check("merge_burst_frames_adaptive" in header, "adaptive fusion helper")
check("burst_frame_fusion_confidence" in header, "confidence weighting")
check("threadgroup_barrier" in metal and "tgDelta1" in metal, "per-block motion threadgroup")
check("pixelValid" in metal and metal.index("threadgroup_barrier") < metal.index("if (!pixelValid)"),
      "partial edge threads reach barrier before return")
check("warp_ref_uv_to_history_uv" in crop and "warp_ref_uv_to_history_uv" in metal,
      "history sampling uses ref-to-history warp")
check("blockCenterPix" in metal, "edge blocks clamp center for matching")
check("flatRef" in header and "confident" in header, "ambiguous blocks prefer zero residual")
check("dispatchThreadgroups" in swift and "block = 16" in swift, "16x16 burst merge dispatch")
check("enqueueLumaSharpnessProbeBatch" in swift and "waitUntilCompleted" not in swift.split("enqueueLumaSharpnessProbeBatch")[1].split("func acquireCroppedLinearTexture")[0],
      "probe batch does not wait per dispatch")
check("beginSnapshotRetentionForStillCapture" in ring and "retainUntilProbeComplete" in ring,
      "ring retains slots during still capture")
check("scheduleSnapshotReleaseWhenCommandBufferCompletes" in ring
      and "retainSnapshotForProbe" not in ring,
      "slot release tied to fusion command buffer not probe")
capture_body = entry.split("func enqueueStillBurstCapture")[1].split("\nfunc ")[0]
check("readScoresAfterGPUCompletion" in capture_body and "waitForScores" not in capture_body,
      "still capture reads probe scores without CPU wait on renderer queue")
check("onCompleted:" in capture_body and "workQueue.async" in capture_body,
      "probe completion resumes burst encode on renderer work queue")
probe_batch_body = swift.split("func enqueueLumaSharpnessProbeBatch")[1].split("\n    func ")[0]
check(
    probe_batch_body.index("addCompletedHandler") < probe_batch_body.index("commandBuffer.commit()"),
    "addCompletedHandler registered before commandBuffer.commit in probe batch",
)
renderer = read("ios/App/M0Harness/M0ProbeRenderer.swift")
capture_fn = renderer.split("func captureS9StillBurst")[1].split("\n    func ")[0]
check("enqueueStillBurstCapture" in capture_fn and "waitUntilCompleted" not in capture_fn,
      "M0 still burst avoids synchronous GPU wait on preview queue")
check("s9StillBurstCaptureInFlight" in renderer,
      "overlapping S9 still burst capture guarded")
check("enqueueLumaSharpnessProbeBatch" in entry, "still entry uses async probe batch")
check("selectReferenceIndex" in entry or "S9BurstReferenceSelection" in read(
    "ios/Renderer/S9BurstReferenceSelection.swift"), "reference selection wired")
check("sizeof(S9BurstPass12Uniforms) == 192" in uniforms, "uniform ABI preserved")
check("pass12Pipeline" in entry, "still entry can probe sharpness")
check("currentISO:" in entry and "enqueueStillBurstCapture" in entry, "ISO forwarded at shutter")
check("testPartialFrameEdgesCompleteWithoutHang" in pass12_tests, "partial frame GPU test present")
check("testSpatialShiftHomographyWarpDirection" in pass12_tests, "translation/shift merge test present")
check("testSharpnessProbeBatchUsesStillQueueOnly" in entry_tests, "probe queue isolation test present")
check((ROOT / "ios/Renderer/S9BurstReferenceSelection.swift").is_file(),
      "reference selection source file present")

print(f"S9 Pass12 static PASS {checks} checks")