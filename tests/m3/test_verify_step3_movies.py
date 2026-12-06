import copy
import unittest
from verify_step3_movies import validate_audio, validate_report


class Step3VerifierTests(unittest.TestCase):
    def test_video_only_rejects_audio(self):
        self.assertEqual(validate_audio([], False, 48000), [])
        self.assertTrue(validate_audio([{}], False, 48000))

    def test_actual_mono_aac_lc(self):
        stream = dict(codec_name="aac", profile="LC", channels=1, channel_layout="mono", sample_rate="48000")
        self.assertEqual(validate_audio([stream], True, "48000.0"), [])
        for key, value in [("profile", "HE-AAC"), ("channels", 2), ("sample_rate", "44100")]:
            changed = dict(stream, **{key: value})
            self.assertTrue(validate_audio([changed], True, 48000))

    def test_missing_evidence_fails(self):
        self.assertTrue(validate_report({}))

    def test_watchdog_and_ceil_cannot_false_pass(self):
        report = dict(state="COMPLETED", automatedChecksPassed=True, synthetic=dict(checks=1, failures=[]),
                      pipelineLifecycleCycles=50, pipelineLiveOwnerDelta=0, test="stall", stopReason="audioHeartbeat1.5s",
                      before=dict(audioMode="pureCinema", configurationCount="1"),
                      after=dict(configurationCount="1", automaticallyConfiguresApplicationAudioSession="false"),
                      clip=dict(audio=dict(appendedFrames=4800, prerollPeakBytes=1920, trimmedPackets=1, trimOffsetSeconds=.00001)))
        self.assertEqual(validate_report(report), [])
        changed = copy.deepcopy(report); changed["stopReason"] = "duration"
        self.assertTrue(validate_report(changed))
        for offset in [-.000001, .001, None]:
            changed = copy.deepcopy(report); changed["clip"]["audio"]["trimOffsetSeconds"] = offset
            self.assertTrue(validate_report(changed))


if __name__ == "__main__":
    unittest.main()
