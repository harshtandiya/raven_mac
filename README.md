# Raven for Mac (experimental)

![Send a Raven: a raven on a branch with a letter in its beak](docs/images/hero.jpg)

> [!WARNING]
> This is an experiment. It can be unstable, and it can break or change at any time.
>
> This is **not** the official Mac client of Raven. The Raven team and Frappe do not make, endorse or support it. For the official app, go to [frappe/raven](https://github.com/frappe/raven). Do not report problems with this app there.

A small native macOS client for a Raven site. It uses SwiftUI and AppKit, has no third-party packages, and runs in the App Sandbox.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/channel-dark.png">
  <img alt="A channel with messages, a file and reactions, and a thread open beside it" src="docs/images/channel-light.png">
</picture>

| Polls and link previews | Search |
|---|---|
| <picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/poll-dark.png"><img alt="A poll with votes and a link preview in a channel" src="docs/images/poll-light.png"></picture> | <picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/search-dark.png"><img alt="Search results beside the conversation" src="docs/images/search-light.png"></picture> |

The people and messages in the pictures are made up.

## Requirements

- A Mac with Apple silicon (M1 or later). It does not run on Intel Macs.
- macOS 26 or later.
- An account on a Frappe site with Raven. The app was tested only with Raven 3.3 on a local server.
- The site must use https, except on localhost.

## Install

1. Download `Raven-<version>.dmg` from the [latest release](https://github.com/harshtandiya/raven_mac/releases/latest).
2. Open it, and drag **Raven** into **Applications**.

   <img alt="The window of the DMG: drag Raven to Applications" src="docs/images/install.png" width="480">

3. Open Raven from Applications. macOS says that it cannot check the app, because it is not signed with an Apple Developer account. Close that message. Do not move the app to the Trash.
4. Open **System Settings**, **Privacy & Security**, and scroll down to **Security**. Next to the message about Raven, click **Open Anyway**, and confirm with your password.

You do steps 3 and 4 once for each version. A Mac that your company manages can forbid them.

If you do not trust a download, [build the app yourself](#build-it-yourself).

### Log in

1. Type the address of your Frappe site and press **Continue**.
2. Log in on the site's own page, in your browser, and allow the access. The browser sends you back to Raven.

A site with an older Raven asks for an API key and an API secret instead. You can also choose that yourself.

Raven keeps your login in the macOS Keychain.

### Update

Raven asks GitHub once a day if there is a newer version, and tells you. It does not install it. You can switch this off in **Settings**, **General**, or ask at any time with **Raven**, **Check for Updates…**.

1. Download the new DMG and quit Raven.
2. Drag the new **Raven** into **Applications**, and choose **Replace**.
3. Do steps 3 and 4 of the installation again.
4. macOS can ask for your Mac's password, so that the new version can read your login. Click **Always Allow**. It can also ask for the microphone again when you record.

You stay logged in.

### Remove

Log out in Raven first. This removes your login from the Keychain. Then quit Raven and move it to the Trash.

## What works

- Workspaces, channels, direct messages and threads: making channels and workspaces, and joining and leaving them
- Channel Details: members, name, type, files, links and threads, and archiving or deleting the channel
- Muting a channel or direct message
- Sending, editing and deleting messages, with suggestions for @mentions
- Formatting while you type: bold, italic, lists, quotes, links and code
- Forwarding, pinning and saving messages, marking them as unread, copying a link, and who read them
- Files and images: upload, paste, drag and drop, Quick Look, share and save
- Voice messages: record, listen before you send, and play. macOS asks for the microphone when you first record
- Reactions, with the emoji picker of macOS, and who reacted
- Polls: making one, voting and closing
- Link previews
- Picking and sending GIFs from KLIPY, when the site has them on. Your searches go from your Mac to KLIPY directly, as they do from Raven's website
- Search in messages, files and links (from the field at the top, and ⇧⌘F in one conversation)
- Unread messages, mentions, presence and your status
- Reminders on messages, and messages sent later or without a notification
- Who is typing
- Shared contacts, and shared locations on Apple's map. When a location is shown, Apple gets its coordinates
- Notifications for direct messages, mentions and replies in your threads. You choose which, and if they make a sound
- Light or dark appearance, and opening Raven at login
- Go to a channel or person, or to a message, from the same field (⌘K or ⌘F)
- The commands of the window in the menu bar too, with ⌘N for a new message and ⌃Tab and ⌃⇧Tab for the next and previous conversation

## What does not work

- Installing updates by itself
- Playing voice messages in WebM format: they open in the browser
- Editing messages with tables, headings or nested lists: do that on the web
- Editing the text of a scheduled message that has files, a GIF or formatting

## Build it yourself

You need the Command Line Tools with Swift 6.2 or later (`xcode-select --install`). Swift 6.4.2 was used. You do not need Xcode.

```sh
git clone https://github.com/harshtandiya/raven_mac.git
cd raven_mac
scripts/build-app.sh
open build/Raven.app
```

| Command | Result |
|---|---|
| `scripts/build-app.sh` | `build/Raven.app` |
| `scripts/build-app.sh dmg` | `build/Raven-<version>.dmg` |
| `scripts/check.sh` | Runs the tests |

The app is signed ad hoc. After each rebuild, macOS can ask you again to allow access to the Keychain.

## More

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the design.

## License

[MIT](LICENSE) for the code in this repository. It does not cover the Raven name and logo, which belong to their owners.
