"""Windows-friendly Step3 report + AAC/MOV/full decode verification.

python tests/m3/verify_step3_movies.py tests/m3/step3 --ffprobe PATH --ffmpeg PATH
Listening, AirPods route review and Instruments remain manual gates.
"""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess

from verify_step2_movies import validate_stream, validate_packets


def validate_audio(streams, enabled, rate):
    errors = []
    if not enabled:
        return ["videoOnly contains audio"] if streams else []
    if len(streams) != 1:
        return ["Exactly one AAC track required"]
    stream = streams[0]
    lc = stream.get("profile") == "LC" or (stream.get("profile") is None and stream.get("mime_codec_string") == "mp4a.40.2")
    if stream.get("codec_name") != "aac" or not lc:
        errors.append("AAC-LC required")
    if stream.get("channels") != 1 or stream.get("channel_layout") != "mono":
        errors.append("Physical mono input required")
    if int(stream.get("sample_rate", 0)) != round(float(rate)):
        errors.append("AAC sample rate differs from actual callback ASBD")
    return errors


def validate_report(report):
    errors = []
    if report.get("state") != "COMPLETED" or not report.get("automatedChecksPassed"):
        errors.append("Phone automated checks did not pass")
    if not report.get("synthetic", {}).get("checks") or report.get("synthetic", {}).get("failures"):
        errors.append("CoreMedia synthetic checks missing/failed")
    if report.get("pipelineLifecycleCycles") != 50 or report.get("pipelineLiveOwnerDelta") != 0:
        errors.append("50 pipeline lifecycle checks missing/failed")
    before, after = report.get("before", {}), report.get("after", {})
    if before.get("configurationCount") != after.get("configurationCount"):
        errors.append("Capture reconfigured during recording")
    if after.get("automaticallyConfiguresApplicationAudioSession") != "false":
        errors.append("Automatic audio configuration must be disabled")
    if report.get("test") == "stall" and report.get("stopReason") != "audioHeartbeat1.5s":
        errors.append("Stall watchdog did not stop recording")
    if before.get("audioMode") == "pureCinema":
        audio = report.get("clip", {}).get("audio", {})
        if audio.get("appendedFrames", 0) <= 0:
            errors.append("No PCM frames appended")
        if audio.get("prerollPeakBytes", 102400) >= 102400:
            errors.append("Audio preroll exceeded byte limit")
        offset = audio.get("trimOffsetSeconds")
        if audio.get("trimmedPackets", 0) > 0 and (offset is None or not 0 <= offset < .001):
            errors.append("Crossing packet trim offset outside [0,1ms)")
        for key in ("invalid", "overflow", "fallbackAllocations"):
            if int(after.get(key, 0)) > int(before.get(key, 0)):
                errors.append(f"Audio {key} increased during recording")
    return errors


def inspect(path, probe, decoder, decode=True):
    report = json.loads(path.read_text(encoding="utf-8"))
    clip = report.get("clip") or {}
    name = clip.get("movie", "")
    if not name or Path(name).name != name:
        raise ValueError("Movie must be a basename next to the report")
    movie = path.parent / name
    errors = validate_report(report)
    data = subprocess.run([probe, "-v", "error", "-show_streams", "-show_packets", "-of", "json", str(movie)],
                          capture_output=True, text=True, check=True, timeout=180)
    metadata = json.loads(data.stdout)
    video = [s for s in metadata.get("streams", []) if s.get("codec_type") == "video"]
    audio = [s for s in metadata.get("streams", []) if s.get("codec_type") == "audio"]
    enabled = report.get("before", {}).get("audioMode") == "pureCinema"
    errors += validate_audio(audio, enabled, report.get("after", {}).get("actualSampleRate", 48000))
    gap = None
    if len(video) != 1:
        errors.append("Exactly one video stream required")
    else:
        errors += validate_stream(video[0], clip["bitDepth"], clip["chroma"])
        packets = [p for p in metadata.get("packets", []) if p["stream_index"] == video[0]["index"]]
        packet_errors, gap = validate_packets(packets)
        errors += packet_errors
        if len(packets) != clip.get("appended"):
            errors.append("Video packet count differs from writer")
    audio_gap = None
    if audio:
        packets = [p for p in metadata.get("packets", []) if p["stream_index"] == audio[0]["index"]]
        times = [float(p["pts_time"]) for p in packets if "pts_time" in p]
        if not times or len(times) != len(packets) or any(b <= a for a, b in zip(times, times[1:])):
            errors.append("AAC packet PTS missing/nonmonotonic")
        audio_gap = max((b-a for a,b in zip(times,times[1:])), default=0)
        if enabled and report.get("test") != "stall" and audio_gap > 2048/float(audio[0]["sample_rate"]) + .001:
            errors.append("AAC packet continuity gap")
    decode_result = "NOT_MEASURED"
    if decode:
        if not decoder:
            errors.append("ffmpeg missing")
        else:
            process = subprocess.run([decoder, "-v", "error", "-xerror", "-i", str(movie),
                "-map", "0:v:0", "-map", "0:a?", "-f", "null", "-"], capture_output=True, text=True, timeout=600)
            decode_result = "PASS" if process.returncode == 0 and not process.stderr.strip() else "FAIL"
            if decode_result != "PASS":
                errors.append("Full audio/video decode failed: " + process.stderr[-2000:])
    return {"report": path.name, "gitCommit": report.get("gitCommit"), "movie": name,
            "sha256": hashlib.file_digest(movie.open("rb"), "sha256").hexdigest(),
            "videoStreams": video, "audioStreams": audio, "maxVideoPTSGapSeconds": gap,
            "maxAudioPTSGapSeconds": audio_gap, "decode": decode_result, "errors": errors,
            "passed": not errors, "manualGates": "Listening/AirPods/actual permission denial/Instruments NOT_SIGNED"}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path)
    parser.add_argument("--ffprobe", default=shutil.which("ffprobe"))
    parser.add_argument("--ffmpeg", default=shutil.which("ffmpeg"))
    parser.add_argument("--no-decode", action="store_true")
    args = parser.parse_args()
    if not args.ffprobe:
        parser.error("--ffprobe required")
    paths = sorted(args.path.glob("m3_step3_*_report.json")) if args.path.is_dir() else [args.path]
    if not paths:
        parser.error("No Step3 reports found")
    results = [inspect(p, args.ffprobe, args.ffmpeg, not args.no_decode) for p in paths]
    output = args.path / "step3_movie_review.json" if args.path.is_dir() else args.path.with_name(args.path.stem + "_review.json")
    output.write_text(json.dumps(results, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps([{"report": r["report"], "passed": r["passed"], "errors": r["errors"]} for r in results], ensure_ascii=False, indent=2))
    return 0 if all(r["passed"] for r in results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
