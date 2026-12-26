// Verify a version against its copy and images, attach the newest build and submit it for review.
//   node submit.mjs <version> [--submit] [IOS|MAC_OS]      without --submit it only reports
import { readFileSync } from 'node:fs'
import { api, all } from './asc.mjs'

const APP = '6760222863'
const args = process.argv.slice(2)
const version = args[0]
const flag = args.includes('--submit') ? '--submit' : null
const only = args.find((a) => a === 'IOS' || a === 'MAC_OS')
const copy = JSON.parse(readFileSync(new URL(`./${version}/copy.json`, import.meta.url)))
const COUNTS = { APP_IPHONE_67: 6, APP_IPAD_PRO_3GEN_129: 5, APP_DESKTOP: 3 }
const sleep = (ms) => new Promise((r) => setTimeout(r, ms))

const plan = []
for (const platform of only ? [only] : ['IOS', 'MAC_OS']) {
  const v = (await api(`/v1/apps/${APP}/appStoreVersions?filter[platform]=${platform}&filter[versionString]=${version}`)).data[0]
  let build
  for (let i = 0; i < 60; i++) {
    build = (await api(`/v1/builds?filter[app]=${APP}&filter[preReleaseVersion.version]=${version}&filter[preReleaseVersion.platform]=${platform}&sort=-uploadedDate&limit=1`)).data[0]
    if (build && build.attributes.processingState !== 'PROCESSING') break
    await sleep(30000)
  }
  const bad = []
  const locs = await all(`/v1/appStoreVersions/${v.id}/appStoreVersionLocalizations?limit=50`)
  const queue = [...locs]
  await Promise.all(Array.from({ length: 6 }, async () => {
    for (let l; (l = queue.shift());) {
      const a = l.attributes
      const text = copy[a.locale]
      if (a.whatsNew !== ((platform === 'MAC_OS' && text?.whatsNewMac) || text?.whatsNew)) bad.push(`${a.locale}: whatsNew`)
      if (!a.description || !a.keywords || !a.supportUrl) bad.push(`${a.locale}: missing text`)
      for (const s of await all(`/v1/appStoreVersionLocalizations/${l.id}/appScreenshotSets`)) {
        const shots = await all(`/v1/appScreenshotSets/${s.id}/appScreenshots`)
        const type = s.attributes.screenshotDisplayType
        const done = shots.filter((x) => x.attributes.assetDeliveryState?.state === 'COMPLETE').length
        if (done !== COUNTS[type]) bad.push(`${a.locale}: ${type} ${done}/${shots.length}`)
      }
    }
  }))
  console.log(platform, v.attributes.appStoreState, '| locales', locs.length, '| build', build?.attributes.version, build?.attributes.processingState,
    'nonExempt', build?.attributes.usesNonExemptEncryption, '| problems', bad.length, bad.slice(0, 8))
  if (build?.attributes.processingState !== 'VALID' || bad.length) process.exitCode = 1
  plan.push({ platform, v, build })
}

if (flag === '--submit' && !process.exitCode) {
  for (const { platform, v, build } of plan) {
    await api(`/v1/appStoreVersions/${v.id}/relationships/build`, 'PATCH', { data: { type: 'builds', id: build.id } })
    const open = (await api(`/v1/reviewSubmissions?filter[app]=${APP}&filter[platform]=${platform}&filter[state]=READY_FOR_REVIEW`)).data[0]
    const sub = open ?? (await api('/v1/reviewSubmissions', 'POST', { data: { type: 'reviewSubmissions', attributes: { platform },
      relationships: { app: { data: { type: 'apps', id: APP } } } } })).data
    await api('/v1/reviewSubmissionItems', 'POST', { data: { type: 'reviewSubmissionItems', relationships: {
      reviewSubmission: { data: { type: 'reviewSubmissions', id: sub.id } }, appStoreVersion: { data: { type: 'appStoreVersions', id: v.id } } } } })
    const r = await api(`/v1/reviewSubmissions/${sub.id}`, 'PATCH', { data: { type: 'reviewSubmissions', id: sub.id, attributes: { submitted: true } } })
    const after = await api(`/v1/appStoreVersions/${v.id}`)
    console.log(platform, 'submitted:', r.data.attributes.state, '| version', after.data.attributes.appStoreState)
  }
}
