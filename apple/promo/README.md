# The D1V promo film, from code

One command builds the film with the subtitle languages you name:

```bash
cd apple/promo
npm install
node make.mjs --subs en,zh          # voiceover and music versions, English with Chinese under it
node make.mjs --subs ja             # one language, one line
node make.mjs --subs es --mode mu   # only the music version, with large captions
node make.mjs --subs none           # no text; the .srt files of any language still fit
```

The films go to `apple/build/promo` as `D1V-macOS-voiceover.<languages>.mp4` and
`D1V-macOS-music.<languages>.mp4`, with an `.srt` file per language for players and upload pages.

The first language is the large line, and it also sets the small labels on screen. The others sit
under it. The voice is always English, and the timing never changes, so the sound is made once and
used for every language.

`node make.mjs --help` lists every option, `--list` the languages.

## Choose the voice

```bash
export DEEPGRAM_API_KEY=...                              # only needed the first time a voice is used
node make.mjs --subs en,zh --mode vo --voice heather     # D1V-macOS-voiceover-heather.en-zh.mp4
```

Any English [Deepgram Flux voice](https://developers.deepgram.com/docs/flux-tts/voices) works: heather, jess
and hannah are American women, florence is British, tegan Australian. A narration is recorded once, into
`media/vo-<voice>`, and used for every subtitle language after that.

`direction.json` says how each line is read: `feel` goes from -2 (calm) to 2 (lively), and `say` is the text for the
voice when it needs other punctuation than the subtitle, such as `...` for a pause. Every take is checked: speech
recognition must hear the right words, and the line must end before the next one starts. To record lines again
after changing them:

```bash
../build/promo/media/venv/bin/python voice.py ../build/promo/media heather v03 b4
```

## Add a language

```bash
node make.mjs --new-lang fr
```

This writes `i18n/fr.json` from the English text. Translate the values, keep each `|` (a long line is
split there, when the voice reaches it), and set `name`, `font` and `display` (the typeface of the
large captions; `displayScale` makes a script that looks big a little smaller). Then:

```bash
node make.mjs --subs fr --still 5,48,92,220   # look at a few moments first
node make.mjs --subs fr
```

The build stops and lists what is missing if a line has no translation.

## What is where

| File | What it does |
|---|---|
| `make.mjs` | The command: footage to frames, timeline, sound, picture, films |
| `i18n/*.json` | All text: narration subtitles, captions of the music version, labels on screen |
| `timeline.py` | Scenes and their lengths, when each line is spoken and shown |
| `film.js` | The picture: sky, camera, cursor and one function per scene (`S.voice`, `S.bg`, …) |
| `voice.py`, `direction.json` | Records the narration, and how each line is said |
| `music.py`, `mix.py`, `master.sh` | The score, the narration over it, the loudness |
| `render.mjs` | Draws the frames in headless Chrome and encodes them |

Needs macOS or Linux with Node 22, Python 3.10 or later, ffmpeg with libx264, and Google Chrome
(`CHROME` sets another path). The Chinese and Japanese typefaces are the ones that come with macOS.

## Footage and narration

They are not in the repository. `make.mjs` looks in `apple/build/promo/media`, which git ignores
(`--media` or `PROMO_MEDIA` sets another place):

- `clips/*.mov`: the app, recorded at 1400 × 850 points in demo mode with sample data
- `vo/*t.wav`, `vo/dur.json`, `vo/words.json`: the narration, the length of each line and the time of each word
- `as/`: logos, the app icon and stills of the permission guide

`fr/`, `audio/`, `work/` and `venv/` are made from these, and can be deleted.

To change one scene, edit it, look at it with `--still`, then render only its five-second pieces:

```bash
ONLY=210,215,220 node make.mjs --subs en,zh
```
