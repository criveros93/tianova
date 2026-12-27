import AppKit
import PDFKit

enum PDFExport {
    /// A vector PDF with one sheet per page.
    static func data(_ view: PagesView) -> Data {
        let pdf = PDFDocument()
        for i in 0..<view.pageCount {
            if let p = PDFDocument(data: view.dataWithPDF(inside: view.pageRect(i)))?.page(at: 0) { pdf.insert(p, at: pdf.pageCount) }
        }
        return pdf.dataRepresentation() ?? Data()
    }
}
