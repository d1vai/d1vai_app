const W = 1920,
  H = 1080,
  cv = document.getElementById('c')
cv.width = W
cv.height = H
const g = cv.getContext('2d', { alpha: false })
const Q = new URLSearchParams(location.search),
  MODE = Q.get('m') || 'vo'
let TL, SC
const clamp = (x, a = 0, b = 1) => Math.min(b, Math.max(a, x)),
  lerp = (a, b, k) => a + (b - a) * k,
  P = (t, a, b) => clamp((t - a) / (b - a)),
  io = (k) => (k < 0.5 ? 4 * k * k * k : 1 - Math.pow(-2 * k + 2, 3) / 2),
  oE = (k) => (k >= 1 ? 1 : 1 - Math.pow(2, -10 * k)),
  iC = (k) => k * k * k,
  oC = (k) => 1 - Math.pow(1 - k, 3),
  oB = (k) => {
    const c = 1.4
    return 1 + (c + 1) * Math.pow(k - 1, 3) + c * Math.pow(k - 1, 2)
  },
  ss = (k) => k * k * (3 - 2 * k)
const hex = (h) => [1, 3, 5].map((i) => parseInt(h.slice(i, i + 2), 16)),
  mix = (a, b, k) => a.map((v, i) => lerp(v, b[i], k)),
  css = (c, a = 1) => `rgba(${c.map(Math.round).join(',')},${a})`
const INK = hex('#101b26'),
  CREAM = hex('#f7efe4'),
  PEACH = hex('#f0b98a'),
  MIST = hex('#a9c3cb'),
  SERIF = '"Instrument Serif"',
  MONO = '"JetBrains Mono Variable"'
let SANS = '"Inter Variable","PingFang SC"'
const lb = (k) => TL.labels[k]
const cvs = (w, h) => {
  const c = document.createElement('canvas')
  c.width = w
  c.height = h
  return c
}
// ---------- sky: t, top, bottom, light, sun x, y, glow, sun colour
const SKYK = [
  ['noise', 0, '#070b11', '#111b26', 0, 960, 1250, 0.25, '#d98f5f'],
  ['noise', 13, '#070b11', '#14202c', 0, 960, 1200, 0.35, '#d98f5f'],
  ['title', 2, '#0d1620', '#2c3340', 0, 960, 1050, 0.8, '#e8a273'],
  ['title', 8.2, '#1b2937', '#a9694a', 0, 960, 900, 1, '#f6bd8c'],
  ['size', 0.2, '#dfe6e6', '#f8e6d2', 1, 520, 300, 0.75, '#ffe9cf'],
  ['import', 0, '#dbe6e8', '#f6ead9', 1, 700, 190, 0.8, '#fff3df'],
  ['ask', 17, '#d8e4e8', '#f4ece0', 1, 960, 150, 0.8, '#fff6e6'],
  ['voice', 0, '#d4e3e8', '#f5ede1', 1, 1000, 150, 0.9, '#fff6e6'],
  ['switch', 14, '#d6e2e4', '#f6e8d4', 1, 1300, 240, 0.8, '#fff0d8'],
  ['operate', 8, '#dae1df', '#f5dfc4', 1, 1400, 320, 0.85, '#ffe6c2'],
  ['sim', 11.4, '#dcdcd6', '#f3d3ae', 1, 1480, 420, 0.9, '#ffdcae'],
  ['three', 0.9, '#1c2835', '#a4624a', 0, 1600, 860, 1, '#f3a878'],
  ['panel', 2, '#172330', '#8d5342', 0, 1660, 940, 0.95, '#ec9b6c'],
  ['bg', 0, '#121b27', '#6a3f37', 0, 1710, 1040, 0.85, '#e08a5e'],
  ['close', 4, '#0d151f', '#33292f', 0, 1760, 1180, 0.5, '#c9744f'],
  ['night', -0.5, '#0b131c', '#1e2630', 0, 1760, 1250, 0.3, '#c9744f'],
  ['night', 1.5, '#04070c', '#0d1722', 0, 300, 1300, 0.1, '#6d8fa3'],
  ['dawn', -2, '#050910', '#121f2c', 0, 300, 1250, 0.2, '#6d8fa3'],
  ['dawn', 2, '#0c1520', '#33323a', 0, 960, 1130, 0.7, '#dd8d62'],
  ['dawn', 5, '#1d2c3a', '#b9714d', 0, 960, 960, 1, '#f8bf8f'],
  ['dawn', 7.2, '#5b6d78', '#f0b98a', 0, 960, 640, 1, '#ffd9b0'],
  ['dawn', 8.4, '#dfe5e3', '#fbdfc0', 1, 960, 420, 1, '#fff1dd'],
  ['dawn', 20, '#e3eaea', '#fbe8d3', 1, 960, 400, 1, '#fff6e8'],
]
let SKY
const at0 = (n) => SC[n].t
let LIGHT = 0,
  FG = CREAM
function sky(t) {
  let i = 0
  while (i < SKY.length - 2 && t > SKY[i + 1][0]) i++
  const a = SKY[i],
    b = SKY[i + 1],
    k = ss(P(t, a[0], b[0])),
    m = (j) => mix(hex(a[j]), hex(b[j]), k),
    n = (j) => lerp(a[j], b[j], k)
  const l = g.createLinearGradient(0, 0, 0, H)
  l.addColorStop(0, css(m(1)))
  l.addColorStop(1, css(m(2)))
  g.fillStyle = l
  g.fillRect(0, 0, W, H)
  LIGHT = n(3)
  FG = mix(CREAM, INK, ss(P(LIGHT, 0.35, 0.65)))
  const sx = n(4),
    sy = n(5),
    q = n(6),
    c = m(7)
  let r = g.createRadialGradient(sx, sy, 0, sx, sy, 1050)
  r.addColorStop(0, css(c, 0.55 * q))
  r.addColorStop(0.25, css(c, 0.26 * q))
  r.addColorStop(1, css(c, 0))
  g.fillStyle = r
  g.fillRect(0, 0, W, H)
  // orbit bands, after the logo
  g.save()
  g.translate(sx, sy)
  g.rotate(t * 0.012)
  for (let j = 0; j < 9; j++) {
    const R = 210 + j * 92
    g.beginPath()
    g.arc(j * 13, j * 7, R, -2.7 + j * 0.11, 1.5 + j * 0.17)
    g.lineWidth = 30 + j * 2.5
    const lg = g.createLinearGradient(-R, -R, R, R)
    const cc = LIGHT > 0.5 ? [255, 255, 255] : c
    lg.addColorStop(0, css(cc, 0))
    lg.addColorStop(0.5, css(cc, (LIGHT > 0.5 ? 0.2 : 0.075) * q * (1 - j / 11)))
    lg.addColorStop(1, css(cc, 0))
    g.strokeStyle = lg
    g.stroke()
  }
  g.restore()
  const st = Math.min(P(t, at0('night') + 0.1, at0('night') + 2), 1 - P(t, at0('dawn') - 1, at0('dawn') + 4)) + Math.max(0, 0.35 * (1 - P(t, 14, 21)))
  if (st > 0)
    for (let j = 0; j < 150; j++) {
      const x = (j * 397.3 + 31) % W,
        y = (j * 211.7 + ((j * j) % 97)) % 780,
        tw = 0.45 + 0.55 * Math.sin(t * (0.6 + (j % 5) * 0.22) + j)
      g.fillStyle = css([215, 228, 235], st * tw * (0.16 + (0.5 * ((j * 7) % 10)) / 10))
      g.beginPath()
      g.arc(x, y, 0.6 + (j % 4) * 0.35, 0, 7)
      g.fill()
    }
}
let grain = []
function mkGrain() {
  let s = 1
  const r = () => (s = (s * 16807) % 2147483647) / 2147483647
  for (let k = 0; k < 4; k++) {
    const c = cvs(W, H),
      x = c.getContext('2d'),
      d = x.createImageData(W, H)
    for (let i = 0; i < d.data.length; i += 4) {
      const v = r() * 255
      d.data[i] = d.data[i + 1] = d.data[i + 2] = v
      d.data[i + 3] = 11
    }
    x.putImageData(d, 0, 0)
    grain.push(c)
  }
}
// ---------- text
function T(s, x, y, o = {}) {
  const { f = SANS, z = 40, w = 400, a = 1, c = FG, al = 'center', ls = 0, it = '' } = o
  if (a <= 0.002) return 0
  g.font = `${it} ${w} ${z}px ${f}`
  g.letterSpacing = ls + 'px'
  g.textAlign = al
  g.textBaseline = 'alphabetic'
  g.fillStyle = css(c, clamp(a))
  g.fillText(s, x, y)
  const m = g.measureText(s).width
  g.letterSpacing = '0px'
  return m
}
// words rise one after another
function words(s, x, y, o, k, out = 0) {
  const { z, f = SERIF, w = 400, ls = 0, c = FG, al = 'center', st = 0.09 } = o
  g.font = `${w} ${z}px ${f}`
  g.letterSpacing = ls + 'px'
  const ws = s.split(' '),
    sp = g.measureText(' ').width,
    wd = ws.map((q) => g.measureText(q).width)
  let X = al == 'center' ? x - (wd.reduce((a, b) => a + b, 0) + sp * (ws.length - 1)) / 2 : x
  ws.forEach((q, i) => {
    const e = oE(clamp((k - i * st) / 0.8)),
      a = Math.min(e * 1.3, 1) * (1 - out)
    T(q, X, y + (1 - e) * z * 0.42 - out * 12, { f, z, w, ls, c, a, al: 'left' })
    X += wd[i] + sp
  })
}
const rr = (c, x, y, w, h, r) => {
  c.beginPath()
  c.roundRect(x, y, w, h, r)
}
// ---------- assets
const IM = {},
  LOGO = {}
const img = (u) =>
  new Promise((s, j) => {
    const i = new Image()
    i.onload = () => s(i)
    i.onerror = () => j(u)
    i.src = u
  })
const AG = [
  ['claude', 'Claude Code', '#d97757'],
  ['openai', 'Codex', null],
  ['githubcopilot', 'Copilot', null],
  ['antigravity', 'Antigravity', '#3f83f8'],
  ['opencode', 'OpenCode', null],
  ['codebuddy', 'CodeBuddy', '#2f7cf6'],
  ['dsh', 'DeepSeek Harness', '#4d6bfe'],
  ['mcode', 'MiniMax Code', '#e0454f'],
  ['zcode', 'ZCode', null],
]
function logo(n, x, y, s, a = 1, col) {
  const e = AG.find((q) => q[0] == n),
    c = col || (e[2] ? hex(e[2]) : FG),
    key = n + c.map((v) => Math.round(v / 6)).join()
  let k = LOGO[key]
  if (!k) {
    k = cvs(320, 320)
    const q = k.getContext('2d')
    q.drawImage(IM[n], 0, 0, 320, 320)
    q.globalCompositeOperation = 'source-in'
    q.fillStyle = css(c)
    q.fillRect(0, 0, 320, 320)
    LOGO[key] = k
  }
  g.globalAlpha = clamp(a)
  g.drawImage(k, x - s / 2, y - s / 2, s, s)
  g.globalAlpha = 1
}
let shadowC
function mkShadow() {
  shadowC = cvs(900, 625)
  const x = shadowC.getContext('2d')
  x.filter = 'blur(34px)'
  x.fillStyle = '#000'
  rr(x, 100, 100, 700, 425, 14)
  x.fill()
}
// ---------- footage
const cache = new Map()
async function frame(c, t) {
  const n = clamp(Math.floor(t * 60) + 1, 1, NF[c]),
    k = c + n
  if (cache.has(k)) {
    const b = cache.get(k)
    cache.delete(k)
    cache.set(k, b)
    return b
  }
  const b = await createImageBitmap(await (await fetch(`fr/${c}/${String(n).padStart(5, '0')}.jpg`)).blob())
  cache.set(k, b)
  if (cache.size > 26) {
    const o = cache.keys().next().value
    cache.get(o).close()
    cache.delete(o)
  }
  return b
}
let NF = {}
const DARK = { panel: 1, sessions: 1, tasks: 1, local: 1, relayA: 1, relayB: 1, tabs: 1, busy: 1 }
let NEED = []
const GOT = {}
const F = (c, t) => {
  if (!NF[c]) c = 'usage'
  const k = c + clamp(Math.floor(t * 60) + 1, 1, NF[c])
  if (!GOT[k]) NEED.push([c, t, k])
  return GOT[k]
}
const CW = 2800,
  CH = 1700,
  WX = 260,
  WY = 54
const wc = cvs(CW, CH),
  wx = wc.getContext('2d')
// one app window, 1400×850 points: rounded, with the real window buttons (the recorder replaces them with its own badge)
function appImg(c, t) {
  const b = F(c, t)
  if (!b) return null
  return { b, d: DARK[c] }
}
function paint(ctx, im, x, y, s) {
  ctx.save()
  rr(ctx, x, y, 1400 * s, 850 * s, 17 * s)
  ctx.clip()
  ctx.imageSmoothingQuality = 'high'
  ctx.drawImage(im.b, x, y, 1400 * s, 850 * s)
  // window buttons
  ctx.drawImage(im.b, 170, 34, 60, 40, x + 6 * s, y + 8 * s, 106 * s, 36 * s)
  ;['#ff5f57', '#febc2e', '#28c840'].forEach((c, i) => {
    ctx.beginPath()
    ctx.arc(x + (26 + 23 * i) * s, y + 26 * s, 6.8 * s, 0, 7)
    ctx.fillStyle = c
    ctx.fill()
  })
  ctx.restore()
  rr(ctx, x + 0.5, y + 0.5, 1400 * s - 1, 850 * s - 1, 17 * s)
  ctx.strokeStyle = im.d ? 'rgba(255,255,255,.16)' : 'rgba(20,30,40,.14)'
  ctx.lineWidth = 1
  ctx.stroke()
}
const L = cvs(W, H),
  lx = L.getContext('2d')
// camera keys: [t, focus x, focus y, zoom]
function cam(K, t) {
  let i = 0
  if (t <= K[0][0]) i = 0
  while (i < K.length - 2 && t > K[i + 1][0]) i++
  const a = K[i],
    b = K[Math.min(i + 1, K.length - 1)],
    k = io(P(t, a[0], b[0] || a[0] + 1)),
    z = Math.exp(lerp(Math.log(a[3]), Math.log(b[3]), k)) * (1 + 0.004 * Math.sin(t * 0.5))
  let x = lerp(a[1], b[1], k),
    y = lerp(a[2], b[2], k)
  const CY = WY + 425
  if (1400 * z >= W) x = clamp(x, 960 / z, 1400 - 960 / z)
  else x = lerp(x, 700, 0.75)
  if (850 * z >= 930) y = clamp(y, CY / z, 850 - (930 - CY) / z)
  else y = 425
  return { x, y, z, sx: (p) => 960 + (p - x) * z, sy: (p) => CY + (p - y) * z }
}
function win(im, C, o = {}) {
  if (!im) return
  const { a = 1, dy = 0, s = 1, spot = null, cur = null, over = null } = o
  const z = C.z * s,
    X = 960 + (0 - C.x) * z,
    Y = WY + 425 + (0 - C.y) * z + dy
  g.globalAlpha = a * (LIGHT > 0.5 ? 0.34 : 0.6) * (1 - ss(P(C.z, 1.02, 1.2)))
  g.drawImage(shadowC, X - 200 * z, Y - 200 * z + 34 * z, 1800 * z, 1250 * z)
  g.globalAlpha = 1
  lx.clearRect(0, 0, W, H)
  paint(lx, im, X, Y, z)
  if (spot && spot[4] > 0) {
    const [qx, qy, qw, qh, q] = spot
    lx.save()
    lx.globalCompositeOperation = 'source-atop'
    lx.beginPath()
    lx.rect(0, 0, W, H)
    lx.roundRect(X + qx * z, Y + qy * z, qw * z, qh * z, 12 * z)
    lx.fillStyle = `rgba(12,20,28,${0.6 * q})`
    lx.fill('evenodd')
    lx.restore()
  }
  if (over) over(lx, X, Y, z)
  if (cur) cursor(lx, cur, X, Y, z)
  const m = ss(P(C.z, 1.02, 1.16))
  if (m > 0) {
    lx.save()
    lx.globalCompositeOperation = 'destination-in'
    const q = lx.createLinearGradient(0, 850, 0, 934)
    q.addColorStop(0, '#000')
    q.addColorStop(1, `rgba(0,0,0,${1 - m})`)
    lx.fillStyle = q
    lx.fillRect(0, 0, W, H)
    lx.restore()
  }
  g.globalAlpha = a
  g.drawImage(L, 0, 0)
  g.globalAlpha = 1
}
// cursor: path [[t,x,y]...], clicks [t...]
function cursor(c, { p, k, t, a = 1 }, X, Y, z) {
  if (a <= 0 || t < p[0][0]) return
  let i = 0
  while (i < p.length - 2 && t > p[i + 1][0]) i++
  const A = p[i],
    B = p[Math.min(i + 1, p.length - 1)],
    q = io(P(t, A[0], B[0] || A[0] + 1)),
    x = X + lerp(A[1], B[1], q) * z,
    y = Y + lerp(A[2], B[2], q) * z - Math.sin(q * Math.PI) * 14 * z
  let pr = 0
  for (const u of k) {
    const e = t - u
    if (e > 0 && e < 0.55) {
      c.beginPath()
      c.arc(x, y, 6 + 44 * oC(e / 0.55), 0, 7)
      c.strokeStyle = `rgba(74,155,245,${0.75 * (1 - e / 0.55)})`
      c.lineWidth = 3
      c.stroke()
    }
    pr = Math.max(pr, 1 - Math.abs(e + 0.01) / 0.11)
  }
  const s = 1.55 * (1 - 0.16 * clamp(pr))
  const v = Math.min(a, P(t, p[0][0], p[0][0] + 0.25))
  c.save()
  c.globalAlpha = v
  c.translate(x, y)
  c.scale(s, s)
  c.shadowColor = 'rgba(0,0,0,.4)'
  c.shadowBlur = 7
  c.shadowOffsetY = 2
  c.beginPath()
  ;[
    [0, 0],
    [0, 16.2],
    [3.9, 12.6],
    [6.5, 18.6],
    [9, 17.5],
    [6.5, 11.7],
    [11.7, 11.7],
  ].forEach(([a, b], i) => (i ? c.lineTo(a, b) : c.moveTo(a, b)))
  c.closePath()
  c.fillStyle = '#0d0f12'
  c.fill()
  c.shadowColor = 'transparent'
  c.lineWidth = 1.3
  c.strokeStyle = '#fff'
  c.lineJoin = 'round'
  c.stroke()
  c.restore()
}
function ring(x, y, s, rot = 0, a = 1) {
  g.save()
  g.translate(x, y)
  g.rotate(rot)
  g.globalAlpha = clamp(a)
  g.imageSmoothingQuality = 'high'
  g.drawImage(LIGHT > 0.5 ? IM.day : IM.amber, -s / 2, -s / 2, s, s)
  g.restore()
  g.globalAlpha = 1
}
// ---------- scenes (t is seconds from the scene start)
const AP = [0.625, 1.875, 3.125, 4.375, 5.625, 6.875, 8.125, 9.375, 10.625],
  PO = [
    [430, 300],
    [1490, 330],
    [960, 235],
    [330, 640],
    [1590, 655],
    [1030, 690],
    [600, 500],
    [1330, 500],
    [720, 205],
  ]
const S = {}
S.noise = (t) => {
  const out = iC(P(t, 13.3, 15)),
    sq = ss(P(t, 8.5, 13))
  AG.forEach((q, i) => {
    const k = oB(P(t, AP[i], AP[i] + 0.55))
    if (t < AP[i]) return
    let [x, y] = PO[i]
    const w = 430,
      h = 268
    x += Math.sin(t * 0.5 + i * 2) * 9
    y += Math.cos(t * 0.43 + i) * 7
    x = lerp(x, 960 + (x - 960) * 0.8, sq)
    y = lerp(y, 470 + (y - 470) * 0.82, sq)
    x = lerp(x, 960, out)
    y = lerp(y, 440, out)
    const s = k * (1 - out * 0.98)
    g.save()
    g.translate(x, y)
    g.rotate((i % 2 ? -1 : 1) * 0.012 * sq + out * (i - 4) * 0.35)
    g.scale(s, s)
    g.globalAlpha = clamp(k) * (1 - out * 0.4)
    rr(g, -w / 2, -h / 2, w, h, 16)
    g.fillStyle = css(mix(hex('#121c27'), hex('#1d2935'), i / 8), 0.95)
    g.fill()
    g.strokeStyle = css(MIST, 0.32)
    g.lineWidth = 1.5
    g.stroke()
    for (let j = 0; j < 3; j++) {
      g.beginPath()
      g.arc(-w / 2 + 20 + j * 16, -h / 2 + 20, 4.5, 0, 7)
      g.fillStyle = css(MIST, 0.35)
      g.fill()
    }
    g.beginPath()
    g.moveTo(-w / 2, -h / 2 + 40)
    g.lineTo(w / 2, -h / 2 + 40)
    g.strokeStyle = css(MIST, 0.16)
    g.stroke()
    logo(q[0], 0, -2, 74, 1)
    g.globalAlpha = 1
    T(q[1], 0, 78, { z: 24, w: 500, c: CREAM, a: 0.86 * k })
    const nb = Math.floor(clamp((t - AP[i] - 1.2) / 1.5, 0, 9))
    if (nb > 0) {
      const u = P((t - AP[i] - 1.2) % 1.5, 0, 0.25),
        r = 17 * (1 + 0.25 * (1 - u))
      g.beginPath()
      g.arc(w / 2 - 6, -h / 2 + 6, r, 0, 7)
      g.fillStyle = css(hex('#e2714c'))
      g.fill()
      T(String(nb), w / 2 - 6, -h / 2 + 13, { z: 20, w: 600, c: [255, 255, 255] })
    }
    g.restore()
  })
  const y = oE(P(t, 10.6, 11.4)) * (1 - P(t, 13.2, 13.8))
  if (y > 0) {
    g.save()
    const r = g.createRadialGradient(960, 470, 0, 960, 470, 420)
    r.addColorStop(0, css([6, 10, 15], 0.72 * y))
    r.addColorStop(1, css([6, 10, 15], 0))
    g.fillStyle = r
    g.fillRect(0, 0, W, H)
    g.restore()
    cursor(
      g,
      {
        p: [
          [0, 0, 0],
          [1, 0, 0],
        ],
        k: [],
        t: 5,
        a: y,
      },
      960,
      440,
      1.6,
    )
    T(lb('you'), 985, 520, { f: `${SERIF},${SANS}`, z: 54, c: PEACH, a: y })
  }
}
S.title = (t, D) => {
  const k = oE(P(t, 0, 2.2)),
    mv = io(P(t, 1.9, 3)),
    out = ss(P(t, 8.7, 9.7)),
    fl = 1 - P(t, 0, 0.7)
  if (fl > 0) {
    const r = g.createRadialGradient(960, 440, 0, 960, 440, 900)
    r.addColorStop(0, css([255, 226, 196], 0.8 * fl * fl))
    r.addColorStop(1, css([255, 226, 196], 0))
    g.fillStyle = r
    g.fillRect(0, 0, W, H)
  }
  const y = 400 - out * 60,
    a = 1 - out
  ring(lerp(960, 745, mv), y, lerp(0.15, 1, k) * lerp(340, 250, mv), (1 - k) * -4.5 + t * 0.015, Math.min(1, k * 2) * a)
  const w = P(t, 2.35, 3.6)
  T('D1V', 905 + (1 - oE(w)) * 60, y + 72, { z: 210, w: 700, ls: -8, al: 'left', a: oE(w) * a })
  if (t > 5) words('Every agent. One window.', 960, 700 - out * 40, { z: 104, ls: -1.5, st: 0.13 }, t - 5, out)
}
const SZ = [
  ['D1V', '30 MB', 30, null],
  ['OpenCode', '373 MB', 373, 'opencode'],
  ['Claude', '736 MB', 736, 'claude'],
  ['WorkBuddy', '1.0 GB', 1024, 'codebuddy'],
  ['ChatGPT', '1.6 GB', 1638, 'openai'],
]
S.size = (t) => {
  const out = ss(P(t, 11.6, 12.4)),
    pull = io(P(t, 5.4, 7.2))
  if (t < 12.4) {
    const k = 11.6,
      s = SZ.map((q) => Math.sqrt(q[2]) * k),
      gap = 58,
      tot = s.reduce((a, b) => a + b, 0) + gap * 4
    let x = 960 - tot / 2
    const by = 800
    SZ.forEach((q, i) => {
      let e = i ? oB(P(t, 6.9 + i * 0.625 - 0.02, 7.4 + i * 0.625)) : 1
      if (i && t < 6.9 + i * 0.625 - 0.02) e = 0
      const w = s[i]
      if (!i) {
        const n = t > 2.3 ? 1 : 0,
          big = lerp(230, w, pull),
          cx = lerp(960, x + w / 2, pull),
          cy = lerp(410, by - w / 2, pull),
          k0 = oB(P(t, 0.2, 0.9))
        const ib = big * k0 * 1.22
        g.globalAlpha = 1 - out
        g.drawImage(IM.icon, cx - ib / 2, cy - ib / 2, ib, ib)
        g.globalAlpha = 1
        if (n) {
          const kk = oE(P(t, 2.5, 3.6)),
            v = Math.round(30 * kk)
          T(`${v} MB`, cx, lerp(720, by + 58, pull), { z: lerp(170, 34, pull), w: 650, ls: lerp(-6, 0, pull), a: kk * (1 - out) })
        }
        T('D1V', cx, by - w - 22, { z: 26, w: 600, a: P(t, 6.6, 7.2) * (1 - out) })
      } else if (e > 0) {
        const h = w * e
        rr(g, x, by - h, w, h, Math.min(26, w * 0.08))
        g.fillStyle = css(INK, 0.075 * (1 - out))
        g.fill()
        g.strokeStyle = css(INK, 0.28 * (1 - out))
        g.lineWidth = 1.5
        g.stroke()
        logo(q[3], x + w / 2, by - w / 2, w * 0.26, clamp(e) * (1 - out) * 0.9)
        T(q[1], x + w / 2, by + 58, { z: 34, w: 600, a: clamp(e) * (1 - out) })
        T(q[0], x + w / 2, by - w - 22, { z: 26, w: 500, a: clamp(e) * (1 - out) * 0.8 })
      }
      x += w + gap
    })
    T(lb('installNote'), 960, 905, { z: 20, w: 400, a: 0.55 * P(t, 7.6, 8.3) * (1 - out) })
  }
  if (t > 12.4) {
    const a = t - 12.5,
      o = ss(P(t, 18.9, 19.7))
    const u = P(a, 0, 1)
    words('Native.', 640, 430, { z: 150, ls: -3 }, a, o)
    T(lb('native'), 640, 500, { z: 26, w: 400, a: 0.65 * P(a, 0.4, 1) * (1 - o) })
    const b = t - (MODE == 'vo' ? 15.6 : 15)
    if (b > 0) {
      const v = (4 * oE(P(b, 0, 1))).toFixed(0)
      T(`${v} MB`, 1290, 430, { z: 150, w: 650, ls: -5, a: oE(P(b, 0, 0.8)) * (1 - o) })
      T(lb('engine'), 1290, 500, { z: 26, a: 0.65 * P(b, 0.3, 1) * (1 - o) })
    }
    g.beginPath()
    for (let x = 380; x <= 1540; x += 3) {
      const q = (x - 380) / 1160,
        ph = q * 3.2 - a * 0.55
      const f = ph - Math.floor(ph),
        y = 690 - (Math.exp(-Math.pow((f - 0.5) / 0.018, 2)) * 56 - Math.exp(-Math.pow((f - 0.54) / 0.02, 2)) * 24) * (1 - o)
      x == 380 ? g.moveTo(x, y) : g.lineTo(x, y)
    }
    const lg = g.createLinearGradient(380, 0, 1540, 0)
    lg.addColorStop(0, css(hex('#cf7a4c'), 0))
    lg.addColorStop(0.5, css(hex('#cf7a4c'), u * (1 - o)))
    lg.addColorStop(1, css(hex('#cf7a4c'), 0))
    g.strokeStyle = lg
    g.lineWidth = 3
    g.stroke()
  }
}
const timeCard = (s, t, a, b) => {
  const o = ss(P(t, b - 0.6, b))
  if (t < a || t > b) return
  const k = oE(P(t, a, a + 0.9))
  T(s, 960, 560 + (1 - k) * 40 - o * 50, { f: SERIF, z: 300, ls: -8, a: k * (1 - o) })
}
S.ask = (t) => {
  timeCard('09:00', t, 0.1, 1.95)
  const e = oE(P(t, 1.75, 2.95))
  if (t < 1.75) return
  const c = t - 1.5
  win(
    appImg('ask', c),
    cam(
      [
        [0, 700, 425, 1],
        [3, 700, 425, 1],
        [4.2, 840, 430, 1.55],
        [6, 840, 430, 1.55],
        [7.1, 840, 425, 1],
        [7.8, 840, 640, 1],
        [9.2, 840, 650, 1.5],
        [12.9, 840, 620, 1.5],
        [14.4, 840, 560, 1.18],
        [20, 840, 560, 1.24],
      ],
      t,
    ),
    {
      a: P(t, 1.75, 1.92),
      dy: (1 - e) * 900,
      cur: {
        p: [
          [2.4, 1180, 700],
          [3.6, 720, 412],
          [4.6, 760, 470],
          [6.6, 900, 560],
        ],
        k: [],
        t,
        a: 1 - P(t, 6, 6.6),
      },
    },
  )
}
// ---------- drawn pieces
const GUIDE = []
// a plain macOS window: x, y, w, h, title. Returns nothing; draw the contents after it.
function box(x, y, w, h, title, o = {}) {
  const { a = 1, r = 16, bg = '#ffffff', bar = '#f3f3f2', halo = 0 } = o
  g.save()
  g.globalAlpha = a
  g.shadowColor = 'rgba(30,40,55,.30)'
  g.shadowBlur = 60
  g.shadowOffsetY = 26
  rr(g, x, y, w, h, r)
  g.fillStyle = bg
  g.fill()
  g.shadowColor = 'transparent'
  g.save()
  rr(g, x, y, w, h, r)
  g.clip()
  g.fillStyle = bar
  g.fillRect(x, y, w, 46)
  g.fillStyle = 'rgba(20,30,40,.09)'
  g.fillRect(x, y + 45, w, 1)
  g.restore()
  if (halo) {
    g.save()
    g.filter = 'blur(7px)'
    rr(g, x - 2, y - 2, w + 4, h + 4, r + 2)
    g.strokeStyle = `rgba(245,143,33,${0.75 * halo})`
    g.lineWidth = 13
    g.stroke()
    g.filter = 'none'
    g.restore()
    rr(g, x - 1, y - 1, w + 2, h + 2, r + 1)
    g.strokeStyle = `rgba(245,143,33,${halo})`
    g.lineWidth = 3.5
    g.stroke()
  } else {
    rr(g, x + 0.5, y + 0.5, w - 1, h - 1, r)
    g.strokeStyle = 'rgba(20,30,40,.14)'
    g.lineWidth = 1
    g.stroke()
  }
  ;['#ff5f57', '#febc2e', '#28c840'].forEach((c, i) => {
    g.beginPath()
    g.arc(x + 24 + i * 22, y + 23, 6.5, 0, 7)
    g.fillStyle = c
    g.fill()
  })
  if (title) T(title, x + w / 2, y + 30, { z: 18, w: 600, c: [60, 66, 74], a })
  g.restore()
}
// a physical key. p: 0 up, 1 down
function key(x, y, s, p, label, o = {}) {
  const { a = 1, globe = 0, glow = 0, z = 0.3, w = s } = o
  if (a <= 0) return
  g.save()
  g.globalAlpha = a
  g.translate(x, y)
  const r = s * 0.2,
    d = s * 0.075 * (1 - p)
  if (glow > 0) {
    const q = g.createRadialGradient(0, 0, s * 0.3, 0, 0, s * 1.25)
    q.addColorStop(0, css(PEACH, 0.75 * glow))
    q.addColorStop(1, css(PEACH, 0))
    g.fillStyle = q
    g.fillRect(-s * 1.3, -s * 1.3, s * 2.6, s * 2.6)
  }
  g.shadowColor = `rgba(40,50,65,${0.34 - 0.16 * p})`
  g.shadowBlur = s * (0.2 - 0.12 * p)
  g.shadowOffsetY = s * (0.12 - 0.09 * p)
  rr(g, -w / 2, -s / 2, w, s, r)
  g.fillStyle = '#c9ccd0'
  g.fill()
  g.shadowColor = 'transparent'
  const l = g.createLinearGradient(0, -s / 2 - d, 0, s / 2 - d)
  l.addColorStop(0, p > 0.5 ? '#eceef0' : '#ffffff')
  l.addColorStop(1, p > 0.5 ? '#e2e5e8' : '#f0f1f2')
  rr(g, -w / 2, -s / 2 - d, w, s - s * 0.03, r)
  g.fillStyle = l
  g.fill()
  g.strokeStyle = 'rgba(30,40,55,.13)'
  g.lineWidth = Math.max(1, s * 0.006)
  g.stroke()
  if (globe) {
    T(label, w / 2 - s * 0.17, -s * 0.2 - d, { z: s * 0.2, w: 500, al: 'right', c: INK })
    g.strokeStyle = css(INK, 0.85)
    g.lineWidth = s * 0.013
    const R = s * 0.095,
      X = -w / 2 + s * 0.24,
      Y = s * 0.25 - d
    g.beginPath()
    g.arc(X, Y, R, 0, 7)
    g.moveTo(X - R, Y)
    g.lineTo(X + R, Y)
    g.moveTo(X, Y - R)
    g.lineTo(X, Y + R)
    g.stroke()
    g.beginPath()
    g.ellipse(X, Y, R * 0.45, R, 0, 0, 7)
    g.stroke()
  } else if (label) T(label, 0, s * z * 0.36 - d, { z: s * z, w: 500, c: INK })
  g.restore()
}
const press = (t, D) => {
  let p = 0
  for (const [a, b] of D) p = Math.max(p, ss(P(t, a - 0.05, a)) * (1 - ss(P(t, b, b + 0.09))))
  return p
}
// D1V's voice pill: a mark, one line of text, and a quiet hint
function pill(x, y, txt, hint, k, o = {}) {
  const { live = 0, done = 0, t = 0, ph = 0 } = o
  if (k <= 0) return
  g.save()
  g.globalAlpha = clamp(k)
  g.translate(x, y + (1 - k) * 16)
  g.font = `500 25px ${SANS}`
  const tw = g.measureText(txt).width
  g.font = `400 19px ${SANS}`
  const hw = hint ? g.measureText(hint).width + 22 : 0,
    w = tw + hw + 92,
    h = 64
  g.shadowColor = 'rgba(30,40,55,.28)'
  g.shadowBlur = 34
  g.shadowOffsetY = 10
  rr(g, -w / 2, -h / 2, w, h, 32)
  g.fillStyle = 'rgba(252,252,251,.94)'
  g.fill()
  g.shadowColor = 'transparent'
  g.strokeStyle = 'rgba(255,255,255,.9)'
  g.lineWidth = 1.5
  g.stroke()
  const X = -w / 2 + 38
  if (done) {
    g.beginPath()
    g.arc(X, 0, 13, 0, 7)
    g.fillStyle = '#31a24c'
    g.fill()
    g.beginPath()
    g.moveTo(X - 6, 0)
    g.lineTo(X - 1.5, 5)
    g.lineTo(X + 6.5, -5)
    g.strokeStyle = '#fff'
    g.lineWidth = 2.8
    g.lineCap = 'round'
    g.stroke()
  } else
    for (let i = 0; i < 4; i++) {
      const q = 6 + (live ? 18 * Math.abs(Math.sin(t * (7 + i * 1.7) + i * 1.9) * Math.sin(t * 2.3 + i)) : 0)
      rr(g, X - 12 + i * 7, -q / 2, 4, q, 2)
      g.fillStyle = '#cf7a4c'
      g.fill()
    }
  T(txt, -w / 2 + 66, 9, { z: 25, w: 500, al: 'left', c: ph ? [140, 146, 152] : INK })
  if (hint) T(hint, w / 2 - 26, 7, { z: 19, al: 'right', c: [140, 146, 152] })
  g.restore()
}
// a macOS menu at x, y; hi is the highlighted row
function menu(c, x, y, rows, hi, o = {}) {
  const { w = 230, rh = 27, a = 1, s = 1, dark = 0, tick = -1 } = o
  if (a <= 0) return
  c.save()
  c.globalAlpha = a
  c.translate(x, y)
  c.scale(s, s)
  c.shadowColor = 'rgba(20,30,45,.35)'
  c.shadowBlur = 30
  c.shadowOffsetY = 10
  rr(c, 0, 0, w, rows.length * rh + 12, 11)
  c.fillStyle = dark ? '#2b2d30' : '#fbfbfa'
  c.fill()
  c.shadowColor = 'transparent'
  c.strokeStyle = dark ? 'rgba(255,255,255,.16)' : 'rgba(20,30,40,.14)'
  c.lineWidth = 1
  c.stroke()
  c.textAlign = 'left'
  c.textBaseline = 'alphabetic'
  c.font = `400 14px ${SANS}`
  rows.forEach((r, i) => {
    const h = i == hi
    if (h) {
      rr(c, 5, 6 + i * rh, w - 10, rh, 6)
      c.fillStyle = '#0a6cf5'
      c.fill()
    }
    c.fillStyle = h || dark ? '#fff' : '#1b2026'
    if (i == tick) c.fillText('✓', 13, 6 + i * rh + 18.5)
    c.fillText(r, 30, 6 + i * rh + 18.5)
  })
  c.restore()
}
const typed = (s, k) => s.slice(0, Math.floor(clamp(k) * s.length + 0.001))
// ---------- the new scenes
S.import = (t) => {
  const c = t < 3.9 ? Math.min(t - 0.4, 3.2) : Math.max(3.2, 3.3 + (t - 5) * 1.5),
    e = oE(P(t, 0.05, 1.3)),
    out = iC(P(t, 9.25, 10)),
    C = cam(
      [
        [0, 700, 425, 0.74],
        [4.1, 700, 425, 0.74],
        [5.05, 700, 400, 1.42],
        [7, 700, 400, 1.42],
        [8, 470, 425, 1.18],
        [10, 470, 425, 1.2],
      ],
      t,
    ),
    k = 1 - ss(P(t, 4.1, 4.8))
  // each app's conversations stream into the window
  const src = [
    ['claude', 'Claude Code', 2.5],
    ['openai', 'Codex', 3.3],
    ['opencode', 'OpenCode', 3.85],
    ['githubcopilot', 'Copilot', 4.2],
  ]
  win(appImg('import', clamp(c, 0, 9.2)), C, {
    a: P(t, 0.05, 0.25) * (1 - P(t, 9.8, 10)),
    dy: (1 - e) * 800 + out * 900,
    cur: {
      p: [
        [1.1, 900, 500],
        [1.75, 1347, 28],
        [2.2, 1347, 28],
        [4.4, 922, 178],
        [5.6, 922, 178],
        [6.6, 1040, 330],
      ],
      k: [1.93, 5.3],
      t,
      a: 1 - P(t, 6.4, 6.9),
    },
  })
  if (k > 0)
    src.forEach((q, i) => {
      const n = oB(P(t, 0.5 + i * 0.16, 1.1 + i * 0.16))
      if (t < 0.5 + i * 0.16) return
      const x = lerp(-80, 228, k),
        y = 150 + i * 185,
        on = t > q[2] ? 1 : 0,
        u = Math.exp(-Math.max(0, t - q[2]) * 3) * on
      for (let j = 0; j < 7; j++) {
        const f = (t * 0.42 + j / 7 + i * 0.19) % 1,
          A = [x + 60, y],
          B = [x + 230, y],
          D = [380, 470],
          E = [640, 430],
          z = 1 - f,
          X = z * z * z * A[0] + 3 * z * z * f * B[0] + 3 * z * f * f * D[0] + f * f * f * E[0],
          Y = z * z * z * A[1] + 3 * z * z * f * B[1] + 3 * z * f * f * D[1] + f * f * f * E[1]
        if (X < 470) {
          g.globalAlpha = k * Math.sin(Math.PI * clamp(f * 1.7)) * (on ? 0.85 : 0.28) * P(t, 1.2, 2)
          rr(g, X - 17, Y - 5, 34 - (j % 3) * 7, 10, 5)
          g.fillStyle = css(j % 2 ? hex('#cf7a4c') : INK, 0.55)
          g.fill()
          g.globalAlpha = 1
        }
      }
      g.save()
      g.globalAlpha = k * clamp(n)
      g.beginPath()
      g.arc(x, y, (50 + 9 * u) * n, 0, 7)
      g.fillStyle = 'rgba(255,255,255,.95)'
      g.shadowColor = 'rgba(40,50,60,.18)'
      g.shadowBlur = 26
      g.shadowOffsetY = 8
      g.fill()
      g.restore()
      logo(q[0], x, y, (56 + 8 * u) * n, k)
      T(q[1], x, y + 82, { z: 21, w: 500, a: k * 0.8 * P(t, 1 + i * 0.16, 1.5 + i * 0.16) })
    })
}
const MODES = ['Read Only', 'Ask', 'Accept Edits', 'Bypass Permissions']
S.access = (t) => {
  const C = cam(
      [
        [0, 840, 560, 1.24],
        [1.7, 840, 560, 1.5],
        [3.3, 840, 560, 1.5],
        [4.5, 1060, 700, 1.7],
        [6.3, 1060, 700, 1.7],
        [7.4, 700, 425, 1],
      ],
      t,
    ),
    chosen = t > 6.02,
    gi = oE(P(t, 6.35, 7.4)),
    go = iC(P(t, 11.75, 12.4))
  win(appImg('approve', t - 0.3), C, {
    a: 1 - P(t, 12.2, 12.5),
    dy: go * 600,
    over: (c, X, Y, z) => {
      if (chosen) {
        c.fillStyle = '#ffffff'
        c.fillRect(X + 1060 * z, Y + 818 * z, 164 * z, 26 * z)
        c.textAlign = 'left'
        c.textBaseline = 'alphabetic'
        c.font = `500 ${11.5 * z}px ${SANS}`
        c.fillStyle = '#d0661f'
        c.fillText('Bypass Permissions', X + 1082 * z, Y + 834 * z)
        c.beginPath()
        c.moveTo(X + 1207 * z, Y + 828 * z)
        c.lineTo(X + 1211 * z, Y + 832 * z)
        c.lineTo(X + 1215 * z, Y + 828 * z)
        c.strokeStyle = '#d0661f'
        c.lineWidth = 1.6 * z
        c.stroke()
        c.beginPath()
        c.arc(X + 1071 * z, Y + 830 * z, 4.2 * z, 0, 7)
        c.fillStyle = '#d0661f'
        c.fill()
      }
      const m = P(t, 4.92, 5.02) * (1 - P(t, 6.12, 6.3))
      if (m > 0) menu(c, X + 1018 * z, Y + 694 * z, MODES, t < 5.2 ? -1 : t < 5.4 ? 1 : t < 5.55 ? 2 : 3, { a: m, s: z, tick: 1, w: 206 })
    },
    cur: {
      p: [
        [0.6, 1000, 640],
        [2.6, 512, 703],
        [3.4, 512, 703],
        [4.6, 1187, 830],
        [5, 1187, 830],
        [5.75, 1100, 794],
        [6.1, 1100, 794],
      ],
      k: [2.9, 4.88, 6],
      t,
      a: 1 - P(t, 6.2, 6.5),
    },
  })
  if (gi > 0 && t < 12.45) {
    g.fillStyle = `rgba(22,32,44,${0.3 * P(t, 6.4, 7) * (1 - go)})`
    g.fillRect(0, 0, W, H)
    const ST = [0, 7.95, 8.55, 9.5, 10.1],
      HT = [444, 505, 474, 535, 347]
    let i = 0
    while (i < 4 && t >= ST[i + 1]) i++
    const q = ss(P(t, ST[i], ST[i] + 0.3)),
      h = i ? lerp(HT[i - 1], HT[i], q) : HT[0],
      z = 1.66,
      w = 460 * z,
      x = 960 - w / 2,
      y = 476 - (h * z) / 2 + (1 - gi) * 760 + go * 900,
      b = 1 + 0.012 * Math.exp(-Math.max(0, t - 10.1) * 5) * (i == 4)
    g.save()
    g.translate(960, 476)
    g.scale(b, b)
    g.translate(-960, -476)
    g.shadowColor = 'rgba(15,25,38,.45)'
    g.shadowBlur = 80
    g.shadowOffsetY = 34
    rr(g, x, y, w, h * z, 17 * z)
    g.fillStyle = '#fff'
    g.fill()
    g.shadowColor = 'transparent'
    g.save()
    rr(g, x, y, w, h * z, 17 * z)
    g.clip()
    g.imageSmoothingQuality = 'high'
    if (i && q < 1) {
      g.drawImage(GUIDE[i - 1], x, y, w, HT[i - 1] * z)
      g.globalAlpha = q
    }
    g.drawImage(GUIDE[i], x, y, w, HT[i] * z)
    g.restore()
    const top = 476 - (h * z) / 2,
      K = [
        [7, 400, 420],
        [7.6, 160, 265],
        [8.1, 160, 265],
        [9.05, 160, 377],
        [9.6, 160, 377],
        [11.1, 389, 309],
        [11.8, 389, 309],
      ]
    cursor(g, { p: K, k: [7.85, 9.4, 11.55], t, a: 1 - P(t, 11.7, 11.95) }, x, top, z)
    g.restore()
  }
}
// voice: one key, three gestures. [down, up] times of the key
const VP = [
    [3, 6.55],
    [9.75, 9.9],
    [10.3, 12.5],
    [16, 16.13],
    [16.33, 16.46],
    [16.66, 16.79],
  ],
  VG = [
    [2.3, 9.05, 2.7, 7.6],
    [9.05, 15.2, 9.4, 13.6],
    [15.2, 22.6, 15.6, 18],
  ]
const KB = [13, 13, 12, 11, 9]
S.voice = (t) => {
  const out = ss(P(t, 21.85, 22.45)),
    mv = io(P(t, 1.15, 2.45)),
    p = press(t, VP),
    kx = lerp(960 - 6.5 * 92 + 46, 470, mv),
    ky = lerp(300 + 4 * 92, 390, mv),
    ks = lerp(80, 300, mv)
  // the keyboard falls away and leaves one key
  if (t < 2.4)
    KB.forEach((n, r) => {
      for (let i = 0; i < n; i++) {
        const tot = 13 * 92,
          w = (tot - (n - 1) * 12) / n,
          X = 960 - tot / 2 + i * (w + 12) + w / 2,
          Y = 300 + r * 92
        if (r == 4 && i == 0) continue
        const d = ((i * 7 + r * 5) % 11) / 11,
          fa = iC(P(t, 0.95 + d * 0.45, 1.75 + d * 0.45)),
          e = oE(P(t, 0.05 + d * 0.15, 0.6 + d * 0.15))
        key(X, Y + fa * 560, 80, 0, '', { a: (1 - fa) * e, w })
      }
    })
  key(kx, ky, ks, p, 'fn', { a: oE(P(t, 0.05, 0.6)) * (1 - out), globe: 1, glow: Math.max(p * 0.9, 0.5 * Math.sin(Math.PI * P(t, 1.2, 2.6))) })
  if (t < 2.2) return
  const G = t < VG[1][0] ? 0 : t < VG[2][0] ? 1 : 2,
    [ga, gb, la, lz] = VG[G],
    a = P(t, ga, ga + 0.35) * (1 - P(t, gb - 0.3, gb)) * (1 - out)
  // what the finger does, drawn as it happens
  const x0 = 250,
    x1 = 690,
    X = (u) => lerp(x0, x1, P(u, la, lz))
  g.globalAlpha = a
  g.beginPath()
  g.moveTo(x0, 668)
  g.lineTo(x1, 668)
  g.strokeStyle = css(INK, 0.16)
  g.lineWidth = 2
  g.stroke()
  VP.forEach(([d, u]) => {
    if (d < ga || d > gb || t < d) return
    const L = X(d),
      r = X(Math.min(t, u)),
      h = t < u ? 26 : 20
    rr(g, L - h / 2, 668 - h / 2, Math.max(h, r - L + h), h, h / 2)
    g.fillStyle = t < u ? '#cf7a4c' : css(INK, 0.82)
    g.fill()
  })
  g.globalAlpha = 1
  T(lb(['hold', 'tapHold', 'tap3'][G]), 470, 760, { f: `${SERIF},${SANS}`, z: 58, ls: -0.5, a: a * P(t, la, la + 0.4) })
  // the desktop on the right
  const dx = 820,
    dy = 96,
    dw = 980,
    dh = 780,
    e = oE(P(t, 2, 3.1)) * (1 - out)
  if (e <= 0) return
  g.save()
  g.globalAlpha = e
  g.translate((1 - e) * 160, 0)
  g.shadowColor = 'rgba(30,40,55,.28)'
  g.shadowBlur = 70
  g.shadowOffsetY = 30
  rr(g, dx, dy, dw, dh, 26)
  const wp = g.createLinearGradient(dx, dy, dx + dw, dy + dh)
  wp.addColorStop(0, '#a9c3cb')
  wp.addColorStop(0.55, '#e3d3c2')
  wp.addColorStop(1, '#eeb487')
  g.fillStyle = wp
  g.fill()
  g.shadowColor = 'transparent'
  rr(g, dx, dy, dw, dh, 26)
  g.clip()
  for (let j = 0; j < 5; j++) {
    g.beginPath()
    g.arc(dx + 760 + j * 22, dy + 640, 260 + j * 110, 0, 7)
    g.strokeStyle = 'rgba(255,255,255,.13)'
    g.lineWidth = 44
    g.stroke()
  }
  g.fillStyle = 'rgba(255,255,255,.28)'
  g.fillRect(dx, dy, dw, 30)
  const hy = dy + dh - 66,
    hx = dx + dw / 2,
    wa = (k) => P(t, VG[k][0], VG[k][0] + 0.35) * (1 - P(t, VG[k][1] - 0.3, VG[k][1]))
  if (G == 0) {
    const x = dx + 150,
      y = dy + 90,
      w = 680,
      h = 470,
      s1 = 'Tulips are in. Put them on the home page, and tell Mia.',
      said = typed(s1, P(t, 3.45, 6.35)).replace(/\s*\S*$/, (m) => (t > 6.3 ? m : '')),
      land = P(t, 6.75, 7.05)
    box(x, y, w, h, 'Friday', { a: wa(0) })
    g.globalAlpha = wa(0)
    T('Shop notes', x + 44, y + 118, { z: 34, w: 700, al: 'left', c: INK })
    T('Mia is back at noon.', x + 44, y + 172, { z: 24, al: 'left', c: [70, 78, 88] })
    g.save()
    g.beginPath()
    g.rect(x + 40, y + 190, 600, 200)
    g.clip()
    if (land > 0) {
      const L = ['Tulips are in. Put them on the home page,', 'and tell Mia.']
      L.forEach((l, i) =>
        T(l, x + 44, y + 226 + i * 40 + (1 - oE(land)) * 14, { z: 24, w: 400, al: 'left', c: mix(hex('#cf7a4c'), INK, P(t, 7.3, 8.3)), a: land }),
      )
    }
    g.restore()
    g.font = `400 24px ${SANS}`
    const cxx = land > 0 ? x + 46 + g.measureText('and tell Mia.').width : x + 45,
      cy = land > 0 ? y + 246 : y + 204
    if (land > 0 || t % 1 < 0.55) {
      g.fillStyle = '#cf7a4c'
      g.fillRect(cxx, cy, 3, 28)
    }
    g.globalAlpha = 1
    pill(hx, hy, said || 'Speak to type', '', P(t, 3.05, 3.3) * (1 - P(t, 7.6, 7.9)), { live: t < 6.5, done: t > 6.75, t, ph: !said })
  }
  if (G == 1) {
    const v = lerp(0.72, 0.3, io(P(t, 12.85, 13.6))),
      x = dx + dw - 400,
      y = dy + 62,
      k = wa(1)
    g.globalAlpha = k * (0.55 + 0.45 * P(t, 12.6, 12.8))
    g.shadowColor = 'rgba(30,40,55,.25)'
    g.shadowBlur = 36
    g.shadowOffsetY = 12
    rr(g, x, y, 360, 110, 26)
    g.fillStyle = 'rgba(250,250,249,.92)'
    g.fill()
    g.shadowColor = 'transparent'
    T('Volume', x + 28, y + 42, { z: 20, w: 600, al: 'left', c: INK })
    T(String(Math.round(v * 100)), x + 332, y + 42, { z: 20, w: 600, al: 'right', c: [110, 118, 126] })
    rr(g, x + 28, y + 66, 304, 14, 7)
    g.fillStyle = 'rgba(20,30,40,.13)'
    g.fill()
    rr(g, x + 28, y + 66, 304 * v, 14, 7)
    g.fillStyle = '#1d2a37'
    g.fill()
    g.beginPath()
    g.arc(x + 28 + 304 * v, y + 73, 13, 0, 7)
    g.fillStyle = '#fff'
    g.shadowColor = 'rgba(0,0,0,.3)'
    g.shadowBlur = 8
    g.fill()
    g.shadowColor = 'transparent'
    // the sound it turns down
    g.globalAlpha = k
    for (let i = 0; i < 44; i++) {
      const q = (28 + 150 * Math.abs(Math.sin(i * 0.55 + t * 3.1) * Math.sin(i * 0.21 - t * 1.7))) * lerp(0.28, 1, (v - 0.3) / 0.42)
      rr(g, dx + 116 + i * 17.3, dy + 420 - q / 2, 8, q, 4)
      g.fillStyle = 'rgba(255,255,255,.75)'
      g.fill()
    }
    g.globalAlpha = 1
    const said = typed('Volume to 30', P(t, 10.75, 12.1))
    pill(hx, hy, said || 'Say a command', '', P(t, 10.35, 10.6) * (1 - P(t, 14.5, 14.8)), { live: t < 12.5, done: t > 12.7, t, ph: !said })
  }
  if (G == 2) {
    const x = dx + 90,
      y = dy + 66,
      w = 800,
      h = 560,
      k = wa(2),
      nt = oE(P(t, 18.05, 18.5)),
      sc = io(P(t, 19.55, 20.2)) * 230,
      ck = t > 20.95
    box(x, y, w, h, '', { a: k, bar: '#e9ebeb' })
    g.globalAlpha = k
    const tab = (X, s, on, al) => {
      if (al <= 0) return
      g.globalAlpha = k * al
      rr(g, X, y + 8, 190, 32, 9)
      g.fillStyle = on ? '#fff' : 'rgba(255,255,255,.35)'
      g.fill()
      T(s, X + 18, y + 30, { z: 16, w: 500, al: 'left', c: INK })
      g.globalAlpha = k
    }
    tab(x + 96, 'Orders', nt < 0.5, 1)
    tab(x + 294 + (1 - nt) * 70, 'Bloom', nt >= 0.5, nt)
    g.save()
    g.beginPath()
    g.rect(x, y + 46, w, h - 46)
    g.clip()
    const Y = y + 46 - (nt >= 0.5 ? sc : 0)
    if (nt < 0.5) {
      for (let i = 0; i < 9; i++) {
        rr(g, x + 40, Y + 40 + i * 54, 300 + ((i * 97) % 160), 16, 8)
        g.fillStyle = 'rgba(20,30,40,.12)'
        g.fill()
        rr(g, x + 620, Y + 40 + i * 54, 120, 16, 8)
        g.fill()
      }
    } else {
      g.fillStyle = '#f7ede1'
      g.fillRect(x, Y, w, 300)
      T('Bloom', x + 44, Y + 110, { f: SERIF, z: 84, al: 'left', c: INK })
      T('Flowers, the same day.', x + 46, Y + 156, { z: 22, al: 'left', c: [90, 96, 104] })
      for (let i = 0; i < 3; i++) {
        const X = x + 470 + i * 96
        g.save()
        g.translate(X, Y + 160)
        for (let j = 0; j < 6; j++) {
          g.rotate(Math.PI / 3)
          g.beginPath()
          g.ellipse(0, -30, 17, 30, 0, 0, 7)
          g.fillStyle = ['#e58e63', '#d97b86', '#efb25c'][i]
          g.globalAlpha = k * 0.75
          g.fill()
        }
        g.beginPath()
        g.arc(0, 0, 11, 0, 7)
        g.fillStyle = '#fff4e0'
        g.globalAlpha = k
        g.fill()
        g.restore()
      }
      for (let i = 0; i < 3; i++) {
        rr(g, x + 44 + i * 242, Y + 340, 222, 150, 16)
        g.fillStyle = ['#f3dccb', '#f2d9dc', '#f6e6c6'][i]
        g.fill()
      }
      T('Already a member?', x + 44, Y + 590, { z: 26, w: 600, al: 'left', c: INK })
      const pr = ck ? 1 - 0.06 * Math.sin(Math.PI * P(t, 20.95, 21.2)) : 1
      g.save()
      g.translate(x + w - 150, Y + 580)
      g.scale(pr, pr)
      if (t > 20.6) {
        g.beginPath()
        g.roundRect(-96, -34, 192, 68, 34)
        g.strokeStyle = `rgba(207,122,76,${P(t, 20.6, 20.8)})`
        g.lineWidth = 4
        g.stroke()
      }
      rr(g, -84, -24, 168, 48, 24)
      g.fillStyle = ck ? '#cf7a4c' : css(INK)
      g.fill()
      T('Sign In', 0, 8, { z: 21, w: 600, c: [255, 255, 255] })
      g.restore()
    }
    g.restore()
    g.globalAlpha = 1
    const says = [
      [17.2, 17.95, 'New tab'],
      [18.75, 19.5, 'Scroll down'],
      [20.05, 20.85, 'Click Sign In'],
    ]
    let tx = '',
      dn = 0
    for (const [A, B, s] of says)
      if (t >= A) {
        tx = typed(s, P(t, A, B - 0.15))
        dn = t > B && t < B + 0.75
        if (t > B + 0.75) tx = ''
      }
    pill(hx, hy, tx || 'Listening', 'fn ×3 to stop', P(t, 16.85, 17.1) * (1 - P(t, 22, 22.3)), { live: !dn, done: dn, t, ph: !tx })
  }
  g.restore()
}
// the agent fills a sheet behind; the user writes in front
const OR = [
    ['1042', 'Avery', 'Spring tulips', '$48'],
    ['1043', 'Noah', 'Ranunculus', '$56'],
    ['1044', 'Mia', 'White peonies', '$64'],
    ['1045', 'Leo', 'Garden mix', '$52'],
    ['1046', 'Iris', 'Spring tulips', '$48'],
    ['1047', 'Theo', 'Anemones', '$44'],
    ['1048', 'June', 'Garden mix', '$52'],
    ['1049', 'Omar', 'White peonies', '$64'],
    ['1050', 'Lena', 'Ranunculus', '$56'],
  ],
  DL = ['Fri 10:00', 'Fri 10:30', 'Fri 11:00', 'Fri 13:00', 'Fri 14:30', 'Sat 9:00', 'Sat 9:30', 'Sat 11:00', 'Sat 12:30']
S.operate = (t) => {
  const e = oE(P(t, 0, 1)),
    out = iC(P(t, 9.3, 10)),
    x = 100,
    y = 100 + (1 - e) * 760 + out * 900,
    w = 1130,
    h = 720,
    ha = P(t, 0.9, 1.4),
    br = 0.86 + 0.14 * Math.sin(t * 3.2)
  box(x, y, w, h, '', { halo: ha * br })
  const cx = [60, 200, 380, 680, 840],
    n = clamp((t - 1.6) / 0.78, 0, 9)
  ;['Order', 'Name', 'Bouquet', 'Total', 'Delivery'].forEach((s, i) => T(s, x + cx[i], y + 92, { z: 18, w: 600, al: 'left', c: [120, 127, 135] }))
  OR.forEach((r, i) => {
    const Y = y + 148 + i * 60
    g.fillStyle = 'rgba(20,30,40,.07)'
    g.fillRect(x + 36, Y - 40, w - 72, 1)
    r.forEach((s, j) => T(s, x + cx[j], Y, { z: 22, w: j == 2 ? 500 : 400, al: 'left', c: INK }))
    const k = clamp(n - i)
    if (k > 0) {
      if (k < 1) {
        rr(g, x + cx[4] - 14, Y - 32, 236, 46, 8)
        g.fillStyle = 'rgba(245,143,33,.13)'
        g.fill()
        g.strokeStyle = 'rgba(245,143,33,.9)'
        g.lineWidth = 2.5
        g.stroke()
      }
      T(typed(DL[i], k * 1.6), x + cx[4], Y, { z: 22, w: 500, al: 'left', c: INK })
    }
  })
  // the agent's own pointer
  if (ha > 0 && n < 9) {
    const i = Math.floor(n),
      f = ss(P(n - i, 0.72, 1)),
      py = y + 148 + (i + f) * 60 + 4,
      px = x + cx[4] + 150 + Math.sin(t * 2) * 5
    g.save()
    g.globalAlpha = ha
    g.beginPath()
    g.arc(px, py, 15, 0, 7)
    g.fillStyle = 'rgba(245,143,33,.28)'
    g.fill()
    g.beginPath()
    g.arc(px, py, 7, 0, 7)
    g.fillStyle = '#f58f21'
    g.fill()
    g.restore()
  }
  if (ha > 0) {
    const s = 'Filling in delivery times'
    g.save()
    g.globalAlpha = ha
    g.translate(x + w / 2, y - 2)
    g.font = `500 20px ${SANS}`
    const q = g.measureText(s).width + 196
    g.shadowColor = 'rgba(30,40,55,.3)'
    g.shadowBlur = 26
    g.shadowOffsetY = 8
    rr(g, -q / 2, -24, q, 48, 24)
    g.fillStyle = '#fdfdfc'
    g.fill()
    g.shadowColor = 'transparent'
    g.strokeStyle = 'rgba(245,143,33,.65)'
    g.lineWidth = 1.5
    g.stroke()
    g.beginPath()
    g.arc(-q / 2 + 26, 0, 6 + 1.5 * Math.sin(t * 5), 0, 7)
    g.fillStyle = '#f58f21'
    g.fill()
    T('D1V', -q / 2 + 44, 7, { z: 20, w: 700, al: 'left', c: INK })
    T(s, -q / 2 + 92, 7, { z: 20, w: 500, al: 'left', c: [70, 78, 88] })
    rr(g, q / 2 - 86, -16, 72, 32, 16)
    g.fillStyle = 'rgba(20,30,40,.08)'
    g.fill()
    T('Stop', q / 2 - 50, 7, { z: 18, w: 600, c: INK })
    g.restore()
  }
  const e2 = oE(P(t, 0.35, 1.35)),
    X = 1215,
    Y = 440 + (1 - e2) * 760 + out * 1000
  box(X, Y, 600, 430, 'Letter')
  const s1 = 'Dear Lena,',
    L = [
      'Your ranunculus will arrive on Saturday,',
      'a little after noon. We added two extra',
      'stems, because the first ones of the',
      'season are always the prettiest.',
    ]
  T(s1, X + 44, Y + 104, { z: 24, w: 600, al: 'left', c: INK })
  let q = (t - 1.3) * 21,
    lx0 = X + 44,
    ly = Y + 160
  L.forEach((l, i) => {
    const k = clamp(q / l.length)
    if (k > 0) {
      const s = typed(l, k)
      T(s, X + 44, Y + 160 + i * 42, { z: 24, al: 'left', c: INK })
      if (k < 1 || i == 3) {
        g.font = `400 24px ${SANS}`
        lx0 = X + 46 + g.measureText(s).width
        ly = Y + 160 + i * 42
      }
    }
    q -= l.length
  })
  if (t % 1.06 < 0.6 || t < 8.6) {
    g.fillStyle = '#0a6cf5'
    g.fillRect(lx0, ly - 23, 3, 29)
  }
  const hi = P(t, 5.7, 6.1) * (1 - P(t, 8.4, 8.9))
  const ux = 1665 + Math.sin(t * 0.9) * 16,
    uy = Y + 330 + Math.cos(t * 0.7) * 12
  if (hi > 0) {
    g.beginPath()
    g.arc(ux + 7, uy + 10, 38 + 4 * Math.sin(t * 4), 0, 7)
    g.strokeStyle = `rgba(10,108,245,${0.55 * hi})`
    g.lineWidth = 3
    g.stroke()
  }
  cursor(
    g,
    {
      p: [
        [0, 0, 0],
        [1, 0, 0],
      ],
      k: [],
      t: 5,
      a: P(t, 1, 1.3) * (1 - out),
    },
    ux,
    uy,
    1.5,
  )
}
// the simulator panel, filmed. simT maps scene time to clip time
const simT = (t) => (t < 7.6 ? t - 0.82 : t < 8.2 ? 6.78 + (t - 7.6) * 2.12 : t < 8.9 ? t - 0.15 : t < 9.4 ? 8.75 + (t - 8.9) * 2.6 : t + 0.65)
const SIMEND = [900, 560, 1.3]
S.sim = (t) => {
  const e = oE(P(t, 0, 1.1)),
    camera = [[0, 700, 425, 1], [2.7, 700, 425, 1], [4.2, 1090, 440, 1.28], [8.8, 1090, 440, 1.28], [10, 900, 555, 1.3], [12.4, ...SIMEND]],
    path = [[1, 900, 500], [2.1, 1376, 26], [2.6, 1376, 26], [4.6, 900, 330], [6.8, 1180, 477], [7.3, 1180, 477], [8.05, 1109, 674], [8.5, 1109, 674], [9.2, 500, 791], [9.7, 500, 791], [10.6, 640, 700]]
  win(appImg('sim', simT(t)), cam(camera, t), { a: P(t, 0, 0.3), dy: (1 - e) * 500, cur: { p: path, k: [2.22, 6.98, 8.17, 9.3], t, a: 1 - P(t, 10.2, 10.7) } })
}
// two sessions side by side; a note crosses between them
const CX = 440,
  CW2 = 800,
  CY0 = 212,
  CH2 = 632
const cc = cvs(980, 760),
  cx2 = cc.getContext('2d')
function chat(clip, ct, x, y, s, who, name, sub, a) {
  const im = F(clip, ct)
  if (!im) return
  const w = CW2 * s,
    h = CH2 * s + 66
  g.save()
  g.globalAlpha = a
  g.shadowColor = 'rgba(0,0,0,.5)'
  g.shadowBlur = 70
  g.shadowOffsetY = 30
  rr(g, x, y, w, h, 22)
  g.fillStyle = '#1c1c1c'
  g.fill()
  g.shadowColor = 'transparent'
  g.save()
  rr(g, x, y, w, h, 22)
  g.clip()
  g.imageSmoothingQuality = 'high'
  g.drawImage(im, CX * 2, CY0 * 2, CW2 * 2, CH2 * 2, x, y + 66, w, CH2 * s)
  g.fillStyle = '#232425'
  g.fillRect(x, y, w, 66)
  g.fillStyle = 'rgba(255,255,255,.09)'
  g.fillRect(x, y + 65, w, 1)
  const q = g.createLinearGradient(0, y + 66, 0, y + 110)
  q.addColorStop(0, '#1c1c1c')
  q.addColorStop(1, 'rgba(28,28,28,0)')
  g.fillStyle = q
  g.fillRect(x, y + 66, w, 44)
  g.restore()
  rr(g, x + 0.5, y + 0.5, w - 1, h - 1, 22)
  g.strokeStyle = 'rgba(255,255,255,.17)'
  g.lineWidth = 1
  g.stroke()
  logo(who, x + 40, y + 33, 30, a, who == 'claude' ? undefined : CREAM)
  T(name, x + 68, y + 41, { z: 22, w: 600, al: 'left', c: CREAM })
  T(sub, x + w - 28, y + 41, { z: 19, al: 'right', c: MIST })
  g.restore()
}
S.relay = (t) => {
  const a = t + 0.3,
    b = t - 1.9,
    s = 1.09,
    w = CW2 * s,
    k1 = oE(P(t, 0, 1.1)),
    k2 = oE(P(t, 0.25, 1.35)),
    out = iC(P(t, 11.85, 12.5)),
    y = 100,
    xa = lerp(-300, 60, k1) - out * 900,
    xb = lerp(1500, 1920 - 60 - w, k2) + out * 900
  const g1 = P(t, 4.85, 5.75),
    g2 = P(t, 9.75, 10.65),
    glow = (u, x) => {
      if (u > 0) {
        const q = g.createRadialGradient(x, 470, 60, x, 470, 640)
        q.addColorStop(0, css(PEACH, 0.32 * u))
        q.addColorStop(1, css(PEACH, 0))
        g.fillStyle = q
        g.fillRect(0, 0, W, H)
      }
    }
  glow(Math.exp(-Math.max(0, t - 5.75) * 1.6) * (t > 5.75), xb + w / 2)
  glow(Math.exp(-Math.max(0, t - 10.65) * 1.6) * (t > 10.65), xa + w / 2)
  chat('relayA', a, xa, y, s, 'claude', 'Add Apple Pay to checkout', 'Claude Code', P(t, 0, 0.3) * (1 - out))
  chat('relayB', Math.max(0, b), xb, y, s, 'openai', 'Fix docs links', 'Codex', P(t, 0.25, 0.55) * (1 - out))
  const fly = (u, x0, y0, x1, y1) => {
    if (u <= 0 || u >= 1) return
    const e = io(u),
      mx = (x0 + x1) / 2,
      my = Math.min(y0, y1) - 300,
      Q = (v) => [(1 - v) ** 2 * x0 + 2 * (1 - v) * v * mx + v * v * x1, (1 - v) ** 2 * y0 + 2 * (1 - v) * v * my + v * v * y1]
    for (let i = 22; i >= 0; i--) {
      const v = e - i * 0.013
      if (v < 0) continue
      const [X, Y] = Q(v)
      g.beginPath()
      g.arc(X, Y, lerp(15, 2, i / 22), 0, 7)
      g.fillStyle = css(PEACH, 0.5 * (1 - i / 22))
      g.fill()
    }
    const [X, Y] = Q(e)
    g.save()
    g.translate(X, Y)
    g.shadowColor = css(PEACH, 0.9)
    g.shadowBlur = 40
    rr(g, -34, -23, 68, 46, 10)
    g.fillStyle = css(CREAM)
    g.fill()
    g.shadowColor = 'transparent'
    g.beginPath()
    g.moveTo(-28, -16)
    g.lineTo(0, 6)
    g.lineTo(28, -16)
    g.strokeStyle = '#cf7a4c'
    g.lineWidth = 4
    g.lineJoin = 'round'
    g.stroke()
    g.restore()
  }
  fly(g1, xa + w * 0.55, y + 66 + (701 - CY0) * s, xb + w * 0.2, y + 66 + (640 - CY0) * s)
  fly(g2, xb + w * 0.3, y + 66 + (660 - CY0) * s, xa + w * 0.4, y + 66 + (720 - CY0) * s)
}
// ⌘W, five times: three tabs, the panel, the session. Then one click brings it back
const TW = [1.5, 2.32, 3.08, 4, 5.88]
S.tabs = (t) => {
  win(
    appImg('tabs', t + 0.2),
    cam(
      [
        [-1, 840, 425, 1],
        [0, 840, 425, 1],
        [1.2, 900, 330, 1.24],
        [3.9, 900, 330, 1.24],
        [5, 560, 330, 1.12],
        [7, 330, 300, 1.62],
        [9, 330, 300, 1.62],
        [10, 620, 360, 1.1],
      ],
      t,
    ),
    {
      over: (c, X, Y, z) => {
        const m = P(t, 7.72, 7.82) * (1 - P(t, 8.72, 8.85))
        if (m > 0) menu(c, X + 112 * z, Y + 218 * z, ['Add Apple Pay to checkout'], t > 8.1 ? 0 : -1, { a: m, s: z, dark: 1, w: 230 })
      },
      cur: {
        p: [
          [6.2, 420, 520],
          [7.3, 109, 205],
          [7.9, 109, 205],
          [8.35, 200, 238],
          [8.8, 200, 238],
          [9.6, 300, 330],
        ],
        k: [7.66, 8.64],
        t,
        a: P(t, 6.2, 6.5),
      },
    },
  )
  const a = oE(P(t, 0.35, 1)) * (1 - P(t, 6.1, 6.6)),
    p = press(
      t,
      TW.map((u) => [u - 0.05, u + 0.13]),
    )
  if (a > 0) {
    key(1480, 770 + (1 - a) * 80, 150, p, '⌘', { a, z: 0.42, glow: p * 0.7 })
    key(1652, 770 + (1 - a) * 80, 150, p, 'W', { a, z: 0.42, glow: p * 0.7 })
  }
}
// ---------- background work: it piles up out of sight, then every task is on one page
const PN = [
  'node server.js',
  'tsc --watch',
  'vite build',
  'pnpm dev',
  'vitest',
  'cargo build',
  'webpack --watch',
  'python -m http.server',
  'docker compose up',
  'next dev',
  'tail -f app.log',
  'jest --watch',
  'esbuild',
  'pytest -w',
  'nodemon',
  'postgres',
  'redis-server',
  'storybook',
  'ffmpeg',
  'npm run dev',
]
let CAPS = null
function mkCaps() {
  CAPS = []
  let i = 0
  const fl = 896
  for (let row = 0; row < 10; row++) {
    let x = -30 + (row % 2) * 46
    while (x < W + 20) {
      const s = PN[(i * 7 + row * 3) % PN.length]
      g.font = `500 21px ${MONO}`
      g.letterSpacing = '0px'
      const w = g.measureText(s).width + 62
      CAPS.push({ s, w, x: x + w / 2, y: fl - row * 62, row, i, r: (((i * 37) % 11) - 5) * 0.006 })
      x += w + 9
      i++
    }
  }
  // inside a row the order is scattered; the first three wait for the words
  const n = CAPS.length
  CAPS.forEach((c) => (c.k = c.row * 100 + ((c.i * 53) % 97)))
  CAPS.sort((a, b) => a.k - b.k)
  CAPS.forEach((c, j) => {
    c.at = j < 3 ? [2.15, 3.05, 3.95][j] : 4.6 + 6.3 * Math.pow((j - 3) / (n - 4), 0.62)
    if (j < 3) {
      c.x = [420, 960, 1500][j]
      c.s = ['node server.js', 'tsc --watch', 'cargo build'][j]
      g.font = `500 21px ${MONO}`
      c.w = g.measureText(c.s).width + 62
    }
  })
  const f3 = CAPS.slice(0, 3)
  CAPS = CAPS.filter((c, j) => j < 3 || c.row || f3.every((q) => Math.abs(q.x - c.x) > (q.w + c.w) / 2 + 6))
}
let LAG = null
function lagged(t) {
  if (!LAG) {
    LAG = [0]
    let u = 0
    while (u < 11.2) {
      u += lerp(1 / 60, 0.34, Math.pow(P(u, 6.6, 11.2), 1.5))
      LAG.push(u)
    }
  }
  let r = 0
  for (const u of LAG) if (u <= t) r = u
  return r
}
S.bg = (t) => {
  if (t < 12.5) {
    if (!CAPS) mkCaps()
    const u = t < 6.6 ? t : Math.min(lagged(t), 11.2),
      ht = P(u, 6, 11.2),
      sh = ht > 0.5 ? 0 : 0
    const q = g.createLinearGradient(0, H, 0, 0)
    q.addColorStop(0, `rgba(214,72,38,${0.62 * ht})`)
    q.addColorStop(1, `rgba(120,30,24,${0.34 * ht})`)
    g.fillStyle = q
    g.fillRect(0, 0, W, H)
    // three agents, each of which starts something
    ;[420, 960, 1500].forEach((x, i) => {
      const k = oE(P(t, 0.3 + i * 0.22, 1.2 + i * 0.22)) * (1 - P(t, 4.4, 5)),
        hit = Math.exp(-Math.max(0, t - [2.15, 3.05, 3.95][i]) * 4) * (t > [2.15, 3.05, 3.95][i])
      if (k <= 0) return
      const y = 330 + (1 - k) * 40 + hit * 10,
        q = g.createRadialGradient(x, y, 0, x, y, 150)
      q.addColorStop(0, css(PEACH, (0.3 + 0.4 * hit) * k))
      q.addColorStop(1, css(PEACH, 0))
      g.fillStyle = q
      g.fillRect(x - 150, y - 150, 300, 300)
      g.beginPath()
      g.arc(x, y, 15 + 5 * hit + 1.5 * Math.sin(t * 3 + i), 0, 7)
      g.fillStyle = css([255, 232, 208], k)
      g.fill()
      T('agent', x, y + 74, { f: MONO, z: 21, w: 500, c: CREAM, a: 0.75 * k })
    })
    let n = 0
    for (const c of CAPS) {
      if (u < c.at) continue
      n++
      const e = u - c.at,
        f = clamp(e / 0.42),
        y = lerp(c.at < 4.5 ? 345 : -60, c.y, f * f) - (f >= 1 ? Math.abs(Math.sin((e - 0.42) * 13)) * 15 * Math.exp(-(e - 0.42) * 6) : 0),
        hot = clamp(ht * 1.3 - c.row * 0.06)
      g.save()
      g.translate(c.x + sh, y)
      g.rotate(c.r)
      rr(g, -c.w / 2, -26, c.w, 52, 26)
      g.fillStyle = css(mix(hex('#1b2632'), hex('#5a2a22'), hot), 0.97)
      g.fill()
      g.strokeStyle = css(mix(MIST, hex('#f0906a'), hot), 0.42)
      g.lineWidth = 1.5
      g.stroke()
      g.beginPath()
      g.arc(-c.w / 2 + 25, 0, 5.5, 0, 7)
      g.fillStyle = css(mix(hex('#7fc79a'), hex('#ffb08a'), hot), 0.6 + 0.4 * Math.sin(u * 5 + c.i))
      g.fill()
      T(c.s, -c.w / 2 + 42, 7, { f: MONO, z: 21, w: 500, al: 'left', c: CREAM, a: 0.92 })
      g.restore()
    }
    // the count
    const na = P(u, 4.5, 5.1)
    if (na > 0) {
      const r = g.createRadialGradient(960, 330, 0, 960, 330, 430)
      r.addColorStop(0, css([14, 18, 26], 0.86 * na))
      r.addColorStop(0.6, css([14, 18, 26], 0.6 * na))
      r.addColorStop(1, css([14, 18, 26], 0))
      g.fillStyle = r
      g.fillRect(400, -60, 1120, 800)
      T(String(n), 960, 380, { f: SERIF, z: 260, ls: -6, c: mix(CREAM, hex('#ffb594'), ht), a: na })
      T(lb('running'), 960, 446, { z: 32, w: 500, c: CREAM, a: 0.85 * na })
    }
    // the pointer trails behind the hand, then waits
    const px = lerp(1500, 620, io(P(u, 7, 11))),
      py = 600 - 120 * Math.sin(P(u, 7, 11) * 3)
    if (u > 6.6) {
      if (u < 9.4)
        cursor(
          g,
          {
            p: [
              [0, 0, 0],
              [1, 0, 0],
            ],
            k: [],
            t: 5,
            a: P(u, 6.6, 7),
          },
          px,
          py,
          1.7,
        )
      else {
        g.save()
        g.translate(px + 12, py + 14)
        g.rotate(Math.floor(u * 4) * 0.6)
        for (let i = 0; i < 12; i++) {
          g.beginPath()
          g.moveTo(0, 0)
          g.arc(0, 0, 25, (i * Math.PI) / 6, ((i + 1.04) * Math.PI) / 6)
          g.closePath()
          g.fillStyle = `hsl(${i * 30} 78% 58%)`
          g.fill()
        }
        g.restore()
      }
    }
    return
  }
  const s = t - 12.5,
    c = t < 21.6 ? (s * 5) / 9.1 : 5 + (t - 21.6) * 1.3,
    k = oE(P(s, 0, 0.8))
  win(
    appImg('busy', c),
    cam(
      [
        [12.5, 700, 425, 1],
        [14.6, 700, 425, 1],
        [15.9, 640, 300, 1.3],
        [17.8, 640, 330, 1.3],
        [18.9, 1060, 440, 1.62],
        [21, 1060, 440, 1.62],
        [22.8, 1060, 330, 1.5],
        [24.2, 840, 425, 1.02],
        [25, 840, 425, 1],
      ],
      t,
    ),
    {
      a: P(s, 0, 0.12),
      s: lerp(1.09, 1, k),
      cur: {
        p: [
          [19.6, 980, 620],
          [21.4, 1280, 481],
          [22.3, 1280, 481],
          [23.6, 1280, 167],
          [24.3, 1280, 167],
          [25, 1000, 300],
        ],
        k: [21.93, 23.98],
        t,
        a: P(t, 19.6, 20),
      },
    },
  )
  const f = 1 - P(s, 0, 0.5)
  if (f > 0) {
    g.fillStyle = `rgba(255,240,224,${0.9 * f * f})`
    g.fillRect(0, 0, W, H)
  }
}
S.agents = (t) => {
  const nm = MODE == 'vo' ? [0.6, 2, 3.2, 4.4, 5.8] : [0.625, 1.875, 3.125, 4.375, 5.625]
  for (let i = 0; i < 4; i++)
    if (t >= nm[i] && t < nm[i + 1] + 0.02) {
      const a = t - nm[i],
        k = oE(P(a, 0, 0.7))
      g.font = `400 190px ${SERIF}`
      g.letterSpacing = '-4px'
      const w = g.measureText(AG[i][1]).width,
        x0 = 960 - (w + 250) / 2
      logo(AG[i][0], x0 + 95, 440, 190 * lerp(0.7, 1, k), k)
      T(AG[i][1], x0 + 250 + (1 - k) * 50, 502, { f: SERIF, z: 190, ls: -4, al: 'left', a: k })
    }
  if (t > 5.7) {
    const o = iC(P(t, 11.7, 12.5)),
      k = oE(P(t, 5.8, 7.2))
    g.save()
    g.translate(960, 470)
    g.beginPath()
    g.ellipse(0, 0, 610 * k * (1 - o), 335 * k * (1 - o), 0, 0, 7)
    g.strokeStyle = css(INK, 0.16 * k)
    g.lineWidth = 1.5
    g.stroke()
    g.restore()
    ring(960, 470, 210 * k * (1 - o * 0.6), (1 - k) * -3 + t * 0.03, k * (1 - o))
    AG.forEach((q, i) => {
      const e = oB(P(t, 5.9 + i * 0.156, 6.5 + i * 0.156))
      if (e <= 0 || t < 5.9 + i * 0.156) return
      const an = -Math.PI / 2 + (i * 2 * Math.PI) / 9 + (t - 5.9) * 0.055,
        x = 960 + Math.cos(an) * 610 * (1 - o),
        y = 470 + Math.sin(an) * 335 * (1 - o),
        s = 62 * e * (1 - o)
      g.beginPath()
      g.arc(x, y, 54 * e * (1 - o), 0, 7)
      g.fillStyle = 'rgba(255,255,255,.92)'
      g.shadowColor = 'rgba(40,50,60,.16)'
      g.shadowBlur = 26
      g.shadowOffsetY = 8
      g.fill()
      g.shadowColor = 'transparent'
      logo(q[0], x, y, s, 1)
      T(q[1], x, y + 84, { z: 21, w: 500, a: 0.8 * P(t, 6.6 + i * 0.156, 7 + i * 0.156) * (1 - P(t, 11.4, 11.8)) })
    })
  }
}
S.switch = (t) => {
  const c = t + 0.2,
    e = oE(P(t, 0, 1.1))
  win(
    appImg('switch', c),
    cam(
      [
        [0, 840, 425, 1],
        [1.2, 840, 425, 1],
        [2.4, 1130, 620, 1.62],
        [5.4, 1130, 620, 1.62],
        [6.7, 840, 620, 1.5],
        [12, 840, 610, 1.5],
        [15, 840, 590, 1.38],
      ],
      t,
    ),
    {
      a: P(t, 0, 0.35),
      dy: (1 - e) * 420,
      cur: {
        p: [
          [0.5, 900, 500],
          [1.75, 1112, 832],
          [2.4, 1112, 832],
          [3.6, 941, 553],
          [4, 941, 553],
          [5, 1190, 484],
          [5.4, 1190, 484],
          [6.3, 780, 791],
        ],
        k: [1.6 + 0.2, 3.4 + 0, 4.8 + 0].map((v, i) => [1.62, 3.42, 4.81][i] + 0.0),
        t: t,
        a: 1 - P(t, 7, 7.5),
      },
    },
  )
}
S.usage = (t) => {
  win(
    appImg('usage', Math.max(0, t + 0.6)),
    cam(
      [
        [-1, 840, 590, 1.38],
        [0, 840, 590, 1.38],
        [1.6, 250, 620, 1.95],
        [7.5, 250, 615, 2.08],
      ],
      t,
    ),
    {
      cur: {
        p: [
          [0, 640, 720],
          [1.05, 256, 822],
          [1.8, 256, 822],
          [3, 470, 760],
        ],
        k: [1.15],
        t,
        a: 1 - P(t, 2.4, 3),
      },
    },
  )
}
S.three = (t) => {
  const w = io(P(t, 0.55, 1.65)),
    K = [
      [0, ...SIMEND],
      [1.05, 700, 425, 1],
      [2.4, 700, 425, 1],
      [3.6, 560, 440, 1.3],
      [8.2, 560, 440, 1.3],
      [10, 840, 425, 1],
    ]
  if (w < 1) win(appImg('sim', simT(12.5)), cam(K, t))
  if (w <= 0) return
  const X = lerp(-60, 1980, w)
  g.save()
  if (w < 1) {
    g.beginPath()
    g.rect(0, 0, X, H)
    g.clip()
  }
  win(t < 3.2 || t >= 7.6 ? appImg('panel', 1) : t < 5.4 ? appImg('sessions', Math.max(2, t - 1.4)) : appImg('sessions', 4.2 + (t - 5.4) * 0.98), cam(K, t), {
    cur: {
      p: [
        [2.2, 500, 600],
        [3.05, 104, 369],
        [4, 104, 369],
        [5.2, 104, 437],
        [6.2, 104, 437],
        [7.4, 104, 265],
        [8.4, 104, 265],
        [9.6, 900, 300],
      ],
      k: [3.2, 5.4, 7.6],
      t,
    },
  })
  g.restore()
  if (w < 1) {
    const q = g.createLinearGradient(X - 150, 0, X + 26, 0)
    q.addColorStop(0, 'rgba(255,196,140,0)')
    q.addColorStop(0.85, 'rgba(255,206,156,.55)')
    q.addColorStop(0.9, 'rgba(255,240,222,.9)')
    q.addColorStop(1, 'rgba(255,214,170,0)')
    g.fillStyle = q
    g.globalAlpha = Math.sin(Math.PI * clamp(w)) ** 0.5
    const y0 = WY,
      h = 850
    g.save()
    rr(g, 260, y0, 1400, h, 17)
    g.clip()
    g.fillRect(X - 150, y0, 176, h)
    g.restore()
    g.globalAlpha = 1
  }
}
S.panel = (t) => {
  const c = t < 4.9 ? Math.min(t + 1, 3.3) : t < 8.1 ? t + 3.6 : t + 3.9
  win(
    appImg('panel', c),
    cam(
      [
        [-1, 840, 425, 1],
        [0, 840, 425, 1],
        [1.7, 1100, 240, 1.62],
        [8, 1100, 300, 1.62],
        [11, 1100, 250, 1.62],
        [12.5, 840, 425, 1.0],
      ],
      t,
    ),
    {
      cur: {
        p: [
          [0.6, 900, 520],
          [2.6, 1150, 330],
          [4.9, 1000, 200],
          [6.7, 905, 98],
          [7.6, 905, 98],
          [8.85, 1036, 26],
          [9.8, 1120, 220],
        ],
        k: [6.8, 8.9],
        t,
        a: 1 - P(t, 10, 10.6),
      },
    },
  )
}
const SE = [
  ['Add Apple Pay to checkout', 'claude', 330, 150],
  ['Fix docs links', 'openai', 440, 200],
  ['Speed up the release build', 'antigravity', 550, 250],
]
S.close = (t) => {
  const C = cam(
      [
        [0, 840, 425, 1],
        [20, 840, 425, 1],
      ],
      t,
    ),
    im = () => appImg('panel', 17)
  if (t < 3.9) {
    const k = iC(P(t, 3.25, 3.8))
    win(im(), C, {
      s: 1 - k * 0.985,
      a: 1 - P(t, 3.72, 3.8),
      cur: {
        p: [
          [0.8, 700, 500],
          [2.9, 26, 27],
          [3.3, 26, 27],
        ],
        k: [3.15],
        t,
        a: 1 - P(t, 3.2, 3.4),
      },
    })
  }
  const a = P(t, 3.7, 4.2) * (1 - P(t, 12.4, 12.7))
  if (a > 0) {
    const hb = [0, 1, 2, 3, 4, 5].map((i) => 5 + i * 1.25).reduce((m, u) => Math.max(m, t > u ? Math.exp(-(t - u) * 3.5) : 0), 0),
      y = WY + 425,
      r = 9 + 7 * hb
    let q = g.createRadialGradient(960, y, 0, 960, y, 190 + 90 * hb)
    q.addColorStop(0, css(PEACH, (0.42 + 0.35 * hb) * a))
    q.addColorStop(1, css(PEACH, 0))
    g.fillStyle = q
    g.fillRect(500, 0, 920, 960)
    g.beginPath()
    g.arc(960, y, r, 0, 7)
    g.fillStyle = css([255, 232, 208], a)
    g.fill()
    T('d1vd', 960, y + 62, { f: '"JetBrains Mono Variable"', z: 22, c: CREAM, a: 0.75 * a * P(t, 8.6, 9.4) })
    SE.forEach((s, i) => {
      const k = oE(P(t, 5.4 + i * 0.4, 6.8 + i * 0.4))
      if (k <= 0) return
      const R = s[2] * k,
        Ry = s[3] * k
      g.beginPath()
      g.ellipse(960, y, R, Ry, 0, 0, 7)
      g.strokeStyle = css(MIST, 0.2 * a)
      g.lineWidth = 1.5
      g.stroke()
      const pr = clamp((t - 5.6) * (0.085 + 0.03 * i) + 0.1)
      g.beginPath()
      g.ellipse(960, y, R, Ry, 0, -1.57, -1.57 + 6.283 * pr)
      g.strokeStyle = css(PEACH, 0.75 * a * k)
      g.lineWidth = 2.5
      g.stroke()
      const an = [2.55, 0.35, -2.35][i] + (t - 5) * 0.05 * (i % 2 ? -1 : 1),
        x = 960 + Math.cos(an) * R,
        yy = y + Math.sin(an) * Ry
      const w = T(s[0], 0, -50, { z: 22, w: 500, a: 0.003 }) + 74
      rr(g, x - w / 2, yy - 25, w, 50, 25)
      g.fillStyle = css(hex('#1a2430'), 0.96 * a * k)
      g.fill()
      g.strokeStyle = css(MIST, 0.3 * a * k)
      g.lineWidth = 1
      g.stroke()
      logo(s[1], x - w / 2 + 29, yy, 25, a * k)
      T(s[0], x - w / 2 + 52, yy + 8, { z: 22, w: 500, al: 'left', c: CREAM, a: a * k })
    })
  }
  if (t > 12.45) {
    const k = oB(P(t, 12.45, 13.15))
    win(im(), C, { s: Math.max(0.02, k), a: P(t, 12.45, 12.6) * (1 - P(t, 17.05, 17.5)), dy: iC(P(t, 16.9, 17.5)) * 200 })
  }
}
S.night = (t) => {
  timeCard('03:00', t, 0.15, 2.1)
  if (t < 1.9) return
  const c = Math.max(0, t - 1.4)
  win(
    appImg('tasks', c),
    cam(
      [
        [1.8, 700, 425, 1],
        [2.8, 700, 425, 1],
        [4.8, 840, 250, 1.5],
        [12.5, 840, 262, 1.64],
      ],
      t,
    ),
    {
      a: P(t, 1.9, 2.05),
      dy: (1 - oE(P(t, 1.9, 3.1))) * 900,
      cur: {
        p: [
          [2.6, 1000, 500],
          [4, 886, 79],
          [4.6, 886, 79],
          [6, 1120, 400],
        ],
        k: [4.15],
        t,
        a: 1 - P(t, 5.4, 6),
      },
    },
  )
  T(lb('awake'), 1860, 1024, { z: 18, al: 'right', a: 0.5 * P(t, 6, 6.6) * (1 - P(t, 11.9, 12.4)) })
}
S.local = (t) => {
  win(
    t < 0.625 ? appImg('tasks', 11) : appImg('local', t),
    cam(
      [
        [0, 840, 262, 1.64],
        [1.4, 900, 380, 1.15],
        [2.4, 1000, 370, 1.6],
        [5.4, 1000, 370, 1.6],
        [6.6, 840, 430, 1.55],
        [10, 840, 430, 1.62],
      ],
      t,
    ),
    {
      cur: {
        p: [
          [0.5, 700, 300],
          [1.7, 1005, 549],
          [2.4, 1005, 549],
          [3.5, 806, 471],
          [4, 806, 471],
          [5.1, 1060, 205],
          [5.4, 1060, 205],
          [6.4, 720, 440],
        ],
        k: [1.8, 3.6, 5.2],
        t,
        a: 1 - P(t, 6.6, 7.1),
      },
    },
  )
}
const GR = [
  ['panel', 2.4],
  ['tasks', 5],
  ['sessions', 4.5],
  ['approve', 7],
  ['switch', 2],
  ['usage', 2],
]
S.dawn = (t) => {
  if (t < 7.4) {
    const m = io(P(t, 4.3, 5.05)),
      C = { x: 700, y: 425, z: 1 }
    if (t < 5.1) {
      const s = 0.385
      GR.forEach((q, i) => {
        const a0 = 0.05 + i * 0.3125,
          k = oE(P(t, a0, a0 + 0.8))
        if (t < a0) return
        const im = appImg(q[0], q[1] + t)
        if (!im) return
        const x = lerp(100 + (i % 3) * (539 + 51.5), 960 - 1400 * 0.5 * 0.94, m),
          y = lerp(76 + Math.floor(i / 3) * (327 + 44), WY, m),
          z = lerp(s, 0.94, m)
        g.globalAlpha = k * (i == 3 ? 1 : 1 - m) * 0.5
        g.drawImage(shadowC, x - 200 * z, y - 200 * z + 30 * z + (1 - k) * 80, 1800 * z, 1250 * z)
        g.globalAlpha = k * (i == 3 ? 1 : 1 - iC(m))
        if (i != 3) paint(g, im, x, y + (1 - k) * 80, z)
        g.globalAlpha = 1
      })
      const im = appImg('approve', 7 + t),
        i = 3,
        k = oE(P(t, 0.05 + i * 0.3125, 0.85 + i * 0.3125))
      if (im && t > 0.05 + i * 0.3125) {
        const x = lerp(100, 960 - 1400 * 0.47, m),
          y = lerp(76 + 371, WY + 24, m),
          z = lerp(s, 0.94, m)
        g.globalAlpha = k
        paint(g, im, x, y + (1 - k) * 80, z)
        g.globalAlpha = 1
      }
    } else {
      const k = iC(P(t, 6.5, 7.3)),
        hit = 1 + 0.035 * Math.exp(-(t - 5.05) * 5)
      win(appImg('approve', 12.1), { x: 700, y: 425, z: 1 }, { s: 0.94 * hit * (1 - k * 0.94), a: 1 - P(t, 7.15, 7.32) })
    }
  }
  if (t > 7.1) {
    const k = oE(P(t, 7.1, 9)),
      mv = io(P(t, 8.6, 9.8)),
      x = lerp(960, 752, mv),
      y = lerp(470, 370, mv),
      fl = 1 - P(t, 7.1, 8)
    if (fl > 0) {
      const r = g.createRadialGradient(960, 470, 0, 960, 470, 900)
      r.addColorStop(0, css([255, 240, 222], 0.85 * fl))
      r.addColorStop(1, css([255, 240, 222], 0))
      g.fillStyle = r
      g.fillRect(0, 0, W, H)
    }
    ring(x, y, lerp(0.12, 1, k) * lerp(330, 236, mv), (1 - k) * -4 + t * 0.012, Math.min(1, k * 2))
    const w = P(t, 9.1, 10.2)
    T('D1V', 900 + (1 - oE(w)) * 50, y + 68, { z: 198, w: 700, ls: -7, al: 'left', a: oE(w) })
    if (t > 11.9) {
      words('Every agent. One window.', 960, 620, { z: 92, ls: -1.5, st: 0.12 }, t - 11.9)
      if (TL.tagline) T(TL.tagline.text, 960, 682, { f: TL.tagline.font, z: 30, w: 400, ls: 2, a: 0.75 * P(t, 12.7, 13.4) })
    }
    const e = P(t, 13.7, 14.5)
    if (e > 0) {
      g.font = `600 32px ${SANS}`
      const s1 = 'd1v.ai',
        s2 = 'github.com/d1vai/d1v-app'
      const w1 = g.measureText(s1).width + 72,
        w2 = g.measureText(s2).width + 72,
        x0 = 960 - (w1 + w2 + 22) / 2,
        yy = 770 + (1 - oE(e)) * 24
      rr(g, x0, yy, w1, 68, 34)
      g.fillStyle = css(INK, e)
      g.fill()
      T(s1, x0 + w1 / 2, yy + 45, { z: 32, w: 600, c: CREAM, a: e })
      rr(g, x0 + w1 + 22, yy, w2, 68, 34)
      g.strokeStyle = css(INK, 0.4 * e)
      g.lineWidth = 2
      g.stroke()
      T(s2, x0 + w1 + 22 + w2 / 2, yy + 45, { z: 32, w: 500, a: e })
      T(lb('source'), 960, 905, { z: 24, a: 0.62 * P(t, 14.6, 15.3) })
    }
    T(lb(MODE == 'mu' ? 'creditsMusic' : 'credits'), 960, 1038, { z: 18, a: 0.42 * P(t, 15.4, 16) })
  }
}
// ---------- clock and captions
const CKK = [
  ['noise', 0, 8 * 60 + 57],
  ['size', 0, 8 * 60 + 58],
  ['import', 0, 8 * 60 + 59],
  ['ask', 0, 9 * 60],
  ['access', 0, 9 * 60 + 1],
  ['voice', 0, 9 * 60 + 40],
  ['agents', 0, 10 * 60 + 30],
  ['switch', 0, 11 * 60 + 20],
  ['usage', 0, 14 * 60],
  ['operate', 0, 15 * 60 + 10],
  ['sim', 0, 16 * 60 + 20],
  ['three', 0, 17 * 60 + 30],
  ['relay', 0, 17 * 60 + 36],
  ['panel', 0, 17 * 60 + 50],
  ['tabs', 0, 17 * 60 + 56],
  ['bg', 0, 18 * 60 + 10],
  ['close', 0, 18 * 60 + 30],
  ['close', 12.4, 21 * 60 + 10],
  ['night', 0, 27 * 60],
  ['local', 0, 27 * 60 + 40],
  ['dawn', 0, 30 * 60 + 58],
  ['dawn', 4, 31 * 60],
]
let CK
function clock(t) {
  let i = 0
  while (i < CK.length - 1 && t >= CK[i + 1][0] - 0.35) i++
  let m = CK[i][1]
  if (i) {
    m = Math.round(lerp(CK[i - 1][1], CK[i][1], io(P(t, CK[i][0] - 0.35, CK[i][0] + 0.65))))
  }
  m %= 1440
  const a = 0.85 * P(t, at0('import') + 0.2, at0('import') + 1) * (1 - P(t, at0('dawn') + 6.5, at0('dawn') + 7.3))
  if (a <= 0) return
  T(`${String(Math.floor(m / 60)).padStart(2, '0')}:${String(m % 60).padStart(2, '0')}`, 60, 1028, { f: SERIF, z: 50, al: 'left', a })
}
// The first language is the large line, the others sit under it. Long lines shrink to fit.
function fit(s, f, w, z, max = 1660) {
  g.font = `${w} ${z}px ${f}`
  const m = g.measureText(s).width
  return m > max ? (z * max) / m : z
}
function caps(t) {
  const Ls = TL.langs,
    one = Ls.length < 2
  for (const s of TL.sub) {
    if (t < s.a - 0.02 || t > s.hold + 0.3) continue
    const o = P(t, s.hold, s.hold + 0.25)
    let y = one ? 1008 : MODE == 'vo' ? 985 : 993
    s.tx.forEach((x, i) => {
      const l = Ls[i]
      if (!x || (MODE == 'vo' && s.id == 'v05' && l.id == 'en')) {
        y += MODE == 'vo' ? 46 : 50
        return
      }
      if (MODE == 'vo') {
        const k = P(t, s.a - 0.02, s.a + 0.22) * (1 - o),
          z = i ? 27 : 33
        T(x, 960, y, { f: l.font, z: fit(x, l.font, i ? 400 : 500, z), w: i ? 400 : 500, a: k * (i ? 0.8 : 1), ls: i ? 0.6 : -0.2 })
        y += 46
      } else if (!i) {
        const z = fit(x, l.display, l.displayWeight, 62 * l.displayScale)
        words(x, 960, y, { f: l.display, w: l.displayWeight, z, ls: -0.6, st: 0.07 }, t - s.a, o)
        y += 50
      } else {
        T(x, 960, y, { f: l.font, z: fit(x, l.font, 400, 26), w: 400, ls: 1.5, a: 0.75 * P(t, s.a + 0.25, s.a + 0.6) * (1 - o) })
        y += 38
      }
    })
  }
}
function draw(t) {
  NEED = []
  g.globalAlpha = 1
  sky(t)
  let n = Object.keys(SC)[0]
  for (const k in SC) if (t >= SC[k].t) n = k
  S[n](t - SC[n].t, SC[n].d)
  clock(t)
  caps(t)
  const c = grain[Math.floor(t * 24) % 4]
  g.globalCompositeOperation = 'overlay'
  g.imageSmoothingEnabled = false
  g.drawImage(c, 0, 0, W, H)
  g.imageSmoothingEnabled = true
  g.globalCompositeOperation = 'source-over'
  const f = Math.max(1 - P(t, 0, 1), P(t, TL.total - 1.3, TL.total - 0.15))
  if (f > 0) {
    g.fillStyle = `rgba(4,7,11,${f})`
    g.fillRect(0, 0, W, H)
  }
}
async function at(t) {
  for (const k in GOT) delete GOT[k]
  for (let i = 0; i < 3; i++) {
    draw(t)
    if (!NEED.length) return
    await Promise.all(
      NEED.map(async ([c, u, k]) => {
        GOT[k] = await frame(c, u)
      }),
    )
  }
}
window.ready = (async () => {
  TL = await (await fetch(`work/tl_${MODE}.json`)).json()
  SC = TL.scenes
  NF = TL.frames
  SANS = TL.labelFont
  SKY = SKYK.map(([n, o, ...r]) => [at0(n) + o, ...r])
  CK = CKK.map(([n, o, m]) => [at0(n) + o, m])
  for (let i = 0; i < 5; i++) GUIDE.push(await img(`as/guide/${i}.png`))
  await Promise.all(
    AG.map(async (q) => {
      let s = await (await fetch(`as/${q[0]}.svg`)).text()
      s = s
        .replace(/<svg /, '<svg data-x="1" ')
        .replace(/(<svg[^>]*?)\sheight="[^"]*"/, '$1')
        .replace(/(<svg[^>]*?)\swidth="[^"]*"/, '$1')
        .replace('<svg ', '<svg width="320" height="320" ')
      IM[q[0]] = await img('data:image/svg+xml;utf8,' + encodeURIComponent(s))
    }),
  )
  IM.icon = await img('as/icon.png')
  IM.day = await img('as/orbit-day@3x.png')
  IM.amber = await img('as/orbit-amber@3x.png')
  await Promise.all(
    [
      '400 40px "Instrument Serif"',
      '400 40px "Inter Variable"',
      '600 40px "Inter Variable"',
      '700 40px "Inter Variable"',
      '400 20px "JetBrains Mono Variable"',
    ].map((f) => document.fonts.load(f)),
  )
  mkGrain()
  mkShadow()
  return 1
})()
window.still = async (t) => {
  await at(t)
  return cv.toDataURL('image/jpeg', 0.9)
}
window.run = async (f0, f1, fps) => {
  let q = []
  let err = null
  const e = new VideoEncoder({
    output: (c) => {
      const b = new Uint8Array(c.byteLength)
      c.copyTo(b)
      q.push(b)
    },
    error: (x) => (err = x),
  })
  e.configure({
    codec: 'avc1.64002a',
    width: W,
    height: H,
    bitrate: 45e6,
    framerate: fps,
    avc: { format: 'annexb' },
    hardwareAcceleration: Q.get('hw') || 'no-preference',
    latencyMode: 'quality',
  })
  const flush = async () => {
    if (!q.length) return
    const b = new Blob(q)
    q = []
    await fetch(`/put?f=${f0}`, { method: 'POST', body: b })
  }
  for (let f = f0; f < f1; f++) {
    await at(f / fps)
    const v = new VideoFrame(cv, { timestamp: Math.round(((f - f0) * 1e6) / fps), duration: Math.round(1e6 / fps) })
    e.encode(v, { keyFrame: (f - f0) % (fps * 2) == 0 })
    v.close()
    while (e.encodeQueueSize > 4) await new Promise((r) => setTimeout(r, 1))
    if (err) throw err
    if ((f - f0) % 60 == 59) await flush()
  }
  await e.flush()
  await flush()
  e.close()
  return f1 - f0
}
