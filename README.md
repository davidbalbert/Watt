# Watt

<div float="left">
    <img width="410" src="/Assets/screenshot1.png?raw=true">
    <img width="410" src="/Assets/screenshot2.png?raw=true">
</div>

A high performance text editor for macOS. Not ready for production use.

See [this YouTube playlist](https://www.youtube.com/playlist?list=PLlwwvfE7L-7mSr2D5aONsutyHO4-xYC5Z) for info on how Watt works.

## Features

- Fast text storage: a copy-on-write B-tree based rope with O(log n) access and mutation.
- A fast, Core Animation based text view. Only draws lines in the viewport, and doesn't redraw on scroll.
- Full Unicode support (extended grapheme clusters, emoji sequences, skin tone modifiers, etc.).
- Monospaced and proportional typefaces.
- A files sidebar supporting live updates, drag and drop, and file renaming.
- Tabs with native file proxy icons, nested split views, and independent selections and scrolling.
- System key bindings and [IMEs](https://en.wikipedia.org/wiki/Input_method) (emoji picker, Romaji, marked text, etc.).
- macOS integration: autosave, file history, reload on change, proxy icons, concurrent file loading, etc.
- Syntax highlighting using Tree-sitter (only C for now).
- System appearance support (dark mode, etc.).
- Themes.

## What's missing

- Non-wrapped text.
- Multiple cursors.
- Auto indent.
- [LSP](https://microsoft.github.io/language-server-protocol/) support: autocomplete, jump to definition, show callers, etc.
- Encodings besides UTF-8.
- Find in File and Find in Project.
- GitHub Copilot.
- Performance improvements:
    - Fast layout for documents with no line breaks – don't draw visual lines that are outside the viewport. 
    - Virtualized document height estimation – don't store heights of lines outside the viewport.
    - Don't block the UI when opening large files – load them piecemeal instead.
    - Don't block the UI when saving large files – use AppKit's asynchronous file writing support.
    - Efficient [diff-based file reloading](https://github.com/xi-editor/xi-editor/blob/master/rust/rope/src/diff.rs).

## Points of interest

- [Text storage](/Watt/Rope/Rope.swift).
- [Rich text storage](/Watt/Rope/AttributedRope.swift). Formatting only. No blocks (lists, tables, etc.).
- [Text layout engine](/Watt/LayoutManager/LayoutManager.swift).
- [A declarative data source](/Watt/Utilities/OutlineViewDiffableDataSource.swift) for NSOutlineView.
- [Declarative drag and drop](/Watt/Utilities/DragAndDrop.swift) – currently NSOutlineView specific.
- 60 FPS [scrolling](/Watt/Utilities/ScrollManager.swift) and [autoscroll while dragging](/Watt/Utilities/Autoscroller.swift).
- [StandardKeyBindingResponder](/StandardKeyBindingResponder), reusable components for selection management and system key bindings.

## Getting started

- Clone this repository.
- Run `git submodule update --init`.
- Copy Developer.xcconfig.example to Developer.xcconfig and set CODE_SIGN_IDENTITY and DEVELOPMENT_TEAM appropriately.
- Open Watt.xcodeproj in Xcode.

### Autosaving

Choose a saving policy in **Watt → Settings… → General** (⌘,). Changes apply to open documents without restarting:

- **Automatically save files** writes edits to the original files. Turning it on also saves outstanding edits in existing named files.
- **Save manually**, with **Save recovery copies** checked, preserves unsaved edits separately for crash recovery. The original files change only when you save.
- **Save manually**, with recovery copies unchecked, disables automatic saving. Existing recovery copies remain until you save or discard the document.

Untitled documents never require a name merely because you change saving policy. AppKit schedules automatic and recovery saves with a 5-second delay; the exact timing is system-controlled.

The underlying `autosaveMode` user default remains available for launch configuration:

| Value | Behavior | Dirty dots and dimmed proxy icons |
| --- | --- | --- |
| `manual` | Save explicitly with ⌘S; no automatic recovery saves. | Shown for unsaved changes. |
| `recovery` | Save explicitly with ⌘S; AppKit periodically saves recovery copies elsewhere, leaving the original file unchanged. | Shown until explicitly saved, even after a recovery autosave. |
| `inPlace` (default) | AppKit automatically saves changes to the original file. Untitled documents are protected separately until named and saved. | Hidden, matching AppKit's autosave-in-place behavior. |

Recovery copies for named files use the original file's stem, a UUID, and the autosave file extension. Watt puts them in its Application Support folder (`~/Library/Application Support/is.dave.Watt/Autosaves` outside a sandbox), so Git and build tools don't see extra files in your project. AppKit still chooses where to autosave untitled documents, reopens recovery copies after a crash, and removes them when you save or discard changes.

The macOS “Ask to keep changes when closing documents” setting still controls AppKit's close-time confirmation for autosave-in-place documents; it does not stop automatic writes during editing.

### Appearance

**Settings… → Appearance** controls the editor font family and size and the theme for all open tabs and splits. Changes apply immediately and persist across launches. Choose **System**, **Light**, or **Dark** to follow macOS or override the appearance of all Watt windows. Each bundled theme includes light and dark palettes; the **Default** theme automatically uses the palette matching the app’s appearance.

**View → Show/Hide Hidden Files** (⌘⇧.) toggles hidden files and folders in every open sidebar and remembers the choice.

## License

Watt is copyright David Albert and released under the terms of the MIT License. See LICENSE.txt for details.

## Acknowledgements

Portions of Watt are adapted from the following projects. See ACKNOWLEDGEMENTS.md for license information.

- [FSEventsWrapper](https://github.com/Frizlab/FSEventsWrapper)
- [Swift Collections](https://github.com/apple/swift-collections)
- [xi-editor](https://github.com/xi-editor/xi-editor)
