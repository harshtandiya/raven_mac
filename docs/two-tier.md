# Two-tier redesign: spec and contract

The owner approved the mockup in `.local/mockups/two-tier.html` on 2026-12-31. Goal: Raven's look and full threads, with Apple's own controls. Values measured in the web app are in `.local/webui/shell.md`, `messages.md` and `pages.md`. `docs/ARCHITECTURE.md` still binds.

## Layout

`NavigationSplitView` with column 1 as its sidebar. Columns 2 and 3 and the thread stand side by side in its detail, with a drag handle (`PaneHandle`) in each gap. Not split view columns and no `.inspector`: SwiftUI draws a line beside those and has no switch for it.

| Column | Width (min / ideal / max) | Content |
|---|---|---|
| 1. Areas | 84, fixed | A rail: DMs, Threads, Notifications, Later, a line, then one row per workspace. Each row is an icon with a small label under it, all of one height. The labels are 10 pt regular, a little tight, with 3 pt of air inside the selection. At the bottom: "+" for a new workspace, for who may make one, which fills quietly under the pointer, and my avatar with my presence, square like the workspaces and with their hairline edge. It is a menu button: my name (opens Profile), Status, the year recap while the site offers it (Dec 20 to Jan 6), Settings, Appearance (Automatic, Light or Dark, as in Settings), notifications on or off, and Log Out, which asks first. A plain system sidebar: the system draws its material and selection |
| 2. List | 220 / 252 / 340 | Title, a field that filters the list ("Filter channels", "Filter people" and so on; Search has its own search field), then the list of the selected area |
| 3. Conversation | rest | Rounded card with header, transcript, composer |
| Thread | 280 / 318 / 480 | Rounded card with the thread |

- Above the columns is a toolbar strip of 40 pt that is always there, with the window buttons and a text field that searches and goes to conversations (see Search field). In full screen it stays, and the app moves down only by what the strip comes down by with the menu bar: nothing on a display with a notch, 30 pt on others.
- A dragged width of column 2 or the thread is kept for the next launch. The conversation keeps 320 pt where the window allows: the list gives way first, then the thread.
- Columns 1 and 2 are Apple `List`s. Keep arrow keys, type select and VoiceOver.
- A row picked by keyboard or VoiceOver leaves the focus in its list. A click, a pick from the search field, ⌃Tab and ⌃⇧Tab put it in the composer. A click in column 1 never leaves the focus there: where the composer does not take it, column 2's list does. Tab and arrow keys keep it in column 1, with the system's blue selection. Typing goes to the composer only when no list or control has the focus.
- Column 1 never folds away: no sidebar button, no menu item, and a drag on its divider does nothing. The smallest window is 922 pt, so that the list, the conversation and a thread have their minimum width beside it (`MainView.minimumWidth`).
- Area shortcuts: ⌘1 DMs, ⌘2 Threads, ⌘3 Notifications, ⌘4 Later, ⌘5 to ⌘9 workspaces. ⌘K and ⌘F go to the search field.
- Menu bar (`Menus.swift`): what a button of the rail, a column header or the composer does is also a command. The menus always hold the same items, and what does not apply is dimmed. File: New Message (⌘N, the picker on the + of Direct Messages), New Channel, New Workspace, Join Workspace, Leave Workspace (also in the menu of its row in the rail; asks first, and the server refuses its last admin), Attach Files, Insert GIF. View: Show Only Unread Threads, Show Only Unread Notifications. Format: see Formatting below. Conversation: Send or Save, Send Without Notification (⇧⌘Return), Send Later, Edit Last Message, Mention, Create Poll, what the two headers' menus offer, Join, Mark All Notifications as Read. Go: ⌃⇧Tab and ⌃Tab for the previous and next conversation, as in Messages, so ⌥↑ and ⌥↓ move by paragraph in the composer. ⌥⇧⌘↑ and ⌥⇧⌘↓ for the previous and next unread one of the list, round its end: DMs, a workspace's channels or the threads, muted ones only with a mention. Help: Raven's documentation. The composer's commands act on the composer used last.
- No message command except Edit Last Message: a message is never selected, so Reply and the others stay in the row's menu and hover toolbar.
- Column 1 counts are red badges on the icon. DMs: unread messages. Threads: number of unread threads. Notifications: unread ones. Workspace: unread mentions in its channels.
- Column 2 shows a red count only for DMs and mentions. An unread channel has a semibold name.
- Every area label fits in full. A long workspace name is cut off, and the tooltip of each row has the full name. Counts above 99 show "99+". The selected area has the filled symbol.
- The workspaces are there with one workspace too, without a header: a line sets them apart, which the arrow keys and VoiceOver skip. Each row has the logo (or first letter) and the name. Column 2 shows the same tile beside the name.
- "More" is the last row when there are public workspaces to join (not by invite only, as in the web app). It opens a popover with Join. A workspace that is not joined is never listed as joined.
- Labels are "DMs" in column 1 and "Direct Messages" as the column 2 title.

## Areas

- **Workspace:** the group Unread comes first: joined channels with unread messages or mentions, a muted one only with a mention. Mentions first, then by name. A channel in it is not in its other group. The open one stays, in its place, until another conversation or area is selected. ⌃⇧Tab and ⌃Tab visit each channel once: what they passed keeps its place for the next step. The group is hidden when empty. Then sections Favourites (channels pinned in Raven), Channels, Not Joined (folded). Icons: `number`, `lock.fill`, `globe` (open channels). "Add to Favourites" / "Remove from Favourites" in the channel's context menu and header menu. The row moves at once, and moves back if the server says no. A private channel that I leave is removed.
- **New channel:** "+" beside the workspace name opens a popover: name, Public / Private / Open, optional description. The name is lower case with hyphens for spaces, and is shown when that differs from what was typed. It may hold letters, combining marks, digits, "-" and "_" of any script, at most 50, because it becomes part of the id and the web address; the server does not check that. Success selects the channel with the composer focused; a refusal keeps the form and shows the server's message, except a 403, which says that only admins can create channels here. The button is always there: `workspaces.get_list` does not say whether only admins may create, so the server's refusal is the answer.
- **New workspace:** "+" above my avatar opens a popover: name, Public / Private, optional description. It is there only when the server says that I may create one (Raven Admin or System Manager). Success shows the workspace; a refusal keeps the form and says why.
- **DMs:** 34 pt avatar with presence dot, name, time, one line of preview ("You: " for mine), red count. Newest first. "+" starts a DM with any enabled user.
- **Threads:** segmented Participating / Other (neutral, as wide as the filter field), "Filter threads" (the server matches the first message only), "Unread only" in a menu. Row: channel and time, unread dot, two lines of the first message, faces and reply count. Loads more at the end. Selecting a row shows the thread in column 3.
- **Notifications:** mentions and reactions, newest first, unread marked. Row: sender and time; what and where ("mentioned you in #general"); preview. Unread dot under the time. "Mark All as Read". Selecting a row opens the conversation at that message. All, Mentions or Reactions under the filter field, and "Unread only" in the header menu. The badge counts all, whatever is shown.
- **Later:** three parts, Saved, Reminders and Scheduled (see Later). The badge in the rail counts reminders that are due and unread.
- **Search:** an area of column 2, reached by See All in the search field, by `⇧⌘F` and by the conversation header button (the last two limit it to the active conversation or thread). `SearchLoader` debounces typing, keeps at most one request running, pages by cursor, shows `From`/`In`/`Kind` filters in a menu with wrapping removable tokens, and marks only `<mark>` spans on text queries. Opening a result reveals far-back messages via `base_message` with bidirectional paging (`loadOlder`/`loadNewer`) while keeping the Search list open. `Esc` clears the query first, then returns to the previous area.
- **Drafts:** what is typed and not sent survives quitting: text, mentions, the reply and a GIF, by account, on this Mac. Staged files are not kept. Written after a pause, and when the app loses the front or quits. Logging out removes them.
- **Clear after** (Settings, Profile, under Status): Don’t clear, 30 minutes, 1 hour, 4 hours, Today, This week (Sunday night). "Until …" shows under it. An expired status shows as empty. An end set elsewhere shows as "At a set time", and a new status typed here does not take it over.
- **Search field:** a real field (`NSSearchField`, 400 pt) in the strip, with suggestions in a non-key child panel under it. A click, `⌘K` or `⌘F` gives it the keyboard in place. Empty: up to 5 recent conversations (opened in this run, then by latest message, not the ones on screen) and up to 5 recent searches. With text: "Go To" (`ChatLogic.rank`, best match highlighted), then up to 5 messages (debounced, from its own `SearchLoader`), then "See All Results for “…”". Arrows move, Return opens the highlighted row or shows all results, `⌘Return` always shows all, Esc empties it and goes back to the composer. A message opens where it is and leaves column 2 alone. Losing the keyboard closes the list. Recent searches are kept on this Mac by account, only when a message was opened from the field or See All was used, and logging out removes them.
- Dates in lists: the time today, "Yesterday", the weekday up to 6 days back, then day and month, with the year for another year.
- Private channels show a lock in place of "#".
- A list loads more at its end only while its filter field is empty, when the filter is local.
- Every list has a loading, an empty and a failed state (`ContentUnavailableView` with "Try Again").

## Threads

- Under a message with a thread: curved line from the avatar, up to 4 faces, "1 reply" / "3 replies". Updates live.
- A double click on a sent message in a channel or DM I am a member of opens its thread beside it, composer focused: anywhere on the row, its words too, except on what has a click of its own (reaction, quote, thread line, file, picture, link card, link, code button, poll).
- "Reply in Thread" in the hover toolbar, its More menu, the right-click menu and VoiceOver's actions does the same for a message that has no thread.
- A message with no thread opens an unmade one: the message on top and no replies, and the server hears nothing. The first send (text, files or a poll) makes the thread. Closed without a send, nothing is left on the server, and a typed draft is kept.
- Thread panel and page: header "Thread" ("in #channel" on the page), menu with Leave Thread and Open in Browser, close button on the panel. The first message stays on top, clipped to a few lines, click to expand. "3 replies", then the replies.
- Not a member: a bar with "Join" in place of the composer. The same bar joins a public channel.

## Reactions

The hover toolbar has the four quick reactions, then "Add Reaction", which opens the system's emoji picker at the button. The pick goes to the message whose button was clicked; picking one I already have takes it away. Text that is no emoji does nothing. Closed without a pick, the next key or shortcut goes where the focus was before.

## Message menu

The right-click menu, More in the hover toolbar and VoiceOver's actions offer the same commands (`TranscriptModel.commands(for:)`). Order: reply, poll, copy, mark (Save, Remind Me), browser, own.

- **Copy Message Link:** `<site>/raven/message/<id>`, one address for channels and threads. Not in a DM or its threads. "Copy Link" stays the link inside the text.
- **Save / Unsave:** at once, on the row and in the Saved list, and back if the site refuses. A save on the web shows here.
- **Mark as Unread:** the message and all after it. In channels and DMs, not threads, and not for my own. The count and the "New" divider show at once and stay until I leave the channel and come back, choose Mark as Read, or send there.
- **Read By…:** a popover over the row with faces and names, the latest reader first. Not for an anonymous poll, in a DM with myself, or when I hide my own read receipts.
- **Forward…:** a sheet on the window with a quoted line of the message, a search field and checkboxes: my channels and open ones, DMs, and people without one. Not for polls (a copy would have no poll, as on the web). The server is not atomic: after a refusal the sheet stays and says why, and nothing sends again by itself.
- **Pin / Unpin:** members, in channels and DMs, not in threads. At once, and back if the site refuses. The channel's `pinnedMessageIDs` has the order. A pin button with the count in the header, there only with pins, opens the list, latest pin first; "Pinned Messages…" in the header's menu and the Conversation menu opens the same.

## Channel Details

A sheet on the window for a channel (not a DM or a thread): "Channel Details…" in the header's menu, the row's right-click menu and the Conversation menu, or a click on the faces in the header. A switch: About, Members, Files, Links, Threads. Done or Esc closes. A tab loads when it is first shown.

- **About:** name, description, type, creator, Leave, Archive, Delete. Who may not manage sees text and no dead controls. Name and description save on Return and on focus loss, at once, and go back if the site refuses. A change of type, Leave, Archive and Delete ask first.
- **Members:** filter, presence, "You", "Admin". A click starts a DM. Make Admin and Remove as Admin for who may manage, Remove from Channel… for a channel admin, never for myself, and no removing or adding in an open channel. "Add People…" for any member.
- **Files, Links, Threads:** newest first, page by page. Files have the sent file's click, drag and menu; files and links have "Show in Conversation". A thread opens beside its channel.
- The sheet follows the channel list: a new name or type shows, and an archived or deleted channel closes it.

## Later

- **Times:** the server keeps naive times in the site's time zone. A preset is worked out in this Mac's zone and calendar, rounded up to the server's 5 minute grid, then written in the site's zone (`ServerTime.wire`).
- **Remind Me** (a message's menu): In 20 Minutes, In 1 Hour, In 3 Hours, Tomorrow, Next Week (as many as apply), or a date, time and note. Reminders lists the due ones, the coming ones, and Completed (folded). A row's menu: Snooze, Edit, Delete. Opening the message completes a due one. A reminder that fires while the app runs shows a notification, if notifications are on; those already due at launch do not.
- **Send Later** (the chevron beside Send, and the Conversation menu): the web's slots for today, tomorrow and the next working day, or a date and time with "Send without notification". Not while editing, not before uploads end, not in a thread that is not made yet. The draft stays until the server has taken it.
- **The scheduled ones:** a line over the composer says how many wait and when, with Show. Rows offer Send Now, Change Time, Edit Text and Delete (asks). A failed one shows the server's reason; a new time puts it back. Edit Text is offered only when the composer is empty and text alone holds the message: it goes back as a draft and the scheduled one is deleted.
- **Send Without Notification** (⇧⌘Return, as on the web): kept on the waiting message, so a retry is silent too.

## Look

- Surfaces come from `Theme`. Text uses system styles (`.primary`, `.secondary`, `.tertiary`) and the system font.
- Cards: radius 14, 5 pt gap, hairline outline and a faint shadow, on the canvas color.
- The selected row in column 2 is a card-colored pill with an outline and no shadow: the list would cut it off. Column 1's is the system's. Rows of column 2 fill quietly under the pointer. Row text uses `NSColor.textColor`, not `.primary`: a focused list turns `.primary` white on a selected row.
- Avatars are circles: one initial, pastel fill, ink from the same hue. Presence dot bottom right with a ring in the color behind it.
- Color appears only in mentions, my reactions, unread marks, presence, avatars and file icons.
- Composer: 6 pt inside its card, rounded outline of radius 8 (14 less 6, so both corners share a center), its text and first icon in line with the header, text area on top, tools ("Aa" for the format bar, `@` mention button and emoji through the system palette) and a dark "Send" button below. No dead buttons.
- Formatting: the markers of `Formatting` are typed or set by the Format menu, and the text is styled as it is typed, markers dim. Format menu: Bold ⌘B, Italic ⌘I, Underline ⌘U, Strikethrough ⇧⌘X, Highlight ⇧⌘H, Spoiler, Code ⌘E, Bulleted List ⇧⌘8, Numbered List ⇧⌘7, Quote ⇧⌘B, Link… ⇧⌘U, Show or Hide Formatting Bar. A command toggles. The bar ("Aa", kept as the other local settings, hidden at first) shows the same buttons above the text, pressed for what the caret is in, in two rows where the pane is narrow. ⇧Return in a list or quote begins the next item, and ends the list on an empty one. An address pasted on selected words makes them a link. A narrow pane shows Send as its arrow.
- Mentions while typing: `@` at the start or after a non-word character opens a non-key child panel of people (avatar with presence dot, name, id on duplicates); `#` lists channels with workspace name at the right. Up/Down move, Return/Tab/click pick, Esc closes only the list. Picked mentions draw as rounded pills in the text (amber for me, subtle fill for others and channels), Backspace right behind removes the whole mention, interior edits drop it back to plain text, undo/redo keep text and mentions in step, and a quiet non-member line appears above the composer once membership is known (never blocking send).
- Editing and deleting my messages: own sent messages in channels/threads I am a member of show Edit in the hover toolbar (when lossless) and Edit / Edit on the Web… and Delete… in the menu. ↑ in an empty composer edits my last message only if it is editable. Editing uses the composer with an "Editing message" bar, Save in place of Send, and a marked row; the previous draft (reply, mentions, future staged files) is saved per conversation and restored on save or cancel. Saving empty plain text asks to delete via a system alert where Delete is destructive and not the default. While editing, files cannot be added (paperclip and drop are off, paste says why), and Reply is kept for the draft that comes back. Clicking a reply quote scrolls to it without hanging when the original was deleted.
- No animation on things done from the keyboard. Respect Reduce Motion, Increase Contrast and both appearances.

## Settings

A window of its own (`⌘,`), laid out as System Settings: 860 × 640, at least 700 × 460, resizable, no full screen.

- **Sidebar**, 200 pt, not foldable: a search field, then Profile, General, Appearance, Channels, Notifications and Account, each with a white symbol on a colored square.
- **Search** finds a pane by its title or by the name of a setting in it (and a few other words, such as "sound"), and lists those names under the pane. Choosing either opens the pane, Return opens the first, Esc clears, `⌘F` puts the keyboard in the field. Logged out, it lists no setting that is not shown then.
- **Notifications pane**, for this Mac only: a switch for all of them; under "Notify me about", Direct messages, Mentions, Thread replies and Reactions to my messages (the only one off at first); and Play a sound. The others are dimmed while the first is off.
- **Pane**: Back and Forward (`⌘[`, `⌘]`, also Go in the menu bar) through the panes seen in this window, the title in the middle of the strip, and under it a grouped form, no wider than reads well. In front, Settings has `⌘[` and `⌘F`; Close Thread and Find in the main window do not.

## Contract

Names and types below are fixed. Extra members are fine.

```swift
// RavenKit
public struct Workspace: Identifiable, Sendable, Hashable { public var id: String; public var name: String; public var logoPath: String? }
public struct ThreadSummary: Sendable, Hashable { public var memberIDs: [String]; public var replyCount: Int }
public struct ThreadItem: Identifiable, Sendable, Hashable {
    public var id: String            // thread channel id == first message id
    public var root: Message         // root.channelID is the parent conversation
    public var workspace: String?
    public var lastReplyAt: String?
    public var replyCount: Int
    public var isDirectMessage: Bool
}
public enum ThreadScope: Sendable { case mine, other }
public struct NotificationItem: Identifiable, Sendable, Hashable {
    public enum Kind: Sendable, Hashable { case mention, reaction(String) }
    public var id: String; public var kind: Kind
    public var senderID: String; public var createdAt: String; public var isRead: Bool
    public var messageID: String; public var channelID: String   // channelID may be a thread
    public var parentChannelID: String?                          // set when channelID is a thread, if the server says so
    public var preview: String
}
public struct SavedItem: Identifiable, Sendable, Hashable { public var id: String { message.id }; public var message: Message; public var parentChannelID: String? }

extension RavenClient {
    public func workspaces() async throws -> (joined: [Workspace], joinable: [Workspace])
    public func joinWorkspace(_ id: String) async throws
    public func pinnedChannelIDs() async throws -> Set<String>
    public func togglePinnedChannel(_ channelID: String) async throws -> Set<String>   // the pinned channels after it
    public func memberIDs(of channelID: String) async throws -> [String]
    public func threadSummary(_ id: String) async throws -> ThreadSummary
    public func threads(_ scope: ThreadScope, search: String, unreadOnly: Bool, offset: Int, limit: Int) async throws -> [ThreadItem]
    public func unreadThreads() async throws -> [String: Int]
    public func createThread(on messageID: String) async throws -> String
    public func join(_ channelID: String) async throws
    public func leave(_ channelID: String) async throws
    public func openDirectMessage(with userID: String) async throws -> String
    public func notifications(offset: Int, limit: Int) async throws -> [NotificationItem]
    public func markAllNotificationsRead() async throws
    public func savedMessages(offset: Int, limit: Int) async throws -> [SavedItem]
    public func activeUserIDs() async throws -> Set<String>
    public func reportActive(_ isActive: Bool) async throws
}
// RealtimeEvent, new cases
case threadReply(threadID: String, parentID: String?, replyCount: Int?, lastReplyAt: String?)
case unreadThread(threadID: String, senderID: String?, at: String?)
case presenceChanged(userID: String, isActive: Bool)
case unreachable(address: String)   // no socket server there: refused or 404 three times in a row
// Credentials
var liveURL: URL                   // socketURL, or for a local bench with a port: port + 1000 (then the site in turn), or the site

// RavenMac
struct AvatarView { init(user: User?, name: String, size: CGFloat, isOnline: Bool = false, ring: Color = Theme.card, load: @escaping (String) async throws -> Data) }
struct AvatarStack { init(users: [(user: User?, name: String)], size: CGFloat, limit: Int = 3, ring: Color = Theme.card, load: @escaping (String) async throws -> Data) }
// TranscriptView, new parameters
let threads: [String: ThreadSummary]      // by first message id
let onlineIDs: Set<String>
let canCreateThread: Bool
let openThreadID: String?                 // its thread line is shown as active
let reveal: (id: String, count: Int)?     // a new count scrolls to the message and marks it briefly
// TranscriptActions, new members
var replyInThread: (Message) -> Void
var threadAppeared: (String) -> Void      // a row with a thread came on screen: load its summary once
```

`Theme` (file `Sources/RavenMac/Theme.swift`), light / dark:

| Name | Light | Dark | | Name | Light | Dark |
|---|---|---|---|---|---|---|
| `canvas` | F8F8F8 | 1F1F1F | | `badge` | E03434 | B03030 |
| `card` | FFFFFF | 171717 | | `online` | 43AC79 | 1F9A5C |
| `selected` | FFFFFF | 383838 | | `mentionInk` | B87408 | E39A3A |
| `hover` | EEEEED | 383838 | | `mentionFill` | FDF6E3 | 331C06 |
| `fill` | F3F3F3 | 292A29 | | `ownInk` | 0B6BCB | 7CBCF5 |
| `border` | E2E2E2 | 383838 | | `ownFill` | E6F2FE | 0D2A45 |
| `button` / `buttonInk` | 171717 / FFFFFF | D9D9DA / 171717 | | `unreadDot` | 1A86F0 | 1A86F0 |

With Increase Contrast: `selected` DCDCDB / 555555, `hover` DADADA / 555555.

Plus `Theme.avatar(for name: String) -> (fill: Color, ink: Color)` with the palette and hash of the web app (`shell.md`), `Theme.cardRadius = 14`, `Theme.gap = 5`, and a `View.card()` modifier (fill, clip, outline, shadow).

## Who owns what

| Builder | Files |
|---|---|
| Kit | `Sources/RavenKit/`, `Tests/` |
| Transcript | `Theme.swift`, `AvatarView.swift`, `Sources/RavenMac/Transcript/` |
| Shell | every other file in `Sources/RavenMac/`, `scripts/`, `docs/ARCHITECTURE.md` |

Out of scope now: voice, edit, delete, pin, search page.

## Link previews

- Under a message with a previewable link: a rounded card (`<= 512` pt wide, radius 10, `Theme.border` hairline) with site name, title (2 lines), description (2 lines), and reserved image box. Large images (`>= 400` pt wide, ratio `>= 1.4`) and narrow columns (`< 340` pt) sit edge-to-edge on top (capped at 256 pt / 160 pt); small, tall, or unsized images sit at the right as a thumbnail. The thread head omits the picture so replies keep room.
- Clicking opens the message's own raw link via `MessageHTML.safeLink`, never the preview's `url`. Context menu and hover toolbar offer `Copy Link`; the sender also gets `Remove Preview` / `Show Preview` (`raven.api.preview_links.hide_link_preview`), updated live for everyone.
- VoiceOver exposes the card as one link element labeled `"Link: title, site"` with a `Copy Link` action.

## Files and images

- A GIF in a message (marked `data-type="gif"`, on a GIF host, or a `.gif` on the site) plays in a box made from its `width` and `height`, so its row keeps its height; without them the box is 240 × 160 until the file says. Only `media.tenor.com` and `static*.klipy.com` are loaded besides the site, over HTTPS; a picture anywhere else stays a link. An uploaded `.gif` up to 20 MB plays over its thumbnail, and not with Reduce Motion. One that fails says "GIF unavailable" in the same box, and a click tries again. The head of a thread shows a GIF's message as text, as it does other pictures.
- Paperclip button (`NSOpenPanel`, multiple selection), drag-and-drop onto conversation/thread (`FileDropZone`), and paste of Finder files or screenshots into the composer. Text drags and browser rich-text pastes remain text.
- Staged files wait as cards above the text with a downsampled oriented thumbnail or type badge, size, upload progress ring, error/limit text, Try Again (for retryable failures) and Remove. Height is capped (`126 pt`, which shows half of the third row) and scrollable for many files; then 6 pt stay before the text, and the edge fades while there is more below.
- Uploads start immediately on staging; Send waits for running uploads. Removing while uploading cancels; removing after upload sends `DELETE /api/resource/File/<name>` (server answers 202).
- Transcript file cards show extension and size (`PDF · 1.2 MB`). Local outbox image rows reserve the thumbnail's oriented size and seed `ImageStore` so rows do not jump when confirmed.

## Attachments

- Files carry the Finder icon of their extension (`FileIcon`, one lookup each) in the composer, in messages and in the thread head. Staged PDFs, videos and documents show their first page (`QLThumbnailGenerator`) once there is one. Sent files keep the icon: drawing a row downloads nothing.
- A click on a sent or staged file or picture opens the system's Quick Look panel; the arrow keys go through the files sent together (or staged together). Space and Esc close it. It replaced the app's own image sheet: Save As… is now in the menu and not in the preview.
- Drag a sent file or picture to Finder or Mail: a file promise, downloaded on drop, under its own name.
- Menu: Quick Look, Open, Save As…, Share…. Apps, scripts, installers, disk images, internet locations and unknown types have Save As… only, and a click on them saves. Web pages and SVGs have no Open.
- A download shows progress on the card after 0.4 s and can be cancelled; a failure says why on the card.

## GIFs

- A "GIF" button beside emoji, only when the site has a KLIPY key, and not while a message is edited. It opens a popover: "Search KLIPY" with the keyboard, and two columns of tiles in KLIPY's order, each tile in the shorter column. Trending until something is typed.
- ↑ ↓ move in a column. ← → move between columns when the field is empty, or after ↑ ↓. Return picks, Esc closes and gives the composer the keyboard.
- A pick waits above the text with a remove button, one per conversation. Backspace in an empty composer removes it. It goes out with the next Send, in one message below the text.

## Polls

- Poll cards render inline in channels, DMs and threads (and in `ThreadRoot` when a thread hangs on a poll), with Create Poll in the composer popover, Retract Vote (when I voted and open) and Close Poll… (when mine and open, with confirmation alert) in the context menu and More menu.
- Non-members see read-only results. Multiple-choice polls respect `max_choices`; `end_date` displays when set. Previews in quotes, lists and notifications format as `"Poll: <question>"`.
- `RealtimeEvent` adds `pollUpdated(channelID:messageID:pollID:)` for `poll_update`.
- `Message` adds optional `pollID: String?`; `Poll` and `PollOption` live in `RavenKit/Models.swift`.

## Voice notes, locations and contacts

Shown and usable; not recorded or sent here. `Message.payload` (`MessagePayload.swift`) is parsed from `json`. Unusable:
the file card for a voice note, the notice with "Open in browser" for the other two.

- **Voice:** 48 pt card with play, waveform (click or drag seeks), time and speed. One plays at a time, through row
  scrolls and conversation changes, until log out or deletion. Space and ← → on the focused card. WebM offers the browser.
- **Location:** 240 × 160, the server's picture with a pin. A click opens Apple Maps; right click also Google Maps and
  Copy Coordinates.
- **Contact:** numbers open `tel:`, addresses `mailto:`. Right click on a row copies it. "…" has Copy Name and Save as
  Contact Card…. More than 6 rows: 5 and "Show All", in a popover.
