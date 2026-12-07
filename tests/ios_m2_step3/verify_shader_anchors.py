"""Freeze promoted production helpers against their tested Git source, without network/history."""
import hashlib
from pathlib import Path

EXPECTED = {'pyramidStatistics': '4dfe234f0ea9bb68d1d2c70926cd080daa4d2e5e36782d02104edebda24d54cb', 'pass0APyramid': 'c9e67d904b3b592b6c485311dae58a7e2659170f7f8894e81c5c124b7b5dc603', 'histogramBinFast': 'fd6503cad513258d6b5335d90a0fe8fb1b3048eeb892c4af148524006b8a3b71', 'accumulateSlotUniform': '9d61b500639e7d45ef01922444698c6503c29c2c0fbbeaea9f802426b3b0e511', 'reduceTileCoopGather': '1e2125c2133b6920d34a51a279275aebe84010e43eac7d03ab6f7a75242fe002', 'pass0APyramidAndHistCoopGather1Bank': 'bbdb691cfa726bc0b6ae8fc92b869c8cdb5697eab8491ef392dc84d776ac63ee'}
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
