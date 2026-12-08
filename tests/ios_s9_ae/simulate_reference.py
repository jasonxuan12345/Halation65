"""Independent Phase 1 equation reference. NOT production Swift/device evidence.

Uses the actual bundled .cube samples and the specified S9 equations. The Swift
host executable in this directory is the production-math counterpart in CI.
"""
import argparse
import csv
import math
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PROFILES = {"hlg": (0.160, 0.76, 1.00), "bt1886": (0.148, 0.72, 0.95), "appleLog": (0.165, 0.90, 1.35)}
checks = 0


def check(condition, label):
    global checks
    checks += 1
    assert condition, label


def cube_sampler(path):
    size, grid = None, []
    lower, upper = (0, 0, 0), (1, 1, 1)
    for raw in path.read_text(encoding="utf-8-sig").splitlines():
        parts = raw.split("#", 1)[0].split()
        if not parts or parts[0] == "TITLE":
            continue
        if parts[0] == "LUT_3D_SIZE":
            size = int(parts[1])
        elif parts[0] == "DOMAIN_MIN":
            lower = tuple(map(float, parts[1:]))
        elif parts[0] == "DOMAIN_MAX":
            upper = tuple(map(float, parts[1:]))
        else:
            grid.append(tuple(map(float, parts)))
    check(size == 33 and len(grid) == size ** 3, "actual bundled 33^3 cube")

    def sample(point):
        pos = [min(1, max(0, (p - lo) / (hi - lo))) * (size - 1) for p, lo, hi in zip(point, lower, upper)]
        low = [int(p) for p in pos]
        high = [min(p + 1, size - 1) for p in low]
        frac = [p - lo for p, lo in zip(pos, low)]
        result = [0.0] * 3
        for corner in range(8):
            coord, weight = [], 1.0
            for axis in range(3):
                upper_half = (corner >> axis) & 1
                coord.append(high[axis] if upper_half else low[axis])
                weight *= frac[axis] if upper_half else 1 - frac[axis]
            r, g, b = coord
            value = grid[(b * size + g) * size + r]
            result = [a + weight * v for a, v in zip(result, value)]
        return result

    return sample


def vintage_bias():
    directory = ROOT / "ios/UI/Resources/LUTs"
    base, look = [cube_sampler(directory / (name + ".cube")) for name in ("soft-neutral", "amber-fade")]
    gains = []
    for gray in (0.50, 0.75):
        color = base([gray] * 3)  # baseStrength=1.0
        out = look(color)
        color = [c + (v - c) * 0.72 for c, v in zip(color, out)]
        y = sum(c * w for c, w in zip(color, (0.2126, 0.7152, 0.0722)))
        gains.append(math.log2(max(1e-6, y) / gray))
    return min(0.15, max(-0.45, -max(gains) - 0.25 * 0.48))


def smooth(a, b, eps, maximum=False):
    return (a + b + (1 if maximum else -1) * math.hypot(a - b, eps)) / 2


def log_luma(value):
    return math.log2(max(value, 1e-12))


def error(scene, mode, bias=0, spot_mean=None):
    p50, p75, p95, p98, _ = scene
    key, ceil95, ceil98 = PROFILES[mode]
    key_log = 0.65 * log_luma(p50) + 0.35 * log_luma(p75)
    if spot_mean is not None:
        key_log = 0.6 * log_luma(spot_mean) + 0.4 * key_log
    ev_key = math.log2(key) + bias - key_log
    ceil = smooth(math.log2(ceil95) + bias - log_luma(p95), math.log2(ceil98) + bias - log_luma(p98), 0.12)
    protect = smooth(ev_key, ceil, 0.14)
    guarded = smooth(protect, ev_key - 1.35, 0.14, maximum=True)
    return smooth(guarded, math.log2(0.032) - log_luma(p50), 0.14, maximum=True)


def step(value, smooth_mode=True, recording=False, dt=1 / 30):
    if abs(value) < (0.03 if smooth_mode else 0.08):
        return 0
    if not smooth_mode:
        return min(0.25, max(-0.25, value))
    clamped_dt = min(0.2, max(1 / 120, dt)) if math.isfinite(dt) else 1 / 30
    abs_error = abs(value)
    if recording:
        tau = 0.25 if abs_error >= 0.8 else (0.42 if abs_error >= 0.4 else 0.65)
        rate_cap = 2.4 if abs_error >= 0.8 else (1.3 if abs_error >= 0.4 else 0.6)
        magnitude = min(abs_error * (1 - math.exp(-clamped_dt / tau)), rate_cap * clamped_dt)
        return math.copysign(magnitude, value)
    tau = 0.12 if abs_error >= 0.8 else 0.22
    rate_cap = 4.0 if abs_error >= 0.8 else 2.2
    alpha = 1 - math.exp(-clamped_dt / tau)
    raw = abs_error * alpha
    max_step = min(rate_cap * clamped_dt, 0.50)
    magnitude = min(max_step, max(min(abs_error, 0.015), raw))
    return math.copysign(magnitude, value)


def scaled(scene, scale):
    return tuple(v * scale for v in scene)


def converge(scene, mode, bias, smooth_mode=True, initial_ev=0):
    scale, previous_step = 2 ** initial_ev, 0
    for _ in range(400):
        change = step(error(scaled(scene, scale), mode, bias), smooth_mode)
        check(change * previous_step >= 0, "reference loop has no sign reversals")
        if change:
            previous_step = change
        scale *= 2 ** change
    check(abs(error(scaled(scene, scale), mode, bias)) < (0.03 if smooth_mode else 0.08), "reference loop converges")
    return scale


def verify_task2_reference():
    """Independent Option A reference, not execution of Swift or Metal."""
    tables = {50: [50, 100, 200, 300, 400, 500, 600, 800, 1000, 1200, 1600, 2000],
              60: [60, 120, 240, 360, 480, 720, 960, 1440, 1920]}
    for hz, table in tables.items():
        for fps in (24, 30, 60):
            default = 1 / (100 if fps == 60 else 50) if hz == 50 else 1 / (120 if fps == 60 else 60)
            cap = 1 / fps
            rungs = [1 / d for d in table + list(range(table[-1] + hz, 20001, hz)) if 1 / d <= default]
            current = (default, 100)
            active = False
            for requested in (default * 1600 * 4, default * 1600 / 4):
                for _ in range(600):
                    seconds, iso = current
                    product = seconds * iso
                    ev = math.log2(requested / product)
                    if active:
                        if requested < default * 1600 * 2 ** -0.15 and product <= default * 1600 * 1.001:
                            active = False
                    elif iso >= 1600 * 0.98 and ev > 0.25 and requested > default * 1600 * 2 ** 0.25:
                        active = True
                    change = step(ev, recording=True)
                    desired = product * 2 ** change
                    if active:
                        new_seconds = min(cap, max(default, desired / 1600))
                    else:
                        new_seconds = next((rung for rung in rungs if rung * 25 <= desired), rungs[-1])
                    new_iso = min(1600, max(25, desired / new_seconds))
                    actual_change = math.log2(new_seconds * new_iso / product)
                    check(abs(actual_change) <= 2.4 / 30 + 1e-12, "reference recording transition never snaps brightness")
                    check(new_seconds <= cap and 25 <= new_iso <= 1600, "reference fallback respects frame/ISO bounds")
                    check(active or new_seconds in rungs, "reference normal auto shutter stays on integer rung")
                    if new_seconds > default:
                        check(active and math.isclose(new_iso, 1600), "reference long shutter requires maxISO fallback")
                    current = (new_seconds, new_iso)
                if requested > default * 1600:
                    check(active and math.isclose(current[0], cap), "reference ultra dark reaches frame cap")
                else:
                    check(not active and current[0] in rungs and current[1] < 1600, "reference recovery restores safe shutter and releases ISO")
                    check(abs(math.log2(requested / (current[0] * current[1]))) < 0.03, "reference recovery converges")
    scene = (0.18, 0.23, 0.50, 0.70, 5)
    for mode in PROFILES:
        check(error(scene, mode, spot_mean=0.08) > error(scene, mode), "reference dark ROI lifts key")
        check(error(scene, mode, spot_mean=0.6) < error(scene, mode), "reference bright ROI lowers key")
        check(math.isclose(error(scaled(scene, 2), mode, spot_mean=0.16), error(scene, mode, spot_mean=0.08) - 1),
              "reference ROI is scale covariant")
        highlights = (0.18, 0.23, 5, 10, 20)
        check(error(highlights, mode, spot_mean=0.08) < error(scene, mode, spot_mean=0.08),
              "reference global highlights constrain ROI lift")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    verify_task2_reference()
    bias = vintage_bias()
    check(-0.45 <= bias < -0.02, "vintage warm sun negative headroom")
    daylight = (0.18, 0.23, 0.50, 0.70, 0.90)
    night = (0.01, 0.02, 0.10, 0.20, 5)
    bright = (0.20, 0.30, 1.2, 1.6, 2)
    backlit = (0.01, 0.03, 20, 60, 100)
    dark_errors = []
    for mode in PROFILES:
        for scene in [(0, 0.001, 0.01, 0.02, 0.05), (-0.05641088, 0.001, 0.01, 0.02, 0.05), (0, 0, 0, 0, 0)]:
            value = error(scene, mode)
            check(math.isfinite(value) and 0 < value < 45, "reference black/negative toe EV is bounded")
            dark_errors.append(value)
        check(-0.8 < error(daylight, mode) < 0.1, "daylight gray anchor")
        check(error(bright, mode) < -0.4, "large highlight brake")
        check(error(night, mode) > 0, "night lift")
        check(error(night, mode) == error(night[:-1] + (0.20,), mode), "point lights ignored")
        for scene in (daylight, night, bright, backlit):
            key = math.log2(PROFILES[mode][0]) - 0.65 * math.log2(scene[0]) - 0.35 * math.log2(scene[1])
            check(error(scene, mode) >= key - 1.35, "backlight pull-down bound")
            check(error(scene, mode) >= math.log2(0.032 / scene[0]), "subject dark floor")
            for ev_bias in (-0.45, 0, 0.15):
                previous = math.inf
                for i in range(-800, 801):
                    ev = i / 40
                    value = error(scaled(scene, 2 ** ev), mode, ev_bias)
                    check(value < previous, "reference strict monotonicity")
                    check(abs(value - error(scene, mode, ev_bias) + ev) < 1e-10, "reference scale covariance")
                    previous = value
                for smooth_mode in (False, True):
                    for initial_ev in (-6, 0, 6):
                        converge(scene, mode, ev_bias, smooth_mode, initial_ev)
    fields = ["evidence", "mode", "scene", "lut_bias_ev", "L_p50", "L_p95", "L_p98", "p50_relative_18pct_ev", "exposure_change_ev", "residual_ev"]
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open("w", newline="", encoding="utf-8") as stream:
        writer = csv.writer(stream)
        writer.writerow(fields)
        for mode in ("hlg", "appleLog"):
            for name, scene, ev_bias in [("daylight", daylight, 0), ("point_light_night", night, 0),
                                         ("area_highlights", bright, 0), ("vintage_warm_sun", daylight, bias)]:
                scale = converge(scene, mode, ev_bias)
                p50, _, p95, p98, _ = scaled(scene, scale)
                row = ["Python equation reference (not Swift/device)", mode, name] + [round(v, 8) for v in
                       (ev_bias, p50, p95, p98, math.log2(p50 / 0.18), math.log2(scale), error(scaled(scene, scale), mode, ev_bias))]
                writer.writerow(row)
                print(",".join(map(str, row[1:])))
    print(f"Python equation reference PASS {checks} checks; NOT production Swift/device evidence")
    print(f"black/negative toe reference EV range=[{min(dark_errors):.8f}, {max(dark_errors):.8f}] (log floor=1e-12)")
    print(f"vintage warm sun LUT bias EV={bias:.8f}; base=1.0 look=0.72 halation=0.48")
    print(f"CSV: {args.output}")


if __name__ == "__main__":
    main()
