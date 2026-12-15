"""Rebake lumix-standard.cube: V-Log/V-Gamut domain input -> Rec.709 display (33^3)."""
from pathlib import Path
import math
import os
import subprocess

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "ios/UI/Resources/LUTs/lumix-standard.cube"
GIT_REF = "e53d3ae:ios/UI/Resources/LUTs/lumix-standard.cube"

K_VLOG_B = 0.00873
K_VLOG_C = 0.241514
K_VLOG_D = 0.598206
K_VLOG_Y_CUT = 0.125
K_VLOG_X_CUT = 0.01

MAT_VG_TO_709 = (
    (1.8065758837, -0.6956972741, -0.1108786096),
    (-0.1700903431, 1.3059552161, -0.1358648730),
    (-0.0252057840, -0.1544683294, 1.1796741134),
)

K_LUMA709 = (0.2126390059, 0.7151686788, 0.0721923154)
K709_ALPHA = 1.099
K709_BETA = 0.099
K709_GAMMA = 0.45
K709_LINEAR_CUT = 0.018

NEUTRAL_VLOG = 0.423
DISPLAY_NEUTRAL_TARGET = 0.40901


def load_pristine_rec709_cube_text() -> str:
    env = dict(os.environ)
    env["GIT_CONFIG_COUNT"] = "0"
    return subprocess.check_output(
        ["git", "show", GIT_REF],
        cwd=ROOT,
        env=env,
        text=True,
        encoding="utf-8",
    )


def vlog_to_linear(v):
    if v < K_VLOG_Y_CUT:
        x = (v - 0.125) / 5.6
        return max(x, 0.0)
    return max(10 ** ((v - K_VLOG_D) / K_VLOG_C) - K_VLOG_B, 0.0)


def mat_mul(m, v):
    return (
        m[0][0] * v[0] + m[0][1] * v[1] + m[0][2] * v[2],
        m[1][0] * v[0] + m[1][1] * v[1] + m[1][2] * v[2],
        m[2][0] * v[0] + m[2][1] * v[1] + m[2][2] * v[2],
    )


def rec709_oetf(linear):
    if linear <= 0.0:
        return 0.0
    if linear < K709_LINEAR_CUT:
        return 4.5 * linear
    return K709_ALPHA * (linear ** K709_GAMMA) - K709_BETA


def apply_gentle_highlight_shoulder709(rgb):
    r, g, b = rgb
    min_c = min(r, g, b)
    if min_c < 0.0:
        y = K_LUMA709[0] * r + K_LUMA709[1] * g + K_LUMA709[2] * b
        if y <= 0.0:
            return (0.0, 0.0, 0.0)
        denom = y - min_c
        if denom > 1e-7:
            t = max(0.0, min(1.0, y / denom))
            r = t * (r - min_c)
            g = t * (g - min_c)
            b = t * (b - min_c)
        else:
            r = g = b = y
    peak = max(r, g, b)
    shoulder_start = 0.75
    if peak <= shoulder_start:
        return (max(r, 0.0), max(g, 0.0), max(b, 0.0))
    headroom = 1.0 - shoulder_start
    excess = peak - shoulder_start
    t_mild = excess / (headroom + excess)
    compressed = shoulder_start + headroom * t_mild
    scale = compressed / peak
    rs, gs, bs = r * scale, g * scale, b * scale
    y_s = K_LUMA709[0] * rs + K_LUMA709[1] * gs + K_LUMA709[2] * bs
    desat = 0.16 * (t_mild * t_mild)
    return (
        max(rs + desat * (y_s - rs), 0.0),
        max(gs + desat * (y_s - gs), 0.0),
        max(bs + desat * (y_s - bs), 0.0),
    )


def parse_cube(text):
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

    c000 = at(lo[0], lo[1], lo[2])
    c100 = at(hi[0], lo[1], lo[2])
    c010 = at(lo[0], hi[1], lo[2])
    c110 = at(hi[0], hi[1], lo[2])
    c001 = at(lo[0], lo[1], hi[2])
    c101 = at(hi[0], lo[1], hi[2])
    c011 = at(lo[0], hi[1], hi[2])
    c111 = at(hi[0], hi[1], hi[2])
    out = [0.0, 0.0, 0.0]
    for i in range(3):
        c00 = c000[i] * (1 - f[0]) + c100[i] * f[0]
        c01 = c001[i] * (1 - f[0]) + c101[i] * f[0]
        c10 = c010[i] * (1 - f[0]) + c110[i] * f[0]
        c11 = c011[i] * (1 - f[0]) + c111[i] * f[0]
        c0 = c00 * (1 - f[1]) + c10 * f[1]
        c1 = c01 * (1 - f[1]) + c11 * f[1]
        out[i] = c0 * (1 - f[2]) + c1 * f[2]
    return tuple(max(0.0, min(1.0, c)) for c in out)


def verify_neutral_display(new_grid, size):
    neutral = sample_trilinear(new_grid, size, (NEUTRAL_VLOG, NEUTRAL_VLOG, NEUTRAL_VLOG))
    channel = neutral[0]
    assert abs(channel - DISPLAY_NEUTRAL_TARGET) < 0.02, (
        f"V-Log neutral {NEUTRAL_VLOG} -> display {channel:.4f}, expected ~{DISPLAY_NEUTRAL_TARGET}"
    )
    assert channel > 0.35, f"broken neutral would be ~0.15, got {channel:.4f}"


def main():
    text = load_pristine_rec709_cube_text()
    size, legacy = parse_cube(text)
    assert size == 33

    def legacy_at_rec709(rgb):
        return sample_trilinear(legacy, size, rgb)

    new_grid = []
    for ib in range(size):
        vb = (ib + 0.5) / size
        for ig in range(size):
            vg = (ig + 0.5) / size
            for ir in range(size):
                vr = (ir + 0.5) / size
                lin_vg = (
                    vlog_to_linear(vr),
                    vlog_to_linear(vg),
                    vlog_to_linear(vb),
                )
                lin_709 = mat_mul(MAT_VG_TO_709, lin_vg)
                lin_709 = apply_gentle_highlight_shoulder709(lin_709)
                rec709_code = tuple(rec709_oetf(max(0.0, min(1.0, c))) for c in lin_709)
                out = legacy_at_rec709(rec709_code)
                new_grid.append(out)

    verify_neutral_display(new_grid, size)

    lines = [
        'TITLE "Halation65 Lumix Standard (V-Log in / Rec.709)"',
        "#LUMIXPHOTOSTYLE VLOG",
        "LUT_3D_SIZE 33",
        "DOMAIN_MIN 0.000000 0.000000 0.000000",
        "DOMAIN_MAX 1.000000 1.000000 1.000000",
    ]
    for r, g, b in new_grid:
        lines.append(f"{r:.6f} {g:.6f} {b:.6f}")
    OUT.write_text("\n".join(lines) + "\n", encoding="utf-8")
    neutral = sample_trilinear(new_grid, size, (NEUTRAL_VLOG, NEUTRAL_VLOG, NEUTRAL_VLOG))
    print(f"Wrote {OUT} ({len(new_grid)} nodes); neutral display R={neutral[0]:.5f}")


if __name__ == "__main__":
    main()