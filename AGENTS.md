# Working on Raven for Mac

A native macOS client for a Raven site. Agents do the work, the owner looks at the results.

## Where things are

| Path | What |
|---|---|
| `Sources/RavenKit/` | REST, realtime, message HTML. No UI, no main-actor default |
| `Sources/RavenMac/` | The app: columns, lists, composer, login. Main-actor by default |
| `Sources/RavenMac/Session*.swift` | State of one login |
| `Sources/RavenMac/Transcript/` | The message list and its rows |
| `Sources/RavenMac/Theme.swift` | Colors, sizes, motion |
| `Sources/RavenMac/Debug/` | Everything made for development: checks, scenes, sample data |
| `Tests/RavenKitTests/` | Unit tests, and live tests against the local server |
| `scripts/` | Every command you need |
| `docs/ARCHITECTURE.md` | Design, rules and decisions |
| `docs/two-tier.md` | Layout and the contract between the UI and `RavenKit` |

## The loop

1. Change the code.
2. `scripts/ui.sh <scene>...` draws the scenes off screen, light and dark, into `.local/ui/`.
   `--list` names the scenes. `--before` first, and later runs show before and after, and what did not change.
   `--theme file.json` tries colors, `cardRadius` and `gap` without a build. `--size WxH` for another window.
3. Look at the pictures. Every one you touched.
4. `scripts/check.sh` (`--live` adds the local test server). One line per suite, logs in `.local/logs/`.

A new state worth looking at gets a scene in `Debug/Scenes.swift`. New logic gets a check.
Motion cannot be judged from a picture: say what only a person can judge.

## Hard rules

- **Apple UI only.** Standard SwiftUI and AppKit controls with built-in styles. Draw by hand only what Apple
  has no control for. `PressStyle` in `Theme.swift` is the press feedback of our own plain buttons.
- **No packages.** Foundation, SwiftUI, AppKit, Network, Security, UserNotifications.
- **Sandbox on**, with the entitlements in `scripts/Raven.entitlements` and no others.
- **Development code only in `Debug/`**, each file wholly inside `#if DEBUG`. A hook in another file is one
  line inside `#if DEBUG`, and its name ends in `ForChecks`. Nothing marked `TEMP:` may stay.
- **Never start the debug binary without a test variable**, and never put a window on the owner's screen,
  take focus or use the mouse. The scripts set the variables. Every run has a time limit.
- **Test only against `.local/server.sh`** (`raven-mac.localhost:8018`). Never another site. Never print keys.
  Delete what your tests create.
- `@ViewState`, not `@State`: the macro plugin ships only with Xcode. Build through `scripts/`.
- Message HTML and file names are untrusted. The API secret goes only to the site's own origin.

## The app and the release gate

| Command | Result |
|---|---|
| `scripts/build-app.sh` | `build/Raven.app`, replaced only if `scripts/check-release.sh` passes it |
| `scripts/build-app.sh debug` | `build-dev/Raven Dev.app`: own bundle id, login and preferences, badged icon |
| `scripts/build-app.sh --check` | Builds and gates the release, keeps nothing |

The owner may have `build/Raven.app` open. Do not rebuild it unless asked, and try changes to
`build-app.sh` in a copy of the repo. The owner opens the apps, not you.

## Git

- Commit and push only when asked.
- Commit only a snapshot that was exported, built and tested on its own: a clean copy of exactly what the
  commit holds, not the working tree that others are still changing.
- Never commit `.local/`, `.build/`, `build/` or `build-dev/`.
