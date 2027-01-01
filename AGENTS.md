# Working on Raven for Mac

A native macOS client for a Raven site. Agents do the work, the owner looks at the results.

## Where things are

| Path | What |
|---|---|
| `Sources/RavenKit/` | REST, realtime, message HTML. No UI, no main-actor default |
| `Sources/RavenMac/` | The app: columns, lists, composer, login. Main-actor by default |
| `Sources/RavenMac/Session*.swift` | State of one login. A new feature adds its own files and one line in `Session.swift` |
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
4. `scripts/check.sh --only <group>` runs the checks of what you changed. Logs in `.local/logs/`.

The full `scripts/check.sh --live` runs once, when the work is done. Not after each change.

The README's pictures are the scenes `readme-channel`, `readme-poll` and `readme-search`. When the look changes, draw them
again and copy them to `docs/images/`.

A new state worth looking at gets a scene in `Debug/Scenes.swift`. New logic gets a check.
Motion cannot be judged from a picture: say what only a person can judge.

## Skills

In `.claude/skills/`. Any agent can read them as plain files.

| Skill | When |
|---|---|
| `build-feature` | A feature, a redesign, or work for subagents: risk first, the brief, review, merge |
| `mac-feel` | Anything the owner sees or presses: Apple's rules as a checklist |
| `ship-release` | Only when the owner says "ship it" |

If the tools for a job are slow, fix the tools first.

**A builder** works only in its own lane, runs only its own groups, never the full check, commits there and never pushes.
**The lead** reviews the code and every picture, merges one lane at a time, and runs `scripts/check-commit.sh` once.

## Flaky checks

Run the check again, alone: `scripts/check.sh --only <group> --repeat 2`. Two runs are enough.
Only if they differ, run a third. A check that differs has a cause: find it. Do not rerun until it passes.
A check waits for a state, never for a time, and does not depend on which group ran before it. It leaves nothing behind: no
window, timer, monitor or posted event.

## Hard rules

- **Apple UI only.** Standard SwiftUI and AppKit controls with built-in styles. Draw by hand only what Apple
  has no control for. `PressStyle` in `Theme.swift` is the press feedback of our own plain buttons.
- **No packages.** Only what ships with macOS, such as SwiftUI, AppKit, Network, CryptoKit and Security.
- **Sandbox on**, with the entitlements in `scripts/Raven.entitlements` and no others.
- **Development code only in `Debug/`**, each file wholly inside `#if DEBUG`. A hook in another file is one
  line inside `#if DEBUG`, and its name ends in `ForChecks`. Nothing marked `TEMP:` may stay.
- **Never start the debug binary without a test variable**, and never put a window on the owner's screen,
  take focus or use the mouse. The scripts set the variables. Every run has a time limit.
  The one exception is `scripts/fullscreen.sh`, and only after the owner said yes: nothing else shows real full screen.
- **The owner's real account is logged in** to Raven and Raven Dev. Never click, type or send there, never read the
  Keychain. Do not open either app: that can mark messages as read. Say that a build is ready, the owner opens it.
- **Test only against `.local/server.sh`** (`raven-mac.localhost:8018`). Never another site. Never print keys.
  Delete what your tests create.
- `@ViewState`, not `@State`: the macro plugin ships only with Xcode. Build through `scripts/`.
- Not sure that an Apple API exists? Look in the SDK's `.swiftinterface` or headers. Do not write it from memory.
- Message HTML and file names are untrusted. The API secret goes only to the site's own origin.

## The app and the release gate

| Command | Result |
|---|---|
| `scripts/build-app.sh` | `build/Raven.app`, replaced only if `scripts/check-release.sh` passes it |
| `scripts/build-app.sh debug` | `build-dev/Raven Dev.app`: own bundle id, login and preferences, badged icon |
| `scripts/build-app.sh dmg` | `build/Raven-<version>.dmg`, through the same gate. Leaves `build/Raven.app` alone |
| `scripts/build-app.sh --check` | Builds and gates the release, keeps nothing |

The owner may have `build/Raven.app` open. Do not rebuild it unless asked, and try changes to
`build-app.sh` in a copy of the repo.

1. A finished feature goes to the branch `two-tier` and into Raven Dev. The owner tries it there.
2. Say what only a person can judge: real clicks, motion, sound, the browser, other sites.
3. `main` and `build/Raven.app` change only when the owner says "ship it". That covers what they have seen, not later work.

## Git

- The lead commits finished work and pushes it to `two-tier` as it goes. Builders commit only in their own lane. Never force a push.
- Commit in between, in small steps. Push only what `scripts/check-commit.sh` passed: it builds and tests a clean copy of what is
  committed and staged,
  and looks for keys and passwords in it. When only `.md` files changed it looks for those and skips the app's checks.
- Never commit `.local/`, `.build/`, `build/` or `build-dev/`.
