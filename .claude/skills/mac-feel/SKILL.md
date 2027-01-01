---
name: mac-feel
description: Checklist for how a good Mac app behaves (menus, shortcuts, windows, search, settings, undo, drag and drop, notifications, keyboard access), from Apple's Human Interface Guidelines and our own lessons. Use when designing, building or reviewing any screen, command, shortcut or window in Raven for Mac, or when the owner asks whether something feels native.
---

# Does it behave like a Mac app?

Go through the sections the change touches. Report each miss with its file and line, and the fix. Apple's text wins over
this list: every page of the guidelines is readable as plain text when `.md` is added to its address, such as
`https://developer.apple.com/design/human-interface-guidelines/the-menu-bar.md`.

## Commands
- Every button in a toolbar, composer or header is also a command in the menu bar. People look there to learn the app.
- Menus always hold the same items. What does not apply is dimmed, not removed. A show/hide item names what it will do.
- Edit, View and Window menus stay, also with one window. App commands get their own menu, most general first.
- A standard shortcut keeps its meaning, in text fields too. New ones only for what is used all the time, with Command first.
- Right click offers what the row can do, and nothing that is only there.

## Keyboard
- Every task works without the mouse: Tab, arrows, Return, Esc. Esc closes the top thing and gives the keyboard back to where it was.
- While an input method composes (`hasMarkedText()`), arrows, Return and Esc belong to it.
- What a key opens does not animate.

## Windows
- The window remembers its size and place. It works at its minimum width, in full screen, and on a display with a notch.
- Dragging an edge stays smooth. Nothing important sits only at the bottom edge.
- It has three looks: key, main and inactive. Look at all three.
- A click on a window behind brings it forward and does nothing destructive.

## Search
- The field says what it searches. Results start while typing. Start wide, and let people narrow it with filters.
- Suggestions never move what the user has already highlighted.

## Settings
- Few, with good defaults, under Command-comma. What belongs to one task is set where the task is.
- Never repeat a system setting: follow Reduce Motion, text size, accent color, appearance, Do Not Disturb.

## Undo, drag and drop
- Text edits undo and redo with the standard keys. Whatever cannot be undone asks first.
- Files and pictures can be dragged in and out, and there is another way to do the same. The target shows that it accepts.

## Notifications
- One for each thing, never repeated, nothing when the conversation is on screen. The badge is right, and is not the only sign.

## Accessibility
- Every control without text has a label. What changes without moving the focus is announced.
- Information is never in color alone.
- Buttons are `Button`s, not tap gestures. That gives keyboard and VoiceOver for free.

## Speed
- A view body does no formatting, sorting or file work: do it once, outside.
- A row reads only its own data. A row that reads a whole list is drawn again when any other row changes.
- Long lists are `NSTableView`, as the transcript is. Nothing runs for a window nobody sees.

What only a person can judge (real clicks, motion, sound, full screen) goes into the report as untested.
