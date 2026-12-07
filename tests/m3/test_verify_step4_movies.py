import copy
from pathlib import Path
import struct
import tempfile
import unittest
from verify_step4_movies import atoms, check_result


class Step4VerifierTests(unittest.TestCase):
    def base(self):
        return dict(stopToIdleMS=50, gpuDrainedWithin100MS=True, hasVideo=True, steps=list(range(7)),
                    clip=dict(pendingWriter=0, errors=[], writerResult='COMPLETED', encoded=9, appended=9, vtSubmitted=9))

    def test_tail_and_timing_cannot_false_pass(self):
        value = self.base(); self.assertEqual(check_result(value), [])
        for key, changed in [('stopToIdleMS', 400), ('gpuDrainedWithin100MS', False), ('steps', [1,2])]:
            item = dict(value, **{key: changed}); self.assertTrue(check_result(item))
        item = copy.deepcopy(value); item['clip']['appended'] = 8
        self.assertTrue(check_result(item))

    def test_no_idr_fast_path(self):
        value = self.base(); self.assertTrue(check_result(value, empty=True))
        value['hasVideo'] = False
        value['clip'].update(writerResult='NO_IDR', encoded=0, appended=0, vtSubmitted=0)
        self.assertEqual(check_result(value, empty=True), [])

    def test_gop_discard_is_explicit(self):
        value = self.base(); value['clip'].update(appended=8, gopDiscarded=1)
        errors = check_result(value)
        self.assertTrue(any('GOP truncation' in e for e in errors))
        self.assertFalse(any('unaccounted' in e for e in errors))

    def test_partial_atom_and_64bit_size(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)/'test.mov'
            path.write_bytes(struct.pack('>I4sQ', 1, b'moof', 16) + struct.pack('>I4s', 100, b'mdat'))
            data = atoms(path)
            self.assertEqual(data[0], dict(type='moof', bytes=16))
            self.assertEqual(data[1], dict(type='mdat', partial=True))


if __name__ == '__main__':
    unittest.main()
