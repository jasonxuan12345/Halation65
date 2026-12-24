import test from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {
  MANUAL_CSV_HEADER,
  ProbeDatabase,
  assertProbeReport,
  flattenReportProfiles,
  mergeSources,
  parseCsvLine,
  profileDedupeKey
} from '../import.mjs'

const sampleReport = {
  productModel: 'TestPhone',
  displayVersion: 'HarmonyOS 6.0.0',
  sdkApiVersion: 18,
  probedAt: '2026-12-24T12:00:00+08:00',
  logicalLenses: [
    {
      cameraId: '0',
      position: '后置',
      lensType: '广角',
      connection: '内置',
      isLogical: true,
      constituentIds: [],
      orientation: 90,
      hostDevice: '',
      hostDeviceType: '',
      lensEquivalentFocalLength: '',
      lensFocalLength: -1,
      minimumFocusDistance: -1,
      lensDistortion: '',
      lensIntrinsicCalibration: '',
      sensorPhysicalSize: '',
      sensorPixelArraySize: '',
      sensorColorFilterArrangement: '',
      automotiveCameraPosition: '',
      peak: { maxPhoto: '4000x3000', maxVideo: '1920x1080', maxP010: '-', maxRaw: '-' },
      lensError: '',
      modes: [
        {
          modeName: 'NORMAL',
          modeValue: 1,
          profiles: [
            { kind: 'photo', format: 'JPEG', width: 4000, height: 3000, fpsMin: 0, fpsMax: 0 }
          ],
          metadataTypes: [],
          error: ''
        }
      ]
    }
  ],
  physicalLenses: [],
  warnings: []
}

test('assertProbeReport accepts CameraProbeReport shape', () => {
  const parsed = assertProbeReport(sampleReport)
  assert.equal(parsed.productModel, 'TestPhone')
})

test('profileDedupeKey stable for same profile', () => {
  const lens = sampleReport.logicalLenses[0]
  const mode = lens.modes[0]
  const profile = mode.profiles[0]
  const a = profileDedupeKey(sampleReport, lens, mode, profile)
  const b = profileDedupeKey(sampleReport, lens, mode, profile)
  assert.equal(a, b)
})

test('mergeSources keeps unique provenance', () => {
  assert.equal(mergeSources('a.json', 'b.json'), 'a.json;b.json')
  assert.equal(mergeSources('a.json;b.json', 'b.json'), 'a.json;b.json')
})

test('flattenReportProfiles includes source path', () => {
  const rows = flattenReportProfiles(sampleReport, 'D:/in/a.json')
  assert.equal(rows.length, 1)
  assert.equal(rows[0].source, 'D:/in/a.json')
})

test('sqlite batch import dedupes profiles but preserves sources', () => {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'probe-import-'))
  const dbPath = path.join(tmp, 't.db')
  const inDir = path.join(tmp, 'in')
  fs.mkdirSync(inDir)
  const jsonA = path.join(inDir, 'camera_probe_report.json')
  const jsonB = path.join(inDir, 'copy.json')
  fs.writeFileSync(jsonA, JSON.stringify(sampleReport))
  fs.writeFileSync(jsonB, JSON.stringify(sampleReport))
  fs.writeFileSync(path.join(inDir, 'probe_1.png'), Buffer.from([1, 2, 3]))

  const db = new ProbeDatabase(dbPath)
  const r = db.importDirectory(inDir)
  assert.equal(r.reports, 2)
  assert.equal(r.shots, 1)
  const count = db.db.prepare('SELECT COUNT(*) AS c FROM probe_profile_rows').get()
  assert.equal(count.c, 1)
  const row = db.db.prepare('SELECT sources FROM probe_profile_rows').get()
  assert.match(row.sources, /camera_probe_report\.json/)
  assert.match(row.sources, /copy\.json/)
  db.close()
})

test('manual CSV uses template header and merges duplicate rows', () => {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'probe-csv-'))
  const dbPath = path.join(tmp, 't.db')
  const csvPath = path.join(tmp, 'manual.csv')
  const line =
    'TestPhone,HarmonyOS 6.0.0,18,2026-12-24,0,是,后置,广角,NORMAL,photo,JPEG,4000,3000,0,0,机房A,'
  fs.writeFileSync(csvPath, `${MANUAL_CSV_HEADER}\n${line}\n${line}\n`)

  const db = new ProbeDatabase(dbPath)
  const n = db.importManualCsv(csvPath, '默认来源')
  assert.equal(n, 2)
  const count = db.db.prepare('SELECT COUNT(*) AS c FROM probe_profile_rows').get()
  assert.equal(count.c, 1)
  const row = db.db.prepare('SELECT sources FROM probe_profile_rows').get()
  assert.equal(row.sources, '机房A')
  db.close()
})

test('parseCsvLine handles quoted cells', () => {
  assert.deepEqual(parseCsvLine('a,"b,c",d'), ['a', 'b,c', 'd'])
})