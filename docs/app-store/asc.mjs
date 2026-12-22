// Minimal App Store Connect API client: signs an ES256 token and calls the public API.
// Needs three environment variables (keep the key file outside the repository):
//   ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_FILE (path to AuthKey_<id>.p8)
// Use as a module:  import { api } from './asc.mjs'
// Or from a shell:  node asc.mjs GET '/v1/apps?limit=5'
import { readFileSync } from 'node:fs'
import { createSign, createPrivateKey } from 'node:crypto'
import { pathToFileURL } from 'node:url'

const need = (name) => { const v = process.env[name]; if (!v) throw new Error(`${name} is not set`); return v }
const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url')

function token() {
  const kid = need('ASC_KEY_ID')
  const key = createPrivateKey(readFileSync(need('ASC_KEY_FILE')))
  const now = Math.floor(Date.now() / 1000)
  const data = `${b64({ alg: 'ES256', kid, typ: 'JWT' })}.${b64({ iss: need('ASC_ISSUER_ID'), iat: now, exp: now + 1100, aud: 'appstoreconnect-v1' })}`
  const sig = createSign('SHA256').update(data).sign({ key, dsaEncoding: 'ieee-p1363' })
  return `${data}.${sig.toString('base64url')}`
}

export async function api(path, method = 'GET', body) {
  const r = await fetch('https://api.appstoreconnect.apple.com' + path, {
    method, headers: { Authorization: 'Bearer ' + token(), 'Content-Type': 'application/json' }, body: body ? JSON.stringify(body) : undefined,
  })
  const text = await r.text()
  const json = text ? JSON.parse(text) : {}
  if (!r.ok) throw new Error(`${method} ${path} ${r.status} ${JSON.stringify(json.errors?.map((e) => e.detail) ?? json).slice(0, 600)}`)
  return json
}

// Follows links.next until every page is read.
export async function all(path) {
  const out = []
  for (let next = path; next;) {
    const j = await api(next)
    out.push(...j.data)
    next = j.links?.next?.replace('https://api.appstoreconnect.apple.com', '')
  }
  return out
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  const [method = 'GET', path = '/v1/apps?limit=5', body] = process.argv.slice(2)
  console.log(JSON.stringify(await api(path, method, body ? JSON.parse(body) : undefined), null, 1))
}
