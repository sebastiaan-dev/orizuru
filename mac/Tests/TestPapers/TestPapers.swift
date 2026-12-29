import AppKit
import PDFKit

/// A PDF with text at exact places, drawn in the given order. What comes first can be larger, as titles are.
public func pdf(_ pages: [[(x: Double, y: Double, text: String)]], size: Double = 9, title: Double? = nil) -> PDFDocument {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
    for (i, page) in pages.enumerated() {
        context.beginPDFPage(nil)
        for (j, part) in page.enumerated() {
            let size = i == 0 && j == 0 ? title ?? size : size
            context.textPosition = CGPoint(x: part.x, y: part.y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: part.text, attributes: [.font: NSFont(name: "Helvetica", size: size)!])), context)
        }
        context.endPDFPage()
    }
    context.closePDF()
    return PDFDocument(data: data as Data)!
}

/// Papers nobody wrote, so tests can show and share them freely.
public enum TestPaper {
    /// Cites three others: one through a link, as most PDFs do, and the others only as numbers in brackets.
    public static func stones() -> PDFDocument {
        let document = pdf([
            [(60, 720, "Balancing Stones in Changing Winds"), (60, 690, "Ada Rockwell and Ben Pebble"),
             (60, 650, "Stacks of stones mark trails where paths are hard to see [1]. Earlier work looked at"),
             (60, 636, "their height, but wind was never considered. We show that flat stones hold longest."),
             (60, 608, "Others have measured how rivers shape them [2, 3], which we build on here.")],
            [(60, 720, "Our second page says that a wide base matters more than the weight of the top stone."),
             (60, 690, "References"),
             (60, 670, "[1] C. Boulder and D. Gravel. Finding the Way with Piles of Rock. In Trails, 2011."),
             (60, 652, "[2] E. Flint. How Rivers Round the Stones They Carry. Journal of Rivers, 2014."),
             (60, 634, "[3] F. Slate, G. Marble, and H. Chalk. Counting Pebbles by Moonlight. In Shores, 2018.")],
        ], size: 11, title: 19)
        let (first, second) = (document.page(at: 0)!, document.page(at: 1)!)
        let text = (first.string ?? "") as NSString, place = text.range(of: "[1]")
        let link = PDFAnnotation(bounds: first.selection(for: NSRange(location: place.location + 1, length: 1))!.bounds(for: first), forType: .link, withProperties: nil)
        link.action = PDFActionGoTo(destination: PDFDestination(page: second, at: CGPoint(x: 58, y: 682)))
        first.addAnnotation(link)
        return document
    }

    public static func rivers() -> PDFDocument {
        pdf([[(60, 720, "How Rivers Round the Stones They Carry"), (60, 690, "Emil Flint"), (60, 650, "A stone that travels far becomes smooth. We followed forty of them for a year.")]], size: 11, title: 19)
    }
}
