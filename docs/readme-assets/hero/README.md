# README hero

`hero.html` is drawn to `../hero-{en,zh}-{light,dark}.png` by `render.sh` (needs Google Chrome).
The numbers are constants at the top of the script in `hero.html`:

- App sizes: `du -sk` of the installed bundle. D1V's is the released build; the others are from
  [bench/RESULTS.md](https://github.com/d1vai/d1v-cli/blob/main/bench/RESULTS.md) (2026-12-22).
- Agent overhead: the same file. Model time is not included, and the picture must say so.

The usage card and the model list (`../usage-*.png`, `../models-*.png`) are the app's own views
with sample data. To draw them again (for Chinese, run the test with `-testLanguage zh-Hans`), then
round the corners before saving:

```bash
cd apple
TEST_RUNNER_README_PICTURES_DIR=/some/folder scripts/test.sh ReadmePicturesTests
```
