#!/usr/bin/env node
/**
 * Generate Halation65 built-in 33^3 Rec.709 .cube 3D LUTs.
 *
 * All LUTs are original mathematical film-inspired Rec.709 transforms designed
 * for Halation65's dual-LUT pipeline (Base + Look) and optical texture stage.
 */

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const SIZE = 33;
const __dirname = path.dirname(fileURLToPath(import.meta.url));
const OUT_DIR = path.resolve(__dirname, "..", "ios", "UI", "Resources", "LUTs");

const clamp = (v, lo = 0, hi = 1) => (v < lo ? lo : v > hi ? hi : v);
const lerp = (a, b, t) => a + (b - a) * t;

function smoothstep(e0, e1, x) {
  const t = clamp((x - e0) / (e1 - e0));
  return t * t * (3 - 2 * t);
}

const luma709 = (r, g, b) => 0.2126 * r + 0.7152 * g + 0.0722 * b;

function rgbToHsv(r, g, b) {
  const mx = Math.max(r, g, b);
  const mn = Math.min(r, g, b);
  const d = mx - mn;
  let h = 0;
  if (d >= 1e-7) {
    if (mx === r) h = (((g - b) / d) % 6 + 6) % 6;
    else if (mx === g) h = (b - r) / d + 2;
    else h = (r - g) / d + 4;
  }
  h *= 60;
  const s = mx < 1e-7 ? 0 : d / mx;
  return [h, s, mx];
}

function hsvToRgb(h, s, v) {
  h = ((h % 360) + 360) % 360;
  const c = v * s;
  const x = c * (1 - Math.abs(((h / 60) % 2) - 1));
  const m = v - c;
  let r = 0, g = 0, b = 0;
  if (h < 60) [r, g, b] = [c, x, 0];
  else if (h < 120) [r, g, b] = [x, c, 0];
  else if (h < 180) [r, g, b] = [0, c, x];
  else if (h < 240) [r, g, b] = [0, x, c];
  else if (h < 300) [r, g, b] = [x, 0, c];
  else [r, g, b] = [c, 0, x];
  return [r + m, g + m, b + m];
}

function hueWeight(h, center, halfWidth) {
  const diff = Math.abs((((h - center + 180) % 360) + 360) % 360 - 180);
  if (diff >= halfWidth) return 0;
  const t = 1 - diff / halfWidth;
  return t * t * (3 - 2 * t);
}

function filmicSCurve(x, { contrast = 0, toeLift = 0, shoulderCompress = 0, pivot = 0.45 } = {}) {
  x = clamp(x);
  let y = x;
  if (contrast !== 0) {
    const s = x * x * (3 - 2 * x);
    y = lerp(x, s, contrast);
    if (pivot !== 0.5) {
      y += (0.5 - pivot) * contrast * 0.25 * Math.sin(Math.PI * x);
    }
  }
  if (shoulderCompress > 0) {
    const hi = smoothstep(0.55, 1, y);
    y -= shoulderCompress * hi * (y - 0.55) * 0.5;
  }
  if (toeLift > 0) {
    y = toeLift + y * (1 - toeLift);
  }
  return clamp(y);
}

function adjustSaturation(r, g, b, scale, vibranceProtect = 0) {
  const y = luma709(r, g, b);
  let eff = scale;
  if (vibranceProtect !== 0) {
    const [, s] = rgbToHsv(r, g, b);
    eff = lerp(scale, 1, vibranceProtect * s);
  }
  return [y + (r - y) * eff, y + (g - y) * eff, y + (b - y) * eff];
}

function splitTone(r, g, b, { shadow, highlight, midtone = [0, 0, 0], skinProtect = 0.5 }) {
  const y = luma709(r, g, b);
  const [h, s] = rgbToHsv(r, g, b);
  const skin = hueWeight(h, 26, 26) * smoothstep(0.08, 0.35, s) * smoothstep(0.18, 0.45, y);
  const keep = 1 - skinProtect * skin;

  const wSh = (1 - smoothstep(0, 0.52, y)) * smoothstep(0, 0.08, y);
  const wHi = smoothstep(0.45, 0.95, y) * (1 - 0.4 * smoothstep(0.92, 1, y));
  const wMid = 4 * y * (1 - y);

  return [
    r + (shadow[0] * wSh + highlight[0] * wHi + midtone[0] * wMid) * keep,
    g + (shadow[1] * wSh + highlight[1] * wHi + midtone[1] * wMid) * keep,
    b + (shadow[2] * wSh + highlight[2] * wHi + midtone[2] * wMid) * keep,
  ];
}

function shiftHueSat(r, g, b, { center, halfWidth, hueDelta = 0, satScale = 1, valScale = 1 }) {
  const [h, s, v] = rgbToHsv(r, g, b);
  const w = hueWeight(h, center, halfWidth) * smoothstep(0.05, 0.25, s);
  if (w <= 1e-6) return [r, g, b];
  const nh = (((h + hueDelta * w) % 360) + 360) % 360;
  const ns = clamp(s * lerp(1, satScale, w));
  const nv = clamp(v * lerp(1, valScale, w));
  return hsvToRgb(nh, ns, nv);
}

// ---------------------------------------------------------------------------
// Built-in Base LUTs (.base)
// ---------------------------------------------------------------------------

function baseSoftNeutral(r, g, b) {
  const curve = { contrast: -0.06, toeLift: 0.016, shoulderCompress: 0.14 };
  r = filmicSCurve(r, curve);
  g = filmicSCurve(g, curve);
  b = filmicSCurve(b, curve);
  [r, g, b] = adjustSaturation(r, g, b, 0.94, 0.25);
  [r, g, b] = splitTone(r, g, b, {
    shadow: [-0.004, 0.001, 0.005],
    highlight: [0.006, 0.003, -0.004],
    skinProtect: 0.65,
  });
  return [clamp(r), clamp(g), clamp(b)];
}

function baseCinema2383(r, g, b) {
  const curve = { contrast: 0.20, toeLift: 0.008, shoulderCompress: 0.18, pivot: 0.46 };
  r = filmicSCurve(r, curve);
  g = filmicSCurve(g, curve);
  b = filmicSCurve(b, curve);
  [r, g, b] = shiftHueSat(r, g, b, { center: 120, halfWidth: 45, hueDelta: 8, satScale: 0.88, valScale: 0.96 });
  [r, g, b] = shiftHueSat(r, g, b, { center: 215, halfWidth: 45, hueDelta: -6, satScale: 0.94, valScale: 0.95 });
  [r, g, b] = shiftHueSat(r, g, b, { center: 5, halfWidth: 25, hueDelta: 3, satScale: 1.06, valScale: 0.98 });
  [r, g, b] = splitTone(r, g, b, {
    shadow: [-0.016, 0.004, 0.018],
    highlight: [0.015, 0.006, -0.014],
    skinProtect: 0.60,
  });
  return [clamp(r), clamp(g), clamp(b)];
}

function baseClassicNeg(r, g, b) {
  const curve = { contrast: 0.14, toeLift: 0.014, shoulderCompress: 0.20, pivot: 0.44 };
  r = filmicSCurve(r, curve);
  g = filmicSCurve(g, curve);
  b = filmicSCurve(b, curve);
  [r, g, b] = shiftHueSat(r, g, b, { center: 110, halfWidth: 50, hueDelta: 14, satScale: 0.76, valScale: 0.93 });
  [r, g, b] = shiftHueSat(r, g, b, { center: 210, halfWidth: 45, hueDelta: -10, satScale: 0.84, valScale: 0.96 });
  [r, g, b] = shiftHueSat(r, g, b, { center: 8, halfWidth: 26, hueDelta: 5, satScale: 0.96, valScale: 0.96 });
  [r, g, b] = adjustSaturation(r, g, b, 0.90);
  [r, g, b] = splitTone(r, g, b, {
    shadow: [-0.012, 0.006, 0.008],
    highlight: [0.012, 0.006, -0.008],
    midtone: [0.004, -0.002, -0.003],
    skinProtect: 0.70,
  });
  return [clamp(r), clamp(g), clamp(b)];
}

function baseMono(r, g, b) {
  let y = 0.34 * r + 0.56 * g + 0.10 * b;
  y = filmicSCurve(y, { contrast: 0.24, toeLift: 0.010, shoulderCompress: 0.16, pivot: 0.46 });
  return [y, y, y];
}

// ---------------------------------------------------------------------------
// Built-in Look LUTs (.look)
// ---------------------------------------------------------------------------

function lookAmberFade(r, g, b) {
  r = filmicSCurve(r, { contrast: -0.04, toeLift: 0.026, shoulderCompress: 0.12 });
  g = filmicSCurve(g, { contrast: -0.04, toeLift: 0.022, shoulderCompress: 0.12 });
  b = filmicSCurve(b, { contrast: -0.04, toeLift: 0.018, shoulderCompress: 0.12 });
  [r, g, b] = shiftHueSat(r, g, b, { center: 115, halfWidth: 45, hueDelta: -10, satScale: 0.84, valScale: 0.96 });
  [r, g, b] = shiftHueSat(r, g, b, { center: 210, halfWidth: 50, hueDelta: -8, satScale: 0.82, valScale: 0.96 });
  [r, g, b] = splitTone(r, g, b, {
    shadow: [0.010, 0.004, -0.008],
    highlight: [0.032, 0.014, -0.026],
    midtone: [0.010, 0.004, -0.010],
    skinProtect: 0.45,
  });
  [r, g, b] = adjustSaturation(r, g, b, 0.93);
  return [clamp(r), clamp(g), clamp(b)];
}

function lookCleanCrisp(r, g, b) {
  const curve = { contrast: 0.12, toeLift: 0, shoulderCompress: 0.08, pivot: 0.48 };
  r = filmicSCurve(r, curve);
  g = filmicSCurve(g, curve);
  b = filmicSCurve(b, curve);
  [r, g, b] = adjustSaturation(r, g, b, 1.05, 0.40);
  [r, g, b] = splitTone(r, g, b, {
    shadow: [-0.009, 0.002, 0.011],
    highlight: [0.009, 0.004, -0.006],
    skinProtect: 0.65,
  });
  return [clamp(r), clamp(g), clamp(b)];
}

function lookCoolSage(r, g, b) {
  r = filmicSCurve(r, { contrast: -0.08, toeLift: 0.024, shoulderCompress: 0.10, pivot: 0.42 });
  g = filmicSCurve(g, { contrast: -0.08, toeLift: 0.026, shoulderCompress: 0.10, pivot: 0.42 });
  b = filmicSCurve(b, { contrast: -0.08, toeLift: 0.028, shoulderCompress: 0.10, pivot: 0.42 });
  [r, g, b] = shiftHueSat(r, g, b, { center: 115, halfWidth: 50, hueDelta: 16, satScale: 0.72, valScale: 0.98 });
  [r, g, b] = shiftHueSat(r, g, b, { center: 210, halfWidth: 45, hueDelta: -12, satScale: 0.86, valScale: 1.04 });
  [r, g, b] = shiftHueSat(r, g, b, { center: 26, halfWidth: 24, hueDelta: -3, satScale: 0.88, valScale: 1.03 });
  [r, g, b] = adjustSaturation(r, g, b, 0.88);
  [r, g, b] = splitTone(r, g, b, {
    shadow: [-0.014, 0.012, 0.016],
    highlight: [-0.006, 0.008, 0.014],
    midtone: [-0.006, 0.005, 0.008],
    skinProtect: 0.75,
  });
  return [clamp(r), clamp(g), clamp(b)];
}

function lookNeon800T(r, g, b) {
  r = filmicSCurve(r, { contrast: 0.10, toeLift: 0.018, shoulderCompress: 0.14, pivot: 0.45 });
  g = filmicSCurve(g, { contrast: 0.10, toeLift: 0.022, shoulderCompress: 0.14, pivot: 0.45 });
  b = filmicSCurve(b, { contrast: 0.10, toeLift: 0.026, shoulderCompress: 0.14, pivot: 0.45 });
  [r, g, b] = shiftHueSat(r, g, b, { center: 195, halfWidth: 50, hueDelta: -6, satScale: 1.12, valScale: 1.0 });
  [r, g, b] = shiftHueSat(r, g, b, { center: 28, halfWidth: 30, hueDelta: -4, satScale: 1.10, valScale: 1.02 });
  [r, g, b] = splitTone(r, g, b, {
    shadow: [-0.030, 0.008, 0.036],
    highlight: [0.036, 0.010, -0.024],
    midtone: [-0.014, 0.004, 0.018],
    skinProtect: 0.50,
  });
  return [clamp(r), clamp(g), clamp(b)];
}

function lookWarmChrome(r, g, b) {
  const curve = { contrast: 0.18, toeLift: 0, shoulderCompress: 0.12, pivot: 0.47 };
  r = filmicSCurve(r, curve);
  g = filmicSCurve(g, curve);
  b = filmicSCurve(b, curve);
  [r, g, b] = shiftHueSat(r, g, b, { center: 10, halfWidth: 32, hueDelta: 4, satScale: 1.16, valScale: 0.97 });
  [r, g, b] = shiftHueSat(r, g, b, { center: 48, halfWidth: 28, hueDelta: -6, satScale: 1.12, valScale: 0.98 });
  [r, g, b] = shiftHueSat(r, g, b, { center: 215, halfWidth: 45, hueDelta: 5, satScale: 1.06, valScale: 0.92 });
  [r, g, b] = adjustSaturation(r, g, b, 1.08, 0.35);
  [r, g, b] = splitTone(r, g, b, {
    shadow: [0.004, -0.003, -0.008],
    highlight: [0.018, 0.009, -0.014],
    skinProtect: 0.55,
  });
  return [clamp(r), clamp(g), clamp(b)];
}

function lookSoftSilver(r, g, b) {
  const curve = { contrast: 0.12, toeLift: 0.014, shoulderCompress: 0.14, pivot: 0.46 };
  r = filmicSCurve(r, curve);
  g = filmicSCurve(g, curve);
  b = filmicSCurve(b, curve);
  [r, g, b] = splitTone(r, g, b, {
    shadow: [-0.005, -0.002, 0.006],
    highlight: [0.008, 0.005, -0.004],
    skinProtect: 0,
  });
  return [clamp(r), clamp(g), clamp(b)];
}

const LUTS = [
  ["soft-neutral", "Halation65 Soft Neutral Rec709", baseSoftNeutral],
  ["kodak-2383", "Halation65 Cinema Base Rec709", baseCinema2383],
  ["classic-neg", "Halation65 Negative Base Rec709", baseClassicNeg],
  ["mono-base", "Halation65 Mono Base Rec709", baseMono],
  ["amber-fade", "Halation65 Amber Fade Rec709", lookAmberFade],
  ["clean-crisp", "Halation65 Clean Crisp Rec709", lookCleanCrisp],
  ["cool-sage", "Halation65 Cool Sage Rec709", lookCoolSage],
  ["neon-800t", "Halation65 Neon 800T Rec709", lookNeon800T],
  ["warm-chrome", "Halation65 Sun Chrome Rec709", lookWarmChrome],
  ["fine-grain", "Halation65 Soft Silver Rec709", lookSoftSilver],
];

fs.mkdirSync(OUT_DIR, { recursive: true });
const denom = SIZE - 1;

for (const [id, title, fn] of LUTS) {
  const lines = [
    `TITLE "${title}"`,
    `LUT_3D_SIZE ${SIZE}`,
    "DOMAIN_MIN 0.000000 0.000000 0.000000",
    "DOMAIN_MAX 1.000000 1.000000 1.000000",
  ];
  for (let b = 0; b < SIZE; b++) {
    const bf = b / denom;
    for (let g = 0; g < SIZE; g++) {
      const gf = g / denom;
      for (let r = 0; r < SIZE; r++) {
        const rf = r / denom;
        const [or, og, ob] = fn(rf, gf, bf);
        lines.push(`${or.toFixed(6)} ${og.toFixed(6)} ${ob.toFixed(6)}`);
      }
    }
  }
  const outPath = path.join(OUT_DIR, `${id}.cube`);
  fs.writeFileSync(outPath, lines.join("\n") + "\n", "utf8");
  const stat = fs.statSync(outPath);
  console.log(`wrote ${id}.cube (${stat.size.toLocaleString()} bytes)`);
}
