# Synthetic HEVC fixture

`synthetic_hevc.mov` contains 60 generated 128x72 color-test frames at30fps,
HEVC Main/8-bit/709, no B-frames, key interval30, no audio or user capture data.
Generated locally with FFmpeg/libx265 testsrc2 for AVAssetWriter passthrough
tail-frame and fragmented-writer crash-recovery tests.
