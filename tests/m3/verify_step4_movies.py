"""Inspect Step4 reports and fragmented MOV files on Windows, optionally decode all frames."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import struct
import subprocess

from verify_step2_movies import validate_stream, validate_packets
from verify_step3_movies import validate_audio


def atoms(path):
    result = []
    length = path.stat().st_size
    with path.open('rb') as handle:
        pos = 0
        while pos + 8 <= length:
            handle.seek(pos)
            size, name = struct.unpack('>I4s', handle.read(8))
            header = 8
            if size == 1:
                if pos + 16 > length:
                    break
                size = struct.unpack('>Q', handle.read(8))[0]; header = 16
            if size == 0:
                size = length - pos
            if size < header or pos + size > length:
                result.append(dict(type=name.decode('ascii', errors='replace'), partial=True)); break
            result.append(dict(type=name.decode('ascii', errors='replace'), bytes=size))
            pos += size
    return result


def check_result(value, empty=False):
    errors = []
    clip = value['clip']
    if len(value.get('steps', [])) != 7:
        errors.append('Seven lifecycle steps missing')
    if value.get('stopToIdleMS', 999999) >= 400:
        errors.append('Stop-to-idle >=400ms')
    if not value.get('gpuDrainedWithin100MS'):
        errors.append('GPU drain >100ms')
    if clip.get('pendingWriter') != 0 or clip.get('errors'):
        errors.append('Writer pending/errors')
    if empty:
        if value.get('hasVideo') or clip.get('writerResult') != 'NO_IDR' or clip.get('appended') != 0:
            errors.append('Fast no-IDR branch failed')
    elif not value.get('hasVideo') or clip.get('writerResult') != 'COMPLETED':
        errors.append('Movie did not complete')
    if clip.get('encoded') != clip.get('appended', 0) + clip.get('gopDiscarded', 0):
        errors.append('Encoded tail packets unaccounted')
    if clip.get('vtSubmitted') != clip.get('encoded'):
        errors.append('VT tail output missing')
    if clip.get('gopDiscarded', 0) > 0:
        errors.append('Explicit GOP truncation occurred; zero-tail-loss acceptance not met')
    return errors


def inspect(report_path, probe, decoder, decode):
    report = json.loads(report_path.read_text(encoding='utf-8'))
    results = []
    for index, value in enumerate(report.get('clips', [])):
        clip = value['clip']; name = clip['movie']
        if Path(name).name != name:
            raise ValueError('Movie must be a basename')
        empty = report['test'] == 'rapid' and index == 30
        errors = check_result(value, empty)
        item = dict(movie=name, errors=errors, stopToIdleMS=value['stopToIdleMS'])
        path = report_path.parent/name
        if empty:
            item['emptyFastStop'] = True
            if path.exists() and path.stat().st_size > 0:
                errors.append('No-IDR branch left nonzero file')
            results.append(item); continue
        proc = subprocess.run([probe, '-v', 'error', '-show_streams', '-show_packets', '-of', 'json', str(path)],
                              capture_output=True, text=True, timeout=180, check=True)
        metadata = json.loads(proc.stdout)
        video = [s for s in metadata['streams'] if s.get('codec_type') == 'video']
        audio = [s for s in metadata['streams'] if s.get('codec_type') == 'audio']
        if len(video) != 1:
            errors.append('Exactly one video stream required')
        else:
            errors += validate_stream(video[0], clip['bitDepth'], clip['chroma'])
            packets = [p for p in metadata['packets'] if p['stream_index'] == video[0]['index']]
            packet_errors, gap = validate_packets(packets); errors += packet_errors
            item['maxVideoPTSGapSeconds'] = gap
            if len(packets) != clip['appended']:
                errors.append('MOV count differs from appended tail')
        errors += validate_audio(audio, report['withAudio'], 48000)
        item['atoms'] = atoms(path)
        item['sha256'] = hashlib.file_digest(path.open('rb'), 'sha256').hexdigest()
        item['videoStreams'], item['audioStreams'] = video, audio
        if decode:
            if not decoder:
                errors.append('ffmpeg missing')
            else:
                proc = subprocess.run([decoder, '-v', 'error', '-xerror', '-i', str(path), '-map', '0:v:0',
                    '-map', '0:a?', '-f', 'null', '-'], capture_output=True, text=True, timeout=600)
                item['decode'] = 'PASS' if proc.returncode == 0 and not proc.stderr.strip() else 'FAIL'
                if item['decode'] != 'PASS':
                    errors.append(proc.stderr[-2000:])
        results.append(item)
    report_errors = []
    if report.get('state') != 'COMPLETED' or not report.get('automatedChecksPassed'):
        report_errors.append('Phone automated checks did not pass')
    if len(results) != (31 if report['test'] == 'rapid' else 1):
        report_errors.append('Expected test rounds missing')
    if report['test'] == 'stall' and any(v['reason'] != 'audioHeartbeat1.5s' for v in report['clips']):
        report_errors.append('Audio watchdog not exercised')
    if report['test'] == 'storage' and any(v['reason'] != 'insufficientStorage' for v in report['clips']):
        report_errors.append('Storage watchdog not exercised')
    return dict(report=report_path.name, testedCommit=report['gitCommit'], clips=results, errors=report_errors,
                passed=bool(results) and not report_errors and not any(x['errors'] for x in results),
                pending='Actual Photos move, device interruption timing and abrupt crash recovery require separate evidence')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('path', type=Path)
    parser.add_argument('--ffprobe', default=shutil.which('ffprobe'))
    parser.add_argument('--ffmpeg', default=shutil.which('ffmpeg'))
    parser.add_argument('--no-decode', action='store_true')
    args = parser.parse_args()
    if not args.ffprobe:
        parser.error('--ffprobe required')
    paths = sorted(p for p in args.path.glob('m3_step4_*_report.json') if 'recovery_report' not in p.name) if args.path.is_dir() else [args.path]
    if not paths:
        parser.error('No Step4 clip reports found (recovery progress is reviewed separately)')
    results = [inspect(p, args.ffprobe, args.ffmpeg, not args.no_decode) for p in paths]
    output = args.path/'step4_movie_review.json' if args.path.is_dir() else args.path.with_name(args.path.stem+'_review.json')
    output.write_text(json.dumps(results, ensure_ascii=False, indent=2), encoding='utf-8')
    print(json.dumps([dict(report=r['report'], passed=r['passed'], errors=r['errors']) for r in results], indent=2))
    return 0 if all(r['passed'] for r in results) else 1


if __name__ == '__main__':
    raise SystemExit(main())
