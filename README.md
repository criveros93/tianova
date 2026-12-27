# Tianova

A native office suite for macOS.

| Application | Purpose | Status |
|---|---|---|
| **Scriptian** | Documents (`.docx`) | 0.1, in development |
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

## Scriptian 0.1

Real pages, styles, text and paragraph formatting, multilevel lists, tables, images, links,
find and replace, spelling, page setup, printing and PDF export.

### Word compatibility

- **Preserved but not displayed:** headers and footers, themes, and text, paragraph and table properties that Scriptian doesn't interpret.
- **Not preserved:** tracked changes, comments, footnotes, fields (tables of contents, dates), equations, shapes, charts, nested tables, multiple sections and floating image positions. When a document contains any of these, Scriptian warns on opening and offers to work on a copy.
- **Not supported:** `.doc`, password-protected documents and strict OOXML.
- Headers and footers are also missing from printed output and PDFs.
