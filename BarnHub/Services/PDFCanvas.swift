import CoreGraphics
import Foundation

#if os(macOS)
import AppKit

typealias PDFColor = NSColor
typealias PDFFont = NSFont
#else
import UIKit

typealias PDFColor = UIColor
typealias PDFFont = UIFont
#endif

/// The US Letter pages of an invoice or contract, drawn with Core Graphics so
/// iOS, Catalyst and macOS share one renderer (#108). Coordinates start at the
/// top left, and `NSString` drawing works as it does in a view.
struct PDFCanvas {
    static let pageSize = CGSize(width: 612, height: 792)
    /// The brand green, as `Color.barnGreen` looks in light mode.
    static let headerColor = PDFColor(red: 74/255, green: 124/255, blue: 63/255, alpha: 1)

    private let context: CGContext

    /// Returns the PDF that `draw` produces, starting on its first page, or
    /// empty data if Core Graphics can't make one. Safe to call from any thread.
    static func render(_ draw: (PDFCanvas) -> Void) -> Data {
        let data = NSMutableData()
        var mediaBox = CGRect(origin: .zero, size: pageSize)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { return Data() }

        // String drawing goes to the current graphics context, which is per thread.
        #if os(macOS)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        defer { NSGraphicsContext.restoreGraphicsState() }
        #else
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }
        #endif

        let canvas = PDFCanvas(context: context)
        canvas.beginPage()
        draw(canvas)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    /// Finishes the current page and starts the next one.
    func newPage() {
        context.endPDFPage()
        beginPage()
    }

    /// A horizontal hairline running right from `start`.
    func drawRule(from start: CGPoint, width: CGFloat, color: PDFColor = .lightGray) {
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(0.5)
        context.move(to: start)
        context.addLine(to: CGPoint(x: start.x + width, y: start.y))
        context.strokePath()
    }

    private func beginPage() {
        context.beginPDFPage(nil)
        // A PDF page starts at the bottom left, and each one starts untransformed.
        context.translateBy(x: 0, y: Self.pageSize.height)
        context.scaleBy(x: 1, y: -1)
    }
}
