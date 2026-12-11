# Stitch 专属首页（Tab 1: Chrono 计时）高阶生成指令

> 💡 **使用建议**：Stitch 对英文的设计系统 Token、材质描述和排版术语理解最为精准。建议优先直接复制 **【版本 A：英文原版大师级指令】** 粘贴进 Stitch；如果你习惯在输入前微调细节，也可以直接使用下方的 **【版本 B：中文高精版指令】**。

---

## 🇬🇧 版本 A：英文原版大师级指令（推荐直接复制喂给 Stitch）

```text
Design a mobile app home screen (iOS dark mode, 393x852px) for an offline personal aviation logbook & flight museum app called "CHRONO // FLIGHT VAULT". 

### 1. AESTHETIC DIRECTION & ANTI-AI SLOP RULES (CRITICAL)
- Style: "Aviation Precision & Swiss Horology" — A hybrid of Flighty App, IWC Pilot Chronograph watches, Garmin G1000 avionics, and Teenage Engineering industrial minimalism.
- STRICT NEGATIVE CONSTRAINTS (NO AI CLICHÉS): 
  * NO generic SaaS purple/blue neon gradients or glowing cyberpunk blobs.
  * NO floating 3D cartoon airplanes or generic stock photos.
  * NO bubbly Material You pastel shapes or oversized 32px rounded corners.
  * NO generic line charts or donut charts.
- Color Palette: 
  * True OLED Stratosphere Black background (`#070A0F`).
  * Primary cards: Matte anodized titanium dark (`#111622`) with ultra-crisp `1px solid rgba(255,255,255,0.08)` top-lit specular borders and subtle noise texture.
  * Semantic Accents ONLY: Afterburner Amber (`#FFB000` for sunset/milestones), Radar Cyan (`#00F0FF` for flight vectors), and Avionics Emerald (`#10B981` for live telemetry).
- Typography: Heavy use of technical Monospace (`JetBrains Mono` / `DIN Pro`) with slashed zeroes for all numbers, coordinates, and IATA codes, paired with crisp editorial Sans-Serif (`Inter`) for Chinese/English labels.

### 2. SCREEN LAYOUT & COMPONENT HIERARCHY (TOP TO BOTTOM)

#### [A] Top Telemetry Status Bar & Split-Flap Editorial Header
- A compact micro-status strip at the very top: `[ SANDBOX DEMO: 128 FLIGHTS LOADED ]` with a subtle emerald pulsing dot and a metallic pill button `[ + IMPORT CSV ]`.
- Below it, a physical Airport Split-Flap Display (Solari board style) banner. Each key number sits inside dark mechanical flap tiles with a visible 1px horizontal hinge split line in the middle:
  * Main Headline in crisp white/amber: "128 SEGMENTS FLOWN · CHASED [ 14 ] STRATOSPHERE SUNSETS"
  * Sub-telemetry line in monospace: `TOTAL AIR TIME: 286.5 HRS  |  TIMEZONE FOLDED: +19.0 HRS EAST`
- A precision horizontal ruler-like Year Scrubber (`[ ALL TIME ]`, `2026`, `2025`, `2024`) with millimeter tick marks, where `[ ALL TIME ]` is locked inside a brushed metal frame.

#### [B] Centerpiece Hero Card: The "Sun-Chaser" Horizon Astrolabe (Full-Width Square Card, 14px radius)
- Instead of a boring chart, design an intricate, circular Swiss watch / cockpit陀螺仪 (gyroscope) dial centered inside the card.
- Outer Ring: 360-degree azimuth compass ticks and a 24-hour UTC/Local dual-time bezel in muted titanium grey.
- Inner Dial: Deep twilight gradient (`#0B1021` to `#2A1B18`) showing a curved Earth horizon line at 10,000m altitude (`Δθ -3.2°`).
- Data Overlay on Dial: 
  * Glowing amber flight trajectory arcs crossing the horizon.
  * Four quadrant callouts around the bezel: `DAWN 12%`, `ZENITH 48%`, `SUNSET CHASER 22% (Highlighted in Amber)`, `RED-EYE 18%`.
  * Center HUD Crosshair locking onto: `GOLDEN ESCAPE WINDOW: FRI 19:00 - 21:00 UTC+8`.
  * Bottom micro-badge inside card: `[CALC] 78% OF YOUR SUNSETS VIEWED FROM RIGHT WINDOW (SEAT K)`.

#### [C] Middle Asymmetric Bento Grid (2 Columns, 14px radius, 12px gap)
- Left Card (Markov Next-Flight Predictor):
  * Header: `NEXT VECTOR PREDICTION [MARKOV-2]`
  * A vertical radar lock-on list showing predicted next destinations based on historical transition matrix:
    1. `SHA ➔ PEK` (Prob: `64.2%` — Amber progress bar)
    2. `SHA ➔ CTU` (Prob: `21.8%` — Cyan progress bar)
  * Footer readout: `GROUNDED: 14 DAYS (CYCLE PULSE: EVERY 18.5 DAYS)`.
- Right Card (Stratosphere Dosimeter & Time-Fold Gauge):
  * Designed like a dual sub-dial chronograph watch face.
  * Top Sub-dial: `COSMIC RADIATION` reading `412 μSv` with a fine needle gauge and micro-note `≈ 4.1 Chest X-Rays`.
  * Bottom Sub-dial: `JETLAG DRIFT` reading `+19h 00m` with a miniature globe longitude grid.

#### [D] Bottom Section: Avionics Dot-Matrix Rhythm Strip
- A sleek horizontal rectangular module titled `52-WEEK FLIGHT RHYTHM MATRIX`.
- Uses a 7x52 grid of miniature LED-style circular/square matrix dots. Inactive weeks are dim recessed holes (`#1A2130`); active flight weeks glow in Radar Cyan or Afterburner Amber, with consecutive high-frequency travel weeks connected by a thin laser-etched track line.

#### [E] Floating Glass Cockpit Dock (Bottom Navigation)
- Floating 16px above the bottom edge: A dark frosted glass pill (`backdrop-filter: blur(24px)`, `#141A29` at 85% opacity, `1px` specular border) containing 4 precision tabs:
  * `[ ⏱ CHRONO ]` (Active — illuminated with an amber indicator bar underneath and crisp monospace text)
  * `[ 📡 RADAR ]`
  * `[ ✈️ HANGAR ]`
  * `[ 🛂 LOGBOOK ]`
- Next to the dock on the right: A circular brushed-metal companion button with a camera/blueprint icon `[ 📤 ]` for exporting the Bento poster.
```

---

## 🇨🇳 版本 B：中文高精版指令（适合中文理解或二次微调）

```text
请设计一款名为“CHRONO // 飞行档案库”的移动端离线个人航空博物馆 App 的首页（iOS 暗黑模式，393x852px，对应 Tab 1：计时 Chrono）。

### 一、 核心视觉美学与“去 AI 塑料感”铁律（必须严格执行）
1. 风格定位：“航空精密仪表 & 瑞士高定机械腕表风”——融合 Flighty 的排版秩序感、万国（IWC）飞行员计时码表的表盘刻度美学、Garmin 航电仪表盘以及 Teenage Engineering 的硬核工业极简风。
2. 严厉禁止的 AI 俗套元素（Negative Prompts）：
   - 严禁使用 SaaS 常见的蓝紫霓虹渐变背景或发光彩色流体光斑。
   - 严禁出现 3D 卡通小飞机插画或廉价商业摄影图。
   - 严禁使用超大圆角（如 32px 糖果盒）或高饱和多巴胺粉彩色块。
   - 严禁使用普通的 ECharts 式折线图或普通饼图。
3. 材质与色彩 Token：
   - 全局背景：纯正平流层 OLED 深空黑（`#070A0F`）。
   - 卡片表面：阳极氧化钛金属暗灰（`#111622`），圆角严格克制在 `14px`，配备 `1px solid rgba(255,255,255,0.08)` 的顶部微光金属倒角描边与极细腻的噪点质感。
   - 语义点缀色（仅限三色）：加力燃烧室琥珀金（`#FFB000`，代表空中日落与荣耀峰值）、战术雷达青（`#00F0FF`，代表航向与常规遥测）、航电翠绿（`#10B981`，代表算法校验状态）。
4. 字体排版：所有数字、机场三字码、经纬度、时间必须使用带斜杠零的等宽技术字体（`JetBrains Mono` 或 `DIN Pro`），中文与说明标签使用冷峻紧凑的无衬线字体。

### 二、 页面从上至下精确布局与组件细节

#### 1. 顶部：微型遥测状态栏 + 航站楼机械翻页钟头图（Split-Flap Header）
- 最顶部一条极窄的航电状态栏：左侧带翠绿呼吸灯显示 `[ 沙盒演示模式：已加载 128 段航程 ]`，右侧为一个金属质感胶囊小按钮 `[ + 导入 CSV ]`。
- 主宣言区采用机场经典的“机械翻页屏（Split-Flap）”拟物细节——核心数字嵌在深色独立机械翻页叶片中，字中间有一条清晰可见的 `1px` 水平物理转轴缝隙：
  * 主标题："累计执飞 128 段航程 · 在平流层追赶过 [ 14 ] 次日落"（数字 14 为琥珀金翻页牌）。
  * 副遥测行（等宽小字）：`AIR TIME: 286.5 HRS  |  TIMEZONE FOLDED: 向东折叠 +19.0 HRS`
- 下方紧贴一条游标卡尺风格的“精密刻度年份滑尺”：带有毫米级刻度线，包含 `[ ALL TIME ]`、`2026`、`2025`、`2024`，当前选中的 `[ ALL TIME ]` 被一个金属拉丝线框锁定高亮。

#### 2. 首屏视觉中心：“云端追日”陀螺仪地平星盘卡（通栏正方形主卡，14px 圆角）
- 不要画普通图表！在卡片中央绘制一枚融合了“瑞士天文腕表表盘 + 战斗机 HUD 地平仪”的正圆形精密仪器：
  * 外表圈（Bezel）：360 度磁航向方位角细密刻度环 + 24 小时 UTC/本地双时区金属拉丝内圈。
  * 内表盘：深邃的高空暮光暗金渐变，中央横贯一条模拟万米高空视角（地平线俯角修正 `Δθ -3.2°`）的地球弧形晨昏线与十字准星。
  * 星盘数据标注：
    - 数条琥珀金发光弧线划过表盘，代表追日航线轨迹。
    - 表盘四角用引出线标注四象限占比：`破晓 12%`、`正午 48%`、`黄昏追日 22%（琥珀金高亮）`、`午夜红眼 18%`。
    - 中央十字准星锁定文字：`黄金逃离窗口：FRI 19:00 - 21:00`。
  * 卡片底部镶嵌一条金属微标：`[CALC 算法推演] 78% 的高空日落出现在你的右侧舷窗 (K座)`。

#### 3. 中区：双列不对称航电 Bento 矩阵（两列并排，14px 圆角，间距 12px）
- 左卡（马尔可夫下一站预言仪）：
  * 顶部微型编号：`NEXT VECTOR // MARKOV-2`
  * 采用雷达目标锁定列表样式，展示基于历史转移矩阵预测的下一站概率：
    1. `SHA ➔ PEK` （概率 `64.2%` —— 琥珀金分段刻度条）
    2. `SHA ➔ CTU` （概率 `21.8%` —— 雷达青分段刻度条）
  * 底部小字：`距今停飞：14 天 (身体节律周期：18.5 天/次)`。
- 右卡（平流层辐射剂量与时差副表盘）：
  * 采用机械计时码表“上下双小表盘（Sub-dials）”布局。
  * 上方小表盘：`COSMIC DOSE` 指针指向 `412 μSv`，旁注微字 `≈ 4.1 次胸片当量`。
  * 下方小表盘：`TIME FOLD` 显示 `+19h 00m`，背景衬有微型经纬网线框。

#### 4. 底区：52 周航电点阵热力条（Avionics Dot-Matrix Strip）
- 通栏扁平长条卡片，标题为 `ANNUAL FLIGHT RHYTHM // 52-WEEK MATRIX`。
- 内部为 7×52 的精密圆形/方形 LED 凹槽点阵：未飞行周呈现深灰内凹暗孔（`#1A2130`）；有飞行的周次点亮为雷达青或琥珀金发光点，且连续高频出差周之间用一条 `1px` 的激光轨迹线串联。

#### 5. 底部悬浮磨砂座舱导航栏（Floating Cockpit Dock）
- 距离屏幕底部 `16px` 悬浮：左侧主体为深色高模糊磨砂玻璃胶囊（`#141A29`，85% 不透明度，`1px` 顶部高光描边），内含 4 个紧凑型导航项：
  * `[ ⏱ 计时 ]`（选中态：底部带有一道锋利的琥珀金发光灯条，文字高亮）
  * `[ 📡 雷达 ]`
  * `[ ✈️ 机库 ]`
  * `[ 🛂 档案 ]`
- 导航栏右侧独立伴生一个圆形金属拉丝按钮 `[ 📤 ]`（用于一键导出 Bento 手账长图）。
```

---

## 🎯 为什么这套 Prompt 能让 Stitch 做出惊艳效果？（进阶调优技巧）

1. **用“物理器械结构词”替代“抽象形容词”**：  
   普通 Prompt 会写 *“做一个好看的暗黑风顶部统计和饼图”*，AI 就会给你画一个老套的圆环图；而上面的指令直接命令 Stitch 绘制 **`Solari Split-Flap Display with 1px horizontal hinge line`（带 1px 水平转轴缝隙的机械翻页牌）**、**`360-degree azimuth bezel with HUD crosshair`（360 度方位角表圈配 HUD 十字准星）** 以及 **`Chronograph Sub-dials`（计时码表副表盘）**，这会直接激活模型在工业设计与钟表 UI 领域的视觉权重。

2. **如果 Stitch 第一版生成的元素太挤怎么办？**  
   如果 Stitch 在一屏内放不下底部的“52 周点阵日历”，你可以紧接着追问一句简短的微调指令：
   
   > *"Keep the exact same dark avionics style, but remove the bottom 52-week dot matrix to give more breathing room and larger scale to the center Sun-Chaser gyroscope dial."*（保持同样的暗黑航电风格，移除底部的 52 周点阵，把空间让给中央的追日陀螺仪星盘，让表盘细节更震撼。）
