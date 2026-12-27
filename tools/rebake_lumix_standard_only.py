"""Rebake lumix-standard.cube (33^3 V-Log) from clean Rec.709 source at git 0cc222d only."""
from __future__ import annotations

import argparse
import hashlib
import math
import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LUT_DIR = ROOT / "ios/UI/Resources/LUTs"
OUT_CUBE = LUT_DIR / "lumix-standard.cube"
GIT_REC709_SOURCE = "0cc222d:ios/UI/Resources/LUTs/lumix-standard.cube"
PROTECTED_CUBES = ("olympus-om.cube", "hasselblad-standard.cube")

K_LUMA709 = (0.2126390059, 0.7151686788, 0.0721923154)
K_BT2020 = (0.2627, 0.6780, 0.0593)
NEUTRAL_VLOG = 0.4233
DISPLAY_NEUTRAL_TARGET = 0.40901
SIZE = 33
MAX_REV_EPS = 1.0 / 876.0

MAT_VG_TO_709 = (
    (1.8065758837, -0.6956972741, -0.1108786096),
    (-0.1700903431, 1.3059552161, -0.1358648730),
    (-0.0252057840, -0.1544683294, 1.1796741134),
)

MAT_2020_TO_VG = (
    (0.9298549537, 0.0123657553, 0.0577792909),
    (0.0265632000, 0.8721362441, 0.1013005559),
    (0.0079599381, 0.0292031662, 0.9628368958),
)


def luma709(rgb):
    return K_LUMA709[0] * rgb[0] + K_LUMA709[1] * rgb[1] + K_LUMA709[2] * rgb[2]


def luma2020(rgb):
    return K_BT2020[0] * rgb[0] + K_BT2020[1] * rgb[1] + K_BT2020[2] * rgb[2]


def mat3_mul_row(m, rgb):
    return (
        m[0][0] * rgb[0] + m[0][1] * rgb[1] + m[0][2] * rgb[2],
        m[1][0] * rgb[0] + m[1][1] * rgb[1] + m[1][2] * rgb[2],
        m[2][0] * rgb[0] + m[2][1] * rgb[1] + m[2][2] * rgb[2],
    )


def git_show_cube(ref: str) -> str:
    env = dict(os.environ)
    env["GIT_CONFIG_COUNT"] = "0"
    return subprocess.check_output(
        ["git", "show", ref], cwd=ROOT, env=env, text=True, encoding="utf-8",
    )


def parse_cube(text: str):
    size = None
    grid = []
    for raw in text.splitlines():
        line = raw.split("#", 1)[0].strip()
        if not line:
            continue
        if line.startswith("LUT_3D_SIZE"):
            size = int(line.split()[-1])
        elif line[0].isdigit() or line[0] == "-":
            parts = line.split()
            if len(parts) >= 3:
                grid.append(tuple(float(x) for x in parts[:3]))
    assert size and len(grid) == size ** 3
    return size, grid


def sample_trilinear(grid, size, p):
    p = tuple(max(0.0, min(1.0, c)) for c in p)
    scaled = [c * (size - 1) for c in p]
    lo = [int(math.floor(c)) for c in scaled]
    hi = [min(l + 1, size - 1) for l in lo]
    f = [scaled[i] - lo[i] for i in range(3)]

    def at(ir, ig, ib):
        return grid[(ib * size + ig) * size + ir]

    corners = [
        at(lo[0], lo[1], lo[2]), at(hi[0], lo[1], lo[2]),
        at(lo[0], hi[1], lo[2]), at(hi[0], hi[1], lo[2]),
        at(lo[0], lo[1], hi[2]), at(hi[0], lo[1], hi[2]),
        at(lo[0], hi[1], hi[2]), at(hi[0], hi[1], hi[2]),
    ]
    out = [0.0, 0.0, 0.0]
    for i in range(3):
        c00 = corners[0][i] * (1 - f[0]) + corners[1][i] * f[0]
        c01 = corners[4][i] * (1 - f[0]) + corners[5][i] * f[0]
        c10 = corners[2][i] * (1 - f[0]) + corners[3][i] * f[0]
        c11 = corners[6][i] * (1 - f[0]) + corners[7][i] * f[0]
        c0 = c00 * (1 - f[1]) + c10 * f[1]
        c1 = c01 * (1 - f[1]) + c11 * f[1]
        out[i] = c0 * (1 - f[2]) + c1 * f[2]
    return tuple(max(0.0, min(1.0, c)) for c in out)


def vlog_eotf(y: float) -> float:
    cut2 = 0.181
    b = 0.00873
    c = 0.241514
    d = 0.598206
    if y <= cut2:
        return (y - 0.125) / 5.6
    return 10.0 ** ((y - d) / c) - b


def vlog_oetf(x: float) -> float:
    cut1 = 0.01
    b = 0.00873
    c = 0.241514
    d = 0.598206
    x = max(x, 0.0)
    if x < cut1:
        return 5.6 * x + 0.125
    return c * math.log10(x + b) + d


def rec709_oetf(x: float) -> float:
    x = max(x, 0.0)
    return 4.5 * x if x < 0.018 else 1.099 * (x ** 0.45) - 0.099


def rgc_compress_channel(dist, th, lim, power):
    if dist <= th:
        return dist
    rng = max(lim - th, 1e-4)
    t_norm = min(max((1.0 - th) / rng, 1e-4), 0.9999)
    s = rng / ((t_norm ** (-power) - 1.0) ** (1.0 / power))
    nd = (dist - th) / max(s, 1e-4)
    return th + s * nd / ((1.0 + nd ** power) ** (1.0 / power))


def apply_lightweight_aces_rgc(rgb):
    ach = max(rgb)
    if ach <= 1e-6:
        return tuple(max(c, 0.0) for c in rgb)
    inv_a = 1.0 / ach
    d = tuple((ach - c) * inv_a for c in rgb)
    th = (0.815, 0.803, 0.880)
    lim = (1.350, 1.350, 1.400)
    power = 1.20
    dc = tuple(
        rgc_compress_channel(d[i], th[i], lim[i], power) for i in range(3)
    )
    return tuple(max(ach * (1.0 - dc[i]), 0.0) for i in range(3))


def linear_bt2020_to_vgamut(rgb):
    lin = mat3_mul_row(MAT_2020_TO_VG, rgb)
    return apply_lightweight_aces_rgc(lin)


def uniform_chroma_gamut_map(rgb):
    y = luma709(rgb)
    dr, dg, db = rgb[0] - y, rgb[1] - y, rgb[2] - y
    if abs(dr) < 1e-12 and abs(dg) < 1e-12 and abs(db) < 1e-12:
        return tuple(max(c, 0.0) for c in rgb)
    s_lo, s_hi = 0.0, 1.0
    for _ in range(24):
        s = 0.5 * (s_lo + s_hi)
        r = y + s * dr
        g = y + s * dg
        b = y + s * db
        if min(r, g, b) >= 0.0 and max(r, g, b) <= 1.0:
            s_lo = s
        else:
            s_hi = s
    s = s_lo
    return (max(y + s * dr, 0.0), max(y + s * dg, 0.0), max(y + s * db, 0.0))


def apply_linear_highlight_shoulder(rgb):
    y = luma709(rgb)
    if y <= 0.92:
        return rgb
    knee = 0.92
    span = 0.55
    y_new = knee + span * math.tanh((y - knee) / span)
    if y <= 1e-12:
        return rgb
    scale = y_new / y
    mapped = (rgb[0] * scale, rgb[1] * scale, rgb[2] * scale)
    return uniform_chroma_gamut_map(mapped)


def monotone_luma_curve(y, k):
    if y <= 0.0:
        return 0.0
    return k * y / (1.0 + (k - 1.0) * y)


def solve_k_for_neutral(yn, target):
    t = target
    if yn <= 1e-12 or abs(1.0 - t) < 1e-12:
        return 1.0
    return t * (1.0 - yn) / (yn * (1.0 - t))


def calibrate_rgb(rgb, k):
    y = luma709(rgb)
    if y <= 1e-12:
        return (0.0, 0.0, 0.0)
    y_new = monotone_luma_curve(y, k)
    scale = y_new / y
    scaled = (rgb[0] * scale, rgb[1] * scale, rgb[2] * scale)
    mapped = uniform_chroma_gamut_map(scaled)
    return tuple(min(1.0, max(0.0, c)) for c in mapped)


def calibrate_grid(grid, k):
    return [calibrate_rgb(rgb, k) for rgb in grid]


def calibration_k(grid, size):
    neutral = sample_trilinear(grid, size, (NEUTRAL_VLOG, NEUTRAL_VLOG, NEUTRAL_VLOG))
    return solve_k_for_neutral(luma709(neutral), DISPLAY_NEUTRAL_TARGET)


def rebake_grid(source_grid, source_size):
    baked = []
    denom = float(SIZE - 1)
    for ib in range(SIZE):
        vb = ib / denom
        for ig in range(SIZE):
            vg = ig / denom
            for ir in range(SIZE):
                vr = ir / denom
                lin_v = (vlog_eotf(vr), vlog_eotf(vg), vlog_eotf(vb))
                lin_709 = mat3_mul_row(MAT_VG_TO_709, lin_v)
                lin_709 = apply_linear_highlight_shoulder(lin_709)
                rec_signal = tuple(rec709_oetf(c) for c in lin_709)
                baked.append(sample_trilinear(source_grid, source_size, rec_signal))
    k = calibration_k(baked, SIZE)
    return calibrate_grid(baked, k)


def write_cube(path: Path, grid):
    header = [
        'TITLE "Halation65 Lumix Standard (V-Log in / Rec.709)"',
        "#LUMIXPHOTOSTYLE VLOG",
        "LUT_3D_SIZE 33",
        "DOMAIN_MIN 0.000000 0.000000 0.000000",
        "DOMAIN_MAX 1.000000 1.000000 1.000000",
    ]
    lines = header[:]
    for r, g, b in grid:
        lines.append(f"{r:.6f} {g:.6f} {b:.6f}")
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    h.update(path.read_bytes())
    return h.hexdigest()


def assert_protected_cubes_unchanged(before: dict[str, str]):
    for name in PROTECTED_CUBES:
        path = LUT_DIR / name
        assert sha256_file(path) == before[name], f"{name} SHA256 changed"


def hlg_inverse_oetf(e):
    a, b, c = 0.17883277, 0.28466892, 0.55991073
    e = max(e, 0.0)
    if e <= 0.5:
        return (e * e) / 3.0
    return (math.exp((e - c) / a) + b) / 12.0


def decode_tier_a_hlg(hlg_rgb):
    e = tuple(hlg_inverse_oetf(c) for c in hlg_rgb)
    y_s = max(luma2020(e), 1e-6)
    inv_oetf = y_s ** (-1.0 / 6.0)
    scene = tuple(c * inv_oetf * 1.427546 for c in e)
    y_lin = max(luma2020(scene), 1e-5)
    hi_gate = smoothstep(1.0, 4.5, y_lin)
    desat = hi_gate * 0.28
    return tuple(max(scene[i] * (1.0 - desat) + y_lin * desat, 0.0) for i in range(3))


def smoothstep(edge0, edge1, x):
    t = max(0.0, min(1.0, (x - edge0) / (edge1 - edge0)))
    return t * t * (3.0 - 2.0 * t)


def encode_linear_vgamut_to_vlog(linear_vg):
    return tuple(min(1.0, max(0.0, vlog_oetf(c))) for c in linear_vg)


def finish_sdr_signal(rgb):
    color = [max(0.0, min(32.0, c)) for c in rgb]
    peak = max(color)
    knee, span = 0.85, 0.15
    compressed = min(peak, knee) + span * math.tanh(max(peak - knee, 0.0) / span)
    scale = compressed / max(peak, 1e-4)
    return tuple(max(0.0, min(1.0, c * scale)) for c in color)


def chroma_mag(rgb):
    y = luma709(rgb)
    return math.sqrt(sum((c - y) ** 2 for c in rgb))


def pipeline_hlg_to_sdr(hlg_rgb, lut_grid):
    scene = decode_tier_a_hlg(hlg_rgb)
    vgamut = linear_bt2020_to_vgamut(scene)
    vlog = encode_linear_vgamut_to_vlog(vgamut)
    lut_out = sample_trilinear(lut_grid, SIZE, vlog)
    return finish_sdr_signal(lut_out)


def hlg_codes_877():
    codes = []
    for code in range(64, 941):
        codes.append(code / 1023.0)
    return codes


def verify_l1(grid):
    for rgb in grid:
        for c in rgb:
            assert 0.0 <= c <= 1.0, f"L1: node out of range {c}"
    for i in range(SIZE - 1):
        y0 = luma709(grid[(i * SIZE + i) * SIZE + i])
        y1 = luma709(grid[((i + 1) * SIZE + (i + 1)) * SIZE + (i + 1)])
        assert y1 + 1e-5 >= y0, f"L1: gray axis inversion at {i}: {y0}->{y1}"
    neutral = sample_trilinear(grid, SIZE, (NEUTRAL_VLOG, NEUTRAL_VLOG, NEUTRAL_VLOG))
    yn = luma709(neutral)
    assert abs(yn - DISPLAY_NEUTRAL_TARGET) < 0.004, f"L1: neutral Y {yn:.4f}"
    assert max(neutral) - min(neutral) < 0.025, f"L1: neutral cast {neutral}"


def max_luma_reversal(lumas):
    rev = 0.0
    for i in range(len(lumas) - 1):
        rev = max(rev, lumas[i] - lumas[i + 1])
    return rev


def verify_l2(grid):
    gray_lumas = []
    for y_code in hlg_codes_877():
        hlg = (y_code, y_code, y_code)
        out = pipeline_hlg_to_sdr(hlg, grid)
        gray_lumas.append(luma709(out))

    rev = max_luma_reversal(gray_lumas)
    assert rev <= MAX_REV_EPS + 1e-6, f"L2: neutral gray reversal {rev:.6f} > {MAX_REV_EPS}"

    dense_lumas = []
    for i in range(4001):
        t = i / 4000.0
        y_code = (64.0 + (940.0 - 64.0) * t) / 1023.0
        out = pipeline_hlg_to_sdr((y_code, y_code, y_code), grid)
        dense_lumas.append(luma709(out))
    assert max_luma_reversal(dense_lumas) <= MAX_REV_EPS + 1e-6, "L2: dense gray reversal"

    mid = pipeline_hlg_to_sdr((0.5, 0.5, 0.5), grid)
    ym = luma709(mid)
    assert 0.404 <= ym <= 0.415, f"L2: 18% gray Y {ym:.4f}"

    hi = [pipeline_hlg_to_sdr((c, c, c), grid) for c in hlg_codes_877() if c >= 0.85]
    hi_y = [luma709(x) for x in hi]
    flat = 0
    for i in range(len(hi_y) - 1):
        if hi_y[i + 1] <= hi_y[i] + 1e-5:
            flat += 1
        else:
            flat = 0
        assert flat < 8, "L2: highlight plateau"

    rays = (
        ("cold_white", (0.90, 0.92, 1.00)),
        ("warm_white", (1.00, 0.96, 0.88)),
        ("light_blue", (0.78, 0.88, 1.00)),
        ("warm_lamp", (1.00, 0.82, 0.55)),
    )
    for name, base in rays:
        lumas = []
        chromas = []
        for i in range(4001):
            t = i / 4000.0
            hlg = tuple(base[j] * (0.55 + 0.45 * t) for j in range(3))
            hlg = tuple(min(1.0, max(0.0, c)) for c in hlg)
            out = pipeline_hlg_to_sdr(hlg, grid)
            lumas.append(luma709(out))
            chromas.append(chroma_mag(out))
        assert max_luma_reversal(lumas) <= MAX_REV_EPS + 2e-4, f"L2: {name} reversal"
        peak_chroma = max(chromas[int(0.6 * len(chromas)) :])
        assert peak_chroma > 0.002, f"L2: {name} lost chroma ({peak_chroma})"

    blue_corner = sample_trilinear(grid, SIZE, (0.04, 0.04, 0.96))
    assert blue_corner[2] > blue_corner[0] + 0.02, f"L2: blue corner collapse {blue_corner}"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--verify", action="store_true", help="Run L1+L2 after rebake (default on)")
    args = parser.parse_args()

    before_hashes = {name: sha256_file(LUT_DIR / name) for name in PROTECTED_CUBES}

    _, source = parse_cube(git_show_cube(GIT_REC709_SOURCE))
    grid_a = rebake_grid(source, SIZE)
    grid_b = rebake_grid(source, SIZE)
    assert grid_a == grid_b, "determinism failed"

    verify_l1(grid_a)
    verify_l2(grid_a)

    write_cube(OUT_CUBE, grid_a)
    assert_protected_cubes_unchanged(before_hashes)

    print(f"L1+L2 PASS; wrote {OUT_CUBE}")
    return 0


if __name__ == "__main__":
    sys.exit(main())