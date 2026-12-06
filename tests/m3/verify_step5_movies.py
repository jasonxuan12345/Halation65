"""Bounded-memory Step5 MOV, timing and independent phase-evidence inspector.

python tests/m3/verify_step5_movies.py tests/m3/step5 --decode
Optional --phase-evidence JSON binds measured source observations to a movie SHA256.
No PTS statistic alone can certify optical/acoustic synchronization.
"""
import argparse
import hashlib
import json
import math
from fractions import Fraction
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile

from verify_step2_movies import validate_stream, expected_matrix, inspect_atoms
from verify_step3_movies import validate_audio
from verify_step4_movies import check_result

ORIENTATION_TRANSFORMS = {
    'portrait': [0, 1, -1, 0, 2160, 0], 'portraitUpsideDown': [0, -1, 1, 0, 0, 3840],
    'landscapeLeft': [1, 0, 0, 1, 0, 0], 'landscapeRight': [-1, 0, 0, -1, 3840, 2160]}


def finite(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


def video_span_tolerance(stream):
    # AVAssetWriter can choose 1/600. Compare independently rounded endpoints
    # using the actual track timebase, not a fictitious 2us MOV precision.
    tick = float(Fraction(stream['time_base']))
    if tick <= 0 or not math.isfinite(tick):
        raise ValueError('Invalid video timebase')
    return 2 * tick + 2e-6


def aac_sample_allowance(stream, packets, rate):
    # AAC's declared priming and at most one padded final 1024-sample frame
    # contribute packet duration without being captured PCM. Preserve these
    # components explicitly instead of assuming every encoder primes 1024.
    priming = max(0, int(stream.get('initial_padding', 0)))
    return max(2048, priming + 1024) + packets * rate * 1e-6


def movie_tracks(path):
    """Seek over multi-GB mdat. Only a bounded moov is passed to the atom parser."""
    end = path.stat().st_size
    moov = None
    with path.open('rb') as handle:
        pos = 0
        while pos < end:
            handle.seek(pos)
            header = handle.read(8)
            if len(header) != 8:
                raise ValueError('Truncated MOV header')
            size, kind = struct.unpack('>I4s', header)
            header_size = 8
            if size == 1:
                extra = handle.read(8)
                if len(extra) != 8:
                    raise ValueError('Truncated extended MOV header')
                size = struct.unpack('>Q', extra)[0]; header_size = 16
            if size == 0:
                size = end - pos
            if size < header_size or pos + size > end:
                raise ValueError('Invalid MOV atom bounds')
            if kind == b'moov':
                if moov is not None or size > 32 * 1024 * 1024:
                    raise ValueError('Duplicate or oversized moov')
                handle.seek(pos)
                moov = handle.read(size)
            pos += size
    if moov is None:
        raise ValueError('Missing moov')
    return inspect_atoms(moov)


class PacketAudit:
    def __init__(self, audio=False):
        self.audio = audio
        self.count = 0
        self.first = self.last = self.end = None
        self.max_gap = self.duration_sum = 0.0
        self.errors = set()

    def add(self, packet):
        try:
            pts, dts, duration = (float(packet[k]) for k in ('pts_time', 'dts_time', 'duration_time'))
            if not all(math.isfinite(v) for v in (pts, dts, duration)) or duration <= 0:
                raise ValueError()
        except (KeyError, TypeError, ValueError):
            self.errors.add('Missing/nonfinite packet PTS/DTS/duration'); return
        if abs(pts - dts) > 1e-6:
            self.errors.add('DTS != PTS')
        if self.last is None:
            self.first = pts
            if not self.audio and 'K' not in packet.get('flags', ''):
                self.errors.add('First video packet is not sync')
        else:
            if pts <= self.last:
                self.errors.add('Packet PTS not strictly increasing')
            self.max_gap = max(self.max_gap, pts - self.last)
            if self.audio and abs(pts - self.end) > 2e-6:
                self.errors.add('AAC packet timeline discontinuity')
        self.count += 1; self.last = pts; self.end = pts + duration
        self.duration_sum += duration

    def summary(self):
        return dict(count=self.count, firstPTS=self.first, lastPTS=self.last, endPTS=self.end,
                    maxGapSeconds=self.max_gap, durationSumSeconds=self.duration_sum, errors=sorted(self.errors))


def probe_movie(path, executable):
    proc = subprocess.run([executable, '-v', 'error', '-show_streams', '-show_format', '-of', 'json', str(path)],
                          capture_output=True, text=True, timeout=180, check=True)
    if proc.stderr.strip():
        raise ValueError(proc.stderr[-2000:])
    metadata = json.loads(proc.stdout)
    audits = {int(s['index']): PacketAudit(s.get('codec_type') == 'audio') for s in metadata.get('streams', [])}
    # Spool compact output rather than loading all packets into RAM or a JSON tree.
    with tempfile.TemporaryFile(mode='w+t', encoding='utf-8') as packets:
        proc = subprocess.run([executable, '-v', 'error', '-show_packets',
            '-show_entries', 'packet=stream_index,pts_time,dts_time,duration_time,flags',
            '-of', 'compact=p=0:nk=0', str(path)], stdout=packets, stderr=subprocess.PIPE, text=True, timeout=600, check=True)
        if proc.stderr.strip():
            raise ValueError(proc.stderr[-2000:])
        packets.seek(0)
        for line in packets:
            fields = dict(part.split('=', 1) for part in line.strip().split('|') if '=' in part)
            if 'stream_index' in fields:
                index = int(fields['stream_index'])
                if index not in audits:
                    raise ValueError('Packet refers to absent stream')
                audits[index].add(fields)
    return metadata, {k: v.summary() for k, v in audits.items()}


def validate_speed(probes, final_frames=None):
    if len(probes) != 2 or [p.get('enabled') for p in probes] != [True, False]:
        return ['Missing live speed enable/restore pair']
    errors = []
    first_frames, next_frames = (p.get('encodedFrames', 0) for p in probes)
    if not first_frames > 0 or not next_frames > first_frames or final_frames is not None and final_frames <= next_frames:
        errors.append('No continuous live output across speed enable/restore')
    if probes[0].get('generation', 0) <= 0 or probes[0].get('generation') != probes[1].get('generation'):
        errors.append('Speed test did not retain the same live session')
    for p in probes:
        if p.get('queryStatus') != 0 or not finite(p.get('observedBitRate')) or p['observedBitRate'] <= 0:
            errors.append('Live bitrate readback missing/failed')
        if p.get('speedStatus') == 0:
            if not p.get('setterAccepted'):
                errors.append('Speed setter result inconsistent')
        elif p.get('speedStatus') == -12900:
            expected = int(p.get('baseBitRate', 0) * (.75 if p.get('enabled') else 1))
            if p.get('bitRateStatus') != 0 or p.get('rateLimitStatus') != 0 or p.get('observedBitRate') != expected or expected <= 0:
                errors.append('Unsupported speed hint did not apply/restore 0.75 bitrate fallback')
        else:
            errors.append('Unexpected VT speed error')
    return errors


def validate_timing(clip, with_audio, long_run):
    t = clip.get('timing') or {}
    errors = []
    if not t or t.get('videoFrames') != clip.get('appended') or not t.get('videoFrames'):
        errors.append('Video timing count differs from writer count')
    if any(t.get(k) != 0 for k in ('videoNonMonotonic', 'invalidTiming')):
        errors.append('Invalid or nonmonotonic source timing')
    first, end = t.get('firstVideoPTS'), t.get('videoEndPTS')
    if not finite(first) or not finite(end) or end <= first or long_run and end - first < 1200:
        errors.append('Media duration missing/too short')
    if with_audio:
        a = clip.get('audio') or {}
        afirst, aend, rate, frames = (t.get(k) for k in ('firstAudioPTS', 'audioEndPTS', 'sampleRate', 'audioFrames'))
        if not all(finite(v) for v in (afirst, aend, rate, frames)) or rate <= 0 or frames <= 0:
            errors.append('PCM sample clock evidence missing')
        else:
            if t.get('audioDiscontinuities') != 0 or abs(aend - afirst - frames / rate) >= .002:
                errors.append('PCM PTS/sample-count discontinuity')
            if a.get('appendedFrames') != frames:
                errors.append('PCM sample count differs from appended frames')
        offset = a.get('firstAudioOffsetSeconds')
        if not finite(offset) or offset < 0 or long_run and offset >= .001:
            errors.append('First audio offset invalid/outside long-run [0,1ms)')
        elif finite(afirst) and finite(first) and abs(afirst - first - offset) > 1e-6:
            errors.append('First audio offset differs from source PTS')
        if a.get('trimmedPackets', 0) > 0:
            trim = a.get('trimOffsetSeconds')
            if not finite(trim) or not 0 <= trim < .001:
                errors.append('Crossing audio trim outside [0,1ms)')
    return errors


def validate_phase_evidence(evidence, movie_hash):
    if not evidence:
        return ['Independent light/beep phase evidence NOT_MEASURED']
    errors = []
    if evidence.get('movieSHA256') != movie_hash or not evidence.get('source') or not evidence.get('reviewedBy'):
        errors.append('Phase evidence lacks matching movie hash/source/reviewer')
    observations = evidence.get('phaseObservations', [])
    if len(observations) != 2:
        return errors + ['Exactly two source phase observations required']
    for item, time in zip(observations, (5, 1195)):
        if not all(finite(item.get(k)) for k in ('timeSeconds', 'audioMinusVideoSeconds', 'uncertaintySeconds')):
            return errors + ['Phase values missing/nonfinite']
        if abs(item['timeSeconds'] - time) > 1 or not 0 <= item['uncertaintySeconds'] < .002:
            errors.append('Phase window/uncertainty invalid')
    a, b = observations
    if abs(b['audioMinusVideoSeconds'] - a['audioMinusVideoSeconds']) + a['uncertaintySeconds'] + b['uncertaintySeconds'] >= .002:
        errors.append('Relative optical/acoustic phase drift not established below 2ms')
    initial, uncertainty = evidence.get('initialOffsetSeconds'), evidence.get('initialOffsetUncertaintySeconds')
    if not finite(initial) or not finite(uncertainty) or uncertainty < 0 or abs(initial) + uncertainty >= 1 / 60:
        errors.append('Absolute initial phase not established below one 60fps frame')
    return errors


def inspect(report_path, probe, decoder=None, decode=False, phase_evidence=None):
    report = json.loads(report_path.read_text(encoding='utf-8'))
    errors, results = [], []
    test = report.get('test')
    if test not in ('orientation', 'long', 'm4', 'storage', 'move'):
        errors.append('Unknown Step5 test')
    if report.get('state') != 'COMPLETED' or not report.get('automatedChecksPassed') or not report.get('sdrLayer709'):
        errors.append('Phone automatic checks incomplete/failed')
    if report.get('captureFPS') != 60:
        errors.append('Actual 4K60 capture selection missing')
    if len(report.get('clips', [])) != (2 if test == 'orientation' else 1):
        errors.append('Expected clip count missing')
    if report.get('startupReadinessVersion') is not None:
        warmups = report.get('warmups', [])
        if report['startupReadinessVersion'] != 1 or len(warmups) != len(report.get('clips', [])) or any(
                not w.get('ready') or len(w.get('observations', [])) < 2 for w in warmups):
            errors.append('Pre-record preview readiness evidence missing/failed')
    if test == 'orientation' and [r['clip'].get('bitDepth') for r in report.get('clips', [])] != [10, 8]:
        errors.append('Dual bit-depth pair missing')
    if test == 'orientation':
        packing = report.get('crossDepthPacking', [])
        if len(packing) != 4 or any(p.get('lumaMismatches') != 0 or p.get('chromaMismatches') != 0 or
                                   p.get('writeCountViolations') != 0 for p in packing):
            errors.append('Cross-input/output-depth GPU packing evidence missing/failed')
    before, after = report.get('before', {}), report.get('after', {})
    if before.get('configurationCount') is None or before.get('configurationCount') != after.get('configurationCount'):
        errors.append('Capture configuration missing/changed during recording')
    if report.get('withAudio'):
        for key in ('invalid', 'overflow', 'fallbackAllocations'):
            if key not in before or key not in after or int(after[key]) != int(before[key]):
                errors.append(f'Audio capture {key} missing/increased')
    if test == 'long':
        injections = report.get('injections', [])
        if not report.get('withAudio') or len(injections) != 39 or any(
            not finite(i.get('startSeconds')) or not finite(i.get('endSeconds')) or
            not .25 <= i['endSeconds'] - i['startSeconds'] < 1 for i in injections):
            errors.append('20min VFR/audio injection evidence missing/incomplete')
    if test == 'storage' and not 2_000_000_000 <= report.get('initialAvailableBytes', 0) <= 2_600_000_000:
        errors.append('Actual low-space precondition not measured')
    if test == 'move' and not 3_500_000_000 <= report.get('initialAvailableBytes', 0) <= 4_000_000_000:
        errors.append('Large-movie move low-space precondition not measured')
    for value in report.get('clips', []):
        clip = value['clip']; name = clip.get('movie', '')
        item = dict(movie=name, errors=check_result(value), decode='NOT_MEASURED')
        results.append(item); ce = item['errors']
        if value.get('reason') != ('insufficientStorage' if test == 'storage' else 'duration'):
            ce.append('Recording ended early/interrupted')
        if clip.get('identityViolations') != 0 or not clip.get('firstIDRConfirmed') or clip.get('gpuFailed') != 0:
            ce.append('IOSurface identity/first IDR/GPU checks failed or missing')
        ce += validate_timing(clip, report.get('withAudio'), test == 'long')
        if test == 'long' and (clip.get('bitDepth') != 10 or not clip.get('preEncodeDroppedFrames')):
            ce.append('Long run must exercise 10-bit pre-encode VFR drops')
        if clip.get('orientation') != report.get('orientation'):
            ce.append('Physical orientation differs from locked report')
        if clip.get('transform') != ORIENTATION_TRANSFORMS.get(clip.get('orientation')):
            ce.append('Transform does not match physical orientation contract')
        if test == 'm4':
            ce += validate_speed(clip.get('speedProbes') or [], clip.get('encoded', 0))
        try:
            if not name or Path(name).name != name or '/' in name or '\\' in name:
                raise ValueError('Movie must be a basename')
            path = report_path.parent / name
            if value.get('fileBytes') is not None and value['fileBytes'] != path.stat().st_size:
                ce.append('Exported file size differs from finalized movie')
            if test == 'move' and path.stat().st_size < 1_200_000_000:
                ce.append('1.2GB large-movie move not exercised')
            tracks = [t for t in movie_tracks(path) if t.get('handler') == 'vide']
            item['tracks'] = tracks
            if len(tracks) != 1:
                ce.append('Exactly one native video track required')
            for track in tracks:
                if track.get('matrixRaw') != expected_matrix(clip['transform']):
                    ce.append('MOV tkhd differs from locked transform')
                if not track['colr'] or any((c['primaries'], c['transfer'], c['matrix']) != (1, 1, 1) for c in track['colr']):
                    ce.append('MOV colr must be 1-1-1')
            metadata, packets = probe_movie(path, probe)
            video = [s for s in metadata.get('streams', []) if s.get('codec_type') == 'video']
            audio = [s for s in metadata.get('streams', []) if s.get('codec_type') == 'audio']
            item['streams'] = metadata.get('streams', []); item['packets'] = packets
            if len(video) != 1:
                ce.append('Exactly one HEVC stream required')
            else:
                ce += validate_stream(video[0], clip['bitDepth'], clip['chroma'])
                if video[0].get('profile') != ('Main 10' if clip['bitDepth'] == 10 else 'Main'):
                    ce.append('HEVC Main/Main10 profile mismatch')
                nominal_fps = float(Fraction(video[0].get('r_frame_rate', '0/1')))
                if min(abs(nominal_fps - 60), abs(nominal_fps - 60000 / 1001)) > .001:
                    ce.append('4K60 nominal video cadence not established')
                p = packets[video[0]['index']]; ce += p['errors']
                if p['count'] != clip['appended']:
                    ce.append('MOV packets differ from appended frames')
                t = clip.get('timing') or {}
                if finite(t.get('firstVideoPTS')) and finite(t.get('lastVideoPTS')) and p['firstPTS'] is not None and p['lastPTS'] is not None:
                    if abs((p['lastPTS'] - p['firstPTS']) - (t['lastVideoPTS'] - t['firstVideoPTS'])) > video_span_tolerance(video[0]):
                        ce.append('MOV/source video span differs')
                if test == 'long' and (p['maxGapSeconds'] < .2 or p['endPTS'] is None or p['endPTS'] - p['firstPTS'] < 1200):
                    ce.append('MOV does not establish 1200s VFR run')
            rate = (clip.get('timing') or {}).get('sampleRate', 48000)
            ce += validate_audio(audio, report.get('withAudio', False), rate)
            for stream in audio:
                p = packets[stream['index']]; ce += p['errors']
                expected_frames = (clip.get('timing') or {}).get('audioFrames', 0)
                allowance = aac_sample_allowance(stream, p['count'], rate)
                p['declaredPrimingSamples'] = int(stream.get('initial_padding', 0))
                p['sampleCountAllowance'] = allowance
                if not p['count'] or abs(p['durationSumSeconds'] * rate - expected_frames) > allowance:
                    ce.append('AAC duration/sample-count mismatch beyond codec priming allowance')
            with path.open('rb') as handle:
                item['sha256'] = hashlib.file_digest(handle, 'sha256').hexdigest()
            if decode:
                if not decoder:
                    ce.append('ffmpeg required for full decode')
                else:
                    proc = subprocess.run([decoder, '-v', 'error', '-xerror', '-i', str(path), '-map', '0:v:0',
                        '-map', '0:a?', '-f', 'null', '-'], capture_output=True, text=True, timeout=7200)
                    item['decode'] = 'PASS' if proc.returncode == 0 and not proc.stderr.strip() else 'FAIL'
                    if item['decode'] != 'PASS':
                        ce.append('Full decode failed: ' + proc.stderr[-2000:])
            if test == 'long':
                item['phaseEvidenceErrors'] = validate_phase_evidence(phase_evidence, item['sha256'])
                item['crossingTrimExercised'] = (clip.get('audio') or {}).get('trimmedPackets', 0) > 0
                item['threeSyncMetricsPassed'] = not ce and item['decode'] == 'PASS' and not item['phaseEvidenceErrors'] and item['crossingTrimExercised']
            events = [e for e in report.get('importEvents', []) if e.get('file') == name and e.get('result') == 'imported']
            item['photosMove'] = events[-1] if events else 'PENDING_CALLBACK_OR_EXTERNAL_REVIEW'
        except (OSError, ValueError, KeyError, subprocess.SubprocessError) as exc:
            ce.append(str(exc))
    passed = bool(results) and not errors and not any(r['errors'] for r in results)
    return dict(report=report_path.name, gitCommit=report.get('gitCommit'), test=test, errors=errors, clips=results,
        automaticChecksPassed=passed, fullDecodePassed=passed and all(r['decode'] == 'PASS' for r in results),
        pending=['Instruments zero-transfer/leaks, cross-player appearance, real low-space Photos move and remaining M3 exit gates require separate evidence'])


def orientation_coverage(reviews):
    expected = {(d, b) for d in ('portrait', 'portraitUpsideDown', 'landscapeLeft', 'landscapeRight') for b in (8, 10)}
    actual = set()
    for review in reviews:
        if review['test'] == 'orientation' and review['fullDecodePassed']:
            for clip in review['clips']:
                # Orientation is independently tied to tkhd by inspect().
                for track in clip.get('tracks', []):
                    for direction, matrix in ORIENTATION_TRANSFORMS.items():
                        if track['matrixRaw'] == expected_matrix(matrix):
                            stream = next((s for s in clip['streams'] if s.get('codec_type') == 'video'), {})
                            actual.add((direction, 10 if '10' in stream.get('pix_fmt', '') else 8))
    return dict(passed=actual == expected, missing=[dict(orientation=d, bitDepth=b) for d, b in sorted(expected - actual)])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('path', type=Path)
    parser.add_argument('--ffprobe', default=shutil.which('ffprobe'))
    parser.add_argument('--ffmpeg', default=shutil.which('ffmpeg'))
    parser.add_argument('--decode', action='store_true')
    parser.add_argument('--phase-evidence', type=Path)
    args = parser.parse_args()
    if not args.ffprobe:
        parser.error('--ffprobe required')
    paths = sorted(args.path.glob('m3_step5_*_report.json')) if args.path.is_dir() else [args.path]
    if not paths:
        parser.error('No Step5 reports')
    evidence = json.loads(args.phase_evidence.read_text(encoding='utf-8')) if args.phase_evidence else None
    reviews = [inspect(p, args.ffprobe, args.ffmpeg, args.decode, evidence) for p in paths]
    output = dict(reports=reviews, dualDepthFourOrientationMetadataAndDecode=orientation_coverage(reviews),
                  m3ExitGatesPassed=False, exitGateState='PENDING_SEPARATE_EVIDENCE')
    destination = args.path / 'step5_movie_review.json' if args.path.is_dir() else args.path.with_name(args.path.stem + '_review.json')
    destination.write_text(json.dumps(output, ensure_ascii=False, indent=2), encoding='utf-8')
    print(json.dumps(dict(review=str(destination), automaticChecksPassed=all(r['automaticChecksPassed'] for r in reviews),
                         fullDecodePassed=all(r['fullDecodePassed'] for r in reviews), m3ExitGatesPassed=False)))
    return 0 if all(r['automaticChecksPassed'] for r in reviews) else 1


if __name__ == '__main__':
    raise SystemExit(main())
