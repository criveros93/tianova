# Tianova

A native office suite for macOS.

| Application | Purpose | Status |
|---|---|---|
| **Scriptian** | Documents (`.docx`) | 0.7, in development |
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

## Scriptian 0.7

Real pages, styles, text and paragraph formatting, borders and shading, symbols, multilevel lists, tables, images, links,
headers, footers and page numbers, table of contents, footnotes, comments, tracked changes, heading navigator, rulers for margins, indents and tabs, find and replace, spelling, page setup, printing and PDF export.

### Word compatibility

- **Preserved but not displayed:** themes, bookmarks, content controls, column breaks, and text, paragraph and table properties that Scriptian doesn't interpret.
- **Displayed as placeholders:** shapes, text boxes, charts, embedded objects and nested tables appear as labelled boxes, and equations as a line of text. They can be moved or deleted but not edited, and are saved as they came. Printed output and PDFs show the placeholders too.
- **Lines and symbols:** paragraph borders, horizontal rules, straight line shapes, underlined tabs and symbol fonts (Symbol, Wingdings, Webdings) are displayed. Decorative and wavy borders appear as plain lines, and page borders are kept but not shown.
- **Images:** position, cropping, rotation and effects are preserved. Images are cropped on screen but always shown in line with the text.
- **Fields:** dates, references and the like keep their instruction and show their last result. Only tables of contents can be updated, with Insert > Update Table of Contents; tables of figures and other special kinds are left as they are.
- **Sections:** preserved, but every page is shown with the size, margins, headers and footers of the last section.
- **Endnotes:** displayed on their own pages after the text, and read-only.
- **Not preserved:** content controls around table rows or that begin or end with a table, and custom XML markup. When a document contains any of these, Scriptian warns on opening and offers to work on a copy.
- **Headers and footers:** displayed, printed and saved exactly as they came. Shapes other than straight lines, such as watermarks, are kept but not shown. Editing a header rewrites it, and Scriptian lists anything that would be lost first.
- **Footnotes and comments:** displayed and editable; the ones you don't edit are saved as they came. Replies to comments appear as separate comments. Footnotes that don't fit on their page are cut off instead of continuing on the next one.
- **Tracked changes:** insertions and deletions can be recorded, accepted and rejected. Tracked formatting and table structure changes are kept in the file but not shown, and moved text becomes a deletion plus an insertion. Changes inside headers and footnotes are kept unless you edit them. Printed output and PDFs show pending changes.
- **Not supported:** `.doc`, password-protected documents and strict OOXML.
