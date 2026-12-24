#!/usr/bin/env node
// Builds the D1V promo film with the subtitle languages you name. See README.md.
import { spawn, execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { parseArgs } from 'node:util'
import { render, stills } from './render.mjs'

const HERE = import.meta.dirname
const HELP = `node make.mjs [options]

  --subs en,zh     subtitle languages: the first is the large line, more go under it; none for no text (default en,zh)
  --mode both      vo (voiceover and music), mu (music and large captions) or both
  --voice NAME     who reads: a Deepgram Flux voice such as heather, jess or hannah; recorded once, with
                   DEEPGRAM_API_KEY set (default: the first narration, in media/vo)
  --out DIR        where the films go (default ../build/promo)
  --media DIR      footage and narration (default ../build/promo/media, or $PROMO_MEDIA)
  --fps 60         frames per second
  --workers N      browsers rendering at the same time
  --still 3,20.5   only draw these moments, as JPEGs, to check a change
  --new-lang ID    write i18n/ID.json from the English text, ready to translate
  --list           list the languages`

const { values: o } = parseArgs({ options: {
  subs: { type: 'string', default: 'en,zh' }, mode: { type: 'string', default: 'both' }, voice: { type: 'string' }, out: { type: 'string', default: path.join(HERE, '../build/promo') },
  media: { type: 'string', default: process.env.PROMO_MEDIA || path.join(HERE, '../build/promo/media') }, fps: { type: 'string', default: '60' },
  workers: { type: 'string', default: String(Math.max(2, Math.min(7, os.cpus().length - 2))) }, still: { type: 'string' }, 'new-lang': { type: 'string' },
  list: { type: 'boolean' }, help: { type: 'boolean', short: 'h' } } })

const langFile = l => path.join(HERE, 'i18n', `${l}.json`)
const languages = () => fs.readdirSync(path.join(HERE, 'i18n')).filter(f => f.endsWith('.json')).map(f => f.slice(0, -5))
const fail = m => { console.error(m); process.exit(1) }
const run = (cmd, args, opt = {}) => new Promise((ok, no) => spawn(cmd, args, { stdio: ['ignore', opt.quiet ? 'ignore' : 'inherit', 'inherit'], cwd: opt.cwd }).on('error', no).on('close', c => c ? no(new Error(`${path.basename(cmd)} ${args[0]} failed (${c})`)) : ok()))

if (o.help) { console.log(HELP); process.exit() }
if (o.list) { for (const l of languages()) console.log(l.padEnd(9), JSON.parse(fs.readFileSync(langFile(l))).name); process.exit() }
if (o['new-lang']) {
  const l = o['new-lang']
  if (!/^[\w-]+$/.test(l)) fail(`Not a language id: ${l}`)
  if (fs.existsSync(langFile(l))) fail(`${langFile(l)} already exists.`)
  fs.copyFileSync(langFile('en'), langFile(l))
  console.log(`Wrote ${langFile(l)}. Translate the values, keep every |, set "name", "font" and "display", then run: node make.mjs --subs ${l}`)
  process.exit()
}

const subs = o.subs === 'none' ? [] : o.subs.split(',').map(s => s.trim()).filter(Boolean)
for (const l of subs) if (!languages().includes(l)) fail(`No text for "${l}". Available: ${languages().join(', ')}. Start one with --new-lang ${l}.`)
const modes = { vo: ['vo'], mu: ['mu'], both: ['vo', 'mu'] }[o.mode] ?? fail(`--mode is vo, mu or both, not ${o.mode}`)
const media = path.resolve(o.media), out = path.resolve(o.out), tag = subs.join('-') || 'no-subs'
if (o.voice && !/^[a-z]+$/.test(o.voice)) fail(`Not a voice name: ${o.voice}`)
const vo = path.join(media, o.voice ? `vo-${o.voice}` : 'vo'), work = path.join(media, 'work', o.voice ? `${tag}.${o.voice}` : tag)
if (!fs.existsSync(path.join(media, 'clips'))) fail(`No footage in ${media}. Set --media.`)
fs.mkdirSync(work, { recursive: true }); fs.mkdirSync(out, { recursive: true })

// ---------- Python, for the timeline and the sound
let python = path.join(media, 'venv/bin/python')
if (!fs.existsSync(python)) {
  console.log('Setting up Python packages (once)')
  await run('python3', ['-m', 'venv', path.join(media, 'venv')])
  await run(python, ['-m', 'pip', '-q', 'install', '-r', path.join(HERE, 'requirements.txt')])
}

// ---------- footage: every clip as 60 JPEGs per second, made once
const frames = {}
async function extract(f) {
  const name = f.slice(0, -4), src = path.join(media, 'clips', f), dir = path.join(media, 'fr', name), mark = path.join(dir, '.done'), stamp = String(fs.statSync(src).mtimeMs)
  if (!fs.existsSync(mark) || fs.readFileSync(mark, 'utf8') !== stamp) {
    fs.rmSync(dir, { recursive: true, force: true }); fs.mkdirSync(dir, { recursive: true })
    await run('ffmpeg', ['-v', 'error', '-y', '-i', src, '-vf', 'fps=60', '-q:v', '2', path.join(dir, '%05d.jpg')])
    fs.writeFileSync(mark, stamp)
  }
  frames[name] = fs.readdirSync(dir).filter(x => x.endsWith('.jpg')).length
}
const clips = fs.readdirSync(path.join(media, 'clips')).filter(f => f.endsWith('.mov'))
await Promise.all(Array.from({ length: 3 }, async () => { while (clips.length) await extract(clips.shift()) }))   // more at once only fight over the disk

// ---------- narration, timeline and subtitle files
if (o.voice) {
  const done = path.join(vo, 'dur.json'), have = fs.existsSync(done) ? JSON.parse(fs.readFileSync(done)) : {}
  if (Object.keys(JSON.parse(fs.readFileSync(langFile('en'))).voice).some(k => !(k in have))) {
    if (!process.env.DEEPGRAM_API_KEY) fail(`The narration of ${o.voice} is not recorded yet. Set DEEPGRAM_API_KEY.`)
    await run(python, [path.join(HERE, 'voice.py'), media, o.voice])
  }
}
await run(python, [path.join(HERE, 'timeline.py'), media, work, subs.join(',') || 'none', vo])
for (const m of modes) {
  const f = path.join(work, `tl_${m}.json`), tl = JSON.parse(fs.readFileSync(f))
  fs.writeFileSync(f, JSON.stringify({ ...tl, frames }))
}

if (o.still) {
  for (const m of modes) await stills({ code: HERE, media, work, mode: m, times: o.still.split(',').map(Number) })
  console.log(`Stills: ${path.join(work, 'still')}`); process.exit()
}

// ---------- sound and picture, side by side; the sound does not depend on the subtitles
async function sound(m) {
  const tl = JSON.parse(fs.readFileSync(path.join(work, `tl_${m}.json`))), h = createHash('sha256')
  h.update(JSON.stringify([tl.scenes, tl.total, tl.sub.map(s => [s.id, s.part, s.a])]))
  for (const f of ['music.py', 'mix.py', 'master.sh']) h.update(fs.readFileSync(path.join(HERE, f)))
  if (m === 'vo') for (const f of fs.readdirSync(vo).sort()) h.update(f).update(fs.readFileSync(path.join(vo, f)))
  const dir = path.join(media, 'audio'), wav = path.join(dir, `${m}-${h.digest('hex').slice(0, 12)}.wav`)
  if (!fs.existsSync(wav)) {
    fs.mkdirSync(dir, { recursive: true })
    const music = path.join(work, `music_${m}.wav`), mixed = path.join(work, 'mix_vo.wav')
    await run(python, [path.join(HERE, 'music.py'), path.join(work, `tl_${m}.json`), music], { quiet: true })
    if (m === 'vo') await run(python, [path.join(HERE, 'mix.py'), path.join(work, 'tl_vo.json'), music, vo, mixed])
    await run('bash', [path.join(HERE, 'master.sh'), m === 'vo' ? mixed : music, `${wav}.tmp.wav`, m === 'vo' ? '-15' : '-14'])
    fs.renameSync(`${wav}.tmp.wav`, wav)
  }
  return wav
}
const t0 = Date.now(), audio = Promise.all(modes.map(sound))
audio.catch(() => {})
for (const [i, m] of modes.entries()) {
  const pic = await render({ code: HERE, media, work, mode: m, fps: +o.fps, workers: +o.workers })
  const name = `D1V-macOS-${m === 'vo' ? (o.voice ? `voiceover-${o.voice}` : 'voiceover') : 'music'}.${tag}`, film = path.join(out, `${name}.mp4`)
  await run('ffmpeg', ['-v', 'error', '-y', '-i', pic, '-i', (await audio)[i], '-map', '0:v', '-map', '1:a', '-c:v', 'libx264', '-preset', 'medium', '-crf', '17', '-pix_fmt', 'yuv420p', '-profile:v', 'high',
    '-color_primaries', 'bt709', '-color_trc', 'bt709', '-colorspace', 'bt709', '-c:a', process.platform === 'darwin' ? 'aac_at' : 'aac', '-b:a', '256k', '-movflags', '+faststart', '-shortest', film])
  for (const l of subs) fs.copyFileSync(path.join(work, `${m}.${l}.srt`), path.join(out, `${name.replace(`.${tag}`, '')}.${l}.srt`))
  fs.rmSync(pic)
  console.log(`${film}  ${(fs.statSync(film).size / 1e6).toFixed(0)} MB  ${((Date.now() - t0) / 1000).toFixed(0)} s`)
}
