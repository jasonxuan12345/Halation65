"""Freeze promoted production helpers against their tested Git source, without network/history."""
import hashlib
from pathlib import Path

EXPECTED = {'pyramidStatistics': '4dfe234f0ea9bb68d1d2c70926cd080daa4d2e5e36782d02104edebda24d54cb', 'pass0APyramid': 'c9e67d904b3b592b6c485311dae58a7e2659170f7f8894e81c5c124b7b5dc603', 'histogramBinFast': 'fd6503cad513258d6b5335d90a0fe8fb1b3048eeb892c4af148524006b8a3b71', 'accumulateSlotUniform': '9d61b500639e7d45ef01922444698c6503c29c2c0fbbeaea9f802426b3b0e511', 'reduceTileCoopGather': '8f9f8b67a12960d8eb0a5ece686a3583b43d77a29a9361137c1f93eb38c5e712', 'pass0APyramidAndHistCoopGather1Bank': '3b7fc164b50a459b85cebbfa2d657776f891d1f447e85e550a23b527a58c71be'}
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
