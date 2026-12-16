import Foundation
import PDFKit
@testable import LiteratureCore
import LiteratureSearchUI

// Invented PDFs only. No system clipboard, live library, network or accounts.
enum VerifiedQuoteSuite {
    private static let book = "b1234567890abcdef1234"

    private static func capture(_ file: URL, pageNumber: Int = 1, needle: String) throws -> VerifiedQuote {
        let fp = try Fingerprint.sha256Hex(ofFileAt: file)
        let document = try expectNotNil(PDFDocument(url: file))
        let page = try expectNotNil(document.page(at: pageNumber - 1))
        let text = try expectNotNil(page.string)
        let range = (text as NSString).range(of: needle, options: [.backwards, .literal])
        try expectNotEqual(range.location, NSNotFound)
        let selection = try expectNotNil(page.selection(for: range))
        let target = try VerifiedQuote.capture(selection, in: document, bookID: book, fingerprint: fp)
        let quote = try VerifiedQuote.read(target, original: file, fingerprint: fp)
        try expectEqual(quote.exact, needle)
        try expectEqual(quote.target.range, range.location..<(range.location + range.length))
        return quote
    }

    static var tests: [TestDesc] {
        [
            TestDesc(suite: "VerifiedQuote", name: "secondOccurrenceLinksToExactSelection") {
                let dir = Fixtures.makeTempDir("verified-repeat")
                defer { Fixtures.cleanup(dir) }
                let file = Fixtures.makePDF(pages: [
                    .init(lines: ["Cover"]),
                    .init(lines: ["First lantern. Second lantern. End."])
                ], in: dir, named: "synthetic-repeat.pdf")
                let quote = try capture(file, pageNumber: 2, needle: "lantern")
                try expectTrue(quote.prefix.hasSuffix("Second "))
                try expectTrue(quote.suffix.hasPrefix(". End."))
                try expectNil(quote.pageLabel)
                try expectEqual(quote.target.page, 2)
                let link = try expectNotNil(DeepLink.parse(quote.url))
                try expectEqual(link, .passage(quote.target))
                try expectFalse(quote.url.absoluteString.contains("lantern"))
                try expectFalse(quote.url.absoluteString.contains(file.lastPathComponent))
                try expectFalse(quote.url.absoluteString.contains(quote.fingerprint))
                try expectEqual(try Fingerprint.sha256Hex(ofFileAt: file), quote.fingerprint)
            },
            TestDesc(suite: "VerifiedQuote", name: "verbatimNotWordExpandedOrWhitespaceFolded") {
                let dir = Fixtures.makeTempDir("verified-fragment")
                defer { Fixtures.cleanup(dir) }
                let file = Fixtures.makePDF(pages: [.init(lines: ["Underwater lantern.", "Second line."])],
                                            in: dir, named: "synthetic-lines.pdf")
                let fragment = try capture(file, needle: "water")
                try expectEqual(fragment.prefix, "Under")
                let multiline = try capture(file, needle: "lantern.\nSecond")
                try expectEqual(multiline.prefix, "Underwater ")
                try expectEqual(multiline.suffix, " line.")
            },
            TestDesc(suite: "VerifiedQuote", name: "boundedChineseContextPreservesQualification") {
                let dir = Fixtures.makeTempDir("verified-zh")
                defer { Fixtures.cleanup(dir) }
                let bookText = String(repeating: "甲", count: 34)
                let file = Fixtures.makePDF(pages: [.init(lines: [bookText, "只在晴天开灯。", bookText])],
                                            in: dir, named: "synthetic-zh.pdf")
                let quote = try capture(file, needle: "只在晴天开灯。")
                try expectEqual(quote.prefix.count, VerifiedQuote.contextLength)
                try expectEqual(quote.suffix.count, VerifiedQuote.contextLength)
            },
            TestDesc(suite: "VerifiedQuote", name: "pageLabelAndPrintedAreIndependent") {
                let dir = Fixtures.makeTempDir("verified-label")
                defer { Fixtures.cleanup(dir) }
                let file = dir.appendingPathComponent("synthetic-label.pdf")
                try SyntheticPDFMaker.writeLabeledPDF(
                    pages: [.init(text: "Cover"), .init(text: "blue star")],
                    labelRules: [(0, "", "r", 1)], to: file)
                let quote = try capture(file, pageNumber: 2, needle: "blue star")
                try expectEqual(quote.pageLabel, "ii")
                let text = L10n.verifiedQuote(exact: quote.exact, prefix: quote.prefix, suffix: quote.suffix,
                                               title: nil, fileName: file.path, physical: quote.target.page,
                                               label: quote.pageLabel, printed: 14, link: quote.url)
                try expectTrue(text.contains("PDF 物理页 2 · PDF 页标签 ii · 印刷页（已登记）14"))
                try expectTrue(text.contains(file.lastPathComponent))
                try expectFalse(text.contains(dir.path))
                try expectTrue(text.hasSuffix(quote.url.absoluteString))
                try expectFalse(text.contains("前文："))
                try expectFalse(text.contains("后文："))
            },
            TestDesc(suite: "VerifiedQuote", name: "noPageEvidenceDoesNotInventNumbers") {
                let text = L10n.verifiedQuote(exact: "invented", prefix: "", suffix: "", title: "Book\nFour",
                                               fileName: "sample.pdf", physical: 12, label: nil, printed: 0,
                                               link: try expectNotNil(DeepLink.quote.build()))
                try expectTrue(text.contains("出处：Book Four"))
                try expectTrue(text.contains("PDF 物理页 12"))
                try expectTrue(text.contains(L10n.labelUnknown))
                try expectTrue(text.contains(L10n.printedPageUnknown))
            },
            TestDesc(suite: "VerifiedQuote", name: "staleFileOrChangedAnchorRefused") {
                let dir = Fixtures.makeTempDir("verified-stale")
                defer { Fixtures.cleanup(dir) }
                let file = Fixtures.makePDF(pages: [.init(lines: ["lamp lamp"])],
                                            in: dir, named: "synthetic-swap.pdf")
                let quote = try capture(file, needle: "lamp")
                let target = quote.target
                let earlier = try expectNotNil(DeepLink.Passage(doc: book, page: 1, start: 0, end: 4,
                                                                proof: target.proof))
                try expectThrows(try VerifiedQuote.read(earlier, original: file, fingerprint: quote.fingerprint))
                let invalid = try expectNotNil(DeepLink.Passage(doc: book, page: 1, start: 0, end: Int.max,
                                                                proof: target.proof))
                try expectThrows(try VerifiedQuote.read(invalid, original: file, fingerprint: quote.fingerprint))
                try SyntheticPDFMaker.write(pages: [.init(lines: ["fork lamp"])], to: file)
                try expectThrows(try VerifiedQuote.read(target, original: file, fingerprint: quote.fingerprint))
                let newFP = try Fingerprint.sha256Hex(ofFileAt: file)
                try expectThrows(try VerifiedQuote.read(target, original: file, fingerprint: newFP))
            },
            TestDesc(suite: "VerifiedQuote", name: "cannotMixMultiplePagesOrDocuments") {
                let dir = Fixtures.makeTempDir("verified-pages")
                defer { Fixtures.cleanup(dir) }
                let file = Fixtures.makePDF(pages: [.init(lines: ["First"]), .init(lines: ["Last"])],
                                            in: dir, named: "synthetic-pages.pdf")
                let doc = try expectNotNil(PDFDocument(url: file))
                let other = try expectNotNil(PDFDocument(url: file))
                let page = try expectNotNil(doc.page(at: 0))
                let first = try expectNotNil(page.selection(for: NSRange(location: 0, length: 5)))
                let both = try expectNotNil(doc.selectionForEntireDocument)
                let fp = try Fingerprint.sha256Hex(ofFileAt: file)
                try expectThrows(try VerifiedQuote.capture(first, in: other, bookID: book, fingerprint: fp))
                try expectThrows(try VerifiedQuote.capture(both, in: doc, bookID: book, fingerprint: fp))
                try expectThrows(try VerifiedQuote.capture(first, in: doc, bookID: file.path, fingerprint: fp))
            },
            TestDesc(suite: "VerifiedQuote", name: "invalidUTF16OffsetsAndSilentEditsRefused") {
                func anchor(_ text: String, _ selected: String, _ start: Int, _ length: Int) throws -> DeepLink.Passage {
                    try VerifiedQuote.anchor(text: text, selected: selected,
                                             range: NSRange(location: start, length: length),
                                             bookID: book, page: 1, fingerprint: "a")
                }
                try expectThrows(try anchor("😀", "\u{FFFD}", 0, 1))
                try expectThrows(try anchor("e\u{301}x", "e", 0, 1))
                try expectThrows(try anchor("e\u{301}x", "é", 0, 2))
                try expectThrows(try anchor("只在晴天", "在晴天", 0, 4))
                try expectThrows(try anchor(" ", " ", 0, 1))
                try expectThrows(try anchor("x", "x", NSNotFound, 1))
                try expectThrows(try anchor("x", "x", 0, Int.max))
                let valid = try anchor("🌱e\u{301}x", "e\u{301}", 2, 2)
                try expectEqual(valid.range, 2..<4)
            },
            TestDesc(suite: "VerifiedQuote", name: "neverAppliesOriginalCoordinatesToOCR") {
                let dir = Fixtures.makeTempDir("verified-routing")
                defer { Fixtures.cleanup(dir) }
                let file = Fixtures.makePDF(pages: [.init(lines: ["Synthetic lantern"])],
                                            in: dir, named: "synthetic-router.pdf")
                let quote = try capture(file, needle: "lantern")
                var hit = SearchHit(bookID: book, filePath: file.path, fileName: file.lastPathComponent,
                                    fingerprint: quote.fingerprint, physicalPage: 1, pageLabel: nil,
                                    printedPage: nil, pageCount: 1, title: nil, author: nil,
                                    version: nil, language: nil, matches: [], snippet: "")
                hit = HitRouterSuite.ocrVariant(of: hit, ocrPage: 42)
                let routed = try expectNotNil(HitRouter.passageHit(for: hit, quote: quote))
                let spec = try expectNotNil(HitRouter.primaryOpenSpec(for: routed))
                try expectEqual(spec.fileURL.path, file.path)
                try expectEqual(spec.physicalPage, 1)
                try expectEqual(spec.highlightRanges, [quote.target.range])
                try expectFalse(spec.showsOCRText)
                try expectNil(routed.ocrPage)
                hit.physicalPage = 2
                try expectNil(HitRouter.passageHit(for: hit, quote: quote))
                hit.physicalPage = 1
                hit.fingerprint = "changed"
                try expectNil(HitRouter.passageHit(for: hit, quote: quote))
            }
        ]
    }
}
