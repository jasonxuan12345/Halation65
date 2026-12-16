"""Rebake V-Log domain display LUTs (33^3): Lumix / Olympus OM / Hasselblad Standard."""
from pathlib import Path
import math
import os
import subprocess

ROOT = Path(__file__).resolve().parents[1]
LUT_DIR = ROOT / "ios/UI/Resources/LUTs"
GIT_LEGACY = "a9743fc:ios/UI/Resources/LUTs"

K_LUMA709 = (0.2126390059, 0.7151686788, 0.0721923154)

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


def gray_diagonal_lumas(grid, size):
    return [luma709(grid[(i * size + i) * size + i]) for i in range(size)]


def monotone_luma_curve(y, k):
    if y <= 0.0:
        return 0.0
    return k * y / (1.0 + (k - 1.0) * y)


def solve_k_for_neutral(yn, target):
    t = target
    if yn <= 1e-12 or abs(1.0 - t) < 1e-12:
        return 1.0
    return t * (1.0 - yn) / (yn * (1.0 - t))


def uniform_chroma_gamut_map(rgb):
    y = luma709(rgb)
    gray = (y, y, y)
    dr, dg, db = rgb[0] - y, rgb[1] - y, rgb[2] - y
    if abs(dr) < 1e-12 and abs(dg) < 1e-12 and abs(db) < 1e-12:
        return (max(rgb[0], 0.0), max(rgb[1], 0.0), max(rgb[2], 0.0))

    s_hi = 1.0
    s_lo = 0.0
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
    return (
        max(y + s * dr, 0.0),
        max(y + s * dg, 0.0),
        max(y + s * db, 0.0),
    )


def calibrate_rgb(rgb, k):
    y = luma709(rgb)
    if y <= 1e-12:
        return (0.0, 0.0, 0.0)
    y_new = monotone_luma_curve(y, k)
    scale = y_new / y
    rgb = (rgb[0] * scale, rgb[1] * scale, rgb[2] * scale)
    return uniform_chroma_gamut_map(rgb)


def calibrate_grid(grid, k):
    return [calibrate_rgb(rgb, k) for rgb in grid]


def calibration_k(legacy_grid, size):
    neutral = sample_trilinear(legacy_grid, size, (NEUTRAL_VLOG, NEUTRAL_VLOG, NEUTRAL_VLOG))
    yn = luma709(neutral)
    return solve_k_for_neutral(yn, DISPLAY_NEUTRAL_TARGET)


def chroma_hue_angle(rgb):
    y = luma709(rgb)
    a = rgb[0] - y
    b = rgb[1] - y
    c = rgb[2] - y
    mag = math.sqrt(a * a + b * b + c * c)
    if mag < 1e-5:
        return None
    return math.atan2(b - a, c - b)


def verify_hue_vs_legacy(legacy_grid, baked_grid, size, label):
    k = calibration_k(legacy_grid, size)
    mid = int(NEUTRAL_VLOG * (size - 1))
    offsets = (-2, -1, 1, 2)
    for di in offsets:
        for dj in offsets:
            for dk in offsets:
                if di == dj == dk == 0:
                    continue
                ir = min(size - 1, max(0, mid + di))
                ig = min(size - 1, max(0, mid + dj))
                ib = min(size - 1, max(0, mid + dk))
                vin = ((ir + 0.5) / size, (ig + 0.5) / size, (ib + 0.5) / size)
                spread = max(vin) - min(vin)
                if spread < 0.02 or spread > 0.35:
                    continue
                src = sample_trilinear(legacy_grid, size, vin)
                exp = calibrate_rgb(src, k)
                out = sample_trilinear(baked_grid, size, vin)
                h_exp = chroma_hue_angle(exp)
                h_out = chroma_hue_angle(out)
                if h_exp is None:
                    continue
                dh = abs(h_out - h_exp)
                if dh > math.pi:
                    dh = 2 * math.pi - dh
                assert dh < 0.08, (
                    f"{label}: hue drift {math.degrees(dh):.2f}° at {vin} "
                    f"(src={src}, out={out}, expected={exp})"
                )


def verify_lut_contract(grid, size, label):
    for rgb in grid:
        for c in rgb:
            assert 0.0 <= c <= 1.0, f"{label}: value {c} out of [0,1]"
    ys = gray_diagonal_lumas(grid, size)
    for i in range(len(ys) - 1):
        assert ys[i + 1] + 1e-5 >= ys[i], (
            f"{label}: gray axis non-monotone at {i}: {ys[i]} -> {ys[i+1]}"
        )
    neutral = sample_trilinear(grid, size, (NEUTRAL_VLOG, NEUTRAL_VLOG, NEUTRAL_VLOG))
    y_n = luma709(neutral)
    assert abs(y_n - DISPLAY_NEUTRAL_TARGET) < 0.02, (
        f"{label}: neutral luma {y_n:.4f}, expected ~{DISPLAY_NEUTRAL_TARGET}"
    )
    cast = max(neutral) - min(neutral)
    assert cast < 0.025, f"{label}: neutral color cast {cast:.4f} (rgb={neutral})"


def verify_neutral_display(grid, size):
    neutral = sample_trilinear(grid, size, (NEUTRAL_VLOG, NEUTRAL_VLOG, NEUTRAL_VLOG))
    channel = neutral[0]
    assert abs(channel - DISPLAY_NEUTRAL_TARGET) < 0.02, (
        f"V-Log neutral {NEUTRAL_VLOG} -> display {channel:.4f}, expected ~{DISPLAY_NEUTRAL_TARGET}"
    )
    assert channel > 0.35, f"broken neutral would be ~0.15, got {channel:.4f}"


def write_cube(path, title, header_lines, grid):
    lines = [f'TITLE "{title}"', "#LUMIXPHOTOSTYLE VLOG", *header_lines]
    for r, g, b in grid:
        lines.append(f"{r:.6f} {g:.6f} {b:.6f}")
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def transpose_rb_axes(grid, size):
    """Fix .cube tables stored with R outermost / B innermost back to standard B-outer / R-inner."""
    fixed = [None] * (size ** 3)
    for ib in range(size):
        for ig in range(size):
            for ir in range(size):
                fixed[(ib * size + ig) * size + ir] = grid[(ir * size + ig) * size + ib]
    return fixed


def verify_color_quadrants(grid, size, label):
    red = sample_trilinear(grid, size, (0.55, 0.38, 0.38))
    grn = sample_trilinear(grid, size, (0.38, 0.55, 0.38))
    blu = sample_trilinear(grid, size, (0.38, 0.38, 0.55))
    skin = sample_trilinear(grid, size, (0.52, 0.44, 0.38))
    assert red[0] > red[1] and red[0] > red[2], f"{label}: red quadrant corrupted {red}"
    assert grn[1] > grn[0] and grn[1] > grn[2], f"{label}: green quadrant corrupted {grn}"
    assert blu[2] > blu[0] and blu[2] > blu[1], f"{label}: blue quadrant corrupted {blu}"
    assert skin[0] > skin[1] > skin[2], f"{label}: skin quadrant corrupted {skin}"


def rebake_brand(cube_name: str):
    _, legacy = parse_cube(git_show_cube(f"{GIT_LEGACY}/{cube_name}"))
    if cube_name == "olympus-om.cube":
        legacy = transpose_rb_axes(legacy, SIZE)
    k = calibration_k(legacy, SIZE)
    return calibrate_grid(legacy, k), legacy


def main():
    brands = (
        ("lumix-standard.cube", "Halation65 Lumix Standard (V-Log in / Rec.709)"),
        ("hasselblad-standard.cube", "Hasselblad Standard Phocus X2D ColorCorrect from V-Log to Rec.709"),
        ("olympus-om.cube", "Olympus OM Color Science from V-Log to Rec.709"),
    )
    headers = {
        "lumix-standard.cube": [
            "LUT_3D_SIZE 33",
            "DOMAIN_MIN 0.000000 0.000000 0.000000",
            "DOMAIN_MAX 1.000000 1.000000 1.000000",
        ],
        "hasselblad-standard.cube": [
            "# INPUT_COLORSPACE Panasonic V-Log / V-Gamut",
            "# OUTPUT_COLORSPACE Rec.709 primaries / D65 / BT.709 OETF",
            "LUT_3D_SIZE 33",
        ],
        "olympus-om.cube": [
            "LUT_3D_SIZE 33",
            "DOMAIN_MIN 0.0 0.0 0.0",
            "DOMAIN_MAX 1.0 1.0 1.0",
        ],
    }

    baked = {}
    legacy_by_name = {}
    for cube_name, _ in brands:
        grid, legacy = rebake_brand(cube_name)
        baked[cube_name] = grid
        legacy_by_name[cube_name] = legacy

    lumix_grid = baked["lumix-standard.cube"]
    lumix_b = rebake_brand("lumix-standard.cube")[0]
    assert lumix_grid == lumix_b, "determinism: two bake passes must match"

    labels = {
        "lumix-standard.cube": "lumix",
        "hasselblad-standard.cube": "hasselblad",
        "olympus-om.cube": "olympus",
    }
    for cube_name, grid in baked.items():
        label = labels[cube_name]
        verify_lut_contract(grid, SIZE, label)
        verify_neutral_display(grid, SIZE)
        verify_hue_vs_legacy(legacy_by_name[cube_name], grid, SIZE, label)
        verify_color_quadrants(grid, SIZE, label)

    write_cube(LUT_DIR / "lumix-standard.cube", brands[0][1], headers["lumix-standard.cube"], lumix_grid)
    write_cube(
        LUT_DIR / "hasselblad-standard.cube",
        brands[1][1],
        headers["hasselblad-standard.cube"],
        baked["hasselblad-standard.cube"],
    )
    write_cube(
        LUT_DIR / "olympus-om.cube",
        brands[2][1],
        headers["olympus-om.cube"],
        baked["olympus-om.cube"],
    )

    for name in baked:
        print(f"Wrote {LUT_DIR / name}")


if __name__ == "__main__":
    main()