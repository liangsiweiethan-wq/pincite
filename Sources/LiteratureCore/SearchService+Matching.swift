import Foundation

// MARK: - SearchService 文本匹配、词路分支、摘要切片与零命中归因

extension SearchService {

    /// Builds a ±context snippet from the original page text (verbatim, with
    /// ellipses marking truncation). Offsets are UTF-16 based.
    public static func snippet(in original: String, around ranges: [Range<Int>], context: Int = 40) -> String {
        guard let window = snippetWindow(in: original, around: ranges, context: context) else { return "" }
        let sliceStart = String.Index(utf16Offset: window.window.lowerBound, in: original)
        let sliceEnd = String.Index(utf16Offset: window.window.upperBound, in: original)
        return (window.ellipsisPrefix ? "…" : "") + String(original[sliceStart..<sliceEnd])
            + (window.ellipsisSuffix ? "…" : "")
    }

    /// snippet 窗口计算与 `snippet(in:around:)` 解耦的纯函数版
    /// （高亮组装需要「原文坐标＋窗口＋省略号位」三元组，供 UI 层把
    /// matches[].originalUTF16Range 平移进 snippet 坐标系着色——渲染层
    /// 零猜测）。窗口/省略号逻辑与 snippet 逐字节同源（snippet 即改由
    /// 本函数派生，单一事实路径）。匹配整页原文之外的 range 一律返回 nil
    /// （调用方降级为无高亮纯文本）。
    public static func snippetWindow(in original: String, around ranges: [Range<Int>],
                                     context: Int = 40) -> (window: Range<Int>, ellipsisPrefix: Bool, ellipsisSuffix: Bool)? {
        guard ranges.allSatisfy({ !$0.isEmpty }),
              let first = ranges.min(by: { $0.lowerBound < $1.lowerBound }),
              let last = ranges.max(by: { $0.upperBound < $1.upperBound }) else { return nil }
        let total = original.utf16.count
        guard total > 0,
              first.lowerBound >= 0, last.upperBound <= total, first.lowerBound <= last.upperBound else { return nil }
        let padding = max(0, context)
        let start = first.lowerBound - min(first.lowerBound, padding)
        let end = last.upperBound + min(total - last.upperBound, padding)
        // Arithmetic is in UTF-16 units, but cutting a grapheme can truncate a
        // combining mark, a surrogate pair or a joined emoji. Expand only the
        // display window, never the stored match coordinates.
        let units = original.utf16
        var left = units.index(units.startIndex, offsetBy: start)
        var right = units.index(units.startIndex, offsetBy: end)
        while left.samePosition(in: original) == nil { units.formIndex(before: &left) }
        while right.samePosition(in: original) == nil { units.formIndex(after: &right) }
        let window = left.utf16Offset(in: original)..<right.utf16Offset(in: original)
        return (window, window.lowerBound > 0, window.upperBound < total)
    }

    /// 词路分支：候选+计数一体（FTS5 MATCH doclist 单趟）→ policy/filter/
    /// 书域在线校验 → round-robin Top-K → 仅 Top-K 物化＋wordMatches 词边界
    /// 验证。与常规路径的语义分界：
    ///   · 计数=拉丁词级（token 语义，CountCaliber.wordLevel 如实透传）；
    ///   · 候选≈真值（无 bigram 假候选税，不经 2MB 门槛/无 LIKE 下推必要）；
    func searchDetailedWordPath(terms: [String], options: SearchOptions,
                                diagnostics: inout QueryDiagnostics) throws -> SearchResult {
        diagnostics.countCaliber = .wordLevel
        let preparedTerms = terms.map { PreparedSearchTerm(term: $0) }
        // 多词项：quoteForFTS 包裹后按 FTS5 隐式 AND 连接（与现行
        // AND-of-terms 契约同形）。词路词项恒纯 [a-z0-9]+（路由保证），
        // 引号内即单 token 字符串，FTS5 词组语义=整 token 序列恰配。
        let wordQuery = terms.map { quoteForFTS($0) }.joined(separator: " ")
        let __tQuery = Date()
        let candidateRowIDs = try store.wordPathCandidateRowIDs(match: wordQuery)
        diagnostics.intersectionCount = candidateRowIDs.count
        diagnostics.queryMs = Date().timeIntervalSince(__tQuery) * 1000

        // 计数+骨架同一单趟（rowid ASC）：book_id 取自常驻 rowidToBookIDCache
        // （零 DB 读）；per-book policy 判定缓存 policyVerdicts；filter probe
        // 用 allBooksCache。ocr.sourced 不参与计数（与常规路径同则——sourcing
        // 只标注来源，不过滤页；展示行的 OCR 标注在下方 pairingCache 段）。
        let __t0 = Date()
        let mapping = try store.rowidToBookIDMappingCached()
        let allBooksMap = (try? store.allBooksCached()) ?? [:]
        var policyVerdicts: [String: Bool] = [:]
        var accepted: [Int64] = []
        accepted.reserveCapacity(min(candidateRowIDs.count, 65536))
        let bookScope = options.filter?.bookIDEquals
        for rowid in candidateRowIDs {
            guard let bid = mapping[rowid] else { continue }
            if let bookScope, bid != bookScope { continue }   // 书域在流内收窄
            guard let book = allBooksMap[bid] else { continue }
            if let policy {
                let allowed = policyVerdicts[bid] ?? {
                    let ok = policy.allowsBook(realPath: book.realPath, rootPath: book.rootPath, bookID: book.id)
                    policyVerdicts[bid] = ok
                    return ok
                }()
                guard allowed else { continue }
            }
            if toolbookExcluded(category: book.contentCategory, filter: options.filter) { continue }
            if let filter = options.filter, filter.isActive {
                // probe 字段全部来自书行。allows 只读 author/version/language/
                // bookID/filePath（＋sourceDomain）——页级字段（physicalPage/
                // label/printedPage/source）恒不被读取，与常规路径逐字段同值。
                let probe = SearchHit(bookID: bid, filePath: book.realPath, fileName: book.fileName,
                                      fingerprint: book.fingerprint, physicalPage: 1, pageLabel: nil,
                                      printedPage: nil, pageCount: book.pageCount, title: book.title,
                                      author: book.author, version: book.version, language: book.language,
                                      matches: [], snippet: "", source: "native",
                                      ocrFilePath: nil, ocrPage: nil, ocrFingerprint: nil)
                guard filter.allows(probe) else { continue }
            }
            accepted.append(rowid)
        }
        let total = accepted.count
        if ProcessInfo.processInfo.environment["LITERATURESEARCH_SEARCH_TRACE"] == "1" {
            FileHandle.standardError.write(Data(
                "[searchDetailed-word] terms=\(terms) candidates=\(candidateRowIDs.count) accepted=\(total) queryMs=\(diagnostics.queryMs)\n".utf8))
        }
        guard total > 0 else {
            diagnostics.totalPageMatches = 0
            diagnostics.materializeMs = Date().timeIntervalSince(__t0) * 1000
            return SearchResult(hits: [], totalPageMatches: 0, truncated: false,
                                zeroHitExplanation: zeroHitExplanation(terms: terms, countCaliber: .wordLevel),
                                countCaliber: .wordLevel)
        }

        // Top-K 切片：roundRobinByBook 复用既有函数（书首现序/书内升序/
        // 每书配额轮转语义零改动）。骨架是选择脚手架：轮转只读 bookID；
        // physicalPage 以接受序占位（下标+1 双射，供 scaffold→rowid 回查），
        // 绝不进入输出——展示行字段全部来自下方 lightPages＋pages 全量物化。
        var scaffolds: [SearchHit] = []
        scaffolds.reserveCapacity(accepted.count)
        for (i, rowid) in accepted.enumerated() {
            guard let bid = mapping[rowid], let book = allBooksMap[bid] else { continue }
            scaffolds.append(SearchHit(bookID: bid, filePath: book.realPath, fileName: book.fileName,
                                       fingerprint: book.fingerprint, physicalPage: i + 1, pageLabel: nil,
                                       printedPage: nil, pageCount: book.pageCount, title: book.title,
                                       author: book.author, version: book.version, language: book.language,
                                       matches: [], snippet: "", source: "native",
                                       ocrFilePath: nil, ocrPage: nil, ocrFingerprint: nil))
        }
        let sliceScaffolds: [SearchHit]
        if let quota = options.perBookLimit, quota > 0 {
            sliceScaffolds = Self.roundRobinByBook(scaffolds, perBookLimit: quota, limit: options.limit)
        } else {
            sliceScaffolds = Array(scaffolds.prefix(options.limit))
        }
        // 保持 round-robin 输出序（与常规路径 hits 序语义一致：书首现序×
        // 每书配额轮转）；scaffold.physicalPage=接受序下标+1 的双射供回查。
        let selectedRowIDs = sliceScaffolds.map { accepted[$0.physicalPage - 1] }
        // 分界线以下只对 Top-K 展示行做字符级工作：真实轻元数据（页码/标签/
        // 印刷页码）→ 全量物化 → wordMatches 词边界验证与 matches 定位。
        let selectedIDStrings = selectedRowIDs.map { String($0) }
        let lightRows = try store.lightPages(rowIDs: selectedIDStrings)
        let fullRows = try resolvedTextSource.pages(rowIDs: selectedIDStrings)
        diagnostics.materializeMs = Date().timeIntervalSince(__t0) * 1000
        diagnostics.pagesLoaded = fullRows.count

        let __tVerify = Date()
        // 展示骨架（真实元数据）＋Stage2 精确配对：与常规路径同构
        //（book 缓存＋pairing 缓存＋pairStage2Rows 按 (bookID,page) 主键配对，
        // 并发写入时按稳定主键配对。

        var bookCache: [String: IndexStore.BookRow] = [:]
        var pairingCache: [String: (sourced: Set<Int>, map: [Int: Int], path: String?, fp: String?)] = [:]
        func pairing(for book: IndexStore.BookRow) -> (sourced: Set<Int>, map: [Int: Int], path: String?, fp: String?) {
            if let cached = pairingCache[book.id] { return cached }
            guard let info = try? store.ocrPairing(bookID: book.id) else {
                let empty = (Set<Int>(), [Int: Int](), nil as String?, nil as String?)
                pairingCache[book.id] = empty
                return empty
            }
            let value = (info.ocrSourcedPages, info.ocrPages, info.ocrRealPath, info.ocrFingerprint)
            pairingCache[book.id] = value
            return value
        }
        var displaySkeletons: [SearchHit] = []
        displaySkeletons.reserveCapacity(lightRows.count)
        for page in lightRows {
            guard let book: IndexStore.BookRow = {
                if let cached = bookCache[page.bookID] { return cached }
                let fetched = try? store.book(byID: page.bookID)
                bookCache[page.bookID] = fetched
                return fetched
            }() else { continue }
            let ocr = pairing(for: book)
            let isOCR = ocr.sourced.contains(page.pageNumber)
            displaySkeletons.append(SearchHit(
                bookID: page.bookID, filePath: book.realPath, fileName: book.fileName,
                fingerprint: book.fingerprint, physicalPage: page.pageNumber,
                pageLabel: page.label, printedPage: page.printedPage, pageCount: book.pageCount,
                title: book.title, author: book.author, version: book.version, language: book.language,
                matches: [], snippet: "",
                source: isOCR ? "ocr" : "native",
                ocrFilePath: isOCR ? ocr.path : nil,
                ocrPage: isOCR ? ocr.map[page.pageNumber] : nil,
                ocrFingerprint: isOCR ? ocr.fp : nil))
        }
        var hits: [SearchHit] = []
        hits.reserveCapacity(fullRows.count)
        for (sk, page) in Self.pairStage2Rows(skeletons: displaySkeletons, fullRows: fullRows) {
            let pageNormBytes = Array(page.textNorm.utf8)
            // 词边界验证与 matches 定位（替代 firstRange 全页扫描的判定层；
            // 每词项全量报告，与 utf8Matches 同一坐标映射链）。
            var matches: [SearchHit.TermMatch] = []
            for prepared in preparedTerms {
                matches.append(contentsOf: Self.wordMatches(page: page, pageNormBytes: pageNormBytes,
                                                            preparedTerm: prepared))
            }
            guard !matches.isEmpty else { continue }
            hits.append(SearchHit(
                bookID: sk.bookID,
                filePath: sk.filePath,
                fileName: sk.fileName,
                fingerprint: sk.fingerprint,
                physicalPage: page.pageNumber,
                pageLabel: page.label,
                printedPage: page.printedPage,
                pageCount: sk.pageCount,
                title: sk.title,
                author: sk.author,
                version: sk.version,
                language: sk.language,
                matches: matches,
                snippet: Self.snippet(in: page.textOriginal, around: matches.map(\.originalUTF16Range)),
                source: sk.source,
                ocrFilePath: sk.ocrFilePath,
                ocrPage: sk.ocrPage,
                ocrFingerprint: sk.ocrFingerprint))
        }
        diagnostics.verifyMs = Date().timeIntervalSince(__tVerify) * 1000
        let truncated = total > options.limit
        diagnostics.totalPageMatches = total
        diagnostics.truncated = truncated
        SearchPhaseTiming.recordSearch(.init(
            queryMs: diagnostics.queryMs,
            materializeMs: diagnostics.materializeMs,
            verifyMs: diagnostics.verifyMs,
            candidates: candidateRowIDs.count,
            pagesLoaded: fullRows.count,
            totalPageMatches: total,
            lightRowsScanned: lightRows.count,
            pagesFullyMaterialized: fullRows.count))
        return SearchResult(
            hits: hits,
            totalPageMatches: total,
            truncated: truncated,
            zeroHitExplanation: total == 0
                ? zeroHitExplanation(terms: terms, countCaliber: .wordLevel) : recordZeroHintSkip(),
            countCaliber: .wordLevel)
    }

    // MARK: Zero-hit explanation (internal workhorse)

    /// 零命中诊断＋第五相计时：searchDetailed 的字符级／词路／语法层三条
    /// 零命中出口统一走这里，语义＝直接调 explainZeroHit，只多做一次 Date
    /// 打点并把差值交给 SearchPhaseTiming.recordZeroHint（探针只在激活时写
    /// stderr，stdout 零改动——不改变既有输出）。
    func zeroHitExplanation(terms: [String],
                            countCaliber: CountCaliber = .characterLevel) -> ZeroHitExplanation {
        let t0 = Date()
        let explanation = explainZeroHit(terms: terms, countCaliber: countCaliber)
        SearchPhaseTiming.recordZeroHint(ms: Date().timeIntervalSince(t0) * 1000)
        return explanation
    }

    /// 非零命中出口：该查询没走第五相，如实记 0.0（进程内计数，零写库；
    /// 见 recordZeroHint 注释）。返回恒 nil，供
    /// `total == 0 ? zeroHitExplanation(…): recordZeroHintSkip` 直接使用。
    @discardableResult
    func recordZeroHintSkip() -> ZeroHitExplanation? {
        SearchPhaseTiming.recordZeroHint(ms: 0)
        return nil
    }

    /// Classifies every indexed book against a zero-hit outcome. Categories:
    ///   - noTextLayer: every indexed page of the book is textless — search
    ///     cannot reach this book at all; this tool performs no OCR, so the
    ///     honest statement is "不可检索（无文字层，未OCR）", never "OCR 完成".
    ///     (After a stale pairing is purged the book lands back here.)
    ///   - termNotMatched: the book has text pages and the terms simply do not
    ///     occur on any of them.
    ///   - excludedByPolicy: query-time policy excludes the book entirely.
    ///   - notAssessable: error book or no page rows.
    func explainZeroHit(terms: [String], countCaliber: CountCaliber = .characterLevel) -> ZeroHitExplanation {
        var explanations: [ZeroHitExplanation.BookExplanation] = []
        let stats = (try? store.perBookPageStats()) ?? []
        let statByID = Dictionary(stats.map { ($0.bookID, $0) }, uniquingKeysWith: { a, _ in a })
        let books = (try? store.allBooks()) ?? []

        for book in books {
            let stat = statByID[book.id]
            let indexedPages = stat?.indexedPages ?? 0
            let pagesWithText = stat?.pagesWithText ?? 0
            let reason: ZeroHitExplanation.BookReason
            if book.status != "ok" || indexedPages == 0 {
                reason = .notAssessable
            } else if let policy,
                      !policy.allowsBook(realPath: book.realPath, rootPath: book.rootPath, bookID: book.id) {
                reason = .excludedByPolicy
            } else if pagesWithText == 0 {
                reason = .noTextLayer
            } else {
                reason = .termNotMatched
            }
            explanations.append(ZeroHitExplanation.BookExplanation(
                bookID: book.id, fileName: book.fileName,
                indexedPages: indexedPages, pagesWithText: pagesWithText, reason: reason))
        }

        let noText = explanations.filter { $0.reason == .noTextLayer }.count
        let missed = explanations.filter { $0.reason == .termNotMatched }.count
        let excluded = explanations.filter { $0.reason == .excludedByPolicy }.count
        var parts: [String] = []
        if noText > 0 { parts.append("\(noText) 本无文字层（未OCR，不可检索）") }
        if missed > 0 { parts.append("\(missed) 本有文字层但词未命中") }
        if excluded > 0 { parts.append("\(excluded) 本被排除策略过滤") }
        if parts.isEmpty { parts.append("索引中无可评估书目") }
        var summary = "0 命中：" + parts.joined(separator: "；")
        if countCaliber == .wordLevel {
            summary += "；词级基准：整词匹配，词内片段（如 copyrights 中的 rights）不计入，" +
                "零命中可能因变位/复数形式，可用语法层通配"
        }
        return ZeroHitExplanation(books: explanations, summary: summary)
    }

    /// Fast byte-level search: returns first index of needle in haystack starting from `from`.
    static func firstRange(_ haystack: [UInt8], _ needle: [UInt8], from: Int) -> Int? {
        if needle.isEmpty || haystack.count < needle.count { return nil }
        var i = max(from, 0)
        let last = haystack.count - needle.count
        let first = needle[0]
        while i <= last {
            if haystack[i] == first {
                var j = 1
                while j < needle.count && haystack[i + j] == needle[j] { j += 1 }
                if j == needle.count { return i }
            }
            i += 1
        }
        return nil
    }

    /// Safe rollback to UTF-8 code point boundary if pointing at a continuation byte (b & 0xC0 == 0x80).
    static func utf8CodePointBoundary(in bytes: [UInt8], at offset: Int) -> Int {
        var i = min(max(offset, 0), bytes.count)
        while i > 0 && i < bytes.count && (bytes[i] & 0xC0) == 0x80 {
            i -= 1
        }
        return i
    }

    /// Legacy match implementation using String.range(of:), kept for parity assertion testing.
    static func legacyMatches(page: IndexStore.PageRow, terms: [String]) -> [SearchHit.TermMatch] {
        let preparedTerms = terms.map { normalizeForSearch($0) }
        var matches: [SearchHit.TermMatch] = []
        for (term, termNormalized) in zip(terms, preparedTerms) {
            var searchStart = page.textNorm.startIndex
            while searchStart < page.textNorm.endIndex,
                  let range = page.textNorm.range(of: termNormalized.text, range: searchStart..<page.textNorm.endIndex) {
                guard let originalRange = page.normalizedOriginalRange(normalizedRange: range) else { break }
                let originalCount = page.textOriginal.utf16.count
                guard originalRange.lowerBound >= 0, originalRange.upperBound <= originalCount else { break }
                let startIdx = String.Index(utf16Offset: originalRange.lowerBound, in: page.textOriginal)
                let endIdx = String.Index(utf16Offset: originalRange.upperBound, in: page.textOriginal)
                let displayTerm = String(page.textOriginal[startIdx..<endIdx])
                matches.append(SearchHit.TermMatch(term: term, displayTerm: displayTerm, originalUTF16Range: originalRange))
                searchStart = range.upperBound
            }
        }
        return matches
    }

    /// UTF-8 byte-level match implementation for a single page row.
    static func utf8Matches(page: IndexStore.PageRow, pageNormBytes: [UInt8], preparedTerms: [PreparedSearchTerm]) -> [SearchHit.TermMatch] {
        var matches: [SearchHit.TermMatch] = []
        let u8View = page.textNorm.utf8

        for prepared in preparedTerms {
            guard !prepared.utf8Bytes.isEmpty else { continue }
            var from = 0
            var lastU8Offset = 0
            var lastU8Index = u8View.startIndex

            while let s = firstRange(pageNormBytes, prepared.utf8Bytes, from: from) {
                let e = s + prepared.utf8Bytes.count
                let safeS = utf8CodePointBoundary(in: pageNormBytes, at: s)
                let safeE = utf8CodePointBoundary(in: pageNormBytes, at: e)

                let u8Start: String.UTF8View.Index
                if safeS >= lastU8Offset {
                    u8Start = u8View.index(lastU8Index, offsetBy: safeS - lastU8Offset)
                } else {
                    u8Start = u8View.index(u8View.startIndex, offsetBy: safeS)
                }
                lastU8Offset = safeS
                lastU8Index = u8Start

                let u8End: String.UTF8View.Index
                if safeE >= lastU8Offset {
                    u8End = u8View.index(lastU8Index, offsetBy: safeE - lastU8Offset)
                } else {
                    u8End = u8View.index(u8View.startIndex, offsetBy: safeE)
                }
                lastU8Offset = safeE
                lastU8Index = u8End

                guard let strStart = String.Index(u8Start, within: page.textNorm),
                      let strEnd = String.Index(u8End, within: page.textNorm),
                      strStart < strEnd else {
                    from = e
                    continue
                }

                guard let originalRange = page.normalizedOriginalRange(normalizedRange: strStart..<strEnd) else {
                    break
                }
                let originalCount = page.textOriginal.utf16.count
                guard originalRange.lowerBound >= 0, originalRange.upperBound <= originalCount else {
                    break
                }
                let startIdx = String.Index(utf16Offset: originalRange.lowerBound, in: page.textOriginal)
                let endIdx = String.Index(utf16Offset: originalRange.upperBound, in: page.textOriginal)
                let displayTerm = String(page.textOriginal[startIdx..<endIdx])
                matches.append(SearchHit.TermMatch(term: prepared.term, displayTerm: displayTerm, originalUTF16Range: originalRange))
                from = e
            }
        }
        return matches
    }

    /// Convenience wrapper for testing / ad-hoc matching.
    static func utf8Matches(page: IndexStore.PageRow, terms: [String]) -> [SearchHit.TermMatch] {
        let prepared = terms.map { PreparedSearchTerm(term: $0) }
        let pageBytes = Array(page.textNorm.utf8)
        return utf8Matches(page: page, pageNormBytes: pageBytes, preparedTerms: prepared)
    }

    // MARK: - 词边界验证

    /// 词路 matches 的域类型（TermMatch，含 term、displayTerm、originalUTF16Range 三元组）。
    typealias MatchRange = SearchHit.TermMatch

    /// ASCII [a-z0-9] 字节判定（词边界与投影共用基准；大写不属之——
    /// text_norm 契约已小写，若上游违约则按分隔符处理，fail-closed 不产假命中）。
    private static func isLatinTokenByte(_ b: UInt8) -> Bool {
        (b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39)
    }

    /// 词边界验证：子串出现处左右邻字节均非 [a-z0-9]（含首尾、CJK、标点）
    /// 才算词命中。与「text_latin 投影 + unicode61」的 token 语义同构：
    /// token 集 = text_norm 中极大 [a-z0-9]+ 串；needle 纯 [a-z0-9] 时
    /// 「needle 恰为极大串」⟺「出现处左右邻非 [a-z0-9]」。UTF-8 安全性：
    /// 非 ASCII 字节（CJK/变音符残留）恒 ≥0x80，与 [a-z0-9] 字节域无交集，
    /// 逐字节判定不裂码位。返回该页该词项的全部词命中（左→右全量报告，
    /// 纯函数；坐标映射与 utf8Matches 同一链路）。
    static func wordMatches(page: IndexStore.PageRow, pageNormBytes: [UInt8],
                            preparedTerm: PreparedSearchTerm) -> [MatchRange] {
        var matches: [MatchRange] = []
        let needle = preparedTerm.utf8Bytes
        guard !needle.isEmpty, pageNormBytes.count >= needle.count else { return matches }
        let u8 = page.textNorm.utf8
        var from = 0
        let last = pageNormBytes.count - needle.count
        while let s = firstRange(pageNormBytes, needle, from: from), s <= last {
            from = s + needle.count
            let e = s + needle.count
            let leftOK = s == 0 || !isLatinTokenByte(pageNormBytes[s - 1])
            let rightOK = e >= pageNormBytes.count || !isLatinTokenByte(pageNormBytes[e])
            guard leftOK, rightOK else { continue }
            // 出现处为纯 ASCII 字节 ⇒ 恒在码位边界（防御性回退与 utf8Matches 同款）。
            let safeS = utf8CodePointBoundary(in: pageNormBytes, at: s)
            let safeE = utf8CodePointBoundary(in: pageNormBytes, at: e)
            guard let strStart = String.Index(u8.index(u8.startIndex, offsetBy: safeS), within: page.textNorm),
                  let strEnd = String.Index(u8.index(u8.startIndex, offsetBy: safeE), within: page.textNorm),
                  strStart < strEnd else { continue }
            guard let originalRange = page.normalizedOriginalRange(normalizedRange: strStart..<strEnd) else { continue }
            let originalCount = page.textOriginal.utf16.count
            guard originalRange.lowerBound >= 0, originalRange.upperBound <= originalCount else { continue }
            let startIdx = String.Index(utf16Offset: originalRange.lowerBound, in: page.textOriginal)
            let endIdx = String.Index(utf16Offset: originalRange.upperBound, in: page.textOriginal)
            let displayTerm = String(page.textOriginal[startIdx..<endIdx])
            matches.append(SearchHit.TermMatch(term: preparedTerm.term, displayTerm: displayTerm,
                                               originalUTF16Range: originalRange))
        }
        return matches
    }
}
