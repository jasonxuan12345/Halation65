"""Offline Step5 evidence review; never reads/decodes MOV media payloads."""
import hashlib
import importlib.util
import json
import math
from pathlib import Path
import statistics
import struct
import subprocess

ROOT = Path(__file__).resolve().parents[2]
INPUT = ROOT / "tests/m2/step5"


def distribution(values):
    ordered = sorted(values)
    assert ordered and all(math.isfinite(v) and v > 0 for v in ordered)
    def percentile(p):
        return ordered[math.ceil((len(ordered) - 1) * p)]
    return dict(samples=len(ordered), mean=statistics.mean(ordered), median=statistics.median(ordered),
                p95=percentile(.95), p99=percentile(.99), min=ordered[0], max=ordered[-1])


def movie_metadata(path, parser, ffmpeg):
    size = path.stat().st_size
    moov = None
    top = []
    with path.open("rb") as stream:
        offset = 0
        while offset < size:
            stream.seek(offset)
            length, kind = struct.unpack(">I4s", stream.read(8))
            header = 8
            if length == 1:
                length = struct.unpack(">Q", stream.read(8))[0]
                header = 16
            elif length == 0:
                length = size - offset
            assert header <= length <= size - offset
            top.append(dict(atom=kind.decode("ascii"), bytes=length))
            if kind == b"moov":
                assert length < 16 * 1024 * 1024
                stream.seek(offset)
                moov = stream.read(length)
            offset += length
    assert offset == size and moov is not None
    tracks = parser.inspect_atoms(moov)
    assert len(tracks) == 1 and tracks[0]["handler"] == "vide"

    def timing(start, end):
        found = {}
        for kind, body, stop in parser.boxes(moov, start, end):
            if kind in (b"moov", b"trak", b"mdia", b"minf", b"stbl"):
                found.update(timing(body, stop))
            elif kind == b"mdhd":
                version = moov[body]
                position = body + (20 if version else 12)
                scale = struct.unpack_from(">I", moov, position)[0]
                duration = struct.unpack_from(">Q" if version else ">I", moov, position + 4)[0]
                found.update(timescale=scale, durationSeconds=duration / scale)
            elif kind == b"stsz":
                found["sampleCount"] = struct.unpack_from(">I", moov, body + 8)[0]
            elif kind == b"stts":
                n = struct.unpack_from(">I", moov, body + 4)[0]
                pairs = [struct.unpack_from(">II", moov, body + 8 + 8 * i) for i in range(n)]
                found.update(sttsSampleCount=sum(n for n, _ in pairs), sttsTicks=sum(n * d for n, d in pairs))
        return found

    times = timing(0, len(moov))
    assert times["sampleCount"] == times["sttsSampleCount"]
    assert times["sttsTicks"] / times["timescale"] == times["durationSeconds"]
    track = tracks[0]
    assert track["codec"] == "hvc1" and track["trackSize"] == [3840, 2160]
    assert track["colr"] == [dict(type="nclc", primaries=1, transfer=1, matrix=1)]
    assert track["matrixRaw"][:5] == [0, 65536, 0, -65536, 0]
    result = subprocess.run([ffmpeg, "-hide_banner", "-i", str(path)], capture_output=True, timeout=30)
    lines = result.stderr.decode("utf-8", errors="replace").splitlines()
    video = next(line.strip() for line in lines if "Video:" in line)
    assert all(value in video for value in ("hevc (Main 10)", "yuv420p10le", "bt709", "3840x2160"))
    return dict(file=path.relative_to(ROOT).as_posix(), bytes=size, topLevelAtoms=top,
                moovBytes=len(moov), moovSHA256=hashlib.sha256(moov).hexdigest(), tracks=tracks,
                timing=times, ffmpegVideoHeader=video, metadataPassed=True,
                fullDecodePerformed=False, entireFileSHA256Performed=False)


def main():
    spec = importlib.util.spec_from_file_location("movcheck", ROOT / "tests/m0/verify_batch3_movie.py")
    parser = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(parser)
    import imageio_ffmpeg
    ffmpeg = imageio_ffmpeg.get_ffmpeg_exe()
    runs, recordings, manifest = {}, {}, []
    for path in sorted(p for folder in ("SDR", "EDR") for p in (INPUT / folder).glob("*.json")):
        raw = path.read_bytes()
        data = json.loads(raw)
        assert data["gitCommit"] == "a462f675ea18a4955fe68fb4772f9bb2526c51cc"
        manifest.append(dict(file=path.relative_to(ROOT).as_posix(), bytes=len(raw), sha256=hashlib.sha256(raw).hexdigest()))
        if path.name == "m2_step5_live_report.json":
            for run in data["runs"]:
                key = (run["timestamp"], run["window"]["windowId"])
                assert key not in runs or runs[key] == run
                runs[key] = run
            for recording in data["recordings"]:
                key = recording["audit"]["file"]
                assert key not in recordings or recordings[key] == recording
                recordings[key] = recording
    synthetic = json.loads((INPUT / "SDR/m2_step5_report.json").read_text(encoding="utf-8"))["synthetic"]
    assert len(synthetic["cases"]) == 432 and all(c["passed"] and c["maxError"] < .007 and
        c["blackBarViolations"] == 0 and c["nonFinite"] == 0 for c in synthetic["cases"])
    assert synthetic["passed"] and synthetic["dither"]["passed"] and synthetic["edrHighlightPreserved"]
    summaries = []
    for run in runs.values():
        before, after, window = run["before"], run["after"], run["window"]
        delta = {k: after[k] - before[k] for k in after if type(after[k]) in (int, float)}
        assert not run.get("interrupted") and run["elapsedSeconds"] >= 600
        assert delta["oddFairRecordingFrames"] > 0 and delta["oddDrawableRequests"] == delta["oddPass2Encoded"] == 0
        assert delta["drawableRequests"] == delta["pass2Encoded"] == delta["minimumDurationPresents"]
        assert before["pendingPresentations"] == after["pendingPresentations"] == 0
        assert delta["presentedFrames"] == len(after["intervalMS"]) + 1
        assert delta["pass2Encoded"] + delta["noPreviewFrames"] == window["submitted"] == window["completed"]
        present, source = after["intervalMS"], after["sourceIntervalMS"]
        transitions = run["transitions"]
        assert len(transitions) == 60 and min(t["dim"] for t in transitions) == .3 and transitions[-1]["dim"] == 1
        assert all(a["elapsedSeconds"] < b["elapsedSeconds"] for a,b in zip(transitions,transitions[1:]))
        for group, field, ascending in ((transitions[:20], "headroom", False),
                                        (transitions[19:40], "dim", False), (transitions[39:], "dim", True)):
            assert all((b[field] >= a[field] if ascending else b[field] <= a[field]) for a,b in zip(group,group[1:]))
        summaries.append(dict(surface=after["surfaceMode"], timestamp=run["timestamp"], selection=run["selection"],
            elapsedSeconds=run["elapsedSeconds"], actualThermalAtEnd=run["actualThermalAtEnd"],
            startHeadroom=before["displayClamp"], endHeadroom=after["displayClamp"],
            displayDelta=delta, completedWithoutPositivePresentedTime=delta["pass2Encoded"] - delta["presentedFrames"],
            presentationIntervalMS=distribution(present), positivePresentationSpanSeconds=sum(present)/1000,
            positivePresentationFPSOverWindow=delta["presentedFrames"]/window["captureWindowSeconds"],
            sourceIntervalMS=distribution(source), sourceMedianFPS=1000/statistics.median(source),
            sourceIntervalsNear5994Within002MS=sum(abs(x-1001/60) < .002 for x in source),
            presentation120HzQuantaCounts={str(q):sum(round(x/(1000/120))==q for x in present) for q in sorted(set(round(x/(1000/120)) for x in present))},
            window={k:window[k] for k in ("submitted","completed","captureDrops","inFlightDrops","noDrawableDrops","gpuErrors","mappingErrors","formatErrors","tearingErrors","checksumFrames","captureWindowSeconds")},
            gpuTimings=window["gpuTimings"], transitions=transitions,
            note="Presentation interval statistics cover positive timestamps only. Pass2 timing samples include zero-valued no-display frames and overlapping stage intervals; not exclusive shader duration."))
    movies = []
    for path in sorted(p for folder in ("SDR", "EDR") for p in (INPUT / folder).glob("*.mov")):
        movie = movie_metadata(path, parser, ffmpeg)
        rec = recordings[path.name]
        counts = [int(rec["audit"][k]) for k in ("submitted", "encoded", "written")]
        assert len(set(counts)) == 1 and counts[0] == movie["timing"]["sampleCount"]
        assert rec["audit"]["videoDropsOrFailures"] == "0" and rec["stopReason"] == "m2_step5_600s"
        assert int(rec["movieInspection"]["bytes"]) == movie["bytes"]
        movie.update(encoderFrameCounts=counts, encoderFailures=0)
        movies.append(movie)
    report = dict(codeCommit="a462f675ea18a4955fe68fb4772f9bb2526c51cc", deviceModel="iPhone18,2", iOSVersion="27.3",
        uniqueRuns=len(runs), syntheticCasesPassed=432, syntheticMaxError=max(c["maxError"] for c in synthetic["cases"]),
        dither=synthetic["dither"], edrHighlightPreserved=True, isolatedBenchmarks=synthetic["benchmarks"],
        runs=summaries, movies=movies, inputJSONManifest=manifest, rawInputsModified=False,
        userObservation="User reports no black flash or obvious stutter; phone left stationary, no scrolling/covering/locking/leaving app reported.",
        acceptancePassed=False,
        pending=["SDR presentation spikes and in-flight drops", "EDR positive presentation coverage incomplete; cause unknown", "Pass2 <0.25ms not established; isolated command means exceed target, System Trace pending", "Input cadence does not establish sustained 59.94fps", "EDR run began with headroom already 1; no 2-to-1 EDR ramp observed", "Full MOV decode and OLED power not measured"])
    (ROOT / "tests/m2/step5_review.json").write_text(json.dumps(report,indent=2)+"\n",encoding="utf-8")
    print(json.dumps(dict(syntheticPassed=432,uniqueRuns=len(runs),moviesMetadataPassed=len(movies),acceptancePassed=False)))


if __name__ == "__main__":
    main()
