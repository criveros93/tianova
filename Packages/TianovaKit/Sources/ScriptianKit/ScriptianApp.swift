import AppKit

/// Application startup and main menu.
@MainActor
public enum ScriptianApp {
    public static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.mainMenu = mainMenu()
        app.run()
    }

    private static func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = mods
        i.tag = tag
        return i
    }

    private static func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let m = NSMenu(title: title), i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        items.forEach(m.addItem)
        i.submenu = m
        return i
    }

    static func mainMenu() -> NSMenu {
        typealias W = DocumentWindowController
        let line = { NSMenuItem.separator() }
        let services = menu("Services", [])
        NSApp.servicesMenu = services.submenu
        let find = { (t: String, a: NSTextFinder.Action, k: String, m: NSEvent.ModifierFlags) in
            item(t, #selector(NSTextView.performFindPanelAction(_:)), k, m, tag: a.rawValue)
        }
        // AppKit fills in this submenu when it finds clearRecentDocuments:.
        let recents = menu("Open Recent", [item("Clear Menu", #selector(NSDocumentController.clearRecentDocuments(_:)))])
        let window = menu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))), line(),
            item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ])
        NSApp.windowsMenu = window.submenu

        let main = NSMenu()
        [
            menu("Scriptian", [
                item("About Scriptian", #selector(NSApplication.orderFrontStandardAboutPanel(_:))), line(), services, line(),
                item("Hide Scriptian", #selector(NSApplication.hide(_:)), "h"),
                item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
                item("Show All", #selector(NSApplication.unhideAllApplications(_:))), line(),
                item("Quit Scriptian", #selector(NSApplication.terminate(_:)), "q"),
            ]),
            menu("File", [
                item("New", #selector(NSDocumentController.newDocument(_:)), "n"),
                item("Open…", #selector(NSDocumentController.openDocument(_:)), "o"), recents, line(),
                item("Close", #selector(NSWindow.performClose(_:)), "w"),
                item("Save…", #selector(NSDocument.save(_:)), "s"),
                item("Duplicate", #selector(NSDocument.duplicate(_:)), "s", [.command, .shift]),
                item("Rename…", #selector(NSDocument.rename(_:))),
                item("Move To…", #selector(NSDocument.move(_:))),
                item("Revert to Saved", #selector(NSDocument.revertToSaved(_:))), line(),
                item("Export as PDF…", #selector(W.exportPDF(_:)), "e", [.command, .shift]), line(),
                item("Page Setup…", #selector(W.configurePage(_:)), "p", [.command, .shift]),
                item("Print…", #selector(NSDocument.printDocument(_:)), "p"),
            ]),
            menu("Edit", [
                item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "z", [.command, .shift]), line(),
                item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
                item("Paste", #selector(NSText.paste(_:)), "v"),
                item("Paste as Plain Text", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift]),
                item("Select All", #selector(NSText.selectAll(_:)), "a"), line(),
                menu("Find", [
                    find("Find…", .showFindInterface, "f", .command),
                    find("Find and Replace…", .showReplaceInterface, "f", [.command, .option]),
                    find("Find Next", .nextMatch, "g", .command),
                    find("Find Previous", .previousMatch, "g", [.command, .shift]),
                ]),
                menu("Spelling", [
                    item("Show Spelling and Grammar", #selector(NSText.showGuessPanel(_:)), ":"),
                    item("Check Document Now", #selector(NSText.checkSpelling(_:)), ";"),
                    item("Check Spelling While Typing", #selector(NSTextView.toggleContinuousSpellChecking(_:))),
                ]),
            ]),
            menu("View", [
                item("Zoom In", #selector(W.zoomIn(_:)), "+"), item("Zoom Out", #selector(W.zoomOut(_:)), "-"),
                item("Actual Size", #selector(W.zoomActual(_:)), "0"), line(),
                item("Hide Rulers", #selector(W.toggleRulers(_:)), "r", [.command, .option]),
                item("Show Navigator", #selector(W.toggleNavigator(_:)), "n", [.command, .option]),
                item("Show Review Panel", #selector(W.toggleReview(_:))), line(),
                item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
            ]),
            menu("Insert", [
                item("Image…", #selector(W.insertImage(_:))), item("Table", #selector(W.insertTable(_:))),
                item("Link…", #selector(W.editLink(_:)), "k"), line(),
                item("Footnote…", #selector(W.insertFootnote(_:)), "f", [.command, .option, .shift]),
                line(),
                item("Header…", #selector(W.editHeader(_:))), item("Footer…", #selector(W.editFooter(_:))),
                menu("Page Number", [
                    item("Bottom Center", #selector(W.insertPageNumber(_:)), tag: 0),
                    item("Bottom Right", #selector(W.insertPageNumber(_:)), tag: 1),
                    item("Top Right", #selector(W.insertPageNumber(_:)), tag: 2),
                ]), line(),
                item("Table of Contents", #selector(W.insertContents(_:))),
                item("Update Table of Contents", #selector(W.updateContents(_:)), "u", [.command, .option]), line(),
                item("Horizontal Line", #selector(W.insertLine(_:))),
                item("Emoji & Symbols", #selector(NSApplication.orderFrontCharacterPalette(_:)), " ", [.command, .control]), line(),
                item("Page Break", #selector(W.insertPageBreak(_:)), "\r"),
            ]),
            menu("Format", [
                menu("Style", BuiltinStyle.allCases.enumerated().map { i, s in
                    item(s.label, #selector(W.applyStyle(_:)), i < 7 ? "\(["0", "7", "8", "1", "2", "3", "9"][i])" : "", [.command, .option], tag: i)
                }), line(),
                item("Bold", #selector(W.toggleBold(_:)), "b"), item("Italic", #selector(W.toggleItalic(_:)), "i"),
                item("Underline", #selector(W.toggleUnderlined(_:)), "u"), item("Strikethrough", #selector(W.toggleStrike(_:)), "x", [.command, .shift]),
                item("Superscript", #selector(W.toggleSuperscript(_:))), item("Subscript", #selector(W.toggleSubscript(_:))),
                item("Increase Size", #selector(W.biggerText(_:)), ">"), item("Decrease Size", #selector(W.smallerText(_:)), "<"),
                item("Clear Formatting", #selector(W.clearFormat(_:)), "\\"), line(),
                menu("Alignment", [
                    item("Left", #selector(W.setAlignment(_:)), "{", tag: 0), item("Center", #selector(W.setAlignment(_:)), "|", tag: 1),
                    item("Right", #selector(W.setAlignment(_:)), "}", tag: 2), item("Justified", #selector(W.setAlignment(_:)), "j", [.command, .option], tag: 3),
                ]),
                menu("Borders", [
                    item("Bottom Border", #selector(W.setBorders(_:)), tag: 0), item("Top Border", #selector(W.setBorders(_:)), tag: 1),
                    item("Box", #selector(W.setBorders(_:)), tag: 2), item("No Border", #selector(W.setBorders(_:)), tag: 3),
                ]),
                item("Image Size…", #selector(W.resizeImage(_:))), line(),
                item("Bullets", #selector(W.toggleBullets(_:)), "8", [.command, .shift]),
                item("Numbering", #selector(W.toggleNumbers(_:)), "7", [.command, .shift]),
                item("Increase Indent", #selector(W.increaseIndent(_:)), "]"), item("Decrease Indent", #selector(W.decreaseIndent(_:)), "["),
            ]),
            menu("Table", [
                item("Add Row Below", #selector(W.addRow(_:))), item("Add Column to the Right", #selector(W.addColumn(_:))), line(),
                item("Delete Row", #selector(W.deleteRow(_:))), item("Delete Column", #selector(W.deleteColumn(_:))),
                item("Delete Table", #selector(W.deleteTable(_:))),
            ]),
            menu("Review", [
                item("Comment…", #selector(W.insertComment(_:)), "m", [.command, .option]), line(),
                item("Track Changes", #selector(W.toggleTracking(_:)), "e", [.command, .option]),
                item("Next Change", #selector(W.nextChange(_:)), "]", [.command, .option]),
                item("Previous Change", #selector(W.previousChange(_:)), "[", [.command, .option]), line(),
                item("Accept Change", #selector(W.acceptChange(_:))), item("Reject Change", #selector(W.rejectChange(_:))),
                item("Accept All Changes", #selector(W.acceptAllChanges(_:))), item("Reject All Changes", #selector(W.rejectAllChanges(_:))),
            ]),
            window,
        ].forEach(main.addItem)
        return main
    }
}
