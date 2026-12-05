import struct
import unittest
from verify_batch3_movie import boxes, inspect_atoms


def atom(kind, payload):
    return struct.pack(">I4s", len(payload) + 8, kind) + payload


class MovieAtomTests(unittest.TestCase):
    def test_nested_colr_and_portrait_matrix(self):
        matrix = [0, 65536, 0, -65536, 0, 0, 2160 * 65536, 0, 1 << 30]
        tkhd = atom(b"tkhd", bytes(40) + struct.pack(">9i2I", *matrix, 3840 << 16, 2160 << 16))
        color = atom(b"colr", b"nclc" + struct.pack(">3H", 1, 13, 1))
        entry = atom(b"hvc1", bytes(78) + color)
        stsd = atom(b"stsd", bytes(4) + struct.pack(">I", 1) + entry)
        handler = atom(b"hdlr", bytes(8) + b"vide")
        data_handler = atom(b"hdlr", bytes(8) + b"alis")
        movie = atom(b"moov", atom(b"trak", tkhd + atom(b"mdia", handler + atom(b"minf", data_handler + atom(b"stbl", stsd)))))
        track = inspect_atoms(movie)[0]
        self.assertEqual(track["colr"][0]["transfer"], 13)
        self.assertEqual(track["matrixRaw"], matrix)
        self.assertEqual(track["handler"], "vide")

    def test_extended_size_and_to_eof(self):
        data = struct.pack(">I4sQ", 1, b"free", 19) + b"abc" + struct.pack(">I4s", 0, b"mdat") + b"xyz"
        self.assertEqual([(k, data[a:b]) for k, a, b in boxes(data)], [(b"free", b"abc"), (b"mdat", b"xyz")])

    def test_reject_truncated_and_overflow(self):
        for data in [b"x", struct.pack(">I4s", 1, b"free"), struct.pack(">I4s", 100, b"moov"), struct.pack(">I4s", 4, b"free")]:
            with self.subTest(data=data), self.assertRaises(ValueError):
                list(boxes(data))

    def test_reject_bad_sample_count(self):
        with self.assertRaises(ValueError):
            inspect_atoms(atom(b"moov", atom(b"stsd", bytes(4) + struct.pack(">I", 1))))

    def test_optional_visual_sample_terminator(self):
        color = atom(b"colr", b"nclc" + struct.pack(">3H", 1, 1, 1))
        for suffix in (b"", bytes(4)):
            entry = atom(b"hvc1", bytes(78) + color + suffix)
            stsd = atom(b"stsd", bytes(4) + struct.pack(">I", 1) + entry)
            track = inspect_atoms(atom(b"moov", atom(b"trak", stsd)))[0]
            self.assertEqual(track["colr"][0]["transfer"], 1)
        # Permit the terminator only inside a visual sample description, and
        # reject partial, nonzero or oversized markers.
        for suffix in (bytes(3), bytes(5), b"\0\0\0\1"):
            entry = atom(b"hvc1", bytes(78) + color + suffix)
            stsd = atom(b"stsd", bytes(4) + struct.pack(">I", 1) + entry)
            with self.subTest(suffix=suffix), self.assertRaises(ValueError):
                inspect_atoms(atom(b"moov", atom(b"trak", stsd)))
        with self.assertRaises(ValueError):
            list(boxes(bytes(4)))


if __name__ == "__main__":
    unittest.main()
