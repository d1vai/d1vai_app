// Create or update one version on iOS and macOS: What's New and screenshots per locale.
//   node publish.mjs <version> <shots dir> [IOS|MAC_OS] [--only en-US,ja]      both platforms by default
// Pass - as the shots dir to set only What's New and keep the screenshots of the last version.
// Needs ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_FILE. Copy comes from <version>/copy.json,
// images from <shots dir>/<locale>/{iphone,ipad,mac}/*.jpg. Safe to run again: finished sets are skipped.
import { readFileSync, readdirSync, existsSync } from 'node:fs'
import { createHash } from 'node:crypto'
import { api, all } from './asc.mjs'

const APP = '6760222863'
const [version, shots, ...rest] = process.argv.slice(2)
const platforms = rest.filter((a) => a === 'IOS' || a === 'MAC_OS')
const only = rest.includes('--only') ? rest[rest.indexOf('--only') + 1].split(',') : null
const copy = JSON.parse(readFileSync(new URL(`./${version}/copy.json`, import.meta.url)))
const SETS = { IOS: [['APP_IPHONE_67', 'iphone'], ['APP_IPAD_PRO_3GEN_129', 'ipad']], MAC_OS: [['APP_DESKTOP', 'mac']] }

async function retry(fn) {
  for (let i = 0; ; i++) {
    try { return await fn() } catch (e) {
      if (i >= 5 || !/ (429|500|502|503|504) |fetch failed|ECONNRESET/.test(e.message)) throw e
      await new Promise((r) => setTimeout(r, 3000 * (i + 1)))
    }
  }
}
const call = (...a) => retry(() => api(...a))
const rel = (type, id) => ({ data: { type, id } })

async function ensureVersion(platform) {
  const found = (await call(`/v1/apps/${APP}/appStoreVersions?filter[platform]=${platform}&filter[versionString]=${version}`)).data[0]
  if (found) return found
  return (await call('/v1/appStoreVersions', 'POST', { data: { type: 'appStoreVersions',
    attributes: { platform, versionString: version, releaseType: 'MANUAL' }, relationships: { app: rel('apps', APP) } } })).data
}

async function upload(setId, file, name) {
  const bytes = readFileSync(file)
  const { data } = await call('/v1/appScreenshots', 'POST', { data: { type: 'appScreenshots',
    attributes: { fileName: name, fileSize: bytes.length }, relationships: { appScreenshotSet: rel('appScreenshotSets', setId) } } })
  for (const op of data.attributes.uploadOperations) {
    await retry(async () => {
      const r = await fetch(op.url, { method: op.method, body: bytes.subarray(op.offset, op.offset + op.length),
        headers: Object.fromEntries(op.requestHeaders.map((h) => [h.name, h.value])) })
      if (!r.ok) throw new Error(`upload ${name} ${r.status} `)
    })
  }
  await call(`/v1/appScreenshots/${data.id}`, 'PATCH', { data: { type: 'appScreenshots', id: data.id,
    attributes: { uploaded: true, sourceFileChecksum: createHash('md5').update(bytes).digest('hex') } } })
  return data.id
}

async function doLocale(platform, loc) {
  const locale = loc.attributes.locale
  const text = copy[locale]
  if (!text) throw new Error(`no copy for ${locale}`)
  await call(`/v1/appStoreVersionLocalizations/${loc.id}`, 'PATCH', { data: { type: 'appStoreVersionLocalizations', id: loc.id, attributes: { whatsNew: (platform === 'MAC_OS' && text.whatsNewMac) || text.whatsNew } } })
  if (shots === '-') return console.log(platform, locale, 'done')
  const sets = await all(`/v1/appStoreVersionLocalizations/${loc.id}/appScreenshotSets`)
  const wanted = new Map(SETS[platform])
  // Sets carried over from the last version that this one does not replace in place.
  for (const s of sets) if (!wanted.has(s.attributes.screenshotDisplayType)) await call(`/v1/appScreenshotSets/${s.id}`, 'DELETE')
  for (const [display, device] of wanted) {
    const dir = `${shots}/${locale}/${device}`
    if (!existsSync(dir)) throw new Error(`missing ${dir}`)
    const files = readdirSync(dir).filter((f) => f.endsWith('.jpg')).sort()
    let set = sets.find((s) => s.attributes.screenshotDisplayType === display)
    if (set) {
      const have = await all(`/v1/appScreenshotSets/${set.id}/appScreenshots`)
      const md5 = (f) => createHash('md5').update(readFileSync(`${dir}/${f}`)).digest('hex')
      if (have.length === files.length && files.every((f, i) => have[i].attributes.sourceFileChecksum === md5(f))) continue
      for (const h of have) await call(`/v1/appScreenshots/${h.id}`, 'DELETE')
    } else {
      set = (await call('/v1/appScreenshotSets', 'POST', { data: { type: 'appScreenshotSets', attributes: { screenshotDisplayType: display },
        relationships: { appStoreVersionLocalization: rel('appStoreVersionLocalizations', loc.id) } } })).data
    }
    const ids = []
    for (const f of files) ids.push(await upload(set.id, `${dir}/${f}`, f))
    await call(`/v1/appScreenshotSets/${set.id}/relationships/appScreenshots`, 'PATCH', { data: ids.map((id) => ({ type: 'appScreenshots', id })) })
  }
  console.log(platform, locale, 'done')
}

let failed = 0
for (const platform of platforms.length ? platforms : ['IOS', 'MAC_OS']) {
  const v = await ensureVersion(platform)
  console.log(platform, version, v.id, v.attributes.appStoreState)
  const locs = (await all(`/v1/appStoreVersions/${v.id}/appStoreVersionLocalizations?limit=50`)).filter((l) => !only || only.includes(l.attributes.locale))
  const queue = [...locs]
  await Promise.all(Array.from({ length: 6 }, async () => {
    for (let loc; (loc = queue.shift());) {
      try { await doLocale(platform, loc) } catch (e) { failed++; console.log(platform, loc.attributes.locale, 'FAILED', e.message.slice(0, 300)) }
    }
  }))
}
console.log('failed', failed)
process.exit(failed ? 1 : 0)
