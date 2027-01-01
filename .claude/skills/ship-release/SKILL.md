---
name: ship-release
description: Moves the work on two-tier to main and into the owner's normal Raven app, and publishes a DMG release when asked. Use only when the owner says "ship it" or asks for a release.
---

# Ship

"Ship it" covers what the owner has seen in Raven Dev, not later work. If `two-tier` has newer commits than the last build
they tried, say which, and ask.

## To the owner's Mac
1. `two-tier` is pushed and passed `scripts/check-commit.sh`.
2. Merge it into `main` without force, and push.
3. The owner may have Raven open. Do not quit it: ask them to.
4. `scripts/build-app.sh` replaces `build/Raven.app` only if `scripts/check-release.sh` passes it.
5. Do not open it. Say it is ready, and what nobody has tested by hand.

## To other people, only when asked for a release
1. Raise `CFBundleShortVersionString` and `CFBundleVersion` in `scripts/Info.plist`.
2. Build from `main`: `scripts/build-app.sh dmg`.
3. `gh release create v<version> build/Raven-<version>.dmg --target main --notes-file <notes>`. The tag is `v` and a version
   in three parts, or the app's update check does not understand it.
