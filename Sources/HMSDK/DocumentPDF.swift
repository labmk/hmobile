import Foundation
import PDFKit
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// One file from a document scan, preserving the camera's page order.
public enum DocumentPDF {
    #if canImport(UIKit)
    public typealias Image = UIImage
    #else
    public typealias Image = NSImage
    #endif

    /// An empty scan does not create a file. The caller owns the temporary destination.
    public static func write(pageCount: Int, at url: URL, pageAt: (Int) -> Image) throws(HMError) -> Bool {
        guard pageCount > 0 else { return false }
        let document = PDFDocument()
        for index in 0..<pageCount {
            guard let page = PDFPage(image: pageAt(index)) else { throw .transport(translated("Could not read a scanned page.")) }
            document.insert(page, at: index)
        }
        guard document.write(to: url) else { throw .transport(translated("Could not create the scan PDF.")) }
        return true
    }
}
