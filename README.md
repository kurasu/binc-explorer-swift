# binc-explorer-swift

Shows and edits any [binc](https://github.com/kurasu/binc) document in a file. A Mac program with AppKit and SwiftUI, on the library in
`../binc-swift`. It covers the same ground as the explorer in Rust (`../binc-rs/explorer`), **but only for files:** the library in Swift
doesn't speak the protocol for servers.

```bash
./make-app.sh
```

makes `build/Binc Explorer.app`. Without the bundle, `swift run BincExplorer some/file.binc` works as well. It needs macOS 15, and Swift 6.4 to build.

## What it does

- Create, open, save, save as, save a copy. Several windows and tabs, recent files, and a question before changes are lost
- The files next to the document, and folders in there
- Damaged files, as far as they can be read. Files that are in use or can't be changed open for reading.
- The nodes as a tree, or in columns. Add, rename, remove and move them, also several, by dragging or with keys
- Type, name and tags
- Values of all types: text, numbers with units, times, references, pictures, binary data, arrays as tables or pictures. Formatted text can be
  changed, and keeps its formats, which can't be changed here.
- References as links, also to other files, which only open for reading. Those outside of the folder have to be allowed first.
- Comments: threads, answer, resolve, edit, remove. What was typed but not sent stays with its node.
- History: all changes or only named versions, every earlier state, what a change did, and the differences to the last version and to now
- Undo and redo, also of what was done before the file was opened
- Search in names, types, tags and values
- Import XML
- Forms for `binc.task`, `binc.person`, `binc.participant`, `binc.event`, `binc.event.change`, `binc.bookmark` and `binc.folder`, next to the list
  of all values. Whatever a form doesn't know stays in the document. If the start of an event moves, the times that are different, and the
  weekdays and the end of the rule, move along, or it is refused if the rule can't follow.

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

- **Servers,** and with them logins, who else is there, and the trash. A `binc://` address in a document is shown, but not opened.
- Removing old history (compaction). The library doesn't have it.
- An event can't be split into "this one and all that follow", and there is no dialog for unusual rules, which are typed.
- Tables show the first rows and columns of an array, and can't be edited.
- A symbol for the program

Not tried: VoiceOver, Macs with Intel, and macOS before 27.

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

They need `../binc-rs` for its example files. `WindowTests` uses real windows behind the desktop, where nobody sees them. After a change to the layout, look
at the pictures:

```bash
EXPLORER_PICTURES=/tmp/pictures swift test --filter WindowTests
```

When events take place is written in Swift, in `Event.swift` and `Rule.swift`. After a change there, compare it with the reader in Python, on the random events
that `cargo test -p binc-conventions -- --ignored` leaves in binc-rs. It takes a minute and a half:

```bash
BINC_EVENTS=../binc-rs/target/tmp swift test --filter sameAsPython
```
