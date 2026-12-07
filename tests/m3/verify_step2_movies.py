"""Verify Step 2 MOV colr/tkhd, HEVC VUI/PTS and optionally full decode.

python tests/m3/verify_step2_movies.py PATH/m3_step2_report.json --decode
Instruments' zero-transfer evidence remains a separate gate.
"""
import argparse
import json
from pathlib import Path
import shutil
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "m0"))
from verify_batch3_movie import inspect_atoms


def validate_stream(stream, bit_depth, chroma):
    errors = []
    if stream.get("codec_name") != "hevc":
        errors.append("HEVC required")
    if (stream.get("width"), stream.get("height")) != (3840, 2160):
        errors.append("Native unrotated UHD required")
    if any(stream.get(k) != "bt709" for k in ("color_primaries", "color_transfer", "color_space")):
        errors.append("NCLC 1-1-1 required for BOTH bit depths")
    if stream.get("chroma_location") != chroma:
        errors.append(f"VUI chroma {stream.get('chroma_location')} != requested {chroma}")
    if bit_depth == 10 and stream.get("pix_fmt") not in ("yuv420p10le", "p010le", "yuv420p10be"):
        errors.append("10-bit 420 required")
    if bit_depth == 8 and stream.get("pix_fmt") not in ("yuv420p", "nv12"):
        errors.append("8-bit 420 required")
    return errors


def validate_packets(packets):
    errors = []
    pts = [float(p["pts_time"]) for p in packets if "pts_time" in p]
    if len(pts) != len(packets) or not pts:
        return ["Missing packet PTS"], 0
    if "K" not in packets[0].get("flags", ""):
        errors.append("First packet must be IDR/keyframe")
    if any(b <= a for a, b in zip(pts, pts[1:])):
        errors.append("PTS must increase strictly")
    if any("dts_time" in p and abs(float(p["dts_time"]) - float(p["pts_time"])) > 1e-6 for p in packets):
        errors.append("DTS != PTS")
    return errors, max((b - a for a, b in zip(pts, pts[1:])), default=0)


def expected_matrix(transform):
    a, b, c, d, tx, ty = transform
    return [round(a*65536), round(b*65536), 0, round(c*65536), round(d*65536), 0,
            round(tx*65536), round(ty*65536), 1 << 30]


def verify(report_path, decode=False):
    report_path = Path(report_path)
    report = json.loads(report_path.read_text(encoding="utf-8"))
    output = {"gitCommit": report["gitCommit"], "clips": [],
              "instrumentsZeroCopy": "NOT_MEASURED", "metadataAndDecodePassed": False}
    probe, decoder = shutil.which("ffprobe"), shutil.which("ffmpeg")
    for clip in report["clips"]:
        name = clip["movie"]
        if Path(name).name != name:
            raise ValueError("Movie path must be a basename")
        path = report_path.parent / name
        item = {"movie": name, "errors": [], "decode": "NOT_MEASURED"}
        tracks = [t for t in inspect_atoms(path.read_bytes()) if t.get("handler") == "vide"]
        if len(tracks) != 1:
            item["errors"].append("Exactly one video track required")
        for track in tracks:
            if not track["colr"] or any((c["primaries"], c["transfer"], c["matrix"]) != (1, 1, 1) for c in track["colr"]):
                item["errors"].append("MOV colr != 1-1-1")
            if track.get("matrixRaw") != expected_matrix(clip["transform"]):
                item["errors"].append("tkhd does not match locked physical orientation")
        item["tracks"] = tracks
        if probe:
            proc = subprocess.run([probe, "-v", "error", "-select_streams", "v:0", "-show_streams",
                                   "-show_packets", "-of", "json", str(path)], capture_output=True, text=True, timeout=60)
            if proc.returncode:
                item["errors"].append(proc.stderr)
            else:
                data = json.loads(proc.stdout)
                streams = data.get("streams", [])
                if len(streams) != 1:
                    item["errors"].append("ffprobe missing video stream")
                for stream in streams:
                    item["errors"] += validate_stream(stream, clip["bitDepth"], clip["chroma"])
                packet_errors, gap = validate_packets(data.get("packets", []))
                item["errors"] += packet_errors
                item["streams"], item["maxPTSGapSeconds"] = streams, gap
                if len(data.get("packets", [])) != clip["appended"]:
                    item["errors"].append("Packet count differs from writer appends")
                if clip["preEncodeDroppedFrames"] > 0 and gap < 0.1:
                    item["errors"].append("Injected backpressure VFR gap not present")
        else:
            item["errors"].append("ffprobe NOT_INSTALLED")
        if decode and decoder:
            proc = subprocess.run([decoder, "-v", "error", "-xerror", "-i", str(path), "-map", "0:v:0",
                                   "-f", "null", "-"], capture_output=True, text=True, timeout=180)
            item["decode"] = "PASS" if proc.returncode == 0 and not proc.stderr.strip() else "FAIL"
            if item["decode"] == "FAIL":
                item["errors"].append(proc.stderr)
        item["metadataPassed"] = not item["errors"]
        output["clips"].append(item)
    output["metadataAndDecodePassed"] = report.get("automatedChecksPassed", False) and len(output["clips"]) == 2 and all(
        c["metadataPassed"] and c["decode"] == "PASS" for c in output["clips"])
    return output


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("report", type=Path)
    parser.add_argument("--decode", action="store_true")
    args = parser.parse_args()
    result = verify(args.report, args.decode)
    print(json.dumps(result, ensure_ascii=False, indent=2))
    raise SystemExit(0 if result["metadataAndDecodePassed"] else 1)
