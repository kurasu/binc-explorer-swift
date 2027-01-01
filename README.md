# binc-explorer-swift

Shows and edits any [binc](https://github.com/kurasu/binc) document, in a file or on a server. A Mac program with AppKit and SwiftUI, on the
library in `../binc-swift`. It covers the same ground as the explorer in Rust (`../binc-rs/explorer`).

```bash
./make-app.sh
```

makes `build/Binc Explorer.app`. Its symbol is drawn by `make-icon.swift`. Without the bundle, `swift run BincExplorer some/file.binc` works as well. It needs macOS 15, and Swift 6.4 to build.

## What it does

- Create, open, save, save as, save a copy. Several windows and tabs, recent files, and a question before changes are lost
- The files next to the document, and folders in there
- Documents on servers, see below
- Damaged files, as far as they can be read. Files that are in use or can't be changed open for reading.
- The nodes as a tree, or in columns. Add, rename, remove and move them, also several, by dragging or with keys
- Type, name and tags
- Values of all types: text, numbers with units, exact numbers such as money, times, references, pictures, binary data, arrays. Formatted text can be changed, and keeps
  its formats, which can't be changed here.
- Arrays as tables, in the inspector or larger in a sheet, and as pictures if they look like one. Type to change an element, and use the
  arrows, Return, Tab and Space. Rows and columns can be added and removed up to 20 million elements. Only what is visible is read, so an
  array can be larger than the memory. With more than two dimensions, the others are chosen above the table.
- References as links, also to other files and documents on servers, which only open for reading. Those outside of the folder have to be
  allowed first, and a document from a server never leads to a file.
- Comments: threads, answer, resolve, edit, remove. What was typed but not sent stays with its node.
- History: all changes or only named versions, every earlier state, what a change did, and the differences to the last version and to now
- Undo and redo, also of what was done before the file was opened
- Remove the old history of a file: all of it, what is before a version, or what is older than a month or a year. The dialog says first how
  many changes and which versions go. On a server, only the server does this.
- Search in names, types, tags and values
- Import XML
- Forms for `binc.task`, `binc.person`, `binc.participant`, `binc.event`, `binc.event.change`, `binc.bookmark` and `binc.folder`, next to the list
  of all values. Whatever a form doesn't know stays in the document. If the start of an event moves, the times that are different, and the
  weekdays and the end of the rule, move along, or it is refused if the rule can't follow.
- Events that repeat: a dialog for rules such as every last Friday, which shows the next times. The pencil next to a time changes only this
  one, or this and all that follow. Then the old event ends before it, and a new one starts there, with a copy of its values, participants
  and links. The times that are different move to the new one, tasks stay, and nothing links the two. It is what
  `../binc-rs/docs/conventions/event.md` says.

## Servers

File > Open Address… (⇧⌘O) takes the address of a server, such as `bincs://example.com`, or of a document there. Servers stay in the sidebar,
with their folders, documents and trash. The app also opens `binc://`, `bincs://` and `binc+tcp://` addresses from other programs.

- Edits are sent at once, so there is nothing to save. What others do is visible at once, also who is there and what they have selected.
- If somebody else changes a text while it is being typed in a field, both changes stay, and the field shows them at once. Of a number or a
  time, only one can stay, so the field says what the other one is.
- Windows come back when the app starts again, as those with files do. That is off in macOS at first: System Settings > Desktop & Dock >
  Close windows when quitting an application.
- Without a connection, everything goes on, and is sent later, also after the app was closed. The window says how much isn't sent yet.
- Documents that were open have a copy on this computer, in `~/Library/Application Support/io.github.kurasu.binc-explorer/servers`. It is
  removed if it wasn't used for 90 days, which the app looks at when it starts, and at once if the document is removed for good here, or with
  its window if it is open. If somebody else removes the document for good, the copy stays for the 90 days, because it can be the last one.
  A copy with changes that were not sent is never removed.
- Logging in with the browser. The app names the server and the provider first. Logins are in the keychain, separate from those of `binc login`.
- New documents, and copies of files on a server. Rename, move, put into the trash, put back, remove for good, empty the trash, in File > Server
  and with a right click in the sidebar
- If the server has removed the history that would tell whether a change has arrived, the window asks what to do with it.
- Undo reverses only what was done in this window, and only where nobody has changed it since.

## Keys

The menus show most of them. These work while the nodes have the cursor:

| | |
|---|---|
| Return | rename |
| ⌘Return, ⇧⌘Return | add a node after the selected one, or in it |
| ⌫ | remove |
| ⌥↑ ⌥↓ ⌥→ ⌥← | move up, down, into the one above, out |
| Space | expand or collapse |

## What is missing

- If two people edit the same comment at once, the later one wins.
- Logging in with a code on another device
- Rules with more than the dialog knows, such as every Friday the 13th, have to be typed.
- In the table of an array, only one element can be selected, so there is no copy and paste of a part. New arrays can't be made here.

Not tried: servers with a real provider for logins, VoiceOver, Macs with Intel, and macOS before 27.

## Large documents

In milliseconds, with 1,000,000 nodes in 37 MB on an M-series Mac, how long the window is busy:

| | |
|---|---|
| open the file | 320, in another thread |
| make the window | 270 |
| select a node | 7 |
| rename, add, undo, with everything expanded | 33, 42, 46 |
| expand all | 760 |
| search | 670, but never more than 40 at once |
| show an earlier state | 340 |
| compare it with now | 700 |

```bash
EXPLORER_SPEED=1 swift test -c release -Xswiftc -enable-testing --scratch-path .build/speed --filter SpeedTests
```

## Tests

```bash
swift test
```

They need `../binc-rs` for its example files, and for its server: `cargo build -p binc-server -p fake-provider`. If they are in another folder, set `BINC_PROGRAMS` to it. Without them, `ServerTests` are skipped. `WindowTests` uses real windows behind the desktop, where nobody sees them. After a change to the layout, look
at the pictures:

```bash
EXPLORER_PICTURES=/tmp/pictures swift test --filter WindowTests
```

When events take place is written in Swift, in `Event.swift` and `Rule.swift`. After a change there, compare it with the reader in Python, on the random events
that `cargo test -p binc-conventions -- --ignored` leaves in binc-rs. It takes a minute and a half:

```bash
BINC_EVENTS=../binc-rs/target/tmp swift test --filter sameAsPython
```
