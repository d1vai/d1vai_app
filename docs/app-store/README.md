# App Store assets

One folder per version with `make_copy.py` (screenshot headlines and What's New for every store
locale), the `copy.json` it writes, and `compose.py` (headline over a real app capture).

1. Capture the debug build in demo mode (`-demoMode 1 -demoPlan build`) into
   `<raw>/{iphone,ipad,mac}/{en,zh-Hans}/<screen>.png`. The app UI is English or Simplified Chinese;
   other locales get a translated headline over the English UI. The Mac captures must come from the
   sandboxed App Store variant (no `DIRECT_DISTRIBUTION`).
2. `python3 <version>/make_copy.py && python3 <version>/compose.py <raw> <shots>`
3. With `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_KEY_FILE` set:
   `node publish.mjs <version> <shots>` (creates the versions, sets What's New and screenshots),
   then `node submit.mjs <version>` to verify and `--submit` to send both platforms for review.

Rendered images and captures are not committed.
