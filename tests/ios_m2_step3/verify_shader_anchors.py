"""Freeze diagnostic anchors against their tested Git source, without network/history."""
import hashlib
from pathlib import Path

EXPECTED = {'pyramidAndHistogram': 'eaf5268f801582debc12a6778f52a20809dfa490b78a0c5476d6a95c780ee84a', 'pyramidStatistics': '4dfe234f0ea9bb68d1d2c70926cd080daa4d2e5e36782d02104edebda24d54cb', 'histogramBin': '4ea782f4b2421a9d606100d8a04a715d5bd99655a14ec545b3a3490a4c0704e2', 'pass0APyramid': 'c9e67d904b3b592b6c485311dae58a7e2659170f7f8894e81c5c124b7b5dc603', 'pass0APyramidAndHistOrig873': '8119ba5524e11bc1fea86eaa6f9f4f9f98c842128aed9ff18ad6f63f852e00d7'}
source = (Path(__file__).resolve().parents[2] / "ios/Renderer/Shaders/Pass0PyramidAndHist.metal").read_text(encoding="utf-8")
for name, expected in EXPECTED.items():
    start = source.index(name + "(")
    start = source.rfind("\n", 0, start) + 1
    brace = source.index("{", start)
    level, end = 1, brace + 1
    while level:
        level += (source[end] == "{") - (source[end] == "}")
        end += 1
    actual = hashlib.sha256(source[start:end].encode()).hexdigest()
    assert actual == expected, f"Frozen GPU anchor changed: {name}"
print(f"M2 Step 3: {len(EXPECTED)} exact Shader source anchors PASS")
