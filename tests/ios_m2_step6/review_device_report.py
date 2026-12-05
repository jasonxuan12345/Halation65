"""Independently reconcile Step6 JSON evidence; no video processing or raw-array dumps."""
import hashlib
import json
from pathlib import Path
import statistics

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "tests/m2/step6"


def main():
    report = json.loads((SOURCE / "m2_step6_report.json").read_text(encoding="utf-8"))
    progress = json.loads((SOURCE / "m2_step6_progress.json").read_text(encoding="utf-8"))
    step2 = json.loads((SOURCE / "m2_step2_report.json").read_text(encoding="utf-8"))
    batch3 = json.loads((SOURCE / "m0_batch3_report.json").read_text(encoding="utf-8"))
    code = "32c39c2823135a96ce25f917f0122c2295e4d577"
    assert all(d["gitCommit"] == code for d in (report, progress, step2, batch3))
    assert report["state"] == progress["state"] == "COMPLETED"
    assert report["phase"] == progress["phase"] and not report.get("error") and not report.get("restorationError")
    assert report["pass0"]["correctnessPassed"] and len(report["pass0"]["cases"]) == 18
    for case in report["pass0"]["cases"]:
        assert case["passed"] and case["gpuBins"] == case["cpuBins"]
        assert sum(case["gpuBins"]) == 8_294_400 and case["p99Error"] < .005
    assert report["pass1"]["passed"] and len(report["pass1"]["cases"]) == 3
    assert all(c["passed"] and c["finite"] and c["masterRangeAndPackingPassed"] and
               c["noPreviewUntouched"] and c["masterPlanesUnchanged"] for c in report["pass1"]["cases"])
    assert report["pass2"]["passed"] and len(report["pass2"]["cases"]) == 432
    assert all(c["passed"] and c["maxError"] < .007 and c["blackBarViolations"] == c["nonFinite"] == 0
               for c in report["pass2"]["cases"])
    assert report["pass2"]["dither"]["passed"] and report["pass2"]["edrHighlightPreserved"]

    windows, summaries = [], []
    assert len(report["routes"]) == 3
    for index, route in enumerate(report["routes"]):
        selection, camera = route["selection"], route["cameraAudit"]
        assert not route.get("error") and selection["fps"] == 60
        assert selection["tier"] == route["tier"] and selection["forceTierBMock"] == (index == 2)
        assert camera["activeColorSpace"] == f"AVCaptureColorSpace(rawValue: {[3,2,0][index]})"
        assert camera["pixelFormat"] == ("420v" if index == 2 else "x420")
        assert abs(float(camera["frameDurationSeconds"]) - 1/60) < 1e-9
        assert [w["label"] for w in route["windows"]] == ["Step6_IDLE","Step6_REC_Performance","Step6_REC_Audit"]
        stress = route["stress"]
        assert stress["completed"] and stress["requestedHz"] == 120 and stress["elapsedSeconds"] >= 10
        assert stress["ticks"] == stress["published"] + stress["slotContentionAttempts"] + stress["bakeErrors"]
        assert stress["bakeErrors"] == 0
        attempts = stress["ticks"] / stress["elapsedSeconds"]
        publications = stress["published"] / stress["elapsedSeconds"]
        assert min(attempts,publications) >= 119
        current = [r["window"] for r in route["windows"]] + [stress["window"]]
        assert current[2]["checksumFrames"] == current[2]["completed"]
        assert current[3]["checksumFrames"] == current[3]["completed"]
        windows.extend(current)
        summaries.append(dict(tier=route["tier"], selection=selection, activeColorSpace=camera["activeColorSpace"],
            pixelFormat=camera["pixelFormat"], attemptedHz=attempts, publishedHz=publications,
            ticks=stress["ticks"], published=stress["published"], contentionSkips=stress["slotContentionAttempts"],
            bakeMS=stress["bakeMS"], performanceWindow=route["windows"][1],
            memoryBeforeMiB=route["memoryBytesBefore"]/1048576, memoryAfterMiB=route["memoryBytesAfter"]/1048576))
    windows.extend(report["enduranceWindows"])
    assert len(set(w["windowId"] for w in windows)) == len(windows)
    measured = dict(completedFrames=0, auditedFrames=0, captureDrops=0, inFlightDrops=0,
                    opticalViolations=0, encodeViolations=0, errors=0)
    sampled = 0
    for window in windows:
        assert window["submitted"] == window["completed"]
        assert window["gpuTimings"]["totalGpuMS"]["samples"] == window["completed"]
        assert window["lastHistogram"]["totalPixels"] == 8_294_400
        assert window["checksumFrames"] == window["pyramidAudit"]["auditedFrames"]
        assert window["mockEncodeAudit"]["samplesChecked"] == 256 * window["mockEncodeAudit"]["auditedFrames"]
        if window["checksumFrames"]:
            assert window["mockEncodeAudit"]["auditedFrames"] == window["completed"]
        measured["completedFrames"] += window["completed"]
        measured["auditedFrames"] += window["checksumFrames"]
        measured["captureDrops"] += window["captureDrops"]
        measured["inFlightDrops"] += window["inFlightDrops"]
        measured["opticalViolations"] += sum(window["pyramidAudit"][k] for k in ("nanCount","infCount","negCount"))
        measured["encodeViolations"] += sum(window["mockEncodeAudit"][k] for k in ("rangeViolations","lsbAlignmentViolations"))
        measured["errors"] += sum(window[k] for k in ("gpuErrors","mappingErrors","formatErrors","tearingErrors","noDrawableDrops"))
        measured["errors"] += window["endSnapshot"]["histogramErrors"] - window["baselineSnapshot"]["histogramErrors"]
        sampled += window["mockEncodeAudit"]["samplesChecked"]
    facts = report["facts"]
    assert all(facts[k] == value for k,value in measured.items())
    assert measured["completedFrames"] >= 10_000 and measured["auditedFrames"] > 0
    assert measured["errors"] == measured["opticalViolations"] == measured["encodeViolations"] == 0
    assert facts["complete"] and facts["routesCompleted"] == facts["stressRoutes"] == 3
    assert facts["switches"] == facts["successfulWakes"] == 50 and facts["liveMappingsAfterDrain"] == 0
    wakes = report["wakes"]
    assert len(wakes) == 50 and wakes == step2["wakeEvidence"]
    assert step2["successfulDeepWakes"] == 50 and step2["failedDeepWakes"] == 0 and step2["fiftyDeepCyclesPassed"]
    assert all(not w.get("error") and w["validPresentedFrames"] >= 2 and w["gpuErrorDelta"] == 0 and
        w["captureAudit"]["automaticControlsRestored"] == "true" and
        w["captureAudit"]["configurationUnchangedAcrossWake"] == "true" for w in wakes)
    assert facts["worstCommandP95MS"] == max(w["gpuTimings"]["totalGpuMS"]["p95"] for w in windows)
    assert report["automatedChecksPassed"] and not report["exitGatePassed"]
    assert [(g["id"],g["status"]) for g in report["gates"]] == [(1,"notMeasured"),(2,"failed"),(3,"notMeasured"),(4,"notMeasured"),(5,"notMeasured")]
    manifest = [dict(file=p.relative_to(ROOT).as_posix(),bytes=p.stat().st_size,
                    sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in sorted(SOURCE.glob("*.json"))]
    result = dict(codeCommit=code, deviceModel=report["deviceModel"], state="COMPLETED",
        independentAutomatedChecksPassed=True, exitGatePassed=False, syntheticCases=[18,3,432],
        pass0MaxP99Error=max(c["p99Error"] for c in report["pass0"]["cases"]),
        pass1MaxLutError=max(c["lutMaxError"] for c in report["pass1"]["cases"]),
        pass2MaxError=max(c["maxError"] for c in report["pass2"]["cases"]),
        derivedFacts=measured, measuredWindows=len(windows), sampledEncodeSites=sampled, routes=summaries,
        switches=dict(roundTrips=facts["switches"],windowCompletedFrames=report["enduranceWindows"][0]["completed"],
                      scope="Source counter after two completed GPU frames per mode; no per-transition image-equivalence proof"),
        deepWakes=dict(count=50,minimumMS=min(w["wakeMS"] for w in wakes),medianMS=statistics.median(w["wakeMS"] for w in wakes),maximumMS=max(w["wakeMS"] for w in wakes)),
        liveMappingsAfterDrain=0,memoryMiB=[v/1048576 for v in report["memoryBytes"]],
        lastMeasuredCumulativeCounters={k:windows[-1]["endSnapshot"][k] for k in ("rendered","captureDrops","inFlightDrops")},
        scope="Measured-window drops24/1 differ from cumulative snapshot367/3; supplementary Batch3/Step2 captured at wake stage before burn. No new video, XCTest execution, Allocations/Leaks, exclusive GPU Trace, SLC, real8s/45s, OLED power or Resolve signoff.",
        gates=report["gates"], inputManifest=manifest, rawInputsModified=False)
    (ROOT/"tests/m2/step6_review.json").write_bytes((json.dumps(result,indent=2)+"\n").encode())
    print(json.dumps(dict(automatedChecks=True,measuredFrames=measured["completedFrames"],auditedFrames=measured["auditedFrames"],wakes=50,exitGatePassed=False)))


if __name__ == "__main__":
    main()
