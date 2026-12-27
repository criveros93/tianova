import AppKit
import TianovaOOXML

/// Documento de texto .docx. AppKit aporta el autoguardado, las versiones y «Abrir recientes».
@objc(ScriptianDocument)
public final class ScriptianDocument: NSDocument {
    static let docx = "org.openxmlformats.wordprocessingml.document"
    private var model = DocxDocument.blank()
    private(set) var editor: Editor?

    public override class var autosavesInPlace: Bool { true }

    public override func makeWindowControllers() {
        let e = Editor(document: model, undoManager: undoManager!)
        e.onChange = { [weak self] in self?.updateChangeCount(.changeDone) }
        editor = e
        addWindowController(DocumentWindowController(editor: e))
    }

    public override func read(from data: Data, ofType typeName: String) throws {
        model = try DocxDocument(data: data)
        guard let window = windowControllers.first else { return }
        // «Volver a» una versión anterior: se sustituye la ventana por otra con el contenido leído.
        removeWindowController(window)
        window.close()
        undoManager?.removeAllActions()
        makeWindowControllers()
        showWindows()
    }

    public override func data(ofType typeName: String) throws -> Data {
        if let editor { return try editor.data() }
        return try model.data(content: model.content, trailing: model.trailing)
    }

    public override func showWindows() {
        super.showWindows()
        warnAboutLosses()
    }

    /// El autoguardado escribe sobre el original: antes de editar hay que avisar de lo que se perdería.
    private func warnAboutLosses() {
        guard !model.losses.isEmpty, fileURL != nil, let window = windowForSheet, window.attachedSheet == nil else { return }
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "Scriptian no puede conservar todo el contenido de este documento"
        a.informativeText = "Al guardarlo se perdería o cambiaría: " + model.losses.sorted().joined(separator: ", ")
            + ".\n\nSi trabajas en una copia, el archivo original no se modifica."
        a.addButton(withTitle: "Trabajar en una copia")
        a.addButton(withTitle: "Editar el original")
        a.beginSheetModal(for: window) { [weak self] r in
            guard let self, r == .alertFirstButtonReturn else { return }
            let name = (self.displayName as NSString).deletingPathExtension
            self.fileURL = nil
            self.fileModificationDate = nil
            self.displayName = name + " (copia)"
            self.updateChangeCount(.changeDone)
        }
    }

    public override func printOperation(withSettings settings: [NSPrintInfo.AttributeKey: Any]) throws -> NSPrintOperation {
        guard let editor else { throw CocoaError(.featureUnsupported) }
        let info = printInfo.copy() as! NSPrintInfo
        info.dictionary().addEntries(from: settings)
        let p = editor.document.page
        info.paperSize = NSSize(width: p.width, height: p.height)
        info.orientation = p.width > p.height ? .landscape : .portrait
        info.topMargin = 0; info.bottomMargin = 0; info.leftMargin = 0; info.rightMargin = 0
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        return NSPrintOperation(view: editor.pagesView, printInfo: info)
    }
}
