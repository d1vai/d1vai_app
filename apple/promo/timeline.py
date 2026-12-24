"""Places the narration, the captions and the scenes in time, for the chosen subtitle languages.

usage: timeline.py MEDIA OUT lang[,lang] [NARRATION]     writes OUT/tl_vo.json and OUT/tl_mu.json
"""
import json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
BAR = 2.5                      # 96 bpm, four beats
BEAT = BAR / 4

# Every scene is a whole number of bars, so cuts fall on the music.
SCENES = [('noise', 15), ('title', 10), ('size', 20), ('import', 10), ('ask', 17.5), ('access', 12.5), ('voice', 22.5),
          ('agents', 12.5), ('switch', 15), ('usage', 7.5), ('operate', 10), ('sim', 12.5), ('three', 10), ('relay', 12.5),
          ('panel', 12.5), ('tabs', 10), ('bg', 25), ('close', 17.5), ('night', 12.5), ('local', 10), ('dawn', 20)]

# Narration: line id -> (scene, seconds from its start).
VOICE = dict(
    v01=('noise', 1.3), v02=('noise', 5.9), v03=('noise', 10.6), v04=('title', 2.6), v05=('title', 5.0),
    v06=('size', .6), v07=('size', 2.5), v08=('size', 6.0), v09=('size', 12.6), i1=('import', .5), i2=('import', 2.5),
    v10=('ask', .5), v11=('ask', 8.9), p1=('access', .5), p2=('access', 4.5),
    f1=('voice', .5), f2=('voice', 2.6), f3=('voice', 9.3), f4=('voice', 15.5),
    v15a=('agents', .6), v15e=('agents', 5.9), v16=('agents', 10), v17=('switch', .6), v18=('usage', 1.1),
    o1=('operate', .7), o2=('operate', 5.6), m1=('sim', .7), m2=('sim', 7.2), v19=('three', .8), v20=('three', 5),
    r1=('relay', .6), r2=('relay', 7.0), v21=('panel', .7), w1=('tabs', .5), w2=('tabs', 6.25),
    b1=('bg', .6), b2=('bg', 5.7), b3=('bg', 13.0), b4=('bg', 21.6),
    v22=('close', .9), v23=('close', 5.6), v24=('close', 8.6), v25=('night', .8), v26=('night', 3.6), v27=('local', .8),
    v28=('dawn', .6), v29=('dawn', 5.0), v30=('dawn', 10))

# The music version's captions: key -> (scene, first beat, last beat).
MUSIC = dict(
    apps=('noise', 2, 7.5), window=('noise', 8, 11.6), limits=('noise', 12, 16), you=('noise', 17, 21.5), tagline=('title', 9, 14.4),
    small=('size', 2, 8), size=('size', 9, 19), light=('size', 21, 31), bring=('import', 1, 7), along=('import', 8, 14.6),
    ask=('ask', 1, 8), plan=('ask', 10, 17), second=('ask', 18, 26), asks=('access', 1, 7), free=('access', 8, 18.4),
    talk=('voice', .6, 3.4), hold=('voice', 4, 13), command=('voice', 15, 23.4), hands=('voice', 25, 34.4),
    accounts=('agents', 12, 19.4), models=('switch', 1, 11), comes=('switch', 12, 23), quota=('usage', 1, 11.4),
    works=('operate', 1, 8), cursor=('operate', 9, 15.2), iphone=('sim', 1, 10), touch=('sim', 11, 19.2),
    three=('three', 1, 15.2), message=('relay', 1, 9), answer=('relay', 11, 19.2),
    changes=('panel', 1, 7.4), files=('panel', 8, 13.4), terminal=('panel', 14, 19.2), close_tab=('tabs', 1, 8.6), reopen=('tabs', 10, 15.4),
    start=('bg', 1, 8), slow=('bg', 9, 17.4), onepage=('bg', 21, 32), gone=('bg', 34, 39.2),
    shut=('close', 1, 6), going=('close', 9, 17), back=('close', 20, 27.4), night=('night', 1, 8), chose=('night', 9, 19.4),
    mac=('local', 1, 8), models_local=('local', 9, 15.4), every=('dawn', 1, 7.5), one=('dawn', 8, 12.5))

words = lambda s: re.sub(r"[^a-z' ]", ' ', s.lower()).split()


def main(out, langs, vo):
    text = {l: json.load(open(f'{HERE}/i18n/{l}.json')) for l in {'en', *langs}}
    en = text['en']
    missing = [f'{l}: {part}.{k}' for l in langs for part in ('voice', 'music', 'labels') for k in en[part] if k not in text[l].get(part, {})]
    missing += [f'{l}: voice.{k} needs {en["voice"][k].count("|") + 1} part(s) split by |' for l in langs for k in en['voice']
                if k in text[l]['voice'] and text[l]['voice'][k].count('|') != en['voice'][k].count('|')]
    if missing: sys.exit('Text missing or uneven:\n  ' + '\n  '.join(missing))

    start, t = {}, 0
    for name, length in SCENES: start[name] = t; t += length
    dur, heard = json.load(open(f'{vo}/dur.json')), json.load(open(f'{vo}/words.json'))
    parts = lambda l, k: [p.strip() for p in text[l]['voice'][k].split('|')]

    sub = []
    for k, (scene, at) in VOICE.items():
        a = start[scene] + at; b = a + dur[k]; ps = parts('en', k); cuts = [a]
        for i in range(1, len(ps)):               # a long line is cut where its next part is spoken
            n = sum(len(words(p)) for p in ps[:i]); w = words(ps[i])[0]
            near = [(abs(j - n), x[1]) for j, x in enumerate(heard.get(k, [])) if re.sub(r"[^a-z']", '', x[0].lower()) == w]
            cuts.append(a + (min(near)[1] if near else dur[k] * n / len(words(' '.join(ps)))))
        for i, c in enumerate(cuts):
            last = i == len(cuts) - 1
            sub.append(dict(id=k, part=i, a=c - .05 * (i > 0), b=b if last else cuts[i + 1] - .2, tx=[parts(l, k)[i] for l in langs]))
    for p, q in zip(sub, sub[1:]):
        if q['a'] <= p['b'] + .09: sys.exit(f"{p['id']} runs into {q['id']}: {p['b']:.2f} > {q['a']:.2f}")
        p['hold'] = min(p['b'] + .7, q['a'] - .08)
    sub[-1]['hold'] = sub[-1]['b'] + .9

    said = {re.sub('[^a-z]', '', w.lower()): x for w, x in reversed(heard['v15a'])}       # each agent's name appears as it is said
    names = [VOICE['v15a'][1] + said.get(n, i * 1.25) for i, n in enumerate(('claude', 'codex', 'copilot', 'antigravity'))] + [VOICE['v15e'][1] - .1]

    cap = [dict(id=k, part=0, a=start[s] + a * BEAT, b=start[s] + b * BEAT, hold=start[s] + b * BEAT, tx=[text[l]['music'][k] for l in langs]) for k, (s, a, b) in MUSIC.items()]
    cap.sort(key=lambda c: c['a'])
    for p, q in zip(cap, cap[1:]): assert q['a'] > p['b'] + .2, (p['id'], q['id'])

    second = next((l for l in langs if l != 'en'), None)
    base = dict(total=t, bar=BAR, scenes={n: dict(t=start[n], d=d) for n, d in SCENES}, labels=text[langs[0] if langs else 'en']['labels'],
                tagline=dict(text=text[second]['labels']['tagline'], font=text[second]['font']) if second else None,
                langs=[dict(id=l, **{k: text[l][k] for k in ('font', 'display', 'displayWeight', 'displayScale')}) for l in langs],
                labelFont=text[langs[0] if langs else 'en']['font'])
    for mode, lines in (('vo', sub), ('mu', cap)):
        json.dump({**base, 'mode': mode, 'sub': lines, 'names': names}, open(f'{out}/tl_{mode}.json', 'w'), ensure_ascii=False)
        for i, l in enumerate(langs):             # the same text as a subtitle file, for players and upload pages
            f = lambda x: '%02d:%02d:%02d,%03d' % (x // 3600, x // 60 % 60, x % 60, x * 1000 % 1000)
            rows = [s for s in lines if s['tx'][i]]
            open(f'{out}/{mode}.{l}.srt', 'w').write('\n'.join(f"{n}\n{f(s['a'])} --> {f(s['hold'])}\n{s['tx'][i]}\n" for n, s in enumerate(rows, 1)))
    print(f'{t} s, {len(sub)} subtitles, {len(cap)} captions, languages: {", ".join(langs) or "none"}')


if __name__ == '__main__': main(sys.argv[2], [l for l in (sys.argv[3] if len(sys.argv) > 3 else '').split(',') if l and l != 'none'], sys.argv[4] if len(sys.argv) > 4 else f'{sys.argv[1]}/vo')
