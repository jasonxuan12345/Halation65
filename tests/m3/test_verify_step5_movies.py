import copy
import json
from pathlib import Path
import struct
import tempfile
import unittest
from unittest.mock import patch

from verify_step5_movies import (PacketAudit, inspect, movie_tracks, orientation_coverage,
                                 validate_phase_evidence, validate_speed, validate_timing,
                                 video_span_tolerance, aac_sample_allowance)
from verify_step3_movies import validate_audio


class Step5VerifierTests(unittest.TestCase):
    def timing_clip(self):
        return dict(appended=70000, audio=dict(appendedFrames=57600000, firstAudioOffsetSeconds=.00001,
            trimmedPackets=1, trimOffsetSeconds=.00001), timing=dict(videoFrames=70000,
            firstVideoPTS=1000, lastVideoPTS=2199.983333333, videoEndPTS=2200, videoNonMonotonic=0,
            invalidTiming=0, firstAudioPTS=1000.00001, audioEndPTS=2200.00001, sampleRate=48000,
            audioFrames=57600000, audioDiscontinuities=0))

    def phase(self):
        return dict(movieSHA256='abc', source='calibrated light/beep', reviewedBy='tester',
            phaseObservations=[dict(timeSeconds=5, audioMinusVideoSeconds=.003, uncertaintySeconds=.0001),
                               dict(timeSeconds=1195, audioMinusVideoSeconds=.004, uncertaintySeconds=.0001)],
            initialOffsetSeconds=.005, initialOffsetUncertaintySeconds=.001)

    def test_good_timing_and_long_duration(self):
        self.assertEqual(validate_timing(self.timing_clip(), True, True), [])

    def test_short_recording_missing_pts_and_pcm_gap_rejected(self):
        for key, value in [('videoEndPTS', 2199.99), ('firstVideoPTS', None), ('videoNonMonotonic', 1),
                           ('invalidTiming', 1), ('audioDiscontinuities', 1), ('audioEndPTS', 2200.003),
                           ('audioFrames', 57600001), ('firstAudioPTS', float('nan'))]:
            with self.subTest(key=key):
                clip = self.timing_clip(); clip['timing'][key] = value
                self.assertTrue(validate_timing(clip, True, True))

    def test_first_trim_strict_one_millisecond(self):
        for key in ('firstAudioOffsetSeconds', 'trimOffsetSeconds'):
            for value in (-.0001, .001, float('inf'), None):
                clip = self.timing_clip(); clip['audio'][key] = value
                self.assertTrue(validate_timing(clip, True, True))

    def test_pts_consistency_cannot_replace_phase_source(self):
        self.assertEqual(validate_timing(self.timing_clip(), True, True), [])
        self.assertTrue(validate_phase_evidence(None, 'abc'))

    def test_phase_requires_hash_reviewer_and_correct_windows(self):
        self.assertEqual(validate_phase_evidence(self.phase(), 'abc'), [])
        for key, value in [('movieSHA256', 'different'), ('source', ''), ('reviewedBy', '')]:
            phase = self.phase(); phase[key] = value
            self.assertTrue(validate_phase_evidence(phase, 'abc'))
        phase = self.phase(); phase['phaseObservations'][1]['timeSeconds'] = 1190
        self.assertTrue(validate_phase_evidence(phase, 'abc'))

    def test_phase_two_ms_boundary_and_uncertainty(self):
        for value, uncertainty in [(.0051, 0), (.0048, .0002), (float('nan'), 0)]:
            phase = self.phase(); phase['phaseObservations'][1].update(audioMinusVideoSeconds=value, uncertaintySeconds=uncertainty)
            self.assertTrue(validate_phase_evidence(phase, 'abc'))

    def test_initial_phase_below_one_frame_including_uncertainty(self):
        phase = self.phase(); phase.update(initialOffsetSeconds=.016, initialOffsetUncertaintySeconds=.001)
        self.assertTrue(validate_phase_evidence(phase, 'abc'))
        phase = self.phase(); phase.update(initialOffsetUncertaintySeconds=-1)
        self.assertTrue(validate_phase_evidence(phase, 'abc'))

    def speed(self, unsupported=False):
        return [dict(enabled=enabled, setterAccepted=not unsupported, speedStatus=-12900 if unsupported else 0,
            bitRateStatus=0, rateLimitStatus=0, queryStatus=0, observedBitRate=67500000 if enabled and unsupported else 90000000,
            baseBitRate=90000000, generation=1, encodedFrames=300 if enabled else 900) for enabled in (True, False)]

    def test_speed_supported_and_fallback_readback(self):
        self.assertEqual(validate_speed(self.speed()), [])
        self.assertEqual(validate_speed(self.speed(True)), [])
        for key, value in [('observedBitRate', 90000000), ('bitRateStatus', -1), ('queryStatus', -1), ('rateLimitStatus', -1)]:
            probes = self.speed(True); probes[0][key] = value
            self.assertTrue(validate_speed(probes))
        probes = self.speed(); probes[1]['generation'] = 2
        self.assertTrue(validate_speed(probes))
        self.assertTrue(validate_speed([]))
        self.assertTrue(validate_speed(self.speed(), 900))
        probes = self.speed(); probes[1]['encodedFrames'] = 300
        self.assertTrue(validate_speed(probes))

    def test_packet_vfr_preserves_gaps_without_random_reindex(self):
        audit = PacketAudit()
        for pts in (0, .016667, .3):
            audit.add(dict(pts_time=pts, dts_time=pts, duration_time=.016667, flags='K_' if pts == 0 else '__'))
        self.assertFalse(audit.errors); self.assertEqual(audit.count, 3)
        self.assertGreater(audit.max_gap, .28)
        audit.add(dict(pts_time=.1, dts_time=.05, duration_time=.01))
        self.assertEqual(len(audit.errors), 2)

    def test_audio_packet_gap_missing_and_nonfinite(self):
        audit = PacketAudit(audio=True)
        for pts in (-.021333, 0, .021333, .043):
            audit.add(dict(pts_time=pts, dts_time=pts, duration_time=.021333))
        self.assertTrue(audit.errors)
        audit.add(dict(pts_time='nan', dts_time='nan', duration_time=.01))
        audit.add(dict(pts_time=5))
        self.assertTrue(any('Missing' in e for e in audit.errors))

    def test_atom_reader_seeks_over_sparse_large_mdat(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)/'sparse.mov'
            with path.open('wb') as handle:
                size = 64*1024*1024
                handle.write(struct.pack('>I4sQ', 1, b'mdat', size))
                handle.seek(size)
                handle.write(struct.pack('>I4s', 8, b'moov'))
            self.assertEqual(movie_tracks(path), [])
            path.write_bytes(struct.pack('>I4sQ', 1, b'moov', 16) + struct.pack('>I4s', 100, b'mdat'))
            with self.assertRaises(ValueError):
                movie_tracks(path)

    def test_duplicate_and_oversized_moov_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)/'test.mov'
            path.write_bytes(struct.pack('>I4s', 8, b'moov')*2)
            with self.assertRaises(ValueError):
                movie_tracks(path)

    def test_empty_or_short_reports_cannot_false_pass(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)/'report.json'
            for test in ('orientation', 'long', 'm4', 'unknown'):
                path.write_text(json.dumps(dict(test=test, state='COMPLETED', automatedChecksPassed=True,
                    sdrLayer709=True, clips=[])), encoding='utf-8')
                self.assertFalse(inspect(path, 'unused')['automaticChecksPassed'])

    def test_missing_movie_and_early_stop_are_failures(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)/'report.json'
            value = dict(clip=dict(self.timing_clip(), movie='missing.mov', orientation='portrait'),
                         stopToIdleMS=50, reason='user', steps=list(range(7)))
            report = dict(test='long', clips=[value], orientation='portrait', before={}, after={})
            path.write_text(json.dumps(report), encoding='utf-8')
            result = inspect(path, 'unused')
            self.assertFalse(result['automaticChecksPassed'])
            self.assertTrue(any('ended early' in e for e in result['clips'][0]['errors']))

    def test_orientation_coverage_does_not_accept_empty_evidence(self):
        result = orientation_coverage([])
        self.assertFalse(result['passed']); self.assertEqual(len(result['missing']), 8)

    def test_real_mov_timebase_does_not_assume_microsecond_precision(self):
        tolerance = video_span_tolerance(dict(time_base='1/600'))
        self.assertLess(abs(4.8 - 4.799836459), tolerance)
        self.assertGreater(abs(4.8 - 4.79), tolerance)
        self.assertLess(video_span_tolerance(dict(time_base='1/60000')), .00004)
        with self.assertRaises(ValueError):
            video_span_tolerance(dict(time_base='-1/600'))

    def test_aac_lc_explicit_mime_fallback_does_not_accept_he(self):
        stream = dict(codec_name='aac', mime_codec_string='mp4a.40.2', channels=1, channel_layout='mono', sample_rate='48000')
        self.assertEqual(validate_audio([stream], True, 48000), [])
        self.assertTrue(validate_audio([dict(stream, profile='HE-AAC')], True, 48000))
        self.assertTrue(validate_audio([dict(stream, mime_codec_string='mp4a.40.5')], True, 48000))
        stream.pop('mime_codec_string')
        self.assertTrue(validate_audio([stream], True, 48000))

    def test_declared_aac_priming_and_final_frame_allowance(self):
        allowance = aac_sample_allowance(dict(initial_padding=2112), 229, 48000)
        self.assertLess(abs(4.885257 * 48000 - 231840), allowance)
        self.assertGreater(abs(4.885257 * 48000 - 230000), allowance)


if __name__ == '__main__':
    unittest.main()
