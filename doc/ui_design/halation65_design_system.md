---
name: "Halation65 — Cinema Camera"
description: "Quiet, precision dark-room design system for Halation65, an independent iPhone real-time color grading and 4K/24 cinema recording app."
---

## Overview

Halation65 is an independent, tactile cinema camera application designed for creators who value filmic color, quiet focus, and deliberate composition. The interface behaves like a lightweight optical instrument: dark, matte surfaces recede so the live viewfinder remains the undisputed focal point, while muted sage-yellow ticks and monospace telemetry provide crisp, legible feedback without visual noise.

## Colors

The palette is strictly dark-mode, anchored by a near-black matte ground (`#111210`) and deep charcoal-olive control panels (`#1B1D19`). Primary typography uses soft warm off-white (`#E9E7DF`) to prevent halation against dark surfaces. A single low-saturation yellow-green (`#C9D49A`) indicates active selections and dial index ticks. Red (`#D6382E`) is reserved exclusively for the record trigger and active recording state.

```yaml
colors:
  surface: "#111210"
  on-surface: "#E9E7DF"
  surface-panel: "#1B1D19"
  on-surface-panel: "#E9E7DF"
  surface-elevated: "#242721"
  on-surface-elevated: "#E9E7DF"
  on-surface-muted: "#B5B4AC"
  outline: "#484B41"
  outline-subtle: "#32352D"
  accent: "#C9D49A"
  on-accent: "#181E00"
  record: "#D6382E"
  on-record: "#FFFFFF"
```

## Typography

Chinese UI labels and headings use **Noto Sans SC** for clean modern legibility, while camera parameters, focal lengths, percentages, and dial readouts use **JetBrains Mono** with tabular numerals (`tabular-nums`). Text hierarchy is strictly limited to three levels per screen, with concise labels.

```yaml
typography:
  title-md:
    fontFamily: "Noto Sans SC"
    fontSize: 16px
    fontWeight: 500
    lineHeight: 22px
    letterSpacing: 0px
  body-md:
    fontFamily: "Noto Sans SC"
    fontSize: 14px
    fontWeight: 400
    lineHeight: 20px
    letterSpacing: 0px
  label-md:
    fontFamily: "Noto Sans SC"
    fontSize: 13px
    fontWeight: 500
    lineHeight: 18px
    letterSpacing: 0.2px
  label-sm:
    fontFamily: "Noto Sans SC"
    fontSize: 12px
    fontWeight: 400
    lineHeight: 16px
    letterSpacing: 0.3px
  mono-md:
    fontFamily: "JetBrains Mono"
    fontSize: 13px
    fontWeight: 500
    lineHeight: 18px
    letterSpacing: 0.4px
  mono-sm:
    fontFamily: "JetBrains Mono"
    fontSize: 12px
    fontWeight: 400
    lineHeight: 16px
    letterSpacing: 0.5px
```

## Layout & Spacing

Mobile-first precision layout built for both portrait (`393×852`) one-handed operation and landscape (`852×393`) right-thumb cinema grip. Safe areas are respected at top and bottom edges. Interactive controls maintain a minimum `44px × 44px` hit target. Spacing follows a `4px` micro-step and `8px` base grid.

```yaml
spacing:
  gutter-xs: 4px
  gutter-sm: 8px
  gutter-md: 12px
  gutter-lg: 16px
  gutter-xl: 24px
  section: 32px
  page-margin: 16px
```

## Elevation & Depth

Flat, matte optical construction. Hierarchy is established through subtle tonal stepping (`#111210` ground to `#1B1D19` panel) and crisp `1px` hairline dividers (`#262822` / `#34372F`).

- **Forbidden:** No glassmorphism (`backdrop-blur`), no large gradients, no heavy drop shadows, and no skeuomorphic metallic bevels.
- **Scrims:** Minimal subtle dark edge protection only where overlay telemetry meets bright highlights in the viewfinder.

## Shapes

Restrained, purposeful radii that avoid over-carding. Controls sit directly on the matte surface or inside a single flat panel without nested rounded containers.

```yaml
rounded:
  xs: 2px
  sm: 4px
  DEFAULT: 8px
  md: 12px
  lg: 16px
  full: 9999px
```

## Motion & Micro-interaction

Crisp, mechanical detent response aligned with `CameraUITheme` SwiftUI spring tokens. Interactive presses feel immediate; dial and carousel motion shares one spring profile. No decorative looping animations.

```yaml
motion:
  press:          # CameraUITheme.pressAnimation — timingCurve 0.23/1/0.32/1, 100ms
  release:        # releaseAnimation — same curve, 160ms
  selection:      # selectionAnimation — spring duration 0.20, bounce 0.06
  dial:           # dialAnimation — spring duration 0.26, bounce 0.04 (recipe dial scroll/snap)
  morph:          # morphAnimation — spring duration 0.26, bounce 0.04
  rotation:       # rotationAnimation — spring duration 0.28, bounce 0.04
  drawerOpen:     # drawerOpenAnimation — spring duration 0.32, bounce 0.06
  drawerClose:    # drawerCloseAnimation — spring duration 0.28, bounce 0.02
  crossfade:      # crossfadeAnimation — timingCurve 0.23/1/0.32/1, 150ms
  reducedMotion:  # reducedMotionFade — easeOut 150ms
```

### Haptic Ladder (`CameraUITheme.Haptic`)

All haptics use iOS 17+ `.sensoryFeedback` and respect the user **haptics** preference.

| Tier | Token | SensoryFeedback | Use when |
|------|--------|-----------------|----------|
| **tick** | `Haptic.tick` | `.selection` | Discrete steps: ruler/dial detents, EV thumbwheel steps, WB pad, recipe dial, LUT carousel selection |
| **detent** | `Haptic.detent` | rigid impact @ 0.55 | Crossing a neutral zero: EV 0, optical ruler/dial when range spans negative and positive, GND horizontal snap (0°) |
| **commit** | `Haptic.commit` | medium impact | Affirming capture: shutter / record phase, save recipe |
| **reset** | `Haptic.reset` | soft impact @ 0.70 | Restoring defaults: adjustment reset, optical filter reset, GND geometry reset, delete recipe |

Do not use UIKit `FeedbackGenerator` in UI code; do not use `.impact(weight: .soft)` (`.soft` is flexibility, not weight).

## Voice & Content Strategy

- **Language:** Concise Simplified Chinese for UI labels (`色彩`, `质感`, `白平衡`, `重置`, `保存配方`, `按住对比`) paired with standard English/alphanumeric cinema abbreviations (`4K / 24`, `BASE`, `LOOK`, `ISO 100`, `WB AUTO`, `1/48`).
- **Tone:** Quiet, factual, technical—zero marketing copy, zero exclamation marks, zero decorative badges.
- **Formatting:** Tabular monospace for all numeric readouts (`100%`, `65%`, `0.5`, `1×`, `2`).

## Components

Component implementations live as individual HTML sticker sheet files in
`components/`. Each file contains the canonical, styled HTML components with
`<!-- COMPONENT: name -->` comment markers. Read each file before use.

- **Button** → `@components/button.html` — `button-primary`, `button-icon`, `button-with-icon`
- **Slider** → `@components/slider.html` — `slider-continuous`, `slider-discrete`, `slider-range`
- **Tabs** → `@components/tabs.html` — `tabs-horizontal`, `tabs-with-icon`
- **Typography** → `@components/typography.html` — `typography-display`, `typography-body`, `typography-label`
