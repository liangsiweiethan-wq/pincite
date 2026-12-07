import Foundation

// MARK: - SearchService 候选筛选、两阶段扫描与切片仲裁

extension SearchService {

    public func matchingBooks(_ rawQuery: String, filter: SearchFilter? = nil) throws -> [BookHitSummary] {
        // 分派：同 searchDetailed——语法字符才进语法层（零漂移）。
        if QuerySyntax.hasSyntaxCharacter(rawQuery) {
            var diag: QueryDiagnostics? = QueryDiagnostics()
            diag?.normalizedQuery = normalizeQuery(rawQuery)
            let normQ = diag?.normalizedQuery ?? ""
            diag?.terms = splitQueryTerms(normQ)
            diag?.syntaxSummary = (try? QuerySyntax.parse(rawQuery).summary) ?? ""
            if let parsed = try? QuerySyntax.parse(rawQuery) {
                diag?.fieldOnlyQuery = parsed.freeTerms.isEmpty && !parsed.hasRegex
            }
            let result = try matchingBooksSyntax(rawQuery, filter: filter, diagnostics: &diag)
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
        // 英文短词快路：单 ASCII 词且 bigram 候选超阈值
        // 时一次 SQL 出计数，避免将全部候选写入临时表。
        if terms.count == 1, let fastCounts = try store.candidateBookCountsViaFTS(term: terms[0]) {
            var out: [BookHitSummary] = []
            let nativeCounts = (try? store.nativeTextPageCountsByBook()) ?? [:]
            let allBooksMap = (try? store.allBooksCached()) ?? [:]
            for (bid, pages) in fastCounts {
                guard let book = try allBooksMap[bid] ?? store.book(byID: bid) else { continue }
                if let policy {
                    guard policy.allowsBook(realPath: book.realPath, rootPath: book.rootPath, bookID: book.id) else { continue }
                }
                // metadata filter 补检。快路
                // 此前只做 policy 检查，而 GUI 两段式阶段一真实传 filter
                //（AppState matchingBooks 调用），单 ASCII 词激活快路时
                // authorContains/bookIDEquals 等元数据过滤整体失效。补与常规
                // 路径（下方主循环）逐字节同款的 probe+allows 段。
                let probe = SearchHit(bookID: bid, filePath: book.realPath, fileName: book.fileName,
                                      fingerprint: book.fingerprint, physicalPage: 1, pageLabel: nil,
                                      printedPage: nil, pageCount: book.pageCount, title: book.title,
                                      author: book.author, version: book.version, language: book.language,
                                      matches: [], snippet: "", source: "native",
                                      ocrFilePath: nil, ocrPage: nil, ocrFingerprint: nil)
                if toolbookExcluded(category: book.contentCategory, filter: filter) { continue }
                if let filter, filter.isActive {
                    guard filter.allows(probe) else { continue }
                }
                out.append(BookHitSummary(bookID: bid, fileName: book.fileName, title: book.title,
                                          author: book.author, version: book.version,
                                          language: book.language, pageCount: book.pageCount,
                                          matchingPages: pages,
                                          nativeTextPages: nativeCounts[bid] ?? 0))
            }
            // 全序决胜排序。此前的 count-only 排序
            // 在 fastCounts 字典随机迭代序上并列时输出逐进程漂移（同款缺陷曾
            // 致 searchDetailed 输出失稳，见 searchDetailed 内注）；书目级输出
            // 也必须确定为 DB 状态的纯函数。决胜键与 matchingBooksSyntax 一致
            // （fileName），再以 bookID 结算保证严格全序。
            out.sort {
                if $0.matchingPages != $1.matchingPages { return $0.matchingPages > $1.matchingPages }
                if $0.fileName != $1.fileName { return $0.fileName < $1.fileName }
                return $0.bookID < $1.bookID
            }
            // 拼音书目命中段与置前——快路此前提前
            // return，拼音层永远执行不到（falv 在书目级只余 Vexley 碎片
            // 页，倒挂根因之一）。与常规路径共用同段同序，快路形态下拼音
            // 命中书同样直中书名排前；非拼音查询 pinned 为空，零扰动。
            let pinnedFast = try appendPinyinBookHits(to: &out, terms: terms, filter: filter)
            sortBookHitsPinyinPrimary(&out, pinned: pinnedFast)
            return out
        }
        var intersection: Set<String>? = nil
        for term in terms {
            let ids = try store.candidatePageIDs(term: term)
            intersection = intersection.map { $0.intersection(ids) } ?? Set(ids)
            if intersection!.isEmpty { break }   // 页面无命中仍可能拼音命中书，不提前返回
        }
        var out: [BookHitSummary] = []
        if let rowIDs = intersection, !rowIDs.isEmpty {
            let counts = try store.matchingPageCounts(rowIDs: Array(rowIDs))
            // One in-memory aggregation pass instead of per-book COUNT or temp table
            let nativeCounts = (try? store.nativeTextPageCountsByBook()) ?? [:]
            let allBooksMap = (try? store.allBooksCached()) ?? [:]
            for (bid, pages) in counts {
                guard let book = try allBooksMap[bid] ?? store.book(byID: bid) else { continue }
                if let policy {
                    guard policy.allowsBook(realPath: book.realPath, rootPath: book.rootPath, bookID: book.id) else { continue }
                }
                let probe = SearchHit(bookID: bid, filePath: book.realPath, fileName: book.fileName,
                                      fingerprint: book.fingerprint, physicalPage: 1, pageLabel: nil,
                                      printedPage: nil, pageCount: book.pageCount, title: book.title,
                                      author: book.author, version: book.version, language: book.language,
                                      matches: [], snippet: "", source: "native",
                                      ocrFilePath: nil, ocrPage: nil, ocrFingerprint: nil)
                if toolbookExcluded(category: book.contentCategory, filter: filter) { continue }
                if let filter, filter.isActive {
                    guard filter.allows(probe) else { continue }
                }
                out.append(BookHitSummary(bookID: bid, fileName: book.fileName, title: book.title,
                                          author: book.author, version: book.version,
                                          language: book.language, pageCount: book.pageCount,
                                          matchingPages: pages,
                                          nativeTextPages: nativeCounts[bid] ?? 0))
            }
        }
        // 全序决胜排序（同 fast-path 处注：counts
        // 字典迭代序逐进程随机，count-only 排序在并列时不确定）。
        out.sort {
            if $0.matchingPages != $1.matchingPages { return $0.matchingPages > $1.matchingPages }
            if $0.fileName != $1.fileName { return $0.fileName < $1.fileName }
            return $0.bookID < $1.bookID
        }
        // 拼音书目检索：ASCII 字母查询词额外做书名/作者/
        // 文件名的拼音包含匹配（yangshu → 样书一）。命中书若不在页面
        // 命中集合，以 matchingPages=0 追加；store 未建投影（老库未迁移完）
        // 时静默跳过。段体原样提取为
        // appendPinyinBookHits 与英文快路共用，并按拼音命中置前（Primary
        // Hit）——书名直中书排位于仅含 bigram 字母碎片的页级伪候选之前，
        // 页面命中集合与 policy/filter 语义零改动。
        let pinned = try appendPinyinBookHits(to: &out, terms: terms, filter: filter)
        sortBookHitsPinyinPrimary(&out, pinned: pinned)
        if ProcessInfo.processInfo.environment["LITERATURESEARCH_SEARCH_TRACE"] == "1" {
            FileHandle.standardError.write(Data("[matchingBooks] terms=\(terms) books=\(out.count) topCounts=\(out.prefix(3).map { "\($0.fileName.prefix(12))=\($0.matchingPages)" })\n".utf8))
        }
        return out
    }

    // MARK: - 拼音书目命中段（提取，常规路/英文快路共用）

    /// 拼音书目命中段（原常规路径尾段逐字提取）：ASCII 字母查询词做书名/
    /// 作者/文件名拼音包含匹配，命中书若不在页面命中集合以 matchingPages=0
    /// 追加；policy/filter/nativeTextPages 语义零改动；投影未建静默跳过。
    /// 返回全部拼音命中 bookID（含已在页面命中集合中的书），供置前排序。
    private func appendPinyinBookHits(to out: inout [BookHitSummary], terms: [String], filter: SearchFilter?) throws -> Set<String> {
        var pinned = Set<String>()
        for term in terms where PinyinNorm.isPinyinQuery(term) {
            guard let ids = try? store.bookIDsMatchingPinyin(term), !ids.isEmpty else { continue }
            pinned.formUnion(ids)
            let known = Set(out.map(\.bookID))
            let allBooksMap = (try? store.allBooksCached()) ?? [:]
            var extra: [BookHitSummary] = []
            for id in ids where !known.contains(id) {
                guard let book = try allBooksMap[id] ?? store.book(byID: id) else { continue }
                if let policy {
                    guard policy.allowsBook(realPath: book.realPath, rootPath: book.rootPath, bookID: book.id) else { continue }
                }
                let probe = SearchHit(bookID: id, filePath: book.realPath, fileName: book.fileName,
                                      fingerprint: book.fingerprint, physicalPage: 1, pageLabel: nil,
                                      printedPage: nil, pageCount: book.pageCount, title: book.title,
                                      author: book.author, version: book.version, language: book.language,
                                      matches: [], snippet: "", source: "native",
                                      ocrFilePath: nil, ocrPage: nil, ocrFingerprint: nil)
                if toolbookExcluded(category: book.contentCategory, filter: filter) { continue }
                if let filter, filter.isActive {
                    guard filter.allows(probe) else { continue }
                }
                extra.append(BookHitSummary(bookID: id, fileName: book.fileName, title: book.title,
                                            author: book.author, version: book.version,
                                            language: book.language, pageCount: book.pageCount,
                                            matchingPages: 0,
                                            nativeTextPages: (try? store.nativeTextPageCount(bookID: id)) ?? 0))
            }
            out.append(contentsOf: extra)
        }
        return pinned
    }

    /// 置前排序：拼音命中书（Primary Hit）排位于仅含 bigram 字母碎片
    private func sortBookHitsPinyinPrimary(_ out: inout [BookHitSummary], pinned: Set<String>) {
        out.sort {
            let aPrimary = pinned.contains($0.bookID)
            let bPrimary = pinned.contains($1.bookID)
            if aPrimary != bPrimary { return aPrimary }
            if $0.matchingPages != $1.matchingPages { return $0.matchingPages > $1.matchingPages }
            if $0.fileName != $1.fileName { return $0.fileName < $1.fileName }
            return $0.bookID < $1.bookID
        }
    }

    /// 候选选择三轨（fast path / 缓存 / 交集）——原 searchDetailed 主体段逐字随迁；
    /// queryMs 计时段（__tQuery）覆盖本函数全部逻辑，queryMs 与 intersectionCount
    func selectSearchCandidates(terms: [String], normalizedQuery: String,
                                diagnostics: inout QueryDiagnostics) throws -> SearchCandidateSelection {
        // Candidate page row-ids per term (AND semantics via intersection).
        // The store returns complete candidate sets — no silent truncation here.
        // Repeated queries reuse the persisted candidate cache (a 2-char CJK
        // term's LIKE fallback scans the whole pages btree); any write purges it.
        //
        // 页级契约（不变式）：searchDetailed 返回页级命中，书目级快查只允许
        // 走 matchingBooks。书目级 FTS 计数会破坏三件事：
        // 1) total 语义：FTS 计数和 ≠ 页级校验命中数；
        // 2) hits 结构：书目级全量无 limit，缺页级 top-20，拼音命中断言失效；
        // 3) 确定性：fastCounts 字典迭代序逐进程随机 + unstable sort，
        // 并列书序每次运行不同，两次运行无法逐字节一致。
        // 确定性快路与下推流水线
        // 快路仅在单 ASCII 词、长度≥2、bigram 倒排规模超 2MB 且索引健康时激活。
        // 【与既有 CLI 输出逐字节等价·双轨分派契约】：
        // 1. 若激活：直出有序 [Int64]，并在 Stage1 直接通过 SQLite C 层 LIKE 谓词下推，
        //    减少假候选物化开销；
        // 2. 若未激活：回落常规两阶段物化，逐字节执行路径与既有实现恒等；
        // 3. 两轨产出的 Stage1 命中序列均严格保持 rowid ASC，为后置仲裁与切片提供一致的同构输入流。
        // 【确定性宣称基准（措辞收敛，项目组）】：以上全部
        // 确定性保证均在**单进程顺序语义**下成立；并发写入下的快照一致性
        // 并发场景由 (bookID, page_number) 主键确定配对。

        // 精确配对兜「不错配」之底（消失行跳过），不宣称快照集完整。
        var isFastPath = false
        var fastOrderedRowIDs: [Int64] = []
        var rowIDs: Set<String>? = nil
        let __tQuery = Date()

        if terms.count == 1,
           let fastIDs = try store.candidateRowIDsViaFTS(term: terms[0]) {
            isFastPath = true
            fastOrderedRowIDs = fastIDs
        } else if let cached = try? store.cachedCandidateRowIDs(normalizedQuery: normalizedQuery) {
            rowIDs = Set(cached)
        } else {
            var intersection: Set<String>? = nil
            for term in terms {
                let ids = try store.candidatePageIDs(term: term)
                if let current = intersection {
                    intersection = current.intersection(ids)
                } else {
                    intersection = Set(ids)
                }
                if intersection!.isEmpty { break }
            }
            if let intersection {
                rowIDs = intersection
                // 空集绝不缓存：重建/导入进行中的空库查询若写入空集，会持续
                // 遮蔽后续已导入数据的真实命中（毒缓存）。
                if !intersection.isEmpty {
                    try? store.storeCandidateRowIDsCache(normalizedQuery: normalizedQuery, rowIDs: Array(intersection))
                }
            }
        }

        let candidateCount = isFastPath ? fastOrderedRowIDs.count : (rowIDs?.count ?? 0)
        diagnostics.intersectionCount = candidateCount
        diagnostics.queryMs = Date().timeIntervalSince(__tQuery) * 1000
        return SearchCandidateSelection(isFastPath: isFastPath, fastOrderedRowIDs: fastOrderedRowIDs, rowIDs: rowIDs, count: candidateCount)
    }

    /// 书域收窄与排序（原 searchDetailed 主体段逐字随迁）：含三个 zero-hit 早退
    /// 分支；早退时由本体统一构造 SearchResult 返回（defer 语义不变）。
    func narrowSearchCandidates(_ candidate: SearchCandidateSelection, options: SearchOptions,
                                diagnostics: inout QueryDiagnostics) throws -> NarrowedSearchCandidates? {
        let isFastPath = candidate.isFastPath
        var fastOrderedRowIDs = candidate.fastOrderedRowIDs
        let rowIDs = candidate.rowIDs
        var regularOrderedRowIDs: [String] = []

        if isFastPath {
            guard !fastOrderedRowIDs.isEmpty else {
                diagnostics.totalPageMatches = 0
                return nil
            }
            // 书域过滤（保留 rowid ASC 全序）
            if let bookScope = options.filter?.bookIDEquals {
                let bookPages = try store.candidateRowIDs(bookID: bookScope)
                let bookPageIDs = Set(bookPages.compactMap(Int64.init))
                // 【为何与既有 CLI 输出逐字节等价·全序保全】：
                // Array.filter 依序保留元素，使得 fastOrderedRowIDs 依然严格保持 rowid ASC 单调递增。
                fastOrderedRowIDs = fastOrderedRowIDs.filter { bookPageIDs.contains($0) }
                if fastOrderedRowIDs.isEmpty {
                    diagnostics.totalPageMatches = 0
                    return nil
                }
            }
        } else {
            guard let rawIDs = rowIDs, !rawIDs.isEmpty else {
                diagnostics.totalPageMatches = 0
                return nil
            }
            // Book-scoped searches never need the whole library's page rows:
            // narrow candidates to the book BEFORE materializing anything.
            var scopedRowIDs = rawIDs
            if let bookScope = options.filter?.bookIDEquals {
                let bookPages = try store.candidateRowIDs(bookID: bookScope)
                scopedRowIDs = rawIDs.intersection(bookPages)
                if scopedRowIDs.isEmpty {
                    diagnostics.totalPageMatches = 0
                    return nil
                }
            }
            regularOrderedRowIDs = scopedRowIDs.sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }
        }

        return NarrowedSearchCandidates(isFastPath: isFastPath, fastOrderedRowIDs: fastOrderedRowIDs, regularOrderedRowIDs: regularOrderedRowIDs)
    }

    func scanSearchStage1(narrowed: NarrowedSearchCandidates, terms: [String],
                          options: SearchOptions) throws -> SearchStage1Scan {
        let isFastPath = narrowed.isFastPath
        let fastOrderedRowIDs = narrowed.fastOrderedRowIDs
        let regularOrderedRowIDs = narrowed.regularOrderedRowIDs

        // 复用同一 round-robin 函数（只消费 bookID，骨架序＝旧 hits 序）。
        var stage1: [Stage1Hit] = []
        let __t0 = Date()
        let lightRows: [IndexStore.LightPageRow]
        let useSQLPrefilter = terms.count == 1
        if useSQLPrefilter {
            let prefilterIDs: [Int64] = isFastPath
                ? fastOrderedRowIDs
                : regularOrderedRowIDs.compactMap(Int64.init)
            lightRows = try store.lightPagesFiltered(rowIDs: prefilterIDs, term: terms[0])
        } else {
            lightRows = try store.lightPages(rowIDs: regularOrderedRowIDs)
        }

        var policyVerdicts: [String: Bool] = [:]
        let preparedTerms = terms.map { PreparedSearchTerm(term: $0) }
        var bookCache: [String: IndexStore.BookRow] = [:]
        // OCR pairing per book, fetched lazily and cached for the run.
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

        for page in lightRows {
            guard let book: IndexStore.BookRow = {
                if let cached = bookCache[page.bookID] { return cached }
                let fetched = try? store.book(byID: page.bookID)
                bookCache[page.bookID] = fetched
                return fetched
            }() else { continue }

            // Query-time policy re-check (path/ID based; no file content is read).
            if let policy {
                let allowed = policyVerdicts[book.id] ?? {
                    let ok = policy.allowsBook(realPath: book.realPath, rootPath: book.rootPath, bookID: book.id)
                    policyVerdicts[book.id] = ok
                    return ok
                }()
                guard allowed else { continue }
            }

            let ocr = pairing(for: book)
            let isOCR = ocr.sourced.contains(page.pageNumber)

            // Metadata filter: positive filters never match unknown fields.
            // (probe 字段全部来自轻量行＋书行，两阶段与全量路径同值)
            if toolbookExcluded(category: book.contentCategory, filter: options.filter) { continue }
            if let filter = options.filter, filter.isActive {
                let probe = SearchHit(bookID: page.bookID, filePath: book.realPath, fileName: book.fileName,
                                      fingerprint: book.fingerprint, physicalPage: page.pageNumber,
                                      pageLabel: page.label, printedPage: page.printedPage, pageCount: book.pageCount,
                                      title: book.title, author: book.author, version: book.version, language: book.language,
                                      matches: [], snippet: "",
                                      source: isOCR ? "ocr" : "native",
                                      ocrFilePath: isOCR ? ocr.path : nil,
                                      ocrPage: isOCR ? ocr.map[page.pageNumber] : nil,
                                      ocrFingerprint: isOCR ? ocr.fp : nil)
                guard filter.allows(probe) else { continue }
            }

            // Stage-one term validation keeps SQL and in-memory substring checks equivalent.
            // useSQLPrefilter 下，p.text_norm LIKE '%term%' 已在 SQLite 内部按字节
            // 精确判定通过（快路与常规单词路径同一判据）；
            // 多词常规路径仍由 Swift 内存 Array(page.textNorm.utf8) + firstRange 进行 ∃ 校验。
            // 两者对规范化单词项「text_norm 子串存在性」的判定同构；但阶段一通过只是
            // 阶段二收录的必要非充分条件：阶段二 utf8Matches 还需 normalizedOriginalRange
            // （norm blob 覆盖）映射成功，短损页会计入 total 而不入 hits。
            // 中文词级查询保留明确的分词结果，短语查询不作猜测。
            // 词路计数走 FTS5 词级索引后，此边界仅余 CJK/拼音/子串路（本文件词路分派处）。
            if !useSQLPrefilter {
                let pageNormBytes = Array(page.textNorm.utf8)
                var anyTermMatched = false
                for prepared in preparedTerms {
                    guard !prepared.utf8Bytes.isEmpty else { continue }
                    if Self.firstRange(pageNormBytes, prepared.utf8Bytes, from: 0) != nil {
                        anyTermMatched = true
                        break
                    }
                }
                guard anyTermMatched else { continue }
            }

            stage1.append(Stage1Hit(rowID: page.rowID, book: book, page: page,
                                    isOCR: isOCR, ocrPath: ocr.path,
                                    ocrPage: ocr.map[page.pageNumber], ocrFingerprint: ocr.fp))
        }

        return SearchStage1Scan(stage1: stage1, lightRows: lightRows, preparedTerms: preparedTerms, startedAt: __t0)
    }

    /// 阶段二仲裁与物化（原 searchDetailed 主体段逐字随迁）：round-robin →
    /// 骨架构建 → pairStage2Rows → hits 组装 → diagnostics 收尾 →
    /// SearchPhaseTiming.recordSearch → 返回 SearchResult。
    func materializeSearchStage2(stage1 stage1Scan: SearchStage1Scan, terms: [String],
                                 options: SearchOptions, candidateCount: Int,
                                 diagnostics: inout QueryDiagnostics) throws -> SearchResult {
        let stage1 = stage1Scan.stage1
        let lightRows = stage1Scan.lightRows
        let preparedTerms = stage1Scan.preparedTerms
        let __t0 = stage1Scan.startedAt
        let total = stage1.count
        // 阶段二仲裁：与旧路径同一 round-robin 函数跑在同一顺序的骨架行上
        // 【为何与既有 CLI 输出逐字节等价·round-robin 语义恒等】：
        // 骨架序列严格按 rowid ASC 注入，各书首次露面顺序（bookOrder）、书内各页升序排布
        // 以及逐轮出队配额仲裁，与基线全量路径严格一致。
        let skeletons: [SearchHit] = stage1.map { h in
            SearchHit(bookID: h.book.id, filePath: h.book.realPath, fileName: h.book.fileName,
                      fingerprint: h.book.fingerprint, physicalPage: h.page.pageNumber,
                      pageLabel: h.page.label, printedPage: h.page.printedPage, pageCount: h.book.pageCount,
                      title: h.book.title, author: h.book.author, version: h.book.version, language: h.book.language,
                      matches: [], snippet: "",
                      source: h.isOCR ? "ocr" : "native",
                      ocrFilePath: h.isOCR ? h.ocrPath : nil,
                      ocrPage: h.isOCR ? h.ocrPage : nil,
                      ocrFingerprint: h.isOCR ? h.ocrFingerprint : nil)
        }
        let sliceSkeletons: [SearchHit]
        if let quota = options.perBookLimit, quota > 0 {
            sliceSkeletons = Self.roundRobinByBook(skeletons, perBookLimit: quota, limit: options.limit)
        } else {
            sliceSkeletons = Array(skeletons.prefix(options.limit))
        }
        // 骨架 → stage1 回查：骨架由 stage1 行全字段派生，且 (book,page) 在
        // 候选集内唯一（rowid 唯一，一行一 (book,page)），可作精确键。
        var skeletonIndex: [SearchHit: Int] = [:]
        for (i, sk) in skeletons.enumerated() { skeletonIndex[sk] = i }
        let selected = sliceSkeletons.compactMap { sk in skeletonIndex[sk].map { stage1[$0] } }
        let fullRows = try resolvedTextSource.pages(rowIDs: selected.map { String($0.rowID) })
        diagnostics.materializeMs = Date().timeIntervalSince(__t0) * 1000
        diagnostics.pagesLoaded = fullRows.count
        if ProcessInfo.processInfo.environment["LITERATURESEARCH_SEARCH_TRACE"] == "1" {
            FileHandle.standardError.write(Data("[searchDetailed] candidates=\(candidateCount) lightScanned=\(lightRows.count) pagesFullyMaterialized=\(fullRows.count) totalMatches=\(total) limit=\(options.limit) bookScope=\(options.filter?.bookIDEquals ?? "-") cost=\(Date().timeIntervalSince(__t0))s\n".utf8))
        }
        let __tVerify = Date()
        var hits: [SearchHit] = []
        hits.reserveCapacity(fullRows.count)
        // 【为何与既有 CLI 输出逐字节等价·Top-20 逐字节恒等】：
        // 选出 Top-K 后，Stage2 调用未作修改的 store.pages，完全复用 utf8Matches 与 snippet，
        // 结果输出的所有字段（rank, bookID, physicalPage, fileName, snippet, matches）与基线 100% 逐字节吻合。
        // Stage1→Stage2 间隙若遇并发写（页行删除），
        // pages 保序但短数组，zip 会把 selected[i] 配给 found[j≠i]（张冠李戴：
        // 骨架的书/页元数据配到别的页文本上）。改按页主键 (bookID, physicalPage)
        // 精确配对——无并发场景与 zip 逐字节一致（输出零漂移），并发场景只跳过
        // 真正消失的页行，绝不错配；计数不齐时向 stderr 输出记录。
        if fullRows.count != selected.count {
            FileHandle.standardError.write(Data("[searchDetailed] concurrent-write guard: stage2 rows \(fullRows.count) != selected \(selected.count); paired by (bookID,page)\n".utf8))
        }
        for (sk, page) in Self.pairStage2Rows(skeletons: sliceSkeletons, fullRows: fullRows) {
            guard let idx = skeletonIndex[sk], idx < stage1.count else { continue }
            let s1 = stage1[idx]
            // Locate ALL occurrences of every term on this page via UTF-8 byte search.
            let pageNormBytes = Array(page.textNorm.utf8)
            let matches = Self.utf8Matches(page: page, pageNormBytes: pageNormBytes, preparedTerms: preparedTerms)
            guard !matches.isEmpty else { continue }

            hits.append(SearchHit(
                bookID: s1.book.id,
                filePath: s1.book.realPath,
                fileName: s1.book.fileName,
                fingerprint: s1.book.fingerprint,
                physicalPage: page.pageNumber,
                pageLabel: page.label,
                printedPage: page.printedPage,
                pageCount: s1.book.pageCount,
                title: s1.book.title,
                author: s1.book.author,
                version: s1.book.version,
                language: s1.book.language,
                matches: matches,
                snippet: Self.snippet(in: page.textOriginal, around: matches.map(\.originalUTF16Range)),
                source: s1.isOCR ? "ocr" : "native",
                ocrFilePath: s1.isOCR ? s1.ocrPath : nil,
                ocrPage: s1.isOCR ? s1.ocrPage : nil,
                ocrFingerprint: s1.isOCR ? s1.ocrFingerprint : nil))
        }
        diagnostics.verifyMs = Date().timeIntervalSince(__tVerify) * 1000
        let truncated = total > options.limit
        diagnostics.totalPageMatches = total
        diagnostics.truncated = truncated
        SearchPhaseTiming.recordSearch(.init(
            queryMs: diagnostics.queryMs,
            materializeMs: diagnostics.materializeMs,
            verifyMs: diagnostics.verifyMs,
            candidates: candidateCount,
            pagesLoaded: fullRows.count,
            totalPageMatches: total,
            lightRowsScanned: lightRows.count,
            pagesFullyMaterialized: fullRows.count))
        return SearchResult(
            hits: hits,
            totalPageMatches: total,
            truncated: truncated,
            // Every candidate filtered away (policy/filter) is also a zero-hit
            // case the user is entitled to see explained.
            zeroHitExplanation: total == 0 ? zeroHitExplanation(terms: terms) : recordZeroHintSkip()
        )
    }

    /// Stage1 骨架 ↔ Stage2 全量行精确配对。
    /// pages(rowIDs:) 输出保序但可能因并发删页短数组，位置 zip 会错配
    /// （selected[i] ↔ found[j≠i]）。此助手以页主键 (bookID, physicalPage)
    /// 建字典精确配对：无并发场景与 zip 逐字节同结果；并发场景只丢弃真正
    /// 消失的页行，绝不错配。internal 供测试直接验证（IndexingRegression 套件）。
    /// 唯一性依据（补证）：pages 表
    /// PRIMARY KEY(book_id, page_number)（IndexStore.swift schema 头注）——
    /// 同书同物理页至多一行，byKey 字典键为单射（一键永不被两行覆盖），
    /// 配对即按页主键的精确一一映射；输入行序的保序由上游契约保证
    /// （pages 保序＋lightPagesFiltered／candidateRowIDsViaFTS 有序注）。
    static func pairStage2Rows(skeletons: [SearchHit],
                               fullRows: [IndexStore.PageRow]) -> [(skeleton: SearchHit, row: IndexStore.PageRow)] {
        var byKey: [String: IndexStore.PageRow] = [:]
        byKey.reserveCapacity(fullRows.count)
        for row in fullRows { byKey["\(row.bookID)\u{1F}#\(row.pageNumber)"] = row }
        var out: [(skeleton: SearchHit, row: IndexStore.PageRow)] = []
        out.reserveCapacity(skeletons.count)
        for sk in skeletons {
            if let row = byKey["\(sk.bookID)\u{1F}#\(sk.physicalPage)"] {
                out.append((skeleton: sk, row: row))
            }
        }
        return out
    }

    /// Round-robin interleave: page 1 of each book (in first-match order),
    /// then page 2 of each book, ... up to `perBookLimit` pages per book and
    /// `limit` hits overall. Guarantees breadth for high-frequency terms.
    static func roundRobinByBook(_ hits: [SearchHit], perBookLimit: Int, limit: Int) -> [SearchHit] {
        var queues: [String: [SearchHit]] = [:]
        var bookOrder: [String] = []
        for hit in hits {
            if queues[hit.bookID] == nil { bookOrder.append(hit.bookID) }
            queues[hit.bookID, default: []].append(hit)
        }
        var out: [SearchHit] = []
        out.reserveCapacity(limit)
        for round in 0..<perBookLimit {
            for book in bookOrder {
                let queue = queues[book]!
                if round < queue.count {
                    out.append(queue[round])
                    if out.count == limit { return out }
                }
            }
        }
        return out
    }
}
