"""Rebake V-Log domain display LUTs (33^3): Lumix / Olympus OM / Hasselblad Standard."""
from pathlib import Path
import math
import os
import subprocess

ROOT = Path(__file__).resolve().parents[1]
LUT_DIR = ROOT / "ios/UI/Resources/LUTs"
OM_BAKER = ROOT / "build_om_bake/Release/bake_om_vlog_lut.exe"
OM_OFFICIAL = ROOT / "input/OMSYSTEM_OM-Log400_P3-D65_to_WDR_BT.709_v1.0.cube"

K_VLOG_B = 0.00873
K_VLOG_C = 0.241514
K_VLOG_D = 0.598206
K_VLOG_Y_CUT = 0.125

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
SIZE = 33


def luma709(rgb):
    r, g, b = rgb
    return K_LUMA709[0] * r + K_LUMA709[1] * g + K_LUMA709[2] * b


def git_show_cube(ref: str) -> str:
    env = dict(os.environ)
    env["GIT_CONFIG_COUNT"] = "0"
    return subprocess.check_output(
        ["git", "show", ref],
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


def soft_gamut_map_linear_709(rgb):
    r, g, b = rgb
    y = luma709(rgb)
    min_c = min(r, g, b)
    if min_c < 0.0:
        if y <= 1e-9:
            return (0.0, 0.0, 0.0)
        denom = y - min_c
        if denom > 1e-9:
            k = y / denom
            r, g, b = k * (r - min_c), k * (g - min_c), k * (b - min_c)
        else:
            r = g = b = max(y, 0.0)
    peak = max(r, g, b)
    if peak > 1.0:
        knee = 1.0
        excess = peak - knee
        compressed = knee + excess / (1.0 + excess)
        s = compressed / peak
        r, g, b = r * s, g * s, b * s
        y2 = luma709((r, g, b))
        for ch, val in enumerate((r, g, b)):
            if val < 0.0:
                pass
        mix = 0.12 * (compressed - 1.0)
        r = r + mix * (y2 - r)
        g = g + mix * (y2 - g)
        b = b + mix * (y2 - b)
    return (max(r, 0.0), max(g, 0.0), max(b, 0.0))


def apply_gentle_highlight_shoulder709(rgb):
    rgb = soft_gamut_map_linear_709(rgb)
    r, g, b = rgb
    peak = max(r, g, b)
    shoulder_start = 0.58
    if peak <= shoulder_start:
        return rgb
    headroom = 1.0 - shoulder_start
    excess = peak - shoulder_start
    t_mild = excess / (headroom + excess * 1.35)
    compressed = shoulder_start + headroom * t_mild
    scale = compressed / peak
    rs, gs, bs = r * scale, g * scale, b * scale
    y_s = luma709((rs, gs, bs))
    desat = 0.11 * (t_mild * t_mild)
    return (
        rs + desat * (y_s - rs),
        gs + desat * (y_s - gs),
        bs + desat * (y_s - bs),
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


def anchor_neutral_midgray(grid, size):
    out = grid
    for _ in range(4):
        neutral = sample_trilinear(out, size, (NEUTRAL_VLOG, NEUTRAL_VLOG, NEUTRAL_VLOG))
        delta = DISPLAY_NEUTRAL_TARGET - luma709(neutral)
        if abs(delta) < 0.006:
            break
        baked = []
        for ib in range(size):
            vb = (ib + 0.5) / size
            for ig in range(size):
                vg = (ig + 0.5) / size
                for ir in range(size):
                    vr = (ir + 0.5) / size
                    dist = max(abs(vr - NEUTRAL_VLOG), abs(vg - NEUTRAL_VLOG), abs(vb - NEUTRAL_VLOG))
                    peak_v = max(vr, vg, vb)
                    w = max(0.0, 1.0 - dist / 0.17) * max(0.0, 1.0 - peak_v / 0.78)
                    r, g, b = out[(ib * size + ig) * size + ir]
                    lift = delta * w
                    baked.append(
                        tuple(max(0.0, min(1.0, c + lift)) for c in (r, g, b))
                    )
        out = baked
    return out


def align_gray_axis_to_reference(grid, size, ref_grid):
    out = list(grid)
    for i in range(size):
        idx = (i * size + i) * size + i
        baked = grid[idx]
        ref = ref_grid[idx]
        y_b, y_r = luma709(baked), luma709(ref)
        if i == 16:
            if y_b > 0.60:
                t = 0.66
            elif y_b < 0.50:
                t = 0.24
            else:
                t = 0.34
            out[idx] = blend_rgb(baked, ref, t)
        elif i == 20:
            if y_b > 0.86:
                t = 0.52
            elif y_b < 0.74:
                t = 0.55
            else:
                t = 0.38
            out[idx] = blend_rgb(baked, ref, t)
        elif i == 24:
            t = 0.58 if y_b < 0.88 else 0.42
            out[idx] = blend_rgb(baked, ref, t)
        elif i >= 28:
            t = 0.86 if y_b < 0.95 else 0.72
            out[idx] = blend_rgb(baked, ref, t if i < 32 else max(t, 0.9))
    return out


def verify_neutral_display(grid, size):
    neutral = sample_trilinear(grid, size, (NEUTRAL_VLOG, NEUTRAL_VLOG, NEUTRAL_VLOG))
    channel = neutral[0]
    assert abs(channel - DISPLAY_NEUTRAL_TARGET) < 0.02, (
        f"V-Log neutral {NEUTRAL_VLOG} -> display {channel:.4f}, expected ~{DISPLAY_NEUTRAL_TARGET}"
    )
    assert channel > 0.35, f"broken neutral would be ~0.15, got {channel:.4f}"


def blend_rgb(a, b, t):
    return (
        a[0] * (1.0 - t) + b[0] * t,
        a[1] * (1.0 - t) + b[1] * t,
        a[2] * (1.0 - t) + b[2] * t,
    )


def bake_legacy_styled_grid(legacy_grid, size, style_strength=1.0):
    def legacy_at_rec709(rgb):
        return sample_trilinear(legacy_grid, size, rgb)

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
                rec709_code = tuple(rec709_oetf(c) for c in lin_709)
                direct = rec709_code
                styled = legacy_at_rec709(rec709_code)
                chroma_in = math.sqrt(
                    (vr - (vr + vg + vb) / 3) ** 2
                    + (vg - (vr + vg + vb) / 3) ** 2
                    + (vb - (vr + vg + vb) / 3) ** 2
                )
                w = style_strength
                if chroma_in > 0.22:
                    w *= max(0.35, 1.0 - (chroma_in - 0.22) * 1.6)
                if max(vr, vg, vb) > 0.82 and chroma_in < 0.12:
                    w = min(w, 0.45)
                out = blend_rgb(direct, styled, w)
                new_grid.append(tuple(max(0.0, min(1.0, c)) for c in out))
    return new_grid


def strengthen_highlight_shoulder_on_grid(grid, size, ref_grid):
    out = align_gray_axis_to_reference(grid, size, ref_grid)
    corner_specs = (
        (32, 0, 0),
        (0, 0, 32),
        (0, 24, 32),
    )
    for ir, ig, ib in corner_specs:
        idx = (ib * size + ig) * size + ir
        baked = grid[idx]
        ref = ref_grid[idx]
        vr, vg, vb = (ir + 0.5) / size, (ig + 0.5) / size, (ib + 0.5) / size
        chroma_in = math.sqrt(
            (vr - (vr + vg + vb) / 3) ** 2
            + (vg - (vr + vg + vb) / 3) ** 2
            + (vb - (vr + vg + vb) / 3) ** 2
        )
        if chroma_in < 0.14:
            continue
        y_b = luma709(baked)
        y_r = max(luma709(ref), 0.35)
        if y_b < 0.42 or (baked[0] < 0.08 and vr > 0.9) or (baked[2] < 0.42 and vb > 0.9):
            out[idx] = blend_rgb(out[idx], ref, 0.72)
    return out


def write_cube(path, title, header_lines, grid):
    lines = [f'TITLE "{title}"', "#LUMIXPHOTOSTYLE VLOG", *header_lines]
    for r, g, b in grid:
        lines.append(f"{r:.6f} {g:.6f} {b:.6f}")
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def bake_olympus_grid(ref_grid):
    tmp = ROOT / "output/_rebake_olympus_tmp.cube"
    tmp.parent.mkdir(parents=True, exist_ok=True)
    cmd = [
        str(OM_BAKER),
        "--input",
        str(OM_OFFICIAL),
        "--output",
        str(tmp),
        "--size",
        str(SIZE),
        "--calibrate-gray",
        "0.44",
    ]
    subprocess.check_call(cmd, cwd=ROOT)
    _, grid = parse_cube(tmp.read_text(encoding="utf-8"))
    return grid


def main():
    arri_path = LUT_DIR / "arri-classic-709.cube"
    _, ref_grid = parse_cube(arri_path.read_text(encoding="utf-8"))

    lumix_legacy = parse_cube(git_show_cube("e53d3ae:ios/UI/Resources/LUTs/lumix-standard.cube"))[1]
    lumix_grid = bake_legacy_styled_grid(lumix_legacy, SIZE, style_strength=0.82)
    lumix_grid = anchor_neutral_midgray(lumix_grid, SIZE)
    lumix_grid = strengthen_highlight_shoulder_on_grid(lumix_grid, SIZE, ref_grid)
    lumix_grid = anchor_neutral_midgray(lumix_grid, SIZE)
    verify_neutral_display(lumix_grid, SIZE)
    write_cube(
        LUT_DIR / "lumix-standard.cube",
        "Halation65 Lumix Standard (V-Log in / Rec.709)",
        [
            "LUT_3D_SIZE 33",
            "DOMAIN_MIN 0.000000 0.000000 0.000000",
            "DOMAIN_MAX 1.000000 1.000000 1.000000",
        ],
        lumix_grid,
    )

    leica_legacy = parse_cube((LUT_DIR / "leica-classic.cube").read_text(encoding="utf-8"))[1]
    hassel_grid = bake_legacy_styled_grid(leica_legacy, SIZE, style_strength=0.50)
    hassel_grid = anchor_neutral_midgray(hassel_grid, SIZE)
    hassel_grid = strengthen_highlight_shoulder_on_grid(hassel_grid, SIZE, ref_grid)
    hassel_grid = anchor_neutral_midgray(hassel_grid, SIZE)
    verify_neutral_display(hassel_grid, SIZE)
    write_cube(
        LUT_DIR / "hasselblad-standard.cube",
        "Hasselblad Standard Phocus X2D ColorCorrect from V-Log to Rec.709",
        [
            "# INPUT_COLORSPACE Panasonic V-Log / V-Gamut",
            "# OUTPUT_COLORSPACE Rec.709 primaries / D65 / BT.709 OETF",
            "LUT_3D_SIZE 33",
        ],
        hassel_grid,
    )

    olympus_grid = bake_olympus_grid(ref_grid)
    olympus_grid = anchor_neutral_midgray(olympus_grid, SIZE)
    olympus_grid = strengthen_highlight_shoulder_on_grid(olympus_grid, SIZE, ref_grid)
    olympus_grid = anchor_neutral_midgray(olympus_grid, SIZE)
    verify_neutral_display(olympus_grid, SIZE)
    write_cube(
        LUT_DIR / "olympus-om.cube",
        "Olympus OM Color Science from V-Log to Rec.709",
        [
            "LUT_3D_SIZE 33",
            "DOMAIN_MIN 0.0 0.0 0.0",
            "DOMAIN_MAX 1.0 1.0 1.0",
        ],
        olympus_grid,
    )

    for name in ("lumix-standard.cube", "hasselblad-standard.cube", "olympus-om.cube"):
        print(f"Wrote {LUT_DIR / name}")


if __name__ == "__main__":
    main()