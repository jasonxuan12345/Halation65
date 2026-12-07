"""Inspect real MOV colr/tkhd atoms and optionally corroborate with ffprobe.

python tests/m0/verify_batch3_movie.py clip.mov --expected-transfer bt709 --expected-bit-depth 10
Uses no third-party Python packages. ffprobe absence is reported, never a decode PASS.
"""
import argparse
import json
from pathlib import Path
import shutil
import struct
import subprocess


def boxes(data, start=0, end=None, allow_sample_terminator=False):
    end = len(data) if end is None else end
    while start < end:
        # QuickTime visual sample descriptions may end in exactly four zero
        # bytes, included in the entry size. This is not a truncated atom.
        # https://developer.apple.com/documentation/quicktime-file-format/video_sample_description
        if allow_sample_terminator and end - start == 4 and data[start:end] == bytes(4):
            return
        if end - start < 8:
            raise ValueError("Truncated MOV atom header")
        size, kind = struct.unpack_from(">I4s", data, start)
        header = 8
        if size == 1:
            if end - start < 16:
                raise ValueError("Truncated extended MOV atom")
            size = struct.unpack_from(">Q", data, start + 8)[0]
            header = 16
        elif size == 0:
            size = end - start
        if size < header or start + size > end:
            raise ValueError("Invalid MOV atom bounds")
        yield kind, start + header, start + size
        start += size


def inspect_atoms(data):
    tracks = []

    def walk(start, end, track=None, sample_extensions=False, parent=None):
        for kind, body, stop in boxes(data, start, end, sample_extensions):
            if kind == b"trak":
                item = {"colr": []}
                tracks.append(item)
                walk(body, stop, item, parent=kind)
            elif kind in (b"moov", b"mdia", b"minf", b"stbl"):
                walk(body, stop, track, parent=kind)
            elif kind == b"hdlr" and track is not None and parent == b"mdia":
                # minf can contain a separate data handler ('alis'); it must
                # not overwrite the media handler ('vide' / 'soun') in mdia.
                if stop - body < 12:
                    raise ValueError("Truncated hdlr")
                track["handler"] = data[body + 8:body + 12].decode("ascii")
            elif kind == b"tkhd" and track is not None:
                if stop == body or data[body] not in (0, 1):
                    raise ValueError("Unsupported tkhd version")
                offset = 52 if data[body] == 1 else 40
                if stop - body < offset + 44:
                    raise ValueError("Truncated tkhd transform")
                track["matrixRaw"] = list(struct.unpack_from(">9i", data, body + offset))
                width, height = struct.unpack_from(">2I", data, body + offset + 36)
                track["trackSize"] = [width / 65536, height / 65536]
            elif kind == b"stsd":
                if stop - body < 8:
                    raise ValueError("Truncated stsd")
                entries = list(boxes(data, body + 8, stop))
                if len(entries) != struct.unpack_from(">I", data, body + 4)[0]:
                    raise ValueError("stsd entry count mismatch")
                for entry, payload, limit in entries:
                    if entry in (b"hvc1", b"hev1", b"avc1", b"apcs", b"apcn", b"apch", b"ap4h"):
                        if limit - payload < 78:
                            raise ValueError("Truncated visual sample entry")
                        if track is not None:
                            track["codec"] = entry.decode("ascii")
                        walk(payload + 78, limit, track, sample_extensions=True)
            elif kind == b"colr" and track is not None:
                if stop - body < 10:
                    raise ValueError("Truncated colr")
                color_type = data[body:body + 4]
                if color_type in (b"nclc", b"nclx"):
                    p, t, m = struct.unpack_from(">3H", data, body + 4)
                    track["colr"].append({"type": color_type.decode("ascii"),
                                           "primaries": p, "transfer": t, "matrix": m})

    walk(0, len(data))
    return tracks


def verify(path, transfer, bit_depth):
    tracks = inspect_atoms(path.read_bytes())
    videos = [t for t in tracks if t.get("handler") == "vide"]
    expected = 1 if transfer == "bt709" else 13
    errors = []
    if not videos:
        errors.append("No video track")
    for track in videos:
        if not track["colr"] or any((c["primaries"], c["transfer"], c["matrix"]) != (1, expected, 1)
                                    for c in track["colr"]):
            errors.append("Missing or mismatched video colr")
        # Portrait direction must be expressed by a quarter-turn transform.
        matrix = track.get("matrixRaw", [])
        if len(matrix) != 9 or matrix[0] != 0 or matrix[4] != 0 or abs(matrix[1]) != 65536 or matrix[3] != -matrix[1]:
            errors.append("Missing or unexpected portrait tkhd transform")
    result = {"file": str(path), "tracks": tracks, "atomChecksPassed": not errors, "errors": errors}
    executable = shutil.which("ffprobe")
    if not executable:
        result["ffprobeStatus"] = "NOT_INSTALLED; bit depth and decode not verified"
    else:
        process = subprocess.run([executable, "-v", "error", "-show_streams", "-show_format",
                                  "-of", "json", str(path)], capture_output=True, text=True, timeout=60)
        if process.returncode:
            result["errors"].append(process.stderr)
            result["ffprobeStatus"] = "FAILED"
        else:
            probe = json.loads(process.stdout)
            result["ffprobe"] = probe
            streams = [s for s in probe.get("streams", []) if s.get("codec_type") == "video"]
            if not streams:
                result["errors"].append("ffprobe found no video")
            for stream in streams:
                if (stream.get("width"), stream.get("height")) != (3840, 2160):
                    result["errors"].append("Unexpected coded dimensions")
                if stream.get("color_transfer") != ("bt709" if transfer == "bt709" else "iec61966-2-1"):
                    result["errors"].append("ffprobe transfer mismatch")
                pixel = stream.get("pix_fmt", "")
                if bit_depth == 10 and "10" not in pixel and pixel not in ("p010le", "p010be"):
                    result["errors"].append("10-bit output not established")
                if bit_depth == 8 and pixel not in ("yuv420p", "nv12", "yuvj420p"):
                    result["errors"].append("8-bit 4:2:0 output not established")
            result["ffprobeStatus"] = "INSPECTED_METADATA_ONLY; play file separately"
    result["result"] = "FAIL" if result["errors"] else ("METADATA_PASS" if executable else "ATOMS_PASS_FFPROBE_PENDING")
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("movie", type=Path)
    parser.add_argument("--expected-transfer", choices=["bt709", "srgb"], required=True)
    parser.add_argument("--expected-bit-depth", type=int, choices=[8, 10], required=True)
    args = parser.parse_args()
    try:
        output = verify(args.movie, args.expected_transfer, args.expected_bit_depth)
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        output = {"result": "FAIL", "errors": [str(error)]}
    print(json.dumps(output, ensure_ascii=False, indent=2))
    raise SystemExit(1 if output["result"] == "FAIL" else 0)
