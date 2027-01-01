# Raven for Mac

A small native macOS client for [Raven](https://github.com/frappe/raven). Personal use.

## Rules

- No third-party packages. Foundation, SwiftUI, AppKit, Network, Security, UserNotifications only.
- **Apple UI components only**, unless the owner says otherwise. Use the standard SwiftUI or AppKit control with a built-in style. No custom `ButtonStyle` except `PressStyle` in `Theme.swift`, the press feedback of our own plain buttons, and no hand-drawn copy of a control that Apple ships. Draw by hand only what has no Apple equivalent, such as avatars and message layout, and use system colors, fonts and materials for it.
- The app runs in the App Sandbox: network client and user-selected files, nothing else.
- Build and test only through `scripts/`. All caches stay in `.build/`, nothing is installed on the Mac.
- `RavenKit` has no UI and no main-actor default. `RavenMac` is main-actor by default.
- Message HTML and file names are untrusted. Never use a web view or `NSAttributedString(html:)`.
- The API secret and the OAuth tokens go only to the site's own origin. They never go into logs or errors.
- Server timestamps stay raw strings. They sort correctly, and only the UI turns them into dates.

## Layout

| Path | Job |
|---|---|
| `Sources/RavenKit/RavenClient.swift` | REST calls |
| `Sources/RavenKit/RavenClient+Pages.swift` | REST calls for workspaces, threads, notifications, saved, presence |
| `Sources/RavenKit/Realtime.swift` | Socket.IO client over `URLSessionWebSocketTask` |
| `Sources/RavenKit/MessageHTML.swift` | Message HTML to plain values |
| `Sources/RavenMac/` | Login, columns, lists, composer, notifications |
| `Sources/RavenMac/Session*.swift` | State of one login. `Session+Areas`, `+Threads`, `+Lists`, `+Presence` |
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
- **Browser login.** Raven's mobile flow: OAuth code with PKCE in a normal tab of the default browser, never a web view; the callback comes back through our URL scheme, and a copy that does not wait for it hands it to the other running copy. Not `ASWebAuthenticationSession`, which opens Safari when the default browser does not support it. All copies of `Credentials` share one `OAuthLogin`, so the app refreshes once; Frappe rotates the refresh token. The socket server checks each new room with the token of the handshake, so the first room joined after a refresh opens a new connection.
- **Ad-hoc signing.** There is no certificate on this Mac. After a rebuild, macOS asks once before the app can read its Keychain item. Debug builds can take a login from the environment to avoid that.
- **`@ViewState` instead of `@State`.** In the macOS 27 SDK `@State` is a macro whose plugin ships only with Xcode. `ViewState` in `App.swift` is an alias for the old property wrapper.
- **Columns.** Only column 1 is a `NavigationSplitView` column. The list, the conversation and a thread beside it are in the detail, side by side. A thread in the Threads area takes column 3 instead (`selectedID` is nil). Column 1 folds away when a thread does not fit and comes back when it does. The spec is `docs/two-tier.md`.
- **Window.** Hidden title bar, so the cards reach the top. A background next to the top edge needs `ignoresSafeAreaEdges: []`, or it paints over the header above it.
- **No divider lines.** There is no public SwiftUI way to hide the line beside a split view column or an inspector, so there are none. `PaneHandle` is an AppKit view: SwiftUI gestures do not answer to events a test makes, and it must not drag the window where it reaches under the title bar.
- **Local socket address.** With none given, a bench on this Mac is tried on the site's port + 1000 and on the site's own port in turn, and the one that joins is kept. When both refuse or answer 404 a few times, the app says there is no live server. A typed address is the only one tried.
- **Focus.** Only a click, ⌘K and ⌥↑/⌥↓ ask for the composer. A row picked any other way keeps the list focused, so arrow keys and type select go on working.
- **Row text color.** In a focused `List`, AppKit marks the selected row as emphasized and SwiftUI then draws `.primary` white, on our pale fill. `backgroundProminence` does not stop it. Rows are drawn with `NSColor.textColor`.
- **`PagedList`.** Threads, Notifications and Saved share one pager. A reload drops the answers of earlier requests. Their search covers loaded rows only, except Threads, which the server searches.
- **Search.** `SearchLoader` pages by cursor (`cursor_creation` + `doc_id` from `id`, not `name`, for `sqlite_search`; `name` for `get_channel_files`; offset for `search_links`) and keeps at most one request running at a time so fast typing drops stale answers. Frappe 17 queues new messages in `search_index_queue` and indexes them every 5 minutes (edits index at once; deletes remove at once; files in a channel and links query MariaDB directly).
- **Deep reveal.** Opening a message not in loaded pages calls `get_messages(base_message:)`. While `ChannelWindow.hasNewer` is true, live incoming messages are not inserted into the middle, `didSee` leaves unread/mentions alone, scrolling down pages forward with `get_newer_messages`, and jumping to latest reloads the present as a fresh load, as do opening the conversation anew and any send or retry of my own. Opening a message of a kept slice drops such a load. A reconnect keeps such a slice and fetches it again from its oldest message up (`include_from_message`), so edits and deletions missed while offline reach it; it is replaced whole or not at all. Messages that arrive during the last newer page are held and added when the window reaches the present.
- **Search snippets.** `SearchSnippet.parse` highlights only paired, non-nested `<mark>...</mark>` spans when a text query was sent; all other tags (`<b>`), entities (`&lt;`), and unpaired marks stay literal text.
- **Who reacted.** `.help` on a reaction chip showed nothing in the real app (why is not known), so `ReactionCard.swift` shows an `NSPopover` of its own. The checks stop at "show this card over this chip": AppKit moves a popover onto a screen even when its window is off every screen.
- **Presence.** "Away" is reported after two minutes without the window, not at once. The server forgets an active user after 15 minutes, so "active" repeats every 10. A failed "active" report is sent again on reconnect.
- **Self-test pictures.** `cacheDisplay` cannot draw glass or vibrancy. A debug build captures its own off-screen window through the window server, only when screen capture is already allowed.
- **Self-test for state.** `SelfTest+Fixes.swift` answers REST calls from a `URLProtocol`, so races and failures can be ordered by hand.
- **File uploads.** Multipart bodies are streamed into temporary files in 64 KB blocks and sent with `URLSession.upload(for:fromFile:delegate:)` (deleted in `defer`), without `doctype` (`doctype=Raven Message` returns 403). Files over 20 MB upload in chunks with a random suffix and restart from chunk 0 on transient errors. File names are sanitized (no CR/LF, escaped quotes) and clamped to 140 Unicode code points (Frappe's `VARCHAR(140)` limit counts code points, not grapheme clusters).
- **Attachment sends and idempotency.** Multi-file sends with optional text use `send_message_with_attachments` and a stable `client_id` (= `message_batch_id`), so retries return the existing messages instead of duplicating them and live echoes match by batch id. Text-only sends keep using `send_message`.
- **Paste and drop priority.** Paste checks file URLs first (Finder puts text and icon TIFF alongside URLs), then text/HTML/RTF (browser copies include snapshot images alongside text; HTML without plain text is stripped through `MessageHTML`), then images (saved as `Screenshot <date> at <time>.png`). `FileDropZone` keeps one view tree when membership flips so the transcript never remounts.
- **Mentions while typing.** `ChatTextView` stays a plain `NSTextView`; mention UTF-16 ranges live in `Session.Draft.mentions` and move via pure `Mention.adjusting`, paired with `undoManager` closures so undo/redo stay aligned. Temporary text attributes carry foreground/medium font, and `InputTextView.drawBackground` draws tight rounded pills without overhanging wrapped spaces. `MentionPopupPresenter` uses a borderless non-key child `NSPanel` that never steals keyboard focus (and skips ordering in off-screen checks, matching `ReactionCardPresenter`). `MentionIndex` pre-folds users/channels once per list change so filtering 1,000 people stays well under 5 ms. `MessageHTML.compose` emits Raven's exact `userMention`/`channelMention` spans while leaving code fences and inline code plain.
- **Sent files on disk.** `AttachmentStore` is the one way: `RavenClient.download` (origin and token rules of `data(at:)`, to disk and not memory), one task per file, kept in the app's caches under a hash of site, message and path, pruned after 7 days or above 1 GB, removed at log out. Names are cleaned by `AttachmentRules.safeName`. The sandbox quarantines what it writes (checked with a signed sandboxed probe), and no new entitlement is needed for Quick Look, thumbnails, file promises or sharing.
- **Which files may do what** (`AttachmentRules`, by `UTType` and a list of extensions). What can run, install or point elsewhere is Save As… only, because the Quick Look panel has its own "Open with" button. Tried with a local server: Quick Look loads nothing for HTML, SVG, web archives or linked images in a DOCX, but it does load a `.webloc`'s address.
- **Quick Look and drag are AppKit.** `QuickLook` puts itself in the window's responder chain, where `QLPreviewPanel` looks. `AttachmentSource` lies over a card or picture for click, drag (`NSFilePromiseProvider`) and menu. Every step that puts something on screen goes through `AttachmentScreen`, which checks replace.
- **Link previews.** Metadata comes only from Raven (`get_messages` side-car, batched `raven.api.preview_links.get_previews` up to 50 URLs, and `link_previews_updated` which omits `status` and carries normalized URLs, so the app re-asks `get_previews` for raw links in that channel without a fetched preview, including those currently in flight). `Message.links` decodes key-present null/empty as `""` and absent as `nil`, so HTML fallback runs only for endpoints that omit `links`. Foreign preview images use `PreviewImageFetcher`: HTTPS only, no cookies/token/referrer, no redirects to non-HTTPS or local/private hosts, 5 MB streaming limit appended in place, 10 s timeout, decoded small via ImageIO; same-origin `/private/files/` images go through `SiteHTTP`. All sites share one card look (`bannerTop` for large/narrow images, `thumb` on the right otherwise), and the thread head hides the image. Card image boxes are sized deterministically via `LinkPreviewCardLayout` (`Rectangle.overlay.clipped`) with aspect ratios clamped to `[0.5, 4.0]`, and `TranscriptController` recreates its `sizer` `NSHostingController` when previews change so heights stay exact in the same turn. Rapid `Remove Preview` / `Show Preview` toggles serialize per message instead of dropping the second click.
- **Polls.** `RavenClient+Polls.swift`, `Session+Polls.swift`, `PollCard.swift` and `CreatePollView.swift`. Polls load lazily through a queue capped at 3 concurrent fetches, cache by message ID (shared between transcript and thread head), clear on logout, and refresh on `poll_update` and reconnect. Votes, retractions and closes apply optimistically with revision checks, ignore mid-flight `poll_update`s, and roll back with the server's reason plus a truth refetch on failure. Single- and multi-choice voting use native `.radioGroup` and `.checkbox` controls; option rows share vertical metrics across loading and results (`loading=189`, `voted=189`), and `RowCell` accepts first mouse click so voting works when the window is behind. Anonymous polls drop any voter IDs on decode and in `Poll.voters(for:)`. `RavenPoll` only checks `end_date` on save, so expired polls close on the server's refusal; voting in a thread requires joining the thread first. The Create Poll form belongs to the conversation it was opened in (`Session.pollFormChannelID`) and closes when that one leaves the screen. Only poll rows force the first click; other rows keep AppKit's own answer, which a reaction chip needs.
