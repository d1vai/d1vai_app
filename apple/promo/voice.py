"""Records the narration with a Deepgram Flux voice and checks every line.

usage: DEEPGRAM_API_KEY=... voice.py MEDIA VOICE [line ...]     writes MEDIA/vo-VOICE; name lines to record only those again

A take is kept when speech recognition hears the right words and the line ends before the next one starts.
"""
import difflib, io, json, os, re, sys, time, urllib.error, urllib.request
from concurrent.futures import ThreadPoolExecutor, as_completed
import numpy as np, soundfile as sf
from timeline import HERE, SCENES, VOICE

SR = 48000
API = 'https://api.deepgram.com'


def post(path, kind, data):
    for wait in (1, 2, 4, 8, 15, None):
        try:
            q = urllib.request.Request(API + path, data, {'Authorization': 'Token ' + os.environ['DEEPGRAM_API_KEY'], 'Content-Type': kind})
            return urllib.request.urlopen(q, timeout=60).read()
        except urllib.error.HTTPError as e:
            if e.code not in (429, 500, 502, 503, 504) or wait is None: raise SystemExit(f'Deepgram: {e.code} {e.read()[:300].decode(errors="replace")}')
        except OSError:
            if wait is None: raise
        time.sleep(wait)


def flat(s):
    s = s.lower().replace('d1v', 'd one v').replace('co-pilot', 'copilot')
    return re.sub(r'[^a-z]', '', s)


def trim(x):
    loud = np.where(np.convolve(abs(x), np.ones(480) / 480, 'same') > .006)[0]
    y = x[max(0, loud[0] - 1500):loud[-1] + 4800].copy()
    y[:720] *= np.linspace(0, 1, 720); y[-2400:] *= np.linspace(1, 0, 2400)
    return y


def record(voice, text, how, room):
    say = how.get('say', text).replace('D1V', 'D one V'); best = None
    for speed in (.95, 1, 1, 1.05, 1.1, 1.15):
        wav = post(f'/v2/speak?model=flux-{voice}-en&expressivity={how["feel"]}&speed={speed}&encoding=linear16&sample_rate={SR}&container=wav', 'application/json', json.dumps({'text': say}).encode())
        x = trim(np.frombuffer(wav[44:len(wav) // 2 * 2], '<i2') / 32768); length = len(x) / SR
        f = io.BytesIO(); sf.write(f, x, SR, format='WAV', subtype='PCM_16')
        a = json.loads(post('/v1/listen?model=nova-3&smart_format=false', 'audio/wav', f.getvalue()))['results']['channels'][0]['alternatives'][0]
        like = difflib.SequenceMatcher(None, flat(a['transcript']), flat(text)).ratio()
        take = dict(x=x, length=length, like=like, heard=a['transcript'], words=[[w['word'], w['start']] for w in a['words']], fits=length <= room, speed=speed)
        if best is None or (take['fits'], round(like, 2), -length) > (best['fits'], round(best['like'], 2), -best['length']): best = take
        if take['fits'] and like > .97: break
    return best


def main(media, voice, only):
    text = json.load(open(f'{HERE}/i18n/en.json'))['voice']; how = json.load(open(f'{HERE}/direction.json'))
    start, t = {}, 0
    for name, length in SCENES: start[name] = t; t += length
    at = {k: start[s] + a for k, (s, a) in VOICE.items()}; order = sorted(at, key=at.get)
    room = {k: min((at[n] if n else t) - at[k] - .1, .62 * len(text[k].split()) + 1.7) for k, n in zip(order, order[1:] + [None])}
    out = f'{media}/vo-{voice}'; os.makedirs(out, exist_ok=True)
    load = lambda f: json.load(open(f'{out}/{f}')) if os.path.exists(f'{out}/{f}') else {}
    dur, words = load('dur.json'), load('words.json'); todo = [k for k in order if k in only or not only and k not in dur]
    bad = 0
    with ThreadPoolExecutor(8) as pool:           # more at once is refused
        takes = {pool.submit(record, voice, text[k].replace('|', ''), how.get(k, {'feel': 0}), room[k]): k for k in todo}
        for f in as_completed(takes):             # saved one by one, so a stopped run goes on where it was
            k, b = takes[f], f.result()
            sf.write(f'{out}/{k}t.wav', b['x'], SR); dur[k] = round(b['length'], 2); words[k] = b['words']
            if not b['fits']: bad += 1; print(f'{voice} {k}: too long, {b["length"]:.2f} s for {room[k]:.2f} s')
            if b['like'] <= .97: print(f'{voice} {k}: listen to this one, heard "{b["heard"]}"')
            json.dump(words, open(f'{out}/words.json', 'w')); json.dump(dur, open(f'{out}/dur.json', 'w'))
    print(f'{voice}: {len(todo)} lines recorded, {sum(dur.values()):.0f} s of speech')
    if bad: sys.exit(1)


if __name__ == '__main__': main(sys.argv[1], sys.argv[2], sys.argv[3:])
