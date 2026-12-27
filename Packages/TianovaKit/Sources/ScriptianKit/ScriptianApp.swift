import AppKit

/// Arranque de la aplicación y menú principal.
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
        let services = menu("Servicios", [])
        NSApp.servicesMenu = services.submenu
        let find = { (t: String, a: NSTextFinder.Action, k: String, m: NSEvent.ModifierFlags) in
            item(t, #selector(NSTextView.performFindPanelAction(_:)), k, m, tag: a.rawValue)
        }
        // AppKit completa este submenú al reconocer clearRecentDocuments:.
        let recents = menu("Abrir recientes", [item("Vaciar menú", #selector(NSDocumentController.clearRecentDocuments(_:)))])
        let window = menu("Ventana", [
            item("Minimizar", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))), line(),
            item("Traer todo al frente", #selector(NSApplication.arrangeInFront(_:))),
        ])
        NSApp.windowsMenu = window.submenu

        let main = NSMenu()
        [
            menu("Scriptian", [
                item("Acerca de Scriptian", #selector(NSApplication.orderFrontStandardAboutPanel(_:))), line(), services, line(),
                item("Ocultar Scriptian", #selector(NSApplication.hide(_:)), "h"),
                item("Ocultar otros", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
                item("Mostrar todo", #selector(NSApplication.unhideAllApplications(_:))), line(),
                item("Salir de Scriptian", #selector(NSApplication.terminate(_:)), "q"),
            ]),
            menu("Archivo", [
                item("Nuevo", #selector(NSDocumentController.newDocument(_:)), "n"),
                item("Abrir…", #selector(NSDocumentController.openDocument(_:)), "o"), recents, line(),
                item("Cerrar", #selector(NSWindow.performClose(_:)), "w"),
                item("Guardar…", #selector(NSDocument.save(_:)), "s"),
                item("Duplicar", #selector(NSDocument.duplicate(_:)), "s", [.command, .shift]),
                item("Cambiar nombre…", #selector(NSDocument.rename(_:))),
                item("Mover a…", #selector(NSDocument.move(_:))),
                item("Volver a la versión guardada", #selector(NSDocument.revertToSaved(_:))), line(),
                item("Exportar como PDF…", #selector(W.exportPDF(_:)), "e", [.command, .shift]), line(),
                item("Configurar página…", #selector(W.configurePage(_:)), "p", [.command, .shift]),
                item("Imprimir…", #selector(NSDocument.printDocument(_:)), "p"),
            ]),
            menu("Edición", [
                item("Deshacer", Selector(("undo:")), "z"), item("Rehacer", Selector(("redo:")), "z", [.command, .shift]), line(),
                item("Cortar", #selector(NSText.cut(_:)), "x"), item("Copiar", #selector(NSText.copy(_:)), "c"),
                item("Pegar", #selector(NSText.paste(_:)), "v"),
                item("Pegar sin formato", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift]),
                item("Seleccionar todo", #selector(NSText.selectAll(_:)), "a"), line(),
                menu("Buscar", [
                    find("Buscar…", .showFindInterface, "f", .command),
                    find("Buscar y reemplazar…", .showReplaceInterface, "f", [.command, .option]),
                    find("Buscar siguiente", .nextMatch, "g", .command),
                    find("Buscar anterior", .previousMatch, "g", [.command, .shift]),
                ]),
                menu("Ortografía", [
                    item("Mostrar ortografía y gramática", #selector(NSText.showGuessPanel(_:)), ":"),
                    item("Revisar documento ahora", #selector(NSText.checkSpelling(_:)), ";"),
                    item("Revisar mientras se escribe", #selector(NSTextView.toggleContinuousSpellChecking(_:))),
                ]),
            ]),
            menu("Ver", [
                item("Acercar", #selector(W.zoomIn(_:)), "+"), item("Alejar", #selector(W.zoomOut(_:)), "-"),
                item("Tamaño real", #selector(W.zoomActual(_:)), "0"), line(),
                item("Pantalla completa", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
            ]),
            menu("Insertar", [
                item("Imagen…", #selector(W.insertImage(_:))), item("Tabla", #selector(W.insertTable(_:))),
                item("Vínculo…", #selector(W.editLink(_:)), "k"), line(),
                item("Salto de página", #selector(W.insertPageBreak(_:)), "\r"),
            ]),
            menu("Formato", [
                menu("Estilo", BuiltinStyle.allCases.enumerated().map { i, s in
                    item(s.label, #selector(W.applyStyle(_:)), i < 7 ? "\(["0", "7", "8", "1", "2", "3", "9"][i])" : "", [.command, .option], tag: i)
                }), line(),
                item("Negrita", #selector(W.toggleBold(_:)), "b"), item("Cursiva", #selector(W.toggleItalic(_:)), "i"),
                item("Subrayado", #selector(W.toggleUnderlined(_:)), "u"), item("Tachado", #selector(W.toggleStrike(_:)), "x", [.command, .shift]),
                item("Superíndice", #selector(W.toggleSuperscript(_:))), item("Subíndice", #selector(W.toggleSubscript(_:))),
                item("Aumentar tamaño", #selector(W.biggerText(_:)), ">"), item("Reducir tamaño", #selector(W.smallerText(_:)), "<"),
                item("Borrar formato", #selector(W.clearFormat(_:)), "\\"), line(),
                menu("Alineación", [
                    item("Izquierda", #selector(W.setAlignment(_:)), "{", tag: 0), item("Centro", #selector(W.setAlignment(_:)), "|", tag: 1),
                    item("Derecha", #selector(W.setAlignment(_:)), "}", tag: 2), item("Justificado", #selector(W.setAlignment(_:)), "j", [.command, .option], tag: 3),
                ]),
                item("Viñetas", #selector(W.toggleBullets(_:)), "8", [.command, .shift]),
                item("Numeración", #selector(W.toggleNumbers(_:)), "7", [.command, .shift]),
                item("Aumentar sangría", #selector(W.increaseIndent(_:)), "]"), item("Reducir sangría", #selector(W.decreaseIndent(_:)), "["),
            ]),
            menu("Tabla", [
                item("Añadir fila debajo", #selector(W.addRow(_:))), item("Añadir columna a la derecha", #selector(W.addColumn(_:))), line(),
                item("Eliminar fila", #selector(W.deleteRow(_:))), item("Eliminar columna", #selector(W.deleteColumn(_:))),
                item("Eliminar tabla", #selector(W.deleteTable(_:))),
            ]),
            window,
        ].forEach(main.addItem)
        return main
    }
}
