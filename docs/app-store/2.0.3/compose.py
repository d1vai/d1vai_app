"""Compose App Store screenshots: headline over a real app capture.

usage: compose.py <raw dir> <out dir> [locale ...]
<raw dir>/{iphone,ipad,mac}/{en,zh-Hans}/<screen>.png are captures of the debug build in demo mode
(-demoMode 1 -demoPlan build). Renders with headless Google Chrome; needs Pillow.
"""
import html, json, pathlib, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor
from PIL import Image

CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
HERE = pathlib.Path(__file__).parent
# headline key -> capture name
SCREENS = {"iphone": [("chat","chat"),("preview","preview"),("projects","projects"),("deploy","deployments"),("data","database"),("terminal","terminal")],
           "ipad":   [("chat","chat"),("preview","preview"),("projects","projects"),("deploy","deployments"),("data","database")],
           "mac":    [("chat","chat"),("projects","projects"),("deploy","deployments")]}
SIZE = {"iphone": (1320, 2868), "ipad": (2064, 2752), "mac": (2880, 1800)}
# capture pixels cropped from top/bottom (the iPad status bar shows the host's date)
CROP = {"ipad": (56, 56)}

def page(device, headline, shot, sw, sh, locale):
    W, H = SIZE[device]
    font = {"iphone": 92, "ipad": 112, "mac": 104}[device]
    top = {"iphone": 430, "ipad": 420, "mac": 300}[device]
    width = {"iphone": 1140, "ipad": 1760, "mac": 2416}[device]
    radius = {"iphone": 92, "ipad": 44, "mac": 22}[device]
    height = width * sh / sw
    if device == "mac" and height > H - top - 60:
        height = H - top - 60; width = height * sw / sh
    rtl = "rtl" if locale in ("ar-SA", "he") else "ltr"
    return f"""<!doctype html><html lang="{locale}" dir="{rtl}"><meta charset="utf-8"><style>
html,body{{margin:0;width:{W}px;height:{H}px;overflow:hidden}}
body{{background:radial-gradient(120% 70% at 50% 0%,#4a3214 0%,#1d150d 45%,#0d0b09 100%);position:relative;
font-family:-apple-system,system-ui,"PingFang SC","PingFang TC","Hiragino Sans",sans-serif}}
h1{{position:absolute;left:{int(W*.06)}px;right:{int(W*.06)}px;top:0;height:{top}px;margin:0;display:flex;align-items:center;justify-content:center;
text-align:center;color:#fff7ea;font-size:{font}px;line-height:1.15;font-weight:700;text-wrap:balance}}
img{{position:absolute;left:{(W-width)/2}px;top:{top}px;width:{width}px;height:{height}px;border-radius:{radius}px;
box-shadow:0 0 0 {2 if device=='mac' else 8}px rgba(255,214,150,.22),0 40px 120px rgba(0,0,0,.6)}}
</style><h1><span>{html.escape(headline)}</span></h1><img src="{shot.as_uri()}"></html>"""

def main():
    raw, out = map(pathlib.Path, sys.argv[1:3])
    copy = json.loads((HERE / "copy.json").read_text())
    locales = sys.argv[3:] or list(copy)
    work = pathlib.Path(tempfile.mkdtemp())
    cropped = {}
    for device in SCREENS:
        for lang in ("en", "zh-Hans"):
            for _, name in SCREENS[device]:
                im = Image.open(raw / device / lang / f"{name}.png").convert("RGB")
                t, b = CROP.get(device, (0, 0))
                im = im.crop((0, t, im.width, im.height - b))
                p = work / f"{device}-{lang}-{name}.png"; im.save(p); cropped[device, lang, name] = (p, im.size)
    jobs = []
    for locale in locales:
        lang = "zh-Hans" if locale == "zh-Hans" else "en"   # the app's UI is English or Simplified Chinese
        for device, screens in SCREENS.items():
            for i, (key, name) in enumerate(screens, 1):
                shot, (sw, sh) = cropped[device, lang, name]
                jobs.append((device, copy[locale]["headlines"][key], shot, sw, sh, locale, out / locale / device / f"{i:02d}-{key}.jpg"))

    def render(job):
        device, headline, shot, sw, sh, locale, target = job
        if target.exists(): return
        target.parent.mkdir(parents=True, exist_ok=True)
        stem = f"{locale}-{device}-{target.stem}"
        src, png = work / f"{stem}.html", work / f"{stem}.png"
        src.write_text(page(device, headline, shot, sw, sh, locale))
        W, H = SIZE[device]
        cmd = [CHROME, "--headless=new", "--hide-scrollbars", "--force-device-scale-factor=1", "--no-first-run",
               f"--user-data-dir={work / ('p-' + stem)}", f"--window-size={W},{H}", f"--screenshot={png}", src.as_uri()]
        for attempt in range(4):   # headless Chrome now and then exits early
            result = subprocess.run(cmd, capture_output=True, timeout=90)
            if result.returncode == 0 and png.exists(): break
        else:
            raise RuntimeError(f"Chrome failed for {target}: {result.stderr[-300:]!r}")
        im = Image.open(png).convert("RGB")
        assert im.size == (W, H), (target, im.size)
        im.save(target, quality=92); png.unlink()

    with ThreadPoolExecutor(5) as pool:
        list(pool.map(render, jobs))
    print(len(jobs), "images in", out)

if __name__ == "__main__":
    main()
