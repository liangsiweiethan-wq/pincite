import Foundation

// MARK: - Search over the index (never touches PDFs; bounds resolved lazily)

public final class SearchService {
    let store: IndexStore
    /// Optional policy re-check at QUERY time (not only at index time):
    /// hits whose book would now be excluded disappear from results.
    let policy: ExclusionPolicy?
    /// verify 阶段的页文本源配置（侧车源经 SearchServiceConfig.sidecar 显式注入才生效）。
    let searchConfig: SearchServiceConfig

    /// 最近一次查询的诊断数据（App 内调试面板读取）。
    public internal(set) var lastQueryDiagnostics: QueryDiagnostics?

    public init(store: IndexStore, policy: ExclusionPolicy? = nil,
                searchConfig: SearchServiceConfig = SearchServiceConfig()) {
        self.store = store
        self.policy = policy
        self.searchConfig = searchConfig
    }

    /// SearchEngine 协议 init 需求的精确形见证（Swift 对 init 见证要求参数
    /// 列表精确匹配——默认参不满足 init 需求，与方法的默认参规则不同）。
    /// 与指定构造器同体（缺省 config＝现路径）；既有两参调用点行为零变化。
    public convenience init(store: IndexStore, policy: ExclusionPolicy?) {
        self.init(store: store, policy: policy, searchConfig: SearchServiceConfig())
    }

    /// verify 相统一取页口（三路 verify 的唯一缝合点）：配置注入了文本源
    /// 走之，否则直通 `store.pages(rowIDs:)`＝现路径（逐字节同源）。
    var resolvedTextSource: PageTextSource {
        searchConfig.textSource ?? SQLitePageTextSource(store: store)
    }

    /// Convenience wrapper: hits only.
    public func search(_ rawQuery: String, options: SearchOptions = SearchOptions()) throws -> [SearchHit] {
        try searchDetailed(rawQuery, options: options).hits
    }

    /// Public zero-hit explainer (CLI/App): classify WHY a query matched
    /// nothing, per book. Honest categories only; OCR is never claimed.
    public func explainZeroHit(_ rawQuery: String) throws -> ZeroHitExplanation {
        let terms = splitQueryTerms(normalizeQuery(rawQuery))
        guard !terms.isEmpty else { throw SearchError.emptyQuery }
        return explainZeroHit(terms: terms)
    }

    func routeTerm(_ term: String) -> TermRoute {
        QuerySyntax.syntaxRoute(term: term, wftsReady: store.wftsReadyForWordPath())
    }

    /// Literal multi-term search: every whitespace-separated term must appear on
    /// the page; ALL occurrences per page are returned. Matching is literal
    /// (no regex, no FTS query syntax), after identical normalization on both sides.
    public func searchDetailed(_ rawQuery: String, options: SearchOptions = SearchOptions()) throws -> SearchResult {
        // 分派：查询串含任一语法字符才进语法层；
        // 其余查询走现行路径——本行以下代码对无语法查询逐字节不变。
        if QuerySyntax.hasSyntaxCharacter(rawQuery) {
            var diag: QueryDiagnostics? = QueryDiagnostics()
            diag?.normalizedQuery = normalizeQuery(rawQuery)
            let normQ = diag?.normalizedQuery ?? ""
            diag?.terms = splitQueryTerms(normQ)
            diag?.syntaxSummary = (try? QuerySyntax.parse(rawQuery).summary) ?? ""
            if let parsed = try? QuerySyntax.parse(rawQuery) {
                diag?.fieldOnlyQuery = parsed.freeTerms.isEmpty && !parsed.hasRegex
            }
            let result = try searchDetailedSyntax(rawQuery, options: options, diagnostics: &diag)
            diag?.totalPageMatches = result.totalPageMatches
            diag?.truncated = result.truncated
            lastQueryDiagnostics = diag
            return result
        }
        var diagnostics = QueryDiagnostics()
        diagnostics.normalizedQuery = normalizeQuery(rawQuery)
        diagnostics.terms = splitQueryTerms(diagnostics.normalizedQuery)
        defer { lastQueryDiagnostics = diagnostics }

        let normalizedQuery = normalizeQuery(rawQuery)
        let terms = splitQueryTerms(normalizedQuery)
        guard !terms.isEmpty else { throw SearchError.emptyQuery }

        let termRoutes = terms.map { routeTerm($0) }
        for (t, r) in zip(terms, termRoutes) { diagnostics.routedTerms[t] = r.routeName() }
        if termRoutes.allSatisfy({ $0 == .latinWordPath }) {
            return try searchDetailedWordPath(terms: terms, options: options, diagnostics: &diagnostics)
        }

        let candidate = try selectSearchCandidates(terms: terms, normalizedQuery: normalizedQuery, diagnostics: &diagnostics)
        guard let narrowed = try narrowSearchCandidates(candidate, options: options, diagnostics: &diagnostics) else {
            return SearchResult(hits: [], totalPageMatches: 0, truncated: false,
                                zeroHitExplanation: zeroHitExplanation(terms: terms))
        }
        let stage1 = try scanSearchStage1(narrowed: narrowed, terms: terms, options: options)
        return try materializeSearchStage2(stage1: stage1, terms: terms, options: options,
                                           candidateCount: candidate.count, diagnostics: &diagnostics)
    }

    /// 命中句 → 页/节上下文扩展（sioyek「命中→上下文」动线形态启发，
    /// 零代码采用）。查询期零写库；页行只读。页不存在返回 nil。
    public func contextExpansion(bookID: String, page: Int) throws -> PageContext? {
        guard page >= 1, let center = try store.page(bookID: bookID, pageNumber: page) else { return nil }
        func pageText(_ row: IndexStore.PageRow) -> PageContext.PageText {
            .init(bookID: row.bookID, pageNumber: row.pageNumber,
                  label: row.label, printedPage: row.printedPage, text: row.textOriginal)
        }
        let prev: PageContext.PageText? = page >= 2 ? (try store.page(bookID: bookID, pageNumber: page - 1)).map(pageText) : nil
        let next: PageContext.PageText? = (try store.page(bookID: bookID, pageNumber: page + 1)).map(pageText)
        // auto_toc：命中页所在节 = page ≤ 命中页的最后一个 entry。表未建
        // （老库/未重建目录）或该书无记录 → nil，如实显示「无目录」。
        let entries = (try? store.autoTOC(for: bookID)) ?? []
        let section = entries.last { $0.page <= page }
        return PageContext(prevPage: prev, page: pageText(center), nextPage: next,
                           sectionLabel: section?.label, sectionLevel: section?.level)
    }

    // MARK: - Citation Validation (AI response provenance verification)

    /// Verifies that a citation target remains valid in the current live index:
    /// 1. bookID 仍在库且状态 ok (book exists in store and book.status == "ok")
    /// 2. 页码 ≤ 页数 (1 <= page <= book.pageCount)
    /// 3. 指纹未漂移 (expectedFingerprint.isEmpty || book.fingerprint == expectedFingerprint)
    public func verifyCitation(bookID: String, page: Int, expectedFingerprint: String) throws -> Bool {
        guard let book = try store.book(byID: bookID) else { return false }
        guard book.status == "ok" else { return false }
        guard page >= 1 && page <= book.pageCount else { return false }
        guard expectedFingerprint.isEmpty || book.fingerprint == expectedFingerprint else { return false }
        return true
    }

    // MARK: - Smart Jump Citation Resolution

    /// Resolves a smart jump citation target across the library.
    /// For same-book jumps, returns the target page in currentBookID.
    /// For external citations, matches against allBooks (by title, author, year)
    /// and falls back to whole-library search for the best matching hit.
    public func resolveCitation(target: CitationTargetKind, currentBookID: String? = nil) throws -> CitationResolvedTarget? {
        switch target {
        case .sameBookPage(let page):
            guard let currentBookID, let book = try store.book(byID: currentBookID) else { return nil }
            let targetPage = min(max(1, page), max(1, book.pageCount))
            return CitationResolvedTarget(bookID: book.id, filePath: book.realPath, fileName: book.fileName,
                                          pageNumber: targetPage, title: book.title, author: book.author, snippet: "")
        case .externalCitation(let author, let title, let year, let page, let rawText):
            let allBooks = try store.allBooks()

            // 1. Exact or substring title match if title is given
            if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let normTitle = normalizeQuery(title)
                for book in allBooks {
                    let bookTitleNorm = normalizeQuery(book.title ?? book.fileName)
                    if bookTitleNorm.contains(normTitle) || normTitle.contains(bookTitleNorm) {
                        let p = page ?? 1
                        let targetPage = min(max(1, p), max(1, book.pageCount))
                        return CitationResolvedTarget(bookID: book.id, filePath: book.realPath, fileName: book.fileName,
                                                      pageNumber: targetPage, title: book.title, author: book.author, snippet: "")
                    }
                }
                // Fallback: search title in library
                if let hits = try? search(title, options: SearchOptions(limit: 5)), let top = hits.first {
                    let targetPage = page ?? top.physicalPage
                    return CitationResolvedTarget(bookID: top.bookID, filePath: top.filePath, fileName: top.fileName,
                                                  pageNumber: targetPage, title: top.title, author: top.author, snippet: top.snippet)
                }
            }

            // 2. Author match if author is given
            if let author, !author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let normAuthor = normalizeQuery(author)
                var authorCandidates: [IndexStore.BookRow] = []
                for book in allBooks {
                    let bookAuthorNorm = normalizeQuery(book.author ?? book.fileName)
                    if bookAuthorNorm.contains(normAuthor) {
                        authorCandidates.append(book)
                    }
                }
                if !authorCandidates.isEmpty {
                    if let year {
                        let yearStr = String(year)
                        if let exact = authorCandidates.first(where: {
                            ($0.version ?? "").contains(yearStr) ||
                            ($0.title ?? "").contains(yearStr) ||
                            $0.fileName.contains(yearStr)
                        }) {
                            let p = page ?? 1
                            let targetPage = min(max(1, p), max(1, exact.pageCount))
                            return CitationResolvedTarget(bookID: exact.id, filePath: exact.realPath, fileName: exact.fileName,
                                                          pageNumber: targetPage, title: exact.title, author: exact.author, snippet: "")
                        }
                    }
                    let first = authorCandidates[0]
                    let p = page ?? 1
                    let targetPage = min(max(1, p), max(1, first.pageCount))
                    return CitationResolvedTarget(bookID: first.id, filePath: first.realPath, fileName: first.fileName,
                                                  pageNumber: targetPage, title: first.title, author: first.author, snippet: "")
                }
                // Fallback: search author + year across library
                let query = year != nil ? "\(author) \(year!)" : author
                if let hits = try? search(query, options: SearchOptions(limit: 5)), let top = hits.first {
                    let targetPage = page ?? top.physicalPage
                    return CitationResolvedTarget(bookID: top.bookID, filePath: top.filePath, fileName: top.fileName,
                                                  pageNumber: targetPage, title: top.title, author: top.author, snippet: top.snippet)
                }
            }

            // 3. Fallback: search rawText
            if !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let hits = try? search(rawText, options: SearchOptions(limit: 5)), let top = hits.first {
                    let targetPage = page ?? top.physicalPage
                    return CitationResolvedTarget(bookID: top.bookID, filePath: top.filePath, fileName: top.fileName,
                                                  pageNumber: targetPage, title: top.title, author: top.author, snippet: top.snippet)
                }
            }
            return nil
        }
    }
}

// MARK: - SearchService 语法分支（仅在查询串含语法字符时调用）

extension SearchService {
    struct SyntaxQueryPlan {
        let parsed: ParsedQuery
        let queryFilter: QueryFilter
        /// 按 pattern 索引的预编译正则（页循环外编译一次）。
        let compiledRegexes: [String: NSRegularExpression]
        /// 查询级正则熔断预算；实例随计划传递，无静态共享态。
        let budget = RegexBudget()
    }

    /// 组装语法查询计划（parse + 正则预编译；无效正则 fail-closed 抛错）。
    /// 正则档大小写不敏感编译：正则在规范化文本（含大小写折叠）上匹配，
    /// 大小写敏感 pattern 对折叠后文本永不命中（与子串档同基准）。
    static func plan(_ rawQuery: String) throws -> SyntaxQueryPlan {
        let parsed = try QuerySyntax.parse(rawQuery)
        var regexes: [String: NSRegularExpression] = [:]
        for node in parsed.nodes {
            if case .regex(let pattern) = node, regexes[pattern] == nil {
                regexes[pattern] = try NSRegularExpression(pattern: pattern,
                                                           options: [.caseInsensitive])
            }
        }
        return SyntaxQueryPlan(parsed: parsed,
                               queryFilter: QueryFilter.from(parsed.fieldNodes),
                               compiledRegexes: regexes)
    }

    /// 语法版页级检索：字段限定→QueryFilter（与 options.filter AND 组合）；
    func searchDetailedSyntax(_ rawQuery: String, options: SearchOptions,
                              diagnostics: inout QueryDiagnostics?) throws -> SearchResult {
        let plan = try Self.plan(rawQuery)
        let parsed = plan.parsed
        let freeTerms = parsed.freeTerms

        let queryStart = Date()
        var rowIDs: Set<String>? = nil
        if !freeTerms.isEmpty {
            var intersection: Set<String>? = nil
            for term in freeTerms {
                let ids = try store.candidatePageIDs(term: term)
                diagnostics?.termCandidates[term] = ids.count
                intersection = intersection.map { $0.intersection(ids) } ?? Set(ids)
                if intersection!.isEmpty { break }
            }
            rowIDs = intersection
        } else {
            rowIDs = try store.allPageRowIDs()
        }
        guard var scoped = rowIDs, !scoped.isEmpty else {
            return SearchResult(hits: [], totalPageMatches: 0, truncated: false,
                                zeroHitExplanation: zeroHitExplanation(terms: parsed.freeTerms))
        }
        diagnostics?.intersectionCount = scoped.count
        diagnostics?.queryMs = Date().timeIntervalSince(queryStart) * 1000

        // 书级字段过滤（QueryFilter）＋既有 GUI 过滤条 AND 组合：字段书集
        // 与书域都在**物化前**与候选页取交集；字段+正则查询不再
        // 物化被字段排除的书页），页循环里另有一行防御判定。
        var allowedBooks: Set<String>? = nil
        if plan.queryFilter.isActive {
            var bookTagIndex: [String: Set<String>] = [:]
            if plan.queryFilter.predicates[.tag] != nil {
                bookTagIndex = try Self.bookTagIndex(store: store)
            }
            var allowed = Set<String>()
            for book in try store.allBooks() {
                if let policy,
                   !policy.allowsBook(realPath: book.realPath, rootPath: book.rootPath, bookID: book.id) {
                    continue
                }
                if plan.queryFilter.allows(book: book, bookTags: bookTagIndex[book.id] ?? []) {
                    allowed.insert(book.id)
                }
            }
            if allowed.isEmpty {
                return SearchResult(hits: [], totalPageMatches: 0, truncated: false,
                                    zeroHitExplanation: zeroHitExplanation(terms: parsed.freeTerms))
            }
            allowedBooks = allowed
        }
        if parsed.freeTerms.isEmpty && !parsed.hasRegex {
            diagnostics?.totalPageMatches = 0
            return SearchResult(hits: [], totalPageMatches: 0, truncated: false,
                                zeroHitExplanation: zeroHitExplanation(terms: []))
        }
        if let bookScope = options.filter?.bookIDEquals {
            let bookPages = try store.candidateRowIDs(bookID: bookScope)
            scoped = scoped.intersection(bookPages)
        }
        if let allowedBooks {
            var allowedPages = Set<String>()
            for bid in allowedBooks {
                allowedPages.formUnion(try store.candidateRowIDs(bookID: bid))
            }
            scoped = scoped.intersection(allowedPages)
            if scoped.isEmpty {
                diagnostics?.totalPageMatches = 0
                return SearchResult(hits: [], totalPageMatches: 0, truncated: false,
                                    zeroHitExplanation: zeroHitExplanation(terms: parsed.freeTerms))
            }
        }

        let materializeStart = Date()
        let orderedRowIDs = scoped.sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }
        //
        // （matchingBooksSyntax 的正则书目级聚合仍走 store.pages——书目级
        // 聚合不在 verify 阶段物化。
        let pages = try resolvedTextSource.pages(rowIDs: orderedRowIDs)
        diagnostics?.materializeMs = Date().timeIntervalSince(materializeStart) * 1000
        diagnostics?.pagesLoaded = pages.count

        let verifyStart = Date()
        var hits: [SearchHit] = []
        var policyVerdicts: [String: Bool] = [:]
        var bookCache: [String: IndexStore.BookRow] = [:]
        var pairingCache: [String: (sourced: Set<Int>, map: [Int: Int], path: String?, fp: String?)] = [:]
        var timedOut = false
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

        for page in pages {
            guard let book: IndexStore.BookRow = {
                if let cached = bookCache[page.bookID] { return cached }
                let fetched = try? store.book(byID: page.bookID)
                bookCache[page.bookID] = fetched
                return fetched
            }() else { continue }
            if let policy {
                let allowed = policyVerdicts[book.id] ?? {
                    let ok = policy.allowsBook(realPath: book.realPath, rootPath: book.rootPath, bookID: book.id)
                    policyVerdicts[book.id] = ok
                    return ok
                }()
                guard allowed else { continue }
            }
            if let allowedBooks, !allowedBooks.contains(book.id) { continue }
            let ocr = pairing(for: book)
            let isOCR = ocr.sourced.contains(page.pageNumber)
            func hitSkeleton() -> SearchHit {
                SearchHit(bookID: page.bookID, filePath: book.realPath, fileName: book.fileName,
                          fingerprint: book.fingerprint, physicalPage: page.pageNumber,
                          pageLabel: page.label, printedPage: page.printedPage, pageCount: book.pageCount,
                          title: book.title, author: book.author, version: book.version, language: book.language,
                          matches: [], snippet: "", source: isOCR ? "ocr" : "native",
                          ocrFilePath: isOCR ? ocr.path : nil,
                          ocrPage: isOCR ? ocr.map[page.pageNumber] : nil,
                          ocrFingerprint: isOCR ? ocr.fp : nil)
            }
            if toolbookExcluded(category: book.contentCategory, filter: options.filter) { continue }
            if let filter = options.filter, filter.isActive {
                guard filter.allows(hitSkeleton()) else { continue }
            }
            let pageNormBytes = Array(page.textNorm.utf8)
            var matches: [SearchHit.TermMatch] = []
            var pageOK = true
            nodeLoop: for node in parsed.nodes {
                switch node {
                case .field:
                    continue   // 书级已过滤
                case .regex(let pattern):
                    // 熔断已触发：余下页的正则整体按超时不命中（如实标注）。
                    if plan.budget.tripped { timedOut = true; pageOK = false; break nodeLoop }
                    do {
                        let m = try QueryMatcher.matches(node: node, page: page,
                                                         pageNormBytes: pageNormBytes,
                                                         regex: plan.compiledRegexes[pattern],
                                                         budget: plan.budget)
                        if m.isEmpty { pageOK = false }
                        matches.append(contentsOf: m)
                    } catch {
                        // 超时按该子句不命中处理，并如实标注。
                        timedOut = true
                        pageOK = false
                    }
                case .term, .exactTerm, .phrase:
                    let m = try QueryMatcher.matches(node: node, page: page, pageNormBytes: pageNormBytes)
                    if m.isEmpty { pageOK = false }
                    matches.append(contentsOf: m)
                }
                if !pageOK { break nodeLoop }
            }
            guard pageOK, !matches.isEmpty else { continue }
            hits.append(SearchHit(
                bookID: page.bookID, filePath: book.realPath, fileName: book.fileName,
                fingerprint: book.fingerprint, physicalPage: page.pageNumber,
                pageLabel: page.label, printedPage: page.printedPage, pageCount: book.pageCount,
                title: book.title, author: book.author, version: book.version, language: book.language,
                matches: matches,
                snippet: Self.snippet(in: page.textOriginal, around: matches.map(\.originalUTF16Range)),
                source: isOCR ? "ocr" : "native",
                ocrFilePath: isOCR ? ocr.path : nil,
                ocrPage: isOCR ? ocr.map[page.pageNumber] : nil,
                ocrFingerprint: isOCR ? ocr.fp : nil))
        }
        diagnostics?.verifyMs = Date().timeIntervalSince(verifyStart) * 1000
        diagnostics?.regexTimedOut = timedOut
        diagnostics?.totalPageMatches = hits.count

        let total = hits.count
        let truncated = total > options.limit
        let slice: [SearchHit]
        if let quota = options.perBookLimit, quota > 0 {
            slice = Self.roundRobinByBook(hits, perBookLimit: quota, limit: options.limit)
        } else {
            slice = Array(hits.prefix(options.limit))
        }
        return SearchResult(
            hits: slice,
            totalPageMatches: total,
            truncated: truncated,
            zeroHitExplanation: total == 0 ? zeroHitExplanation(terms: parsed.freeTerms) : recordZeroHintSkip())
    }

    /// 语法版书目级聚合：词项/正则/短语节点都须命中（页级求值，与
    /// searchDetailedSyntax 同 matcher/同超时语义）；字段限定→QueryFilter
    /// 书级过滤（AND 组合）。字段-only 查询 matchingPages=0（无页级词命中
    func matchingBooksSyntax(_ rawQuery: String, filter: SearchFilter?,
                             diagnostics: inout QueryDiagnostics?) throws -> [BookHitSummary] {
        let plan = try Self.plan(rawQuery)
        let parsed = plan.parsed
        let freeTerms = parsed.freeTerms
        let queryStart = Date()
        var intersection: Set<String>? = nil
        for term in freeTerms {
            let ids = try store.candidatePageIDs(term: term)
            diagnostics?.termCandidates[term] = ids.count
            intersection = intersection.map { $0.intersection(ids) } ?? Set(ids)
            if intersection!.isEmpty { break }
        }
        diagnostics?.intersectionCount = intersection?.count ?? 0
        diagnostics?.queryMs = Date().timeIntervalSince(queryStart) * 1000

        var countsByBook: [String: Int] = [:]
        if let rowIDs = intersection, !rowIDs.isEmpty {
            countsByBook = try store.matchingPageCounts(rowIDs: Array(rowIDs))
        }
        let regexNodes = parsed.nodes.compactMap { node -> String? in
            if case .regex(let p) = node { return p }
            return nil
        }
        var bookTagIndex: [String: Set<String>] = [:]
        var preAllowedBooks: Set<String>? = nil
        if policy != nil || plan.queryFilter.isActive {
            if plan.queryFilter.predicates[.tag] != nil {
                bookTagIndex = try Self.bookTagIndex(store: store)
            }
            var allowed = Set<String>()
            for book in try store.allBooks() {
                if let policy,
                   !policy.allowsBook(realPath: book.realPath, rootPath: book.rootPath, bookID: book.id) {
                    continue
                }
                if plan.queryFilter.isActive,
                   !plan.queryFilter.allows(book: book, bookTags: bookTagIndex[book.id] ?? []) {
                    continue
                }
                allowed.insert(book.id)
            }
            preAllowedBooks = allowed
        }
        if !regexNodes.isEmpty {
            let universe: [String]
            if freeTerms.isEmpty {
                universe = Array(try store.allPageRowIDs())
            } else {
                universe = Array(intersection ?? [])
            }
            var perBook: [String: Int] = [:]
            if !universe.isEmpty, preAllowedBooks?.isEmpty != true {
                let ordered = universe.sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }
                for page in try store.pages(rowIDs: ordered) {
                    if let preAllowedBooks, !preAllowedBooks.contains(page.bookID) { continue }
                    if plan.budget.tripped {
                        diagnostics?.regexTimedOut = true   // 熔断：余下页如实计入超时
                        break
                    }
                    var pageOK = true
                    let normBytes = Array(page.textNorm.utf8)
                    nodeLoop: for pattern in regexNodes {
                        do {
                            let m = try QueryMatcher.matches(node: .regex(pattern: pattern), page: page,
                                                             pageNormBytes: normBytes,
                                                             regex: plan.compiledRegexes[pattern],
                                                             budget: plan.budget)
                            if m.isEmpty { pageOK = false; break nodeLoop }
                        } catch {
                            diagnostics?.regexTimedOut = true
                            pageOK = false; break nodeLoop
                        }
                    }
                    if pageOK { perBook[page.bookID, default: 0] += 1 }
                }
            }
            // AND 语义：正则求值全集已含词项候选约束（或为字段-only 全库）。
            countsByBook = perBook
        }
        // 候选书集＝词命中书；字段-only（无词项）时＝全部书，由字段过滤收敛。
        var candidateBooks: [IndexStore.BookRow] = []
        if freeTerms.isEmpty && regexNodes.isEmpty {
            candidateBooks = (try? store.allBooks()) ?? []
        } else {
            for bid in countsByBook.keys {
                if let b = try store.book(byID: bid) { candidateBooks.append(b) }
            }
        }
        let nativeCounts = (try? store.nativeTextPageCountsByBook()) ?? [:]
        var out: [BookHitSummary] = []
        for book in candidateBooks {
            if let policy {
                guard policy.allowsBook(realPath: book.realPath, rootPath: book.rootPath, bookID: book.id) else { continue }
            }
            if plan.queryFilter.isActive {
                guard plan.queryFilter.allows(book: book, bookTags: bookTagIndex[book.id] ?? []) else { continue }
            }
            let probe = SearchHit(bookID: book.id, filePath: book.realPath, fileName: book.fileName,
                                  fingerprint: book.fingerprint, physicalPage: 1, pageLabel: nil,
                                  printedPage: nil, pageCount: book.pageCount, title: book.title,
                                  author: book.author, version: book.version, language: book.language,
                                  matches: [], snippet: "", source: "native")
            if toolbookExcluded(category: book.contentCategory, filter: filter) { continue }
            if let filter, filter.isActive {
                guard filter.allows(probe) else { continue }
            }
            out.append(BookHitSummary(bookID: book.id, fileName: book.fileName, title: book.title,
                                      author: book.author, version: book.version,
                                      language: book.language, pageCount: book.pageCount,
                                      matchingPages: countsByBook[book.id] ?? 0,
                                      nativeTextPages: nativeCounts[book.id] ?? 0))
        }
        // 补第三决胜键 bookID 结算——fileName 同名
        // 书（不同目录同名文件）在同级计数下原比较器返回 false 双向（非严格
        // 全序），输出依赖不稳定的迭代序。与 matchingBooks 两路全序决胜一致：
        // matchingPages 降序 → fileName 升序 → bookID 升序。
        out.sort {
            if $0.matchingPages != $1.matchingPages { return $0.matchingPages > $1.matchingPages }
            if $0.fileName != $1.fileName { return $0.fileName < $1.fileName }
            return $0.bookID < $1.bookID   // 字段-only 全 0 时亦严格全序
        }
        diagnostics?.totalPageMatches = out.reduce(0) { $0 + $1.matchingPages }
        return out
    }

    /// 标签投影（favorites kind=book 行的 tags；未收藏书恒不命中——
    /// 既有基准，帮助文案写明）。纯读，零写库。
    static func bookTagIndex(store: IndexStore) throws -> [String: Set<String>] {
        var out: [String: Set<String>] = [:]
        let rows = try FavoritesStore(indexStore: store).favorites(kind: .book)
        for fav in rows {
            if case .book(let bookID, _, _) = fav.target {
                out[bookID, default: []].formUnion(Set(fav.tags))
            }
        }
        return out
    }
}
