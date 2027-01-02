---
name: build-feature
description: How the lead takes a Raven for Mac feature from request to Raven Dev - finding the risk, briefing builder agents in lanes, reviewing, merging and checking without wasted runs. Use when the owner asks for a feature, a redesign or a larger fix, or when work is handed to subagents.
---

# Build a feature

In the last job we measured, 55 % of the time went to running checks and 31 % to thinking and writing. Save runs first.

## Before code
1. Read how Raven on the web does it, and what its server allows. The server code is the truth.
2. Name the one thing most likely to fail on the owner's Mac and try it for real, in minutes.
   Example: the default browser's `Info.plist` shows that `ASWebAuthenticationSession` opens Safari instead.
3. Something new to look at: show two or three mockups, the owner picks. Small fixes need none.
4. Cut it into pieces the owner can try.

## The brief
Two builders at most, one job each, one lane each: `scripts/lane.sh <name>`. If two share a type, fix its interface in both
briefs and let one of them use a stand-in. Every brief has:

- **Goal**, as what the owner will see, with the states: empty, loading, error, offline, long text.
- **Where**: the files, the existing code to reuse, and the files that belong to the other builder.
- **Must not change**, and the hard rules from `AGENTS.md` that matter here: the owner's account, no window on the screen.
- **Checks** to add and the groups to run with `--only`. Its own groups only, several edits before each run.
- **Design first when it is risky**: half a page to the lead on state, races and failures, before the code.
- **Way out**: after 10 minutes stuck, take the simpler way and say so.
- **Report**: commit, results with numbers, paths of pictures, decisions, what is not verified.

Give facts, not guesses: paste the real server field, the real API from the SDK's `.swiftinterface`. Agents invent AppKit calls.

## While they build
Look every two minutes: last edit, what runs, failures. Step in when nothing has changed for two looks. Work on something else.

## Review and merge
1. Read the whole diff. Look for: state after an `await`, monitors and observers that are never removed, work for a hidden
   window, secrets in logs or sent to another host, code that could be deleted.
2. Look at every picture, light and dark. Go through `mac-feel` for what the change touches.
3. Merge one lane: `git merge --squash <lane>`, then `scripts/check-commit.sh` once.
4. Commit, push to `two-tier`, and build Raven Dev if it is not running.

## When a check fails
1. Run it again, alone. Passes alone and fails in the full run: an earlier group left something behind. Run the two together
   with `--only a,b`. Seen so far: a mouse release that was posted and never taken.
2. Compare with the last commit in an untouched lane before blaming the change.
3. Is the screen locked or asleep? Then no window is drawn as active.
4. A mistake that comes back twice becomes a check, not another sentence in a document.
