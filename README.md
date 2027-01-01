# Raven for Mac (experimental)

> [!WARNING]
> This is an experiment. It can be unstable, and it can break or change at any time.
>
> This is **not** the official Mac client of Raven. The Raven team and Frappe do not make, endorse or support it. For the official app, go to [frappe/raven](https://github.com/frappe/raven). Do not report problems with this app there.

A small native macOS client for a Raven site. It uses SwiftUI and AppKit, has no third-party packages, and runs in the App Sandbox.

## What works

- Channels and direct messages
- Threads that already exist, in a side panel
- Sending messages and replies
- Adding and removing reactions
- Unread messages and mentions
- Notifications for direct messages and mentions
- Quick switcher (⌘K)
- Viewing images, and saving images and files

## What does not work

- Uploading files
- Editing or deleting messages
- Typing indicators
- Message search
- Suggestions when you type an @mention
- Starting a new thread, channel or direct message
- Joining a channel (the app sends you to the browser)
- Polls and voice messages (you can open them in the browser)

## Requirements

- macOS 26 or later
- Swift 6.4.2 was used to build it. The package needs Swift tools 6.2 or later.
- The Command Line Tools are enough. You do not need Xcode.

It was tested only against a local Raven 3.3 server.

## Build and run

```sh
scripts/build-app.sh
open build/Raven.app
```

Run the tests:

```sh
scripts/swift.sh test
```

The app is signed ad hoc. After a rebuild, macOS can ask you again to allow access to the Keychain.

To log in, type the address of your Frappe site and press Continue. You log in on the site's own page, in your browser. A site with an older Raven asks for an API key and API secret instead, and you can choose that yourself. The site must use https, except on localhost.

## More

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the design.

The Raven name and logo belong to their owners.
