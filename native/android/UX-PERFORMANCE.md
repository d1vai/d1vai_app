# Native Android: UX and performance follow-up

This review builds on PR #3's original native port at `3abceec95a063096bdf45041eea26525153f3e55`. It does not replace the current Android release or change cloud or paired-computer privileges. Design references are the D1V Apple clients' warm, flat workbench surfaces; Android controls, sizing and window behavior remain native.

## Review checklist

- Consistent semantic light/dark surfaces, one restrained amber accent, clear titles/status and predictable navigation. Compact screens use labelled destination controls; expanded windows use a stable workspace navigation area. Sign-in, project selection, chat, account and paired sessions retain meaningful loading/empty/error/permission states.
- Chat keeps the user's reading position while output streams, with a way back to the bottom. Following the tail schedules a request after a frame without forcing reentrant Compose measurement; oversized final rows use their measured offset. Fenced code is selectable native text instead of executable HTML. Drafts and model selection stay associated with their original session.
- The Computers experience makes host trust, actual access, session state and ambiguous delivery explicit. Neither a disconnected device nor a view-only grant implies authority to issue actions.
- The cloud terminal explains its target and lifecycle (open, reconnect, detach, destructive end). Its bundled VT WebView is not constructed while the user only browses the tab.
- English, Simplified Chinese and Japanese resource strings, large-text and theme-aware layouts. UI tests use synthetic accounts and conversations only; no live D1V login or actual computer is needed.

## Reproducible streaming measurement

The checked-in `ChatStreamingFixtureTest` runs the production ChatController using an eager StateFlow test collector to count every published transcript backing-list identity. The controller receives the exact same 1,000 history rows and 4,096 consecutive assistant deltas (8 characters each; 32,768 characters total) in both arms, with one execute request and two history reads. The output is checked byte-for-byte. The fixture includes two warm-up trials and seven measured trials; the sample p95 is the maximum of seven values, not a population percentile.

| Controller fixture metric | Base `3abceec9` | Revised |
| --- | ---: | ---: |
| Transcript list publications (each trial) | 4,097 | 34 |
| All conversation state publications (each trial) | 4,099 | 36 |
| Host JVM median elapsed | 24.509 ms | 6.065 ms |
| Host JVM sample p95/max | 41.085 ms | 9.223 ms |
| Final assistant characters | 32,768 | 32,768 |

This is a synthetic JVM controller measurement on the same cloud host, using Kotlin 2.0.21 and coroutines 1.9.0. It measures collection and state-publication work, not Android rendering FPS, app startup, network delay, or model latency. The deterministic gate is no more than 40 transcript publications in **every** trial and exact output equivalence, not a hardware-dependent elapsed time threshold. The base violates that publication gate. The revised controller passes; elapsed values are diagnostic only.

The frozen seven elapsed samples in milliseconds were baseline `[25.183144, 24.212564, 21.368977, 24.509124, 41.085472, 27.383958, 22.327037]` and revised `[6.113829, 6.065327, 4.922832, 4.617770, 5.527840, 9.223080, 6.351952]`. Earlier exploratory runs had the same publication counts with different elapsed results due to host load.

The first delta still publishes immediately. Later compatible append-only deltas publish within a scheduled 32 ms interval, or sooner on the 128-frame or 4,096-character batch threshold and semantic boundaries. There is no sleep in the network path; scheduler/main-thread congestion may delay a UI update. Terminal, complete, changed-role and interrupted frames preserve ordering; obsolete collectors cannot publish into a different scope. Duplicate in-flight refreshes are shared and obsolete paging jobs are cancelled.

Run the fixture:

```sh
cd native/android
./gradlew :app:testDebugUnitTest --tests 'ai.d1v.android.ui.ChatStreamingFixtureTest'
```

To compare the original implementation, run the *same* fixture source against the immutable base in a separate disposable worktree and do not change the baseline's production code. The new publication-count gate is expected to fail in that arm; capture the printed metrics before the failure and keep the byte-equivalence checks. Never use an old live account or an existing device's data for measurement.

## Remote session stream and reading position

The remote session live-text reducer uses a bounded buffer and a 33 ms publication cadence. `RemoteUxTest` supplies 12,000 synthetic deltas at one simulated millisecond intervals: the old per-delta updates would publish 12,000 times, while the revised buffer publishes 365 times with the exact same final 64,000-character tail. The fixture also checks a sequence-keyed scroll anchor across new rows and the bounded 2,000-entry timeline. These are reducer/work-count observations, not measured socket throughput or rendering speed.

## Terminal allocation

The old terminal screen allocated its WebView on composition even if no terminal was opened. `DeferredTerminalDisplayTest` verifies zero VT display allocations for a browse-only visit, one allocation for an explicit open, the same instance through 50 consecutive reopens, and disposal exactly once. This is an allocation/work-count invariant, not a measured milliseconds or memory-size claim. The existing offline xterm input/render test remains in the device suite.

## Device review and visual evidence

The PR-only `Native Android review` workflow retains unit tests, a debug APK, lint and instrumentation compilation. The same disposable API 35 emulator runs all device fixtures at phone size and repeats the responsive fixture at tablet width and enlarged text. Synthetic screenshots and their fixture/device manifest are short-retention CI artifacts, never committed. Capture is separate from timings and waits for rendered-window frame commits/presentation before checking nonblank/distinct fixture images. Startup observations, if all five launches are valid, are debug emulator process-cold `am start -W` times only; there is no claim of a production startup or Flutter comparison.

Before production cutover, still require a signed in-place upgrade, real user-authorized host pairing and revocation/turn/approval smoke test, accessibility review on physical hardware, and acceptance of the remaining web or legacy-only features in [UI-PARITY.md](UI-PARITY.md).
