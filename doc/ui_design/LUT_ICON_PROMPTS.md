# LUT Icon Generation Prompts

双 LUT 选片（相机 / 胶卷）图标的设计提示词归档。每段英文块可直接复制进图像模型，中文仅说明用途，不进入生成。

---

## 1. Camera presentation sheet（六台相机总览图）

生成一张 1536×1024 横版展示稿，3×2 等方格，深底石墨卡片。每台相机正面、剪影清晰，格下单色等宽小字标注型号/系列（与 App 资源 ID 对应，见映射表）。

```
One landscape 1536x1024 presentation sheet of SIX bespoke miniature camera icons for a premium iOS photography app.

Layout: precise 3 columns by 2 rows, equal square cells. Near-black canvas #09090b. Graphite cards #1c1c20, subtly rounded with hairline charcoal rims. One small off-white monospaced caption directly under each object only — no sheet header, titles, or other UI.

Style: Japanese retro industrial design, tactile machined metal, softly bevelled edges, restrained stylised illustration with dimensional shading, bold silhouettes legible at 64px. Consistent DIRECT FRONT elevation: round lens facing viewer, concentric stepped rings with restrained teal and violet glass glint. Soft silver edge light from upper left, subtle contact shadow under each object. Each camera fills 76% of its tile width. No tilt, clutter, or tiny lens lettering.

Top row, left to right:
1) Panasonic Lumix S9 — flat compact with NO viewfinder; charcoal top, muted olive leather; black lens slightly off center. Caption: Lumix Standard
2) Fujifilm X100VI — silver top and bottom, black leather rangefinder body, corner optical finder, small flash, silver pancake lens and front lever. Caption: Fuji Standard
3) ARRI Alexa Mini — boxy dark cinema rig, bridge handle and side EVF, yellow cine markings and blue accent. Caption: ARRI

Bottom row, left to right:
4) Hasselblad X2D — dark titanium, rounded viewfinder hump, sculpted deep grip on the LEFT side of the body, orange shutter button and thin orange lens mount ring. Caption: Hasselblad Standard
5) Leica M — all-black rectangular rangefinder, red dot badge, black prime lens with silver rim. Caption: Leica Classic
6) Olympus OM-1 — silver and black SLR, peaked pentaprism crown, knurled silver dials, black leatherette. Caption: Olympus OM
```

---

## 2. Film presentation sheet（六卷胶卷总览图）

与相机稿同网格与卡片规范。135 暗盒直立，自上方俯视约 12 度（非朝观者前倾），胶片舌向右，标签大号印刷名。无 ISO、外盒或卷轴。

```
Same grid, typography, and graphite card treatment as the camera sheet: landscape 1536x1024, 3 columns by 2 rows, equal square cells, near-black #09090b canvas, graphite #1c1c20 cards with hairline charcoal rims, small off-white monospaced caption under each cartridge only.

Subject: Japanese analog 135 film cartridges standing upright, viewed from slightly above with about 12 degrees overhead pitch — NOT tilted forward toward the viewer. Black spool hub and rolled black metal rims, matte paper labels with large crisp printed film names only — no ISO numbers, no boxes, no reels. Short curved translucent amber-brown film tongue extending to the RIGHT with two rows of rectangular perforations. Softbox key from upper left, delicate edge light, soft shadows, subtle paper texture. Each cartridge fills 70% of tile width.

Top row, left to right:
1) ASTIA — pink cherry blossoms on ivory, sweeping raspberry ribbon, burgundy type
2) Classic Chrome — slate blue label with brushed silver bands, stacked white type
3) Classic Neg — vintage emerald and cream, thin scarlet racing stripe, green mountain silhouettes

Bottom row, left to right:
4) ETERNA — espresso brown with antique metallic gold lines, cinematic gold serif type
5) PRO Neg Std — butter yellow with bold black lower band and cream pinstripe, italic black type
6) Velvia — vivid raspberry magenta above deep forest green, alpine peaks with narrow white diagonal, italic white type
```

---

## 3. Transparent extraction & split（抠透明并拆单图）

对已批准的相机或胶卷总览稿做抠图，保留物件本体与印刷字，去掉底、卡片、格下字幕与地面阴影。按行优先拆成六张 512×512 RGBA PNG。

```
Attach one approved presentation sheet (camera OR film). Preserve exactly SIX objects in their original left-to-right, top-to-bottom order, including colors, lettering printed ON the objects, perspective, silhouettes, and specular highlights.

Remove: full canvas background, graphite card panels, all captions BELOW objects, and ground/contact shadows.

Output: true transparent RGBA PNG — no checkerboard baked in, no white/grey halos, no added text or watermarks. Preserve transparent openings (camera strap lugs, viewfinder cutouts) and film sprocket holes as real alpha.

For each object: center the complete asset in its own 512x512 cell with clear margin around the silhouette. Export six separate PNGs in row-major order (top-left through bottom-right).

Do not reorder, recolor, or redesign objects.
```

---

## 4. Sheet order → `ios/UI/Resources/LUTIcons` 文件名

下表按**展示稿扫描顺序**（非 App 内排序）。行优先，先上排左→右，再下排左→右。

| # | 展示稿位置 | 物件 | PNG 文件名 |
|---|------------|------|------------|
| 1 | 相机 · 上左 | Lumix S9 → Lumix Standard | `camera-lumix-standard.png` |
| 2 | 相机 · 上中 | Fujifilm X100VI → Fuji Standard | `camera-fuji-standard.png` |
| 3 | 相机 · 上右 | ARRI Alexa Mini → ARRI | `camera-arri-classic-709.png` |
| 4 | 相机 · 下左 | Hasselblad X2D → Hasselblad Standard | `camera-hasselblad-standard.png` |
| 5 | 相机 · 下中 | Leica M → Leica Classic | `camera-leica-classic.png` |
| 6 | 相机 · 下右 | Olympus OM-1 → Olympus OM | `camera-olympus-om.png` |
| 7 | 胶卷 · 上左 | ASTIA | `film-fuji-astia.png` |
| 8 | 胶卷 · 上中 | Classic Chrome | `film-fuji-classic-chrome.png` |
| 9 | 胶卷 · 上右 | Classic Neg | `film-fuji-classic-neg.png` |
| 10 | 胶卷 · 下左 | ETERNA | `film-fuji-eterna.png` |
| 11 | 胶卷 · 下中 | PRO Neg Std | `film-fuji-pro-neg-std.png` |
| 12 | 胶卷 · 下右 | Velvia | `film-fuji-velvia.png` |

**备注** Fuji Standard 采用 PROVIA 富士底色，Classic Neg 为独立氛围。