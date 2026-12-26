# Design and structure

The Android app follows the iPhone app: the same tabs, screens, words and order, built from Material 3
parts. When this document does not answer a question, open the matching Swift view in `apple/D1V` and
do what it does. It replaces the brown, outlined first version.

## Rules

1. **One accent.** Blue marks what can be pressed or is selected. Green, orange and red only report a
   state, through `Tone`. No literal colours in screens: use `MaterialTheme.colorScheme` or `Tone`.
2. **No outlines.** A card differs from the page by its colour. No border, no shadow, no card in a card.
3. **One main action.** At most one `PrimaryButton` per screen or sheet. Rows open things; icons in the
   bar act on the page (refresh is pull-to-refresh, never a button); the rest sits behind a "more" menu.
4. **Icons, not words, in bars.** Back, search, add and more are icons with a content description.
5. **Rows are quiet.** Name at `bodyLarge`, one grey line below, state at the right. Never show raw
   backend values: format dates relative ("3 hours ago"), sizes, durations and money; translate states.
6. **Sheets for choices and short forms**, a full screen for long forms, dialogs only to confirm.
   Deleting always asks, names what is deleted, and uses the red action.
7. **Four states everywhere.** Skeleton on first load, `EmptyState` with the way out, `FailedState`,
   and content that stays visible during a refresh.
8. **Everything reads at 360 dp, 1.3 font scale, in Japanese, and on a tablet.** Text columns are
   `Readable`. Touch targets are at least 48 dp. Bars never wrap or clip their labels.
9. Money, publishing, deleting and access changes are only sent on an explicit tap, never retried on
   their own, and their button is disabled while one is in flight.

## Tokens and components (`ui/D1vTheme.kt`, `ui/UiKit.kt`, `ui/Markdown.kt`)

| Need | Use |
|---|---|
| Root tab title | `LargeTitle(title) { IconAction(…) }` |
| Pushed screen | `Page(title, { nav.pop() }, subtitle, actions) { … }` |
| Load and refresh | `rememberLoadable(keys) { … }` with `Refreshable(data) { value -> LazyColumn … }` |
| Card and rows | `Card { ListRow(…); RowDivider(IconRowInset); SwitchRow(…) }`, title above: `SectionLabel` |
| Buttons | `PrimaryButton`, `SecondaryButton`, `SmallButton`, `IconAction` |
| Input | `Field`, `SearchField`, `Segmented` |
| State | `StatusPill(text, tone)`, `PlanBadge`, `Banner`, `UsageBar`, `EmojiAvatar` |
| Empty / failed | `EmptyState(icon, title, message, action)`, `FailedState` |
| Over the page | `Sheet(title, close) { … }`, `Confirm(…)`, `LocalShell.current.say("Copied")` |
| Answers, posts | `MarkdownText(text)`, `CodeCard(code, language)` |

Icons are `Icons.Rounded.*` (`Icons.Outlined.*` where the Apple symbol is an outline). A missing
component goes into the feature's own file; it moves to `UiKit` when a second feature needs it.

## Structure

- `Workspace.kt`: sign-in or tabs, the tab bar and the tablet sidebar. Each tab has its own `Nav`.
- A screen is a `Route(name, ids…)`. The part before `/` picks the feature's `…Routes(route)` function.
  Navigate with `LocalShell.current.nav.push("project", id, name)`; after saving, `nav.pop(changed = true)`.

| Feature | Route names |
|---|---|
| Projects | `projects`, `projects/new`, `projects/templates`, `projects/github` |
| Files | `files`(projectId, projectName), `files/view`(projectId, path) |
| Project | `project`(id, name), `project/deployments`(id), `project/domains`(id), `project/env`(id), `project/settings`(id) |
| Project data | `data/repository`(id), `data/commit`(id, sha), `data/database`(id), `data/table`(id, schema, table), `data/storage`(id), `data/payments`(id), `data/analytics`(id) |
| Chat | `chat`(id, name) |
| Community | `community`, `community/post`(slug), `community/component`(id), `community/skill`(id), `community/user`(slug), `community/publish`(projectId) |
| Account | `account`, `account/profile`, `account/plan`, `account/pricing`, `account/usage`, `account/credits`, `account/orders`, `account/keys`, `account/github`, `account/invites`, `account/settings`, `account/about`, `account/delete` |
| Terminal | `terminal`, `terminal`(projectId, projectName) |

- Backend calls live in one service per feature under `data/`, built on `AccountHttp` (`LocalShell.current.api`).
  It is bound to the account the screen was drawn for. Ids go through `Wire.segment`.
  Parse leniently, like the Swift models: a missing optional field never fails a page.
- Strings: `values/strings_<feature>.xml` plus `values-zh-rCN` and `values-ja`, named `<feature>_…`.
  Take the Chinese wording from the Apple app's `Localizable.xcstrings` whenever it has the text.
- Demo replies: `src/debug/…/demo/Demo<Feature>.kt`, the same made-up data as the Apple demo.
- Pictures: a `Shots` subclass per feature in `src/test/…/screens`. No emulator is needed:

  ```bash
  ./gradlew :app:testDebugUnitTest --tests '*ProjectShots*'   # app/build/shots/*.png
  ```

## Steps

1. Tokens, components, navigation, demo data and pictures (the foundation).
2. Screens and missing features, one owner per feature. See the gap list in `UI-PARITY.md`.
3. One pass over all of them for consistency; device tests at phone and tablet size, light and dark.
