import { DatabaseSync } from 'node:sqlite'
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const TOOL_ROOT = path.dirname(fileURLToPath(import.meta.url))

const SCHEMA_SQL = `
CREATE TABLE IF NOT EXISTS probe_reports (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  product_model TEXT NOT NULL,
  display_version TEXT NOT NULL,
  sdk_api_version INTEGER NOT NULL,
  probed_at TEXT NOT NULL,
  source_path TEXT NOT NULL UNIQUE,
  report_json TEXT NOT NULL,
  imported_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS probe_screenshots (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  report_id INTEGER,
  file_path TEXT NOT NULL UNIQUE,
  source_path TEXT NOT NULL,
  imported_at TEXT NOT NULL,
  FOREIGN KEY (report_id) REFERENCES probe_reports(id)
);
CREATE TABLE IF NOT EXISTS probe_profile_rows (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  dedupe_key TEXT NOT NULL UNIQUE,
  product_model TEXT NOT NULL,
  camera_id TEXT NOT NULL,
  is_logical INTEGER NOT NULL,
  mode_name TEXT NOT NULL,
  kind TEXT NOT NULL,
  format TEXT NOT NULL,
  width INTEGER NOT NULL,
  height INTEGER NOT NULL,
  fps_min INTEGER NOT NULL,
  fps_max INTEGER NOT NULL,
  sources TEXT NOT NULL,
  note TEXT NOT NULL DEFAULT ''
);
`

export const MANUAL_CSV_HEADER =
  '机型,系统版本,SDK,探测时间,镜头ID,逻辑镜,位置,镜头类型,模式,配置类型,格式,宽,高,FPS最小,FPS最大,来源,备注'

/** @param {unknown} report */
export function assertProbeReport(report) {
  if (typeof report !== 'object' || report === null) {
    throw new Error('invalid report')
  }
  const r = /** @type {Record<string, unknown>} */ (report)
  if (typeof r.productModel !== 'string' || typeof r.displayVersion !== 'string') {
    throw new Error('invalid report fields')
  }
  if (!Array.isArray(r.logicalLenses) || !Array.isArray(r.physicalLenses)) {
    throw new Error('invalid lenses')
  }
  return report
}

/** @param {string} line */
export function parseCsvLine(line) {
  const cells = []
  let cur = ''
  let inQuotes = false
  for (let i = 0; i < line.length; i++) {
    const ch = line[i]
    if (ch === '"') {
      if (inQuotes && line[i + 1] === '"') {
        cur += '"'
        i++
      } else {
        inQuotes = !inQuotes
      }
      continue
    }
    if (ch === ',' && !inQuotes) {
      cells.push(cur)
      cur = ''
      continue
    }
    cur += ch
  }
  cells.push(cur)
  return cells
}

/** @param {string} cell */
function escapeCsvCell(cell) {
  if (/[",\n\r]/.test(cell)) {
    return `"${cell.replace(/"/g, '""')}"`
  }
  return cell
}

/** @param {string[]} cells */
export function formatCsvLine(cells) {
  return cells.map(escapeCsvCell).join(',')
}

/** @param {Record<string, unknown>} report @param {{ cameraId: string }} lens @param {{ modeName: string }} mode @param {{ kind: string, format: string, width: number, height: number, fpsMin: number, fpsMax: number }} profile */
export function profileDedupeKey(report, lens, mode, profile) {
  return [
    report.productModel,
    lens.cameraId,
    mode.modeName,
    profile.kind,
    profile.format,
    profile.width,
    profile.height,
    profile.fpsMin,
    profile.fpsMax
  ].join('|')
}

/**
 * @param {string} existingSources
 * @param {string} nextSource
 */
export function mergeSources(existingSources, nextSource) {
  const parts = existingSources.split(';').map((s) => s.trim()).filter((s) => s.length > 0)
  if (!parts.includes(nextSource)) {
    parts.push(nextSource)
  }
  return parts.join(';')
}

/** @param {Record<string, unknown>} report @param {string} sourcePath */
export function flattenReportProfiles(report, sourcePath) {
  /** @type {Array<Record<string, string | number | boolean>>} */
  const rows = []
  const logicalLenses = /** @type {Array<Record<string, unknown>>} */ (report.logicalLenses)
  const physicalLenses = /** @type {Array<Record<string, unknown>>} */ (report.physicalLenses)
  const all = [
    ...logicalLenses.map((l) => ({ lens: l, logical: true })),
    ...physicalLenses.map((l) => ({ lens: l, logical: false }))
  ]
  for (const item of all) {
    const lens = item.lens
    const modes = /** @type {Array<Record<string, unknown>>} */ (lens.modes)
    for (const mode of modes) {
      const profiles = /** @type {Array<Record<string, unknown>>} */ (mode.profiles)
      for (const profile of profiles) {
        const dedupeKey = profileDedupeKey(
          report,
          /** @type {{ cameraId: string }} */ (lens),
          /** @type {{ modeName: string }} */ (mode),
          /** @type {{ kind: string, format: string, width: number, height: number, fpsMin: number, fpsMax: number }} */ (profile)
        )
        rows.push({
          dedupeKey,
          productModel: report.productModel,
          cameraId: lens.cameraId,
          isLogical: item.logical,
          position: lens.position,
          lensType: lens.lensType,
          modeName: mode.modeName,
          kind: profile.kind,
          format: profile.format,
          width: profile.width,
          height: profile.height,
          fpsMin: profile.fpsMin,
          fpsMax: profile.fpsMax,
          source: sourcePath,
          note: mode.error
        })
      }
    }
  }
  return rows
}

export class ProbeDatabase {
  /** @param {string} dbPath */
  constructor(dbPath) {
    this.dbPath = dbPath
    fs.mkdirSync(path.dirname(dbPath), { recursive: true })
    this.db = new DatabaseSync(dbPath)
    this.db.exec(SCHEMA_SQL)
    this.upsertProfile = this.db.prepare(`
      INSERT INTO probe_profile_rows (
        dedupe_key, product_model, camera_id, is_logical, mode_name,
        kind, format, width, height, fps_min, fps_max, sources, note
      ) VALUES (
        @dedupeKey, @productModel, @cameraId, @isLogical, @modeName,
        @kind, @format, @width, @height, @fpsMin, @fpsMax, @sources, @note
      )
      ON CONFLICT(dedupe_key) DO UPDATE SET
        sources = @sources,
        note = CASE WHEN length(@note) > length(note) THEN @note ELSE note END
    `)
    this.insertReport = this.db.prepare(`
      INSERT INTO probe_reports (
        product_model, display_version, sdk_api_version, probed_at, source_path, report_json, imported_at
      ) VALUES (
        @productModel, @displayVersion, @sdkApiVersion, @probedAt, @sourcePath, @reportJson, @importedAt
      )
      ON CONFLICT(source_path) DO UPDATE SET
        report_json = excluded.report_json,
        imported_at = excluded.imported_at
    `)
    this.findReportId = this.db.prepare(
      `SELECT id FROM probe_reports WHERE source_path = ?`
    )
    this.insertShot = this.db.prepare(`
      INSERT INTO probe_screenshots (report_id, file_path, source_path, imported_at)
      VALUES (@reportId, @filePath, @sourcePath, @importedAt)
      ON CONFLICT(file_path) DO UPDATE SET
        source_path = excluded.source_path,
        imported_at = excluded.imported_at
    `)
    this.getProfileSources = this.db.prepare(
      `SELECT sources FROM probe_profile_rows WHERE dedupe_key = ?`
    )
  }

  close() {
    this.db.close()
  }

  /** @param {Record<string, string | number | boolean>} row */
  upsertProfileRow(row) {
    const existing = this.getProfileSources.get(row.dedupeKey)
    const sources = existing
      ? mergeSources(String(existing.sources), String(row.source))
      : String(row.source)
    this.upsertProfile.run({
      dedupeKey: row.dedupeKey,
      productModel: row.productModel,
      cameraId: row.cameraId,
      isLogical: row.isLogical ? 1 : 0,
      modeName: row.modeName,
      kind: row.kind,
      format: row.format,
      width: row.width,
      height: row.height,
      fpsMin: row.fpsMin,
      fpsMax: row.fpsMax,
      sources,
      note: row.note ?? ''
    })
  }

  /** @param {Record<string, unknown>} report @param {string} sourcePath */
  importReport(report, sourcePath) {
    const importedAt = new Date().toISOString()
    this.insertReport.run({
      productModel: report.productModel,
      displayVersion: report.displayVersion,
      sdkApiVersion: report.sdkApiVersion,
      probedAt: report.probedAt,
      sourcePath,
      reportJson: JSON.stringify(report),
      importedAt
    })
    const idRow = this.findReportId.get(sourcePath)
    for (const row of flattenReportProfiles(report, sourcePath)) {
      this.upsertProfileRow(row)
    }
    return idRow?.id ?? null
  }

  /** @param {string} jsonPath */
  importReportFile(jsonPath) {
    const abs = path.resolve(jsonPath)
    const text = fs.readFileSync(abs, 'utf8')
    const report = assertProbeReport(JSON.parse(text))
    return this.importReport(report, abs)
  }

  /** @param {string} dir */
  importDirectory(dir) {
    const root = path.resolve(dir)
    let reports = 0
    let shots = 0
    const reportIdsByDir = new Map()
    for (const filePath of walkFiles(root)) {
      const base = path.basename(filePath).toLowerCase()
      if (base.endsWith('.json')) {
        const reportId = this.importReportFile(filePath)
        reports++
        reportIdsByDir.set(path.dirname(filePath), reportId)
      }
    }
    for (const filePath of walkFiles(root)) {
      const base = path.basename(filePath).toLowerCase()
      if (base.endsWith('.png') && (base.startsWith('probe_') || base.includes('probe'))) {
        const reportId = reportIdsByDir.get(path.dirname(filePath)) ?? null
        this.insertShot.run({
          reportId,
          filePath: path.resolve(filePath),
          sourcePath: path.resolve(filePath),
          importedAt: new Date().toISOString()
        })
        shots++
      }
    }
    return { reports, shots }
  }

  /**
   * @param {string} csvPath
   * @param {string} sourceLabel
   */
  importManualCsv(csvPath, sourceLabel) {
    const abs = path.resolve(csvPath)
    const lines = fs.readFileSync(abs, 'utf8').split(/\r?\n/).filter((l) => l.trim().length > 0)
    if (lines.length === 0) {
      return 0
    }
    const header = lines[0].replace(/^\uFEFF/, '')
    if (header !== MANUAL_CSV_HEADER) {
      throw new Error(`CSV 表头必须是: ${MANUAL_CSV_HEADER}`)
    }
    let count = 0
    for (let i = 1; i < lines.length; i++) {
      const cells = parseCsvLine(lines[i])
      if (cells.length < 16) {
        continue
      }
      const [
        productModel,
        displayVersion,
        sdkText,
        probedAt,
        cameraId,
        logicalText,
        position,
        lensType,
        modeName,
        kind,
        format,
        widthText,
        heightText,
        fpsMinText,
        fpsMaxText,
        sourceCell,
        note
      ] = cells
      const source = sourceCell.trim().length > 0 ? sourceCell.trim() : sourceLabel
      const profile = {
        kind,
        format,
        width: Number(widthText),
        height: Number(heightText),
        fpsMin: Number(fpsMinText),
        fpsMax: Number(fpsMaxText)
      }
      const isLogical = logicalText === '是' || logicalText === '1' || logicalText.toLowerCase() === 'true'
      const dedupeKey = [
        productModel,
        cameraId,
        modeName,
        kind,
        format,
        profile.width,
        profile.height,
        profile.fpsMin,
        profile.fpsMax
      ].join('|')
      this.upsertProfileRow({
        dedupeKey,
        productModel,
        cameraId,
        isLogical,
        position,
        lensType,
        modeName,
        kind,
        format,
        width: profile.width,
        height: profile.height,
        fpsMin: profile.fpsMin,
        fpsMax: profile.fpsMax,
        source,
        note: note ?? ''
      })
      count++
    }
    return count
  }
}

/** @param {string} root */
function* walkFiles(root) {
  const stack = [root]
  while (stack.length > 0) {
    const cur = stack.pop()
    for (const name of fs.readdirSync(cur)) {
      const full = path.join(cur, name)
      const st = fs.statSync(full)
      if (st.isDirectory()) {
        stack.push(full)
      } else {
        yield full
      }
    }
  }
}

function printUsage() {
  console.log(`用法:
  node import.mjs batch <目录> [--db <数据库路径>]
  node import.mjs csv <文件.csv> [--source 手录标签] [--db <数据库路径>]
默认数据库: tools/CameraProbe/data/probe_aggregate.db
说明见 offline_import_zh.md，手录表头模板见 templates/manual_devices.csv`)
}

function defaultDbPath() {
  return path.join(TOOL_ROOT, 'data', 'probe_aggregate.db')
}

function runCli(argv) {
  const args = argv.slice(2)
  if (args.length === 0) {
    printUsage()
    process.exit(1)
  }
  let dbPath = defaultDbPath()
  const cmd = args[0]
  if (cmd === 'batch') {
    const dir = args[1]
    if (!dir) {
      printUsage()
      process.exit(1)
    }
  for (let i = 2; i < args.length; i++) {
      if (args[i] === '--db' && args[i + 1]) {
        dbPath = args[++i]
      }
    }
    const db = new ProbeDatabase(dbPath)
    const result = db.importDirectory(dir)
    db.close()
    console.log(`导入完成: JSON ${result.reports} 份, 截图 ${result.shots} 张 -> ${dbPath}`)
    return
  }
  if (cmd === 'csv') {
    const csvFile = args[1]
    if (!csvFile) {
      printUsage()
      process.exit(1)
    }
    let sourceLabel = '手录CSV'
    for (let i = 2; i < args.length; i++) {
      if (args[i] === '--db' && args[i + 1]) {
        dbPath = args[++i]
      }
      if (args[i] === '--source' && args[i + 1]) {
        sourceLabel = args[++i]
      }
    }
    const db = new ProbeDatabase(dbPath)
    const n = db.importManualCsv(csvFile, sourceLabel)
    db.close()
    console.log(`手录 CSV 导入 ${n} 行（已按配置去重并保留来源）-> ${dbPath}`)
    return
  }
  printUsage()
  process.exit(1)
}

const isMain =
  process.argv[1] !== undefined &&
  fileURLToPath(import.meta.url) === path.resolve(process.argv[1])
if (isMain) {
  runCli(process.argv)
}