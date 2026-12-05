"""Preserve historical conditional-release evidence; this does not rerun device GPU tests."""
import hashlib
import json
from pathlib import Path

root = Path(__file__).resolve().parents[2]
raw = (root / "tests/m2/step3_diagnostics/2/m2_step3_report.json").read_bytes()
assert hashlib.sha256(raw).hexdigest() == "07463b3ebc5a1e26640706fcb070fd695db121e9c55a53efac581d9a9cd9aaca"
diagnostics = json.loads(raw)["synthetic"]["diagnostics"]
cases = diagnostics["cases"]
assert len(cases) == 90 and all(c["passed"] for c in cases)
for case in cases:
    assert case["gpuBins"] == case["cpuBins"] and sum(case["gpuBins"]) == 8_294_400
    assert case["p99Error"] < 0.005
    anchor = next(c for c in cases if c["strategy"] == "orig_873" and c["tier"] == case["tier"] and c["pattern"] == case["pattern"])
    assert case["audit"]["outputSHA256"] == anchor["audit"]["outputSHA256"]
benchmarks = [b for b in diagnostics["benchmarks"] if b["strategy"] == "coop_gather_1bank" and b["histogramEnabled"]]
assert len(benchmarks) == 9
for b in benchmarks:
    times = sorted(b["rawGpuMS"])
    assert len(times) == 120 and min(times) > 0
    # Match TimingDistribution's existing ceil((N-1)*p) percentile definition.
    import math
    assert sum(times) / 120 < 0.45 and times[math.ceil(119*0.5)] < 0.45
    assert times[math.ceil(119*0.95)] < 0.50 and times[math.ceil(119*0.99)] < 0.65
white = next(b for b in benchmarks if b["tier"].startswith("S ") and b["pattern"] == "superwhite")
assert white["rawGpuMS"][111] > 0.575 and not white["strictMaxPassed"]
assert sum(b["strictMaxPassed"] for b in benchmarks) == 8
print("Historical device evidence: 90/90 precision, 9/9 conditional timing; strict 8/9 and sample 111 preserved (not re-executed)")
