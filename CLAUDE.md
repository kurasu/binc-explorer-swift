# binc-explorer-swift — agent overview

A Mac program that shows and edits binc documents in files, on `../binc-swift`. The README has the features and what is missing. The format is explained in `../binc-rs/CLAUDE.md`,
and the shared types (`binc.*`) in `../binc-rs/docs/conventions`.

## Layout (`Sources`)

`ExplorerCore` draws nothing:

- `Event.swift`, `Rule.swift` — when events take place, as in `binc-conventions` in Rust. **Set a start only with `Event.Move`,** which moves the changes, the weekdays and the end of the rule along. `RulePlan.swift` is what the dialog for rules knows (`RuleView.swift`).
- `Conventions.swift` — tasks, people and names of nodes. `Address.swift`: **ask it before anything opens an address from a document.**
- `ValueType.swift`, `TimeText.swift` — typed text to values. `Words.swift` — values and changes in words. `Merge.swift` — what somebody types, with what others do to the same text. `Compaction.swift` — removing old history. `Comparison.swift`, `Search.swift`, `Arrays.swift`, `Tree.swift` (moving, XML).

`ExplorerUI`:

- `Store.swift` — the document of a window, what is shown (`shown`, which can be an earlier state) and the selection. **Every edit goes through `edit`** (or `tryEdit`, for fields that show the error), because setters of the library
  stop the program if something isn't possible. `document` can be another one after old history was removed, so don't keep it. Anything that needs the document as people see it calls `finishEditing` first, which takes over what is still in a text field.
- `ExplorerDocument.swift` — `NSDocument`, the list of documents and the start. AppKit opens files on other threads: **what it calls for that has to be `nonisolated`,** or Swift stops the program. The test `program` finds this.
- `WindowController.swift` — the window with all commands, `Menus.swift` the menus. A key that means something in a text field, such as ⌘⌫, must not be in a menu; `Store.handle` has those.
- `TreeController.swift`, `ColumnsController.swift` — with AppKit, because SwiftUI is too slow for large trees. They are told about changes through `listeners`.
- `ArrayView.swift` — the table of an array, drawn by hand, because no scroll view is large enough. **It never reads more than what is visible** (`ArrayTable` in `Arrays.swift`).
- `NodeView.swift` (all values), `Forms.swift`, `CommentsView.swift`, `HistoryView.swift`, `Panels.swift` (notices, files) — with SwiftUI. `Fields.swift` has the fields: give a `CommitField` an `id` of node and attribute, and read `store.revision` in a view that only gets a node, or it isn't drawn again.
  **For a form for another type,** add a case to `FormType`.

`BincExplorer` only starts it, and `make-app.sh` makes the bundle.

## Tests

See the README. Without pictures, the window tests take 15 seconds. Tests must not open the browser, and windows have to stay behind the desktop. To try the program without taking the focus from the user, use `open -g`, and delete its settings
afterwards (`defaults delete io.github.kurasu.binc-explorer`).
