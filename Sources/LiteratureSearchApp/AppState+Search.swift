import Foundation
import SwiftUI
import WidgetKit
import LiteratureCore
import LiteratureSearchUI

extension AppState {
    /// Client-side derivation for the grouped result list; the search service
    /// still returns the flat top-N (protocol and truncation semantics intact).
    /// Books whose COMPLETE hit list was loaded replace their top-N slice and
    /// are marked complete; an unloaded book that is absent from the top-N can
    /// still appear after a per-book load.
    var sourceFilteredHits: [SearchHit] {
        sourceFilter.isEmpty ? hits : hits.filter { $0.source == sourceFilter }
    }
    var groupedHits: [HitRouter.HitGroup] {
        // Phase-two groups: only books whose complete hit list has been loaded.
        var groups: [HitRouter.HitGroup] = []
        for (bid, full) in bookFullHits {
            let filtered = sourceFilter.isEmpty ? full : full.filter { $0.source == sourceFilter }
            guard let first = filtered.first else { continue }
            groups.append(HitRouter.HitGroup(bookID: bid, fileName: first.fileName,
                                             title: first.title, author: first.author,
                                             version: first.version, language: first.language,
                                             pageCount: first.pageCount, hits: filtered,
                                             isComplete: true))
        }
        groups.sort { lhs, rhs in
            if lhs.hits.count != rhs.hits.count { return lhs.hits.count > rhs.hits.count }
            let la = lhs.author ?? "", ra = rhs.author ?? ""
            if la != ra { return la < ra }
            return lhs.fileName < rhs.fileName
        }
        return groups
    }

    /// Loads the COMPLETE per-book hit list for the current query (book-scoped
    /// search, generous cap, honest truncation flag). Auto-expands the group.
    func loadAllHitsForBook(_ bookID: String) {
        let q = query
        guard !q.trimmingCharacters(in: .whitespaces).isEmpty, loadingBookID == nil else { return }
        loadingBookID = bookID
        Task(priority: .userInitiated) {
            do {
                let s = try storeOrOpen()
                let service = SearchService(store: s, policy: policy)
                let filter = SearchFilter(authorContains: filterAuthor.isEmpty ? nil : filterAuthor,
                                          versionContains: filterVersion.isEmpty ? nil : filterVersion,
                                          languageEquals: filterLanguage.isEmpty ? nil : filterLanguage,
                                          bookIDEquals: bookID,
                                          includeToolBooks: UserDefaults.standard.bool(forKey: "includeToolBooks"))
                let effectiveLimit = bookHitsLimit == 0 ? Int.max : bookHitsLimit
                let result = try service.searchDetailed(q, options: SearchOptions(limit: effectiveLimit, filter: filter))
                bookFullHits[bookID] = result.hits
                bookFullTotalPages[bookID] = result.totalPageMatches
                if result.truncated { bookFullTruncated.insert(bookID) } else { bookFullTruncated.remove(bookID) }
                expandedGroupIDs.insert(bookID)
            } catch {
                searchError = String(describing: error)
            }
            loadingBookID = nil
        }
    }

    func refreshHistory() {
        historyEntries = history.history()
    }

    /// Clears the shared search-history store (the widget reads the same
    /// file), preserving the coverage snapshot. Additive accessor — the
    /// store exposes no mutating clear, and search logic is untouched.
    func clearHistory() {
        let url = history.fileURL
        if let data = try? Data(contentsOf: url),
           var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            object["history"] = [Any]()
            if let out = try? JSONSerialization.data(withJSONObject: object) {
                try? out.write(to: url, options: .atomic)
            }
        }
        historyEntries = []
    }

    // MARK: 每日一句（后台抽取 + Widget 共享面）
    //
    // Launch path mirrors scheduleCoverageRefresh: the store opens on the main
    // thread (sub-millisecond), the pool extraction runs detached and ONLY when
    // the pool is empty (full-library scan, seconds — never on the first frame),
    // and the cheap per-day pick + shared-file write land back on the main actor.

    func scheduleDailyQuoteRefresh() {
        quoteLoading = true
        guard let s = try? storeOrOpen() else { quoteLoading = false; return }
        Task.detached(priority: .userInitiated) { [weak self] in
            let picked: Quote?
            do {
                if QuoteExtractor.today(store: s) == nil {
                    // 池空才全库抽取（幂等：DELETE 当日 + INSERT 事务）。
                    _ = try QuoteExtractor.extract(from: s)
                }
                picked = QuoteExtractor.today(store: s)
            } catch {
                await MainActor.run { [weak self] in
                    self?.quoteLoading = false
                }
                return
            }
            guard let picked else {
                await MainActor.run { [weak self] in
                    self?.quoteLoading = false
                }
                return
            }
            let pool = (try? s.allDailyQuotes()) ?? []
            var books: [String: QuoteBookInfo] = [:]
            for q in [picked] + pool {
                guard books[q.bookID] == nil, let row = try? s.book(byID: q.bookID) else { continue }
                books[q.bookID] = QuoteBookInfo(title: row.title, author: row.author)
            }
            let snapshotBooks = books
            await MainActor.run { [weak self] in
                self?.applyDailyQuote(picked: picked, pool: pool, books: snapshotBooks)
            }
        }
    }

    /// Main-actor application of the picked quote: state, shared file, widget reload.
    private func applyDailyQuote(picked: Quote, pool: [Quote], books: [String: QuoteBookInfo]) {
        todayQuote = picked
        quoteAlternatives = Array(pool.filter { $0.id != picked.id }.prefix(5))
        quoteBooks = books
        quoteLoading = false
        let shared = SharedQuoteStore(fileURL: SharedQuoteStore.quoteFileURL())
        shared.save(SharedQuoteState(sentence: picked.sentence, bookFileName: picked.fileName,
                                    physicalPage: picked.pageNumber, date: Self.quoteDateString()))
        // App Group 文件已变化：立刻刷新 Widget 时间线（另有过夜 .daily 刷新）。
        WidgetCenter.shared.reloadTimelines(ofKind: "DailyQuoteWidget")
    }

    static func quoteDateString(_ date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar.current
        return formatter.string(from: date)
    }

    /// Widget 深链入口：跳到每日一句分区；数据缺失时触发一次后台刷新。
    func openTodayQuote() {
        sidebarSection = .quote
        if todayQuote == nil && !quoteLoading {
            scheduleDailyQuoteRefresh()
        }
    }

    /// Quote → 完全忠实的 SearchHit：在页文本内定位句子的 UTF-16 区间作
    /// 高亮（定位失败则不高亮，页码/指纹不受影响）；OCR 来源页带齐配对，
    /// 坐标留在 OCR 文件，绝不映射回原书（HitRouter 不变式）。
    func hit(for quote: Quote) -> SearchHit? {
        guard let s = try? storeOrOpen() else { return nil }
        guard let book = try? s.book(byID: quote.bookID),
              let page = try? s.page(bookID: quote.bookID, pageNumber: quote.pageNumber) else {
            return nil
        }
        let pairing = try? s.ocrPairing(bookID: quote.bookID)
        let isOCR = pairing?.ocrSourcedPages.contains(quote.pageNumber) ?? false
        let range = Self.quoteRange(of: quote.sentence, in: page.textOriginal)
        let match = range.map { SearchHit.TermMatch(term: "", displayTerm: quote.sentence,
                                                    originalUTF16Range: $0) }
        return SearchHit(
            bookID: book.id, filePath: book.realPath, fileName: book.fileName,
            fingerprint: book.fingerprint, physicalPage: quote.pageNumber,
            pageLabel: page.label, printedPage: page.printedPage, pageCount: book.pageCount,
            title: book.title, author: book.author, version: book.version, language: book.language,
            matches: match.map { [$0] } ?? [], snippet: quote.sentence,
            source: isOCR ? "ocr" : "native",
            ocrFilePath: isOCR ? pairing?.ocrRealPath : nil,
            ocrPage: isOCR ? pairing?.ocrPages[quote.pageNumber] : nil,
            ocrFingerprint: isOCR ? pairing?.ocrFingerprint : nil)
    }

    /// 在页文本中定位摘录句的 UTF-16 区间：精确匹配优先，去首尾空白回退。
    static func quoteRange(of sentence: String, in text: String) -> Range<Int>? {
        if let r = text.range(of: sentence) {
            return r.lowerBound.utf16Offset(in: text)..<r.upperBound.utf16Offset(in: text)
        }
        let trimmed = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, let r = text.range(of: trimmed) {
            return r.lowerBound.utf16Offset(in: text)..<r.upperBound.utf16Offset(in: text)
        }
        return nil
    }

    /// 「打开原书此页」：合成 hit 走既有 select/openGuard 管线，
    /// 双指纹守卫自动生效（OCR 句：显示在 OCR 文件页，可在阅读条切原件视图）。
    func openQuoteInBook(_ quote: Quote) async {
        guard let hit = hit(for: quote) else {
            quoteBlockedReason = L10n.quoteBookMissing
            return
        }
        quoteHit = hit
        quoteBlockedReason = nil
        await select(hit: hit)
        if let reason = openBlockedReason {
            quoteBlockedReason = reason
        }
    }

    func search() {
        let q = query
        searchedOnce = true
        isSearching = true
        searchTask?.cancel()   // 新搜取消旧搜（旧任务回写另由代次守卫挡）
        searchGeneration += 1
        let generation = searchGeneration
        searchTask = Task { @MainActor in
            guard let s = try? storeOrOpen() else {
                self.isSearching = false
                self.searchError = "库打开失败"
                return
            }
            let policy = self.policy
            // 工具书开关从设置页键透传（默认 false=不含）。
            let includeToolBooks = UserDefaults.standard.bool(forKey: "includeToolBooks")
            let filter = SearchFilter(
                authorContains: self.filterAuthor.isEmpty ? nil : self.filterAuthor,
                versionContains: self.filterVersion.isEmpty ? nil : self.filterVersion,
                languageEquals: self.filterLanguage.isEmpty ? nil : self.filterLanguage,
                sourceDomain: self.filterDomain.isEmpty ? nil : self.filterDomain,
                includeToolBooks: includeToolBooks
            )
            let openBookID = self.selectedHit?.bookID
            await Task.detached(priority: .userInitiated) { [generation] in
                do {
                    // 主检索入口经引擎注册表解析（偏好缺失/未知值
                    // fail-closed 回 fts5-default＝现引擎，检索语义零变化）。
                    let service = SearchEngineRegistry.resolve(UserDefaults.standard.string(forKey: SearchEngineRegistry.preferenceKey))
                        .init(store: s, policy: policy) // query-time policy re-check
                    // 两段式：阶段一只做书目级聚合（不物化任何页面行，快）；
                    // 阶段二（点开某本）按需加载该书全部命中。
                    let summaries = try service.matchingBooks(q, filter: filter)
                    let zeroHit = summaries.isEmpty ? try service.explainZeroHit(q) : nil
                    // 诊断面只在默认引擎上存在。
                    let diagnostics = (service as? SearchService)?.lastQueryDiagnostics
                    await MainActor.run {
                        self.applySearchResults(generation: generation,
                                                summaries: summaries, zeroHit: zeroHit,
                                                diagnostics: diagnostics, query: q,
                                                openBookID: openBookID)
                    }
                } catch {
                    await MainActor.run { [generation] in
                        guard generation == self.searchGeneration else { return }   // 乱序守卫
                        self.isSearching = false
                        self.hits = []
                        self.bookResults = []
                        self.totalMatchingPages = 0
                        self.truncatedNotice = nil
                        self.zeroHitExplanation = nil
                        self.searchError = String(describing: error)
                    }
                }
            }.value
        }
    }

    /// 检索结果回写与联动刷新（主线程；search 的 detached 完成侧）。
    /// 乱序守卫：两次连发时旧查询可能后完成——代次不匹配
    private func applySearchResults(generation: Int, summaries: [SearchService.BookHitSummary],
                                    zeroHit: ZeroHitExplanation?,
                                    diagnostics: QueryDiagnostics?, query: String,
                                    openBookID: String?) {
        guard generation == searchGeneration else { return }
        defer { isSearching = false }
        let groups = aggregateVersionGroups(summaries)
        self.bookResults = groups
        // Each work counts once: the group's total is its PRIMARY's
        // matching-page count (other versions never double-counted).
        self.totalMatchingPages = totalMatchingPagesAcrossGroups(groups)
        self.hits = []
        self.zeroHitExplanation = zeroHit
        self.truncatedNotice = nil
        self.searchError = nil
        self.sourceFilter = ""
        // New query invalidates per-book complete lists.
        bookFullHits = [:]
        bookFullTotalPages = [:]
        bookFullTruncated = []
        expandedGroupIDs = []
        // 最近一次查询分相诊断（调试面板读）。
        self.lastSearchDiagnostics = diagnostics
        // 当前查询的「上次选择」锚点（锚点行数据源；无记录/学习
        // 关闭即 nil＝不显示。展示层再校验 bookID 在当前结果内且页码有效）。
        self.lastSelectionAnchor = searchMemory.anchor(for: query)
        // 预览与书内分区数据随新查询失效。
        self.previewRows = []
        self.previewTruncatedNotice = nil
        // 书内分区：当前有打开书时并行跑该书 scope（独立
        // Task；行数与全库档该书记数走既有「双标」诚实呈现）。
        if let openBookID {
            self.loadBookScopeHits(query, bookID: openBookID)
        } else {
            self.bookScopeHits = []
            self.bookScopeBookID = nil
            self.bookScopeTotal = 0
        }
        // Zero-hit: the detail pane must not keep showing the previous
        // search's PDF next to a "no results" list (misleading).
        if summaries.isEmpty { self.closePDF() }
        history.record(query: query, hitCount: self.totalMatchingPages)
        self.refreshHistory()
    }

    // MARK: Policy re-check on open (not only at index time)

    func policyAllows(_ hit: SearchHit) -> String? {
        guard policy.evaluateBookID(hit.bookID) == .allowed else {
            return "该书目 ID 命中当前排除策略（查询/打开时复查）"
        }
        let allowed = policy.allowsBook(realPath: hit.filePath,
                                        rootPath: URL(fileURLWithPath: hit.filePath).deletingLastPathComponent().path,
                                        bookID: hit.bookID)
        if !allowed { return "该文件命中当前排除策略（查询/打开时复查）" }
        return nil
    }

    /// Pre-open/pre-send re-check: policy + BOTH fingerprints (original, and
    /// for OCR hits the OCR file). Any drift refuses open/send, fail closed.
    /// 结构债 (a)：全量 sha256 经
    /// sha256HexOffMain 出主线程（原同步实现 GB 级书首触哈希卡 UI 数秒）；
    /// 守卫语义逐字节不变（同一三重判定＋fail-closed），仅哈希执行线程变化。
    func openGuard(for hit: SearchHit) async -> String? {
        if let reason = policyAllows(hit) { return reason }
        let isOCR = hit.source == "ocr"
        let origMatches = await Fingerprint.sha256HexOffMain(ofFileAt: URL(fileURLWithPath: hit.filePath)) == hit.fingerprint
        var ocrMatches: Bool? = nil
        if isOCR {
            if let p = hit.ocrFilePath, let fp = await Fingerprint.sha256HexOffMain(ofFileAt: URL(fileURLWithPath: p)) {
                ocrMatches = (fp == hit.ocrFingerprint)
            } else {
                ocrMatches = false
            }
        }
        return HitRouter.fingerprintGuard(isOCR: isOCR, originalMatches: origMatches, ocrMatches: ocrMatches)
    }

    func select(hit: SearchHit, passage: DeepLink.Passage? = nil) async {
        selectionRequest &+= 1
        let request = selectionRequest
        let reason = await openGuard(for: hit)
        guard request == selectionRequest else { return }
        if let reason {
            openBlockedReason = reason
            access.stopAllAccess()
            selectedHit = nil
            return
        }
        var hit = hit
        if let passage {
            let original = URL(fileURLWithPath: hit.filePath)
            let fingerprint = hit.fingerprint
            let quote = await Task.detached(priority: .userInitiated) {
                try? VerifiedQuote.read(passage, original: original, fingerprint: fingerprint)
            }.value
            guard request == selectionRequest else { return }
            guard let quote, let anchored = HitRouter.passageHit(for: hit, quote: quote) else {
                postFavoriteNotice(L10n.passageUnavailable)
                return
            }
            hit = anchored
            sidebarSection = .search
            detailColumnVisible = true
            passageJump &+= 1
        }
        reselectedSameHit = passage == nil && Self.key(for: hit) == lastSelectedHitKey
        lastSelectedHitKey = Self.key(for: hit)
        // Hold security-scoped access while the selection is displayed
        // (covers reading the ORIGINAL and, for OCR hits, the OCR file).
        var roles: [LibraryAccess.Role] = [.library]
        if hit.source == "ocr" { roles.append(contentsOf: [.originalRoot, .ocrRoot]) }
        access.startAccess(roles)
        openBlockedReason = nil
        selectedHit = hit
        // 一次性学习——记录本查询的选中（同查询下次检索置顶显示
        // 锚点行；store 内部按开关门与空查询门自守，检索排序零参与）。
        if passage == nil {
            searchMemory.recordSelection(query: query, bookID: hit.bookID, page: hit.physicalPage)
        }
        sessionLedger.opened(hit.bookID, tabType: "pdf")
        sessionLedger.activated(hit.bookID, tabType: "pdf")
        // Load current metadata into the edit sheet (unknown stays empty).
        metaEditTitle = hit.title ?? ""
        metaEditAuthor = hit.author ?? ""
        metaEditVersion = hit.version ?? ""
        metaEditLanguage = hit.language ?? ""
        metaEditMessage = nil
    }

    /// 锚点行跳转——合成 hit 走既有 select/openGuard 管线
    ///（openQuoteInBook 同款；书不在库/非 ok/页越界如实处理，守卫自动生效）。
    func select(anchor: SearchSelectionAnchor) async {
        guard let s = try? storeOrOpen(), let b = try? s.book(byID: anchor.bookID), b.status == "ok" else { return }
        let page = min(max(1, anchor.page), max(1, b.pageCount))
        await select(hit: SearchHit(bookID: b.id, filePath: b.realPath, fileName: b.fileName,
                                    fingerprint: b.fingerprint, physicalPage: page, pageLabel: nil,
                                    printedPage: nil, pageCount: b.pageCount, title: b.title,
                                    author: b.author, version: b.version, language: b.language,
                                    matches: [], snippet: ""))
    }

    func closePDF() {
        selectionRequest &+= 1
        if let closing = selectedHit {
            sessionLedger.closed(closing.bookID, tabType: "pdf")
        }
        selectedHit = nil
        openBlockedReason = nil
        access.stopAllAccess()
        //书关闭即隐藏书内分区（不显示空壳）＋ 上下文失效。
        bookScopeHits = []
        bookScopeBookID = nil
        bookScopeTotal = 0
        hitContexts = [:]
    }

    // MARK: Metadata editing / sidecar import (index-only; originals untouched)

    func saveMetadataEdits() {
        guard let hit = selectedHit else { return }
        do {
            let s = try storeOrOpen()
            let ok = try s.updateMetadata(
                bookID: hit.bookID,
                title: metaEditTitle.isEmpty ? nil : metaEditTitle,
                author: metaEditAuthor.isEmpty ? nil : metaEditAuthor,
                version: metaEditVersion.isEmpty ? nil : metaEditVersion,
                language: metaEditLanguage.isEmpty ? nil : metaEditLanguage,
                source: "manual"
            )
            metaEditMessage = ok ? L10n.metaWriteSuccess : L10n.metaWriteMissingBook
            search() // refresh visible metadata
        } catch {
            metaEditMessage = L10n.metaWriteFailurePrefix + "\(error)"
        }
    }

    func importSidecar() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.json, .commaSeparatedText, .data]
        panel.prompt = "选择书目 sidecar（JSON/CSV）"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let s = try storeOrOpen()
            let data = try Data(contentsOf: url)
            let records: [MetadataRecord]
            switch url.pathExtension.lowercased() {
            case "json": records = try MetadataImporter.parseJSON(data)
            case "csv": records = try MetadataImporter.parseCSV(data)
            default:
                records = try (try? MetadataImporter.parseJSON(data)) ?? MetadataImporter.parseCSV(data)
            }
            let report = MetadataImporter.apply(records, store: s)
            metaEditMessage = "导入完成：应用 \(report.applied)，跳过 \(report.skipped.count)（未匹配的书目不猜测）"
            search()
        } catch {
            metaEditMessage = "导入失败: \(error)"
        }
    }

    var filteredLibraryBooks: [IndexStore.BookRow] {
        guard !libraryBookFilter.isEmpty else { return libraryBooks }
        let f = libraryBookFilter.lowercased()
        return libraryBooks.filter {
            $0.fileName.lowercased().contains(f)
                || ($0.title?.lowercased().contains(f) ?? false)
                || ($0.author?.lowercased().contains(f) ?? false)
        }
    }

    func sortKey(_ b: IndexStore.BookRow) -> String {
        (b.title ?? b.fileName).lowercased()
    }

    func openBookDetail(bookID: String) {
        guard let s = try? storeOrOpen() else { return }
        bookDetail = try? s.book(byID: bookID)
        bookDetailStat = (try? s.perBookPageStats())?.first { $0.bookID == bookID }
        if let b = bookDetail {
            bookDetailMetaEdit = (b.title ?? "", b.author ?? "", b.version ?? "", b.language ?? "")
        }
        bookDetailMessage = nil
    }

    func closeBookDetail() {
        bookDetail = nil
        bookDetailStat = nil
        bookDetailMessage = nil
    }

    func saveBookDetailMetadata() {
        guard let book = bookDetail else { return }
        do {
            let s = try storeOrOpen()
            let e = bookDetailMetaEdit
            let ok = try s.updateMetadata(
                bookID: book.id,
                title: e.title.isEmpty ? nil : e.title,
                author: e.author.isEmpty ? nil : e.author,
                version: e.version.isEmpty ? nil : e.version,
                language: e.language.isEmpty ? nil : e.language,
                source: "manual"
            )
            bookDetailMessage = ok ? L10n.metaWriteSuccess : L10n.metaWriteMissingBook
            reloadBookDetailFields()
            if !query.trimmingCharacters(in: .whitespaces).isEmpty { search() }
        } catch {
            bookDetailMessage = L10n.metaWriteFailurePrefix + "\(error)"
        }
    }

    func reloadBookDetailFields() {
        guard let book = bookDetail, let s = try? storeOrOpen(),
              let fresh = try? s.book(byID: book.id) else { return }
        bookDetail = fresh
        bookDetailMetaEdit = (fresh.title ?? "", fresh.author ?? "", fresh.version ?? "", fresh.language ?? "")
    }

    static func key(for hit: SearchHit) -> String {
        "\(hit.bookID)#\(hit.physicalPage)"
    }

    // MARK: - 检索增强批（App 侧组装）

    /// 档该书记数（候选基准）并存——两数走既有「双标」诚实呈现。
    func loadBookScopeHits(_ query: String, bookID: String) {
        Task(priority: .userInitiated) {
            do {
                let s = try storeOrOpen()
                let service = SearchService(store: s, policy: policy)
                var filter = SearchFilter()
                filter.bookIDEquals = bookID
                // 工具书开关透传（书内档与全库档同则）。
                filter.includeToolBooks = UserDefaults.standard.bool(forKey: "includeToolBooks")
                let result = try service.searchDetailed(
                    query, options: SearchOptions(limit: AppState.bookHitsLimitDefault, filter: filter))
                guard self.query == query, self.selectedHit?.bookID == bookID else { return }
                self.bookScopeHits = result.hits
                self.bookScopeBookID = bookID
                self.bookScopeTotal = result.totalPageMatches
            } catch {
                // 书内档失败不遮蔽全库档（如实空分区，不假称）。
                self.bookScopeHits = []
                self.bookScopeBookID = nil
                self.bookScopeTotal = 0
            }
        }
    }

    private static let bookHitsLimitDefault = 50

    //命中页预览：当前查询跑 searchDetailed（200/4 上限），逐条读命中
    /// 页行全文并经 SnippetHighlighter 组装高亮段（渲染层零猜测）。
    /// 重活在 Task.detached 后台线程跑（Task{} 会继承主 actor
    /// 把全库级检索压进 UI 线程），UI 状态写经 MainActor.run 回主线程。
    func loadPreviewHits() {
        guard !previewLoading else { return }
        previewLoading = true
        previewTruncatedNotice = nil
        let q = query
        Task.detached(priority: .userInitiated) {
            defer { Task { @MainActor in self.previewLoading = false } }
            do {
                // 主 actor 句柄/策略先取（storeOrOpen 属主线程纪律），重活在本 detached 线程。
                let s = try await MainActor.run { try self.storeOrOpen() }
                let policy = await MainActor.run { self.policy }
                let service = SearchService(store: s, policy: policy)
                var options = SearchOptions(limit: 200)
                options.perBookLimit = 4
                let result = try service.searchDetailed(q, options: options)
                var rows: [PreviewRow] = []
                for hit in result.hits {
                    // 命中页行全文（该来源页文本——OCR 命中即 OCR 页文本，
                    // 高亮坐标同源；零猜测：读不到行即跳过该条）。
                    guard let page = try s.page(bookID: hit.bookID, pageNumber: hit.physicalPage) else { continue }
                    let assembled = SnippetHighlighter.assemble(
                        fullText: page.textOriginal, ranges: hit.matches.map(\.originalUTF16Range))
                    rows.append(PreviewRow(fileName: hit.fileName, physicalPage: hit.physicalPage,
                                           isOCR: hit.source == "ocr", matchCount: hit.matches.count,
                                           snippet: assembled))
                }
                let rowsFinal = rows
                let hitCount = result.hits.count
                let total = result.totalPageMatches
                let truncated = result.truncated
                await MainActor.run {
                    self.previewRows = rowsFinal
                    if truncated {
                        self.previewTruncatedNotice = L10n.previewTruncated(hitCount, total)
                    }
                }
            } catch {
                await MainActor.run {
                    self.previewRows = []
                    self.previewTruncatedNotice = String(describing: error)
                }
            }
        }
    }

    //命中行上下文展开/收起（查询期零写库；无目录如实 nil）。
    func toggleContext(for hit: SearchHit) {
        let key = Self.key(for: hit)
        if hitContexts[key] != nil {
            hitContexts[key] = nil
            contextGenerations[key] = nil
            return
        }
        let gen = UUID()
        contextGenerations[key] = gen
        Task.detached(priority: .userInitiated) {
            do {
                let s = try await MainActor.run { try self.storeOrOpen() }
                let policy = await MainActor.run { self.policy }
                let service = SearchService(store: s, policy: policy)
                let context = try service.contextExpansion(bookID: hit.bookID, page: hit.physicalPage)
                await MainActor.run {
                    if self.contextGenerations[key] == gen {   // 期间未被收起/重开才回写
                        self.hitContexts[key] = context
                    }
                }
            } catch {
                // 上下文读取失败：不写假数据，如实留空（展开区显示无上下文）。
            }
        }
    }

    //相似文档（进程内缓存；未建倒排/单词书如实空列表）。
    /// /计算走后台线程（Task{} 会继承主 actor 把全库级
    /// 相似计算压进 UI 线程）；引擎带排除策略（策略排除书不进推荐）。
    func loadSimilarBooks(bookID: String) {
        if similarBooksFor == bookID { return }
        similarBooksFor = bookID
        similarLoading = true
        Task.detached(priority: .userInitiated) {
            defer { Task { @MainActor in self.similarLoading = false } }
            do {
                let s = try await MainActor.run { try self.storeOrOpen() }
                let engine: SimilarBooksEngine = await MainActor.run {
                    if let e = self.similarEngine { return e }
                    let e = SimilarBooksEngine(store: s, policy: self.policy)
                    self.similarEngine = e
                    return e
                }
                let result = try engine.similar(to: bookID)
                await MainActor.run {
                    if self.similarBooksFor == bookID {
                        self.similarBooks = result
                    }
                }
            } catch {
                await MainActor.run { self.similarBooks = [] }   // 失败如实空，不假称
            }
        }
    }

}

// MARK: - 前置页屏蔽（extension 追加块）

extension AppState {
    /// 书级正文起始物理页（nil = 未设置/库未开——不屏蔽，默认关）。
    /// storeOrOpen 主线程开库惯例（AppState.search 同款）。
    func frontMatterBodyStart(bookID: String) -> Int? {
        guard let s = try? storeOrOpen() else { return nil }
        return FrontMatterFilter.readBodyStartPage(store: s, bookID: bookID)
    }

    /// 手动校正写入（书详情面板；nil = 清除）。只写书级 meta 键，检索
    /// 链路零接触；写后既有查询结果重渲染即生效（视图层过滤每次重算）。
    func frontMatterWriteBodyStart(bookID: String, page: Int?) throws {
        guard let s = try? storeOrOpen() else {
            throw FrontMatterError("库未打开，无法保存正文起始页")
        }
        try FrontMatterFilter.writeBodyStartPage(page, store: s, bookID: bookID)
    }
}
