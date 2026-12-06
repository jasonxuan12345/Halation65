import unittest
from verify_step2_movies import validate_stream, validate_packets, expected_matrix

class Step2MovieInspectorTests(unittest.TestCase):
    def stream(self, bits=10, chroma="center"):
        return dict(codec_name="hevc",width=3840,height=2160,color_primaries="bt709",color_transfer="bt709",
                    color_space="bt709",chroma_location=chroma,pix_fmt="yuv420p10le" if bits==10 else "yuv420p")
    def test_both_depths_and_chroma(self):
        for bits in (8,10):
            for chroma in ("center","left"):
                self.assertEqual(validate_stream(self.stream(bits,chroma),bits,chroma),[])
    def test_srgb_label_fails_8bit(self):
        s=self.stream(8); s["color_transfer"]="iec61966-2-1"
        self.assertTrue(validate_stream(s,8,"center"))
    def test_forced_left_is_not_center_pass(self):
        self.assertTrue(validate_stream(self.stream(chroma="left"),10,"center"))
    def test_wrong_depth_or_rotation_pixels(self):
        self.assertTrue(validate_stream(self.stream(8),10,"center"))
        s=self.stream(); s["width"],s["height"]=2160,3840
        self.assertTrue(validate_stream(s,10,"center"))
    def test_pts_gap_is_valid_vfr(self):
        packets=[dict(pts_time="0",dts_time="0",flags="K_"),dict(pts_time="1.02",dts_time="1.02",flags="__")]
        errors,gap=validate_packets(packets)
        self.assertEqual(errors,[]); self.assertEqual(gap,1.02)
    def test_missing_idr_duplicate_pts_and_bframes(self):
        self.assertTrue(validate_packets([dict(pts_time="0",dts_time="-1",flags="__"),dict(pts_time="0")])[0])
        self.assertTrue(validate_packets([])[0])
    def test_tkhd_translation_is_fixed16(self):
        self.assertEqual(expected_matrix([0,1,-1,0,2160,0]),[0,65536,0,-65536,0,0,2160*65536,0,1<<30])

if __name__ == "__main__": unittest.main()
