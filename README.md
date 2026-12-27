# Tianova

A native office suite for macOS.

| Application | Purpose | Status |
|---|---|---|
| **Scriptian** | Documents (`.docx`) | 0.4, in development |
| **Cellian** | Spreadsheets | Planned |
| **Deckian** | Presentations | Planned |

## Building

Requires macOS 14 or later and Xcode 16 or later. There are no external dependencies.

```sh
open Apps/Scriptian/Scriptian.xcodeproj      # then press ⌘R
swift test --package-path Packages/TianovaKit
```

## Structure

- `Packages/TianovaKit/Sources/TianovaOOXML`: ZIP and OOXML container, shared by all three applications.
- `Packages/TianovaKit/Sources/ScriptianKit`: `.docx` reading and writing, editor and interface.
- `Apps/Scriptian`: application (startup, icon, permissions).
- `scripts/make-icon.swift`: generates the Scriptian icon.

## Scriptian 0.4

Real pages, styles, text and paragraph formatting, multilevel lists, tables, images, links,
headers, footers and page numbers, footnotes, comments, tracked changes, find and replace, spelling, page setup, printing and PDF export.

### Word compatibility

- **Preserved but not displayed:** themes, and text, paragraph and table properties that Scriptian doesn't interpret.
- **Not preserved:** endnotes, fields (tables of contents, dates), equations, shapes, charts, nested tables, multiple sections and floating image positions. When a document contains any of these, Scriptian warns on opening and offers to work on a copy.
- **Headers and footers:** displayed, printed and saved exactly as they came. Editing one rewrites it, and Scriptian lists anything that would be lost first.
- **Footnotes and comments:** displayed and editable; the ones you don't edit are saved as they came. Replies to comments appear as separate comments. Footnotes that don't fit on their page are cut off instead of continuing on the next one.
- **Tracked changes:** insertions and deletions can be recorded, accepted and rejected. Tracked formatting and table structure changes are kept in the file but not shown, and moved text becomes a deletion plus an insertion. Changes inside headers and footnotes are kept unless you edit them. Printed output and PDFs show pending changes.
- **Not supported:** `.doc`, password-protected documents and strict OOXML.
