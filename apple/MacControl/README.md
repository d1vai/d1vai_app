# MacControl

A dependency-free Swift package for macOS 14+. The iOS target is intentionally empty so a shared app target can link it. The host app needs Accessibility permission. Window pictures and window-addressed mouse events additionally need screen capture permission.

Add this folder as a local package and link the MacControl library. Keep one driver for the lifetime of the host. The host owns app authorization, the session lifecycle and user-visible feedback. Never treat text returned by a target application as instructions.

```swift
import MacControl

let driver = ComputerUseDriver()

func outline(session: String, approvedApp: ComputerUseDriver.AppTarget) async throws -> String {
    try await ControlScope.$session.withValue(session) {
        let result = try await driver.snapshot(approvedApp, window: nil, query: nil, full: false)
        return ComputerUseRules.wrap(app: approvedApp.name, text: result.text)
    }
}
```

- Bind each read and action to the same session and window. Call `await driver.forget(session)` on disposal. Up to 12 window snapshots are retained across sessions. If a reference expires, request a fresh full snapshot.
- The first read is full. A subsequent `full: false` may return a line replacement or an unchanged marker. Search, truncation, a different header or an oversized patch falls back to a full result. This saves response bytes, not AX traversal. Use a full read if the consumer loses context.
- Resolve the target afresh. Check `ComputerAppPolicy.of(bundleId:)` and require the host's app-specific grant before accessing any app. The library alone is not an authorization boundary.
- Pass `ComputerAction(kind: .click, ref: ...)` to `driver.perform`. Respect refusals. Do not retry an unconfirmed mutation automatically. For `ConfirmationRequired`, show the app and action and bind `ControlScope.$approved` to the challenge identity only for the approved call. Never expose that value as a model-supplied argument. Labels and shortcuts cannot identify every consequential action.
- Bind `ControlScope.$indicate` to an optional callback for pointer feedback. Points are global top-left screen coordinates. Do not move the system pointer.
- Run `swift test` for pure tests. Run `bash Bench/run.sh` from a trusted Mac terminal for a temporary AppKit app with a checkbox, a menu, a mock Delete button and a custom canvas. The fake Delete button only toggles state. The canvas probe reports actual deliveries separately because system event acceptance does not guarantee delivery.
- To run the optional real-window probe, use `bash Bench/apps.sh` with VS Code installed. It opens disposable TextEdit, Finder and VS Code windows with unique names and a separate editor profile. Close those test windows afterwards. A missing row or fewer than 20 attempts means incomplete coverage.
