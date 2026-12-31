# Raven for Mac

A small native macOS client for [Raven](https://github.com/frappe/raven). Personal use.

## Rules

- No third-party packages. Foundation, SwiftUI, AppKit, Network, Security, UserNotifications only.
- **Apple UI components only**, unless the owner says otherwise. Use the standard SwiftUI or AppKit control with a built-in style. No custom `ButtonStyle`, and no hand-drawn copy of a control that Apple ships. Draw by hand only what has no Apple equivalent, such as avatars and message layout, and use system colors, fonts and materials for it.
- The app runs in the App Sandbox: network client and user-selected files, nothing else.
- Build and test only through `scripts/`. All caches stay in `.build/`, nothing is installed on the Mac.
- `RavenKit` has no UI and no main-actor default. `RavenMac` is main-actor by default.
- Message HTML and file names are untrusted. Never use a web view or `NSAttributedString(html:)`.
- The API secret goes only to the site's own origin. It never goes into logs or errors.
- Server timestamps stay raw strings. They sort correctly, and only the UI turns them into dates.

## Layout

| Path | Job |
|---|---|
| `Sources/RavenKit/RavenClient.swift` | REST calls |
| `Sources/RavenKit/Realtime.swift` | Socket.IO client over `URLSessionWebSocketTask` |
| `Sources/RavenKit/MessageHTML.swift` | Message HTML to plain values |
| `Sources/RavenMac/` | Login, sidebar, composer, notifications |
| `Sources/RavenMac/Transcript/` | Message list and rows |

## Commands

| Command | Result |
|---|---|
| `scripts/build-app.sh` | `build/Raven.app` (release) |
| `scripts/swift.sh test` | Unit tests |
| `.local/server.sh start` | Local Raven test server, separate from any real site |

## Decisions

- **Own Socket.IO client.** Raven needs one namespace and plain JSON events. The Swift library is old and pulls in Starscream.
- **`NSTableView` for the transcript.** It keeps the scroll position when older pages load. `LazyVStack` guesses heights and jumps.
- **Ad-hoc signing.** There is no certificate on this Mac. After a rebuild, macOS asks once before the app can read its Keychain item. Debug builds can take a login from the environment to avoid that.
- **`@ViewState` instead of `@State`.** In the macOS 27 SDK `@State` is a macro whose plugin ships only with Xcode. `ViewState` in `App.swift` is an alias for the old property wrapper.
