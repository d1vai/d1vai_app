# What the Android app does, compared with the iPhone app

The iPhone app (`apple/D1V`) is the reference for screens, words and behaviour. "Web" means the
official site opens in the system browser, without this app's token in the address.

| Area | Native | Not here yet |
| --- | --- | --- |
| Sign-in | Browser (PKCE, checked callback), email code, password | |
| Projects | List with search, sorting, pinning and filters; organization switching; new project from a prompt or a template; GitHub import | The list kept for offline use |
| Project | Overview, deployments with logs, promote and roll back, domains, environment variables with import and export, settings, transfer, delete | |
| Project data | Branches, commits and diffs; tables with adding, editing and deleting rows; storage with preview and saving; payments; analytics | Uploading a file (web, as on iPhone); a stored file over 32 MB opens on the web |
| Chat | Structured transcript (steps, thinking, diffs, questions), images, models, queue, stop, preview, reconnecting without sending twice | Voice input |
| Files | Tree, code and image viewer, editing text files | |
| Computers | Pairing by code, sessions, approvals, questions, models, permissions, new sessions, changes, the plan's limit | The list of queued messages |
| Terminal | Cloud shell of an account or a project | |
| Community | Posts, components, skills, profiles, likes, comments, publishing | |
| Account | Profile, plan, usage, credits, orders, API keys, GitHub, invitations, appearance, language, deletion | Buying a plan (web); see below |
| Languages | English, Simplified Chinese, Japanese | The other languages of the Flutter app |

Two deliberate differences from iPhone: after Stop the queued messages wait for a tap, and a
connection refused for a reason of trust (key changed, declined, expired) is never retried by itself.

## Before it replaces the Flutter app

- **Version and key.** Sign with the key of the published APK, and use a version code above the one
  published (`-Pd1vVersionCode`, `-Pd1vVersionName`). The default in `build.gradle.kts` is not above it.
- **Upgrade.** Install a signed build over the published app on a device and check that the sign-in survives.
- **Real services.** Browser and email sign-in, a paid plan, a deployment, a paired computer
  (allow, decline, view only, removed), a cloud terminal. The tests use made-up data only.
- **Android 8.0 or later.** Check how many current users are below that.
- **Google Play.** Buying a plan on the web is for the APK from the site; Play would need Play Billing.
- **Accessibility.** TalkBack and the largest font on a real phone.

## Tests

- `src/test`: protocol, parsing and state, plus `screens/*Shots`, which draw every screen of the demo
  (light, dark, Chinese, small Japanese phone, tablet) to `app/build/shots` and check what is on it.
- `src/androidTest`: the real activity, the keystore, the terminal's WebView, and `DemoJourneyTest`:
  the tabs, the keyboard and rotation on a real window.
