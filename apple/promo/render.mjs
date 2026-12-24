// Draws the film in headless Chrome and encodes it, five seconds at a time in several browsers.
import { execFileSync } from 'node:child_process'
import fs from 'node:fs'
import http from 'node:http'
import path from 'node:path'
import puppeteer from 'puppeteer-core'

const CHROME = process.env.CHROME || '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
const TYPES = { html: 'text/html', js: 'text/javascript', css: 'text/css', json: 'application/json', svg: 'image/svg+xml', png: 'image/png', jpg: 'image/jpeg', woff2: 'font/woff2' }

async function open({ code, media, work, mode }, use) {
  const seg = path.join(work, 'seg'); fs.mkdirSync(seg, { recursive: true })
  const within = (dir, p) => { const f = path.join(dir, p); return f.startsWith(dir + path.sep) && !path.basename(f).startsWith('.') && fs.existsSync(f) && fs.statSync(f).isFile() ? f : null }
  const server = http.createServer((q, r) => {
    const u = new URL(q.url, 'http://x'), p = decodeURIComponent(u.pathname)
    if (u.pathname === '/put') {
      const c = []
      return q.on('data', x => c.push(x)).on('end', () => { fs.appendFileSync(path.join(seg, `${mode}_${u.searchParams.get('f').padStart(6, '0')}.h264`), Buffer.concat(c)); r.end('ok') })
    }
    const f = p.startsWith('/work/') ? within(work, p.slice(6)) : within(code, p) || within(media, p)
    if (!f) { r.statusCode = 404; return r.end() }
    r.setHeader('content-type', TYPES[f.split('.').pop()] || 'application/octet-stream'); fs.createReadStream(f).pipe(r)
  }).listen(0, '127.0.0.1')
  await new Promise(r => server.once('listening', r))
  const profiles = []
  const page = async () => {
    const dir = fs.mkdtempSync(path.join(seg, 'profile-')); profiles.push(dir)
    const browser = await puppeteer.launch({ executablePath: CHROME, headless: true, userDataDir: dir, protocolTimeout: 3e6, args: ['--enable-gpu', '--use-angle=metal', '--ignore-gpu-blocklist', '--hide-scrollbars', '--disable-background-timer-throttling', '--disable-renderer-backgrounding', '--no-first-run'] })
    const p = await browser.newPage(); p.on('pageerror', e => console.error('page:', e.message)); p.on('console', m => console.log('page:', m.text()))
    await p.setViewport({ width: 1920, height: 1080 }); await p.goto(`http://127.0.0.1:${server.address().port}/film.html?m=${mode}`); await p.evaluate(() => window.ready)
    return { browser, p }
  }
  try { return await use(page, seg) } finally { server.close(); for (const d of profiles) fs.rmSync(d, { recursive: true, force: true, maxRetries: 5 }) }
}

export const stills = job => open(job, async page => {
  const { browser, p } = await page(), dir = path.join(job.work, 'still'); fs.mkdirSync(dir, { recursive: true })
  for (const t of job.times) fs.writeFileSync(path.join(dir, `${job.mode}_${t.toFixed(2).padStart(6, '0')}.jpg`), Buffer.from((await p.evaluate(t => window.still(t), t)).split(',')[1], 'base64'))
  await browser.close()
})

// ONLY=5,120 in the environment renders just the five-second pieces that start there again.
export const render = job => open(job, async (page, seg) => {
  const { mode, fps, workers, work } = job, tl = JSON.parse(fs.readFileSync(path.join(work, `tl_${mode}.json`))), end = Math.round(tl.total * fps), only = process.env.ONLY?.split(',').map(Number)
  const wanted = f => !only || only.includes(f / fps), jobs = []
  for (const f of fs.readdirSync(seg)) if (f.startsWith(`${mode}_`) && wanted(parseInt(f.split('_')[1]))) fs.rmSync(path.join(seg, f))
  for (let f = 0; f < end; f += fps * 5) if (wanted(f)) jobs.push([f, Math.min(end, f + fps * 5)])
  const count = jobs.length; let done = 0
  await Promise.all(Array.from({ length: Math.min(workers, count) }, async () => {
    const { browser, p } = await page()
    while (jobs.length) { const [a, b] = jobs.shift(); await p.evaluate((a, b, f) => window.run(a, b, f), a, b, fps); done++; if (done % 10 === 0 || done === count) console.log(`${mode}: ${done}/${count}`) }
    await browser.close()
  }))
  const out = path.join(work, `picture_${mode}.mp4`), raw = path.join(seg, `${mode}.h264`)
  fs.writeFileSync(raw, ''); for (const f of fs.readdirSync(seg).filter(f => f.startsWith(`${mode}_`)).sort()) fs.appendFileSync(raw, fs.readFileSync(path.join(seg, f)))
  execFileSync('ffmpeg', ['-v', 'error', '-y', '-r', String(fps), '-f', 'h264', '-i', raw, '-c', 'copy', out]); fs.rmSync(raw)
  return out
})
