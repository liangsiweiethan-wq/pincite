import Foundation
import PDFKit

/// Read-only evidence, tied to the original PDF and *its* UTF-16 text.
///
/// A link stores only opaque coordinates and a checksum, never the selected
/// text, context, title or path. This is drift detection, not a signature.
public struct VerifiedQuote: Sendable {
    public let fingerprint: String
    public let exact: String
    public let prefix: String
    public let suffix: String
    public let pageLabel: String?
    public let target: DeepLink.Passage
    public let url: URL
    public static let contextLength = 32

    public enum Failure: Error {
        case invalidSelection, changedSource, changedText
    }

    /// Take a snapshot of the PDFKit selection on the reader's thread.
    /// Never use a "find first", snippet, expanded word, or normalized match.
    public static func capture(_ selection: PDFSelection, in document: PDFDocument,
                               bookID: String, fingerprint: String) throws -> DeepLink.Passage {
        guard selection.pages.count == 1, let page = selection.pages.first,
              page.document === document, selection.numberOfTextRanges(on: page) == 1,
              let selected = selection.string, let text = page.string else { throw Failure.invalidSelection }
        let index = document.index(for: page)
        guard index >= 0, index < document.pageCount else { throw Failure.invalidSelection }
        var range = selection.range(at: 0, on: page)
        // PDFKit can include an unselected final line break in its range
        // while leaving it out of selection.string. Only shorten that suffix
        // at this very offset; never trim real selected text or search again.
        let count = selected.utf16.count
        if range.location >= 0, range.location < text.utf16.count,
           range.length <= text.utf16.count - range.location, range.length > count,
           let whole = Range(range, in: text) {
            let suffix = text[whole].utf16.dropFirst(count)
            if suffix.elementsEqual([10]) || suffix.elementsEqual([13]) || suffix.elementsEqual([13, 10]) {
                range.length = count
            }
        }
        return try anchor(text: text, selected: selected, range: range,
                          bookID: bookID, page: index + 1, fingerprint: fingerprint)
    }

    static func anchor(text: String, selected: String, range: NSRange, bookID: String,
                       page: Int, fingerprint: String) throws -> DeepLink.Passage {
        let length = text.utf16.count
        guard range.location >= 0, range.location < length,
              range.length > 0, range.length <= length - range.location,
              let slice = Range(range, in: text),
              slice.lowerBound.samePosition(in: text) != nil, slice.upperBound.samePosition(in: text) != nil,
              text[slice].utf8.elementsEqual(selected.utf8),
              !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw Failure.invalidSelection }
        // Bind the page text too: a PDFKit extraction change can move a
        // repeated phrase even though the file bytes haven't changed.
        let header = "pincite:1\n\(bookID)\n\(fingerprint)\n\(page)\n\(range.location):\(range.length)\n"
        let proof = Fingerprint.sha256Hex(of: Data((header + text).utf8))
        guard let target = DeepLink.Passage(doc: bookID, page: page, start: range.location,
                                            end: range.location + range.length, proof: proof)
        else { throw Failure.invalidSelection }
        return target
    }

    /// Call off the main thread. Re-open the original; never trust a cached
    /// selection or an index excerpt. Both copy and re-open use this path.
    public static func read(_ target: DeepLink.Passage, original: URL,
                            fingerprint: String) throws -> VerifiedQuote {
        guard original.isFileURL,
              let document = PDFDocument(url: original),
              let hash = try? Fingerprint.sha256Hex(ofFileAt: original), hash == fingerprint
        else { throw Failure.changedSource }
        let range = NSRange(target.range)
        guard target.page <= document.pageCount, let page = document.page(at: target.page - 1),
              let text = page.string, target.range.upperBound <= text.utf16.count,
              let bounds = Range(range, in: text),
              let selection = page.selection(for: range),
              let verified = try? capture(selection, in: document, bookID: target.doc, fingerprint: hash),
              verified == target, let url = DeepLink.passage(target).build()
        else { throw Failure.changedText }
        let declared = PageLabelDeclaration.declaresPageLabels(fileURL: original)
        return VerifiedQuote(fingerprint: hash, exact: String(text[bounds]),
                             prefix: String(text[..<bounds.lowerBound].suffix(contextLength)),
                             suffix: String(text[bounds.upperBound...].prefix(contextLength)),
                             pageLabel: declared ? page.label : nil, target: target, url: url)
    }
}
