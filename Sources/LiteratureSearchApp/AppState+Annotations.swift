import AppKit
import Foundation
import LiteratureCore
import LiteratureSearchUI

extension AppState {
    /// 导出目录 URL（exportSnapshot 等“导出动作”的初始落点）。
    var exportDirectoryURL: URL {
        URL(fileURLWithPath: exportDirectoryPath, isDirectory: true)
    }

    /// 「更改导出目录」：NSOpenPanel 选目录 → UserDefaults 持久化。
    @MainActor
    func chooseExportDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.storageChooseExportDir
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exportDirectoryPath = url.path
        UserDefaults.standard.set(url.path, forKey: Self.exportDirectoryDefaultsKey)
    }

    /// 删除请求唯一入口（四个删除调用点全部上抛至此）：softDelete → 置
    /// notice → 5 秒到点清 nil。已删/不存在（changes==0 抛错）静默返回，
    /// 不重复上抛。
    @MainActor
    func requestAnnotationDelete(_ highlight: UserHighlight) {
        requestAnnotationDelete(id: highlight.id)
    }

    /// id 形态入口：PDF 选区操作条与标注菜单两条通道只有高亮 id（不重构
    /// 视图层级取整行），语义与整行入口完全一致。
    @MainActor
    func requestAnnotationDelete(id: Int64) {
        assert(Thread.isMainThread, "annotation deletes must run on the main thread")
        guard let store = highlightStore else { return }
        guard (try? store.softDelete(id: id)) != nil else { return }
        highlightsVersion &+= 1
        annotationUndoExpiryTask?.cancel()
        let notice = AnnotationUndo.makeNotice(highlightID: id, issuedAt: Date())
        annotationUndo = notice
        annotationUndoExpiryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(AnnotationUndo.windowSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.expireAnnotationUndo(ifSameAs: notice)
        }
    }

    /// 撤销：窗口内点「撤销」→ restore（批注原样回来，墓碑清空）。
    @MainActor
    func undoAnnotationDelete() {
        assert(Thread.isMainThread, "annotation undo must run on the main thread")
        guard let notice = annotationUndo else { return }
        annotationUndoExpiryTask?.cancel()
        annotationUndo = nil
        guard let store = highlightStore else { return }
        // 恢复失败（行已被外部硬删等）不问题：toast 照收，版本号照 bump。
        _ = try? store.restore(id: notice.highlightID)
        highlightsVersion &+= 1
    }

    /// 到点清理：只收 toast，不做二次硬删（约束：墓碑永久保留）。
    @MainActor
    private func expireAnnotationUndo(ifSameAs notice: AnnotationUndoNotice) {
        if annotationUndo == notice { annotationUndo = nil }
    }

    // MARK: 批注区查询桥接（薄封装；主线程纪律照侧边面板先例）

    //跨书分页窗口（摘录板/总列表数据源； allHighlights 透传）。
    func excerptWindows(limit: Int, offset: Int) -> [UserHighlight] {
        assert(Thread.isMainThread, "annotation queries must run on the main thread")
        guard let store = highlightStore else { return [] }
        return (try? store.allHighlights(limit: limit, offset: offset, viewSource: nil)) ?? []
    }

    /// 跨书总数（分页「已加载/共 N」如实标注）。
    func annotationTotalCount() -> Int {
        assert(Thread.isMainThread, "annotation queries must run on the main thread")
        guard let store = highlightStore else { return 0 }
        return (try? store.allHighlightsCount()) ?? 0
    }

    /// 每书计数（摘录板分组头徽标；withNote = 带注行数）。
    func excerptBookCounts() -> [(bookID: String, total: Int, withNote: Int)] {
        assert(Thread.isMainThread, "annotation queries must run on the main thread")
        guard let store = highlightStore else { return [] }
        return (try? store.highlightsByBookCounts()) ?? []
    }

    /// created_at 区间窗口（每日回顾数据源；区间换算在视图侧纯函数）。
    func reviewWindows(from: Date?, to: Date?, limit: Int, offset: Int) -> [UserHighlight] {
        assert(Thread.isMainThread, "annotation queries must run on the main thread")
        guard let store = highlightStore else { return [] }
        return (try? store.highlightsCreated(from: from, to: to, limit: limit, offset: offset)) ?? []
    }

    /// created_at 区间总数（每日回顾「共 N 条」如实标注）。
    func reviewTotalCount(from: Date?, to: Date?) -> Int {
        assert(Thread.isMainThread, "annotation queries must run on the main thread")
        guard let store = highlightStore else { return 0 }
        return (try? store.highlightsCreatedCount(from: from, to: to)) ?? 0
    }

    /// 触发一次批量导出（后台 Task 跑管道；书间检查取消；进度/汇总回主线程）。
    /// 三条注入（三轨页码行/颜色名/文件名清洗）全部取既有 App 层实现；引注
    /// 数据在主线程先取好再进 detached（管道回调闭包非隔离可执行）。
    func runAnnotationExport(directory: URL, selection: AnnotationExportSelection) {
        guard annotationExportTask == nil else { return }
        guard let s = try? storeOrOpen(), let store = highlightStore else {
            annotationExportError = L10n.annotationExportStoreUnavailable
            return
        }
        let citationRows = citationExportRows()
        let citationsMD = citationsMarkdown()
        annotationExportError = nil
        annotationExportSummary = nil
        annotationExportRunning = true
        annotationExportProgress = AnnotationExportProgress(total: 0, done: 0, failed: 0, currentBook: nil)
        annotationExportTask = Task.detached(priority: .userInitiated) { [weak self] in
            let pipeline = AnnotationExportPipeline(highlightStore: store, indexStore: s)
            do {
                let summary = try pipeline.run(
                    directory: directory, selection: selection,
                    citations: citationRows,
                    citationsMarkdown: citationsMD,
                    pageTrackText: { bookID, page in
                        let line = AppState.pageTrackLine(store: s, bookID: bookID, pageNumber: page)
                        return line.isEmpty ? L10n.highlightsPageLabel(page) : line
                    },
                    colorName: { color in
                        AppState.exportColorName(color)
                    },
                    cleanName: { CitationFormatter.cleanFileName($0) },
                    shouldCancel: { Task.isCancelled },
                    progress: { value in
                        Task { @MainActor in self?.annotationExportProgress = value }
                    })
                await MainActor.run { [weak self] in
                    self?.annotationExportSummary = summary
                    if summary.allFailed {
                        self?.annotationExportError = L10n.annotationExportAllFailed
                    }
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.annotationExportError = String(describing: error)
                }
            }
            await MainActor.run { [weak self] in
                self?.annotationExportTask = nil
                self?.annotationExportRunning = false
            }
        }
    }

    /// 取消当前导出（书间生效；已写文件保留如实报告）。
    func cancelAnnotationExport() {
        annotationExportTask?.cancel()
    }

    /// 引注 CSV 行（books 全表投影；citation 串走 CitationFormatter 既有体例）。
    private func citationExportRows() -> [AnnotationExportCitationRow] {
        guard let s = try? storeOrOpen(), let books = try? s.allBooks() else { return [] }
        return books.map { book in
            AnnotationExportCitationRow(
                author: book.author ?? "", title: book.title ?? "",
                version: book.version ?? "", language: book.language ?? "",
                fileName: book.fileName,
                citation: CitationFormatter.bookCitation(fileName: book.fileName,
                                                         title: book.title))
        }
    }

    /// 引注 MD（bibliography 一行一书；books 全表）。
    private func citationsMarkdown() -> String {
        guard let s = try? storeOrOpen(), let books = try? s.allBooks() else { return "" }
        return CitationFormatter.bibliography(
            books.map { (fileName: $0.fileName, title: $0.title) },
            style: .faxueYinzhuShouce)
    }

    /// 三轨页码行（非隔离静态：detached 导出任务内可用；照 highlightsExport
    /// Markdown 同款组装——物理/标签/印刷页，印刷页经 PageNumberService）。
    /// `s` 由调用方传入（IndexStore 线程安全读），不触 MainActor 状态。
    nonisolated private static func pageTrackLine(store s: IndexStore,
                                                  bookID: String, pageNumber: Int) -> String {
        guard let book = try? s.book(byID: bookID) else { return "" }
        let page = try? s.page(bookID: bookID, pageNumber: pageNumber)
        let hit = SearchHit(bookID: book.id, filePath: book.realPath, fileName: book.fileName,
                            fingerprint: book.fingerprint, physicalPage: pageNumber,
                            pageLabel: page?.label, printedPage: nil,
                            pageCount: book.pageCount, title: book.title, author: book.author,
                            version: book.version, language: book.language,
                            matches: [], snippet: "", source: "native")
        return HitRouter.threeTrackPageText(
            for: hit,
            printed: PageNumberService.forStore(s).printedPage(bookID: bookID,
                                                               physical: pageNumber))
    }

    // MARK: - 高亮与收藏（阅读侧视图层支撑）

    func postFavoriteNotice(_ text: String) {
        lastFavoriteNotice = text
        favoriteNoticeTask?.cancel()
        favoriteNoticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            self?.lastFavoriteNotice = nil
        }
    }

    func favoriteBook(bookID: String, fileName: String, title: String?) {
        guard let store = favoritesStore else { postFavoriteNotice(L10n.favoriteAddFailed); return }
        do {
            _ = try store.add(.book(bookID: bookID, fileName: fileName, title: title))
            postFavoriteNotice(L10n.favoriteAddedBook)
        } catch { postFavoriteNotice(L10n.favoriteAddFailed) }
    }

    func favoritePage(_ hit: SearchHit) {
        guard let store = favoritesStore else { postFavoriteNotice(L10n.favoriteAddFailed); return }
        let range = hit.matches.first?.originalUTF16Range
        do {
            _ = try store.add(.page(bookID: hit.bookID, fileName: hit.fileName,
                                    pageNumber: hit.physicalPage, snippet: hit.snippet,
                                    utf16Start: range?.lowerBound, utf16End: range?.upperBound))
            postFavoriteNotice(L10n.favoriteAddedPage)
        } catch { postFavoriteNotice(L10n.favoriteAddFailed) }
    }

    func favoriteQuote() {
        guard let store = favoritesStore, let quote = todayQuote else {
            postFavoriteNotice(L10n.favoriteAddFailed); return
        }
        do {
            _ = try store.add(.quote(bookID: quote.bookID, fileName: quote.fileName,
                                     pageNumber: quote.pageNumber, sentence: quote.sentence))
            postFavoriteNotice(L10n.favoriteAddedQuote)
        } catch { postFavoriteNotice(L10n.favoriteAddFailed) }
    }

    func favoriteCurrentSearch() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard let store = favoritesStore, !q.isEmpty else {
            postFavoriteNotice(L10n.favoriteAddFailed); return
        }
        do {
            _ = try store.add(.search(query: q))
            postFavoriteNotice(L10n.favoriteAddedSearch)
        } catch { postFavoriteNotice(L10n.favoriteAddFailed) }
    }

    /// 存为智能集合——query＋过滤四件（:37-43 @Published）整体
    /// 入库（集合存条件本身，FavoritesView 打开时经 state.search 现算，
    /// 零快照）。filter 组装照 search 内既有基准；四件全空存 nil（等价
    /// 无条件）。旧 favoriteCurrentSearch 入口原样保留。
    func saveCurrentSearchAsSmartCollection() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard let store = favoritesStore, !q.isEmpty else {
            postFavoriteNotice(L10n.favoriteAddFailed); return
        }
        let filter = SearchFilter(
            authorContains: filterAuthor.isEmpty ? nil : filterAuthor,
            versionContains: filterVersion.isEmpty ? nil : filterVersion,
            languageEquals: filterLanguage.isEmpty ? nil : filterLanguage,
            sourceDomain: filterDomain.isEmpty ? nil : filterDomain)
        do {
            _ = try store.add(.smartSearch(query: q, filter: filter.isActive ? filter : nil))
            postFavoriteNotice(L10n.favoriteAddedSmartSearch)
        } catch { postFavoriteNotice(L10n.favoriteAddFailed) }
    }

    /// 设置页「立即归类」（两处显式时机之一——无
    /// Timer 无常驻）。主线程只取库句柄（storeOrOpen 纪律），求值落后台。
    func runClassificationNow() {
        guard let store = classificationStore else {
            classificationMessage = L10n.classificationFailed
            return
        }
        // 主线程落地走 let 常量闭包（detached 内不捕 var self——不新增
        // Sendable 捕获 warning；求值仍全程后台，主线程零阻塞）。
        let finish: @MainActor (String) -> Void = { [weak self] message in
            self?.classificationMessage = message
        }
        Task.detached(priority: .userInitiated) {
            do {
                let report = try store.classifyAll()
                let skipped = report.disabledSkipped + report.invalidSkipped
                await finish(L10n.classificationResult(
                    report.classified, report.unclassified, skipped))
            } catch {
                await finish(L10n.classificationFailed)
            }
        }
    }

    /// open 动词：书在库中才动作；书缺 → 显式 toast 不静默。page=nil 走
    /// 既有书级打开（openBookDetail，不开页）；page 非 nil 走 openBookPage
    ///（synthesizedHit→select，openGuard 双指纹自动生效），页不在也显式报。
    func deepLinkOpen(doc: String, page: Int?, highlight: Int64?) async {
        guard let s = try? storeOrOpen(), (try? s.book(byID: doc)) != nil else {
            postFavoriteNotice(L10n.deepLinkBookMissing)
            return
        }
        if let highlight {
            let rows = (try? highlightStore?.highlightsForBook(doc, viewSource: nil)) ?? nil
            guard let pageFromRow = rows.flatMap({ DeepLink.highlightPage(in: $0, id: highlight) }) else {
                postFavoriteNotice(L10n.deepLinkHighlightMissing)
                return
            }
            await openBookPage(bookID: doc, pageNumber: pageFromRow)
            return
        }
        guard let page else {
            openBookDetail(bookID: doc)
            return
        }
        guard synthesizedHit(bookID: doc, pageNumber: page) != nil else {
            postFavoriteNotice(L10n.deepLinkPageMissing)
            return
        }
        await openBookPage(bookID: doc, pageNumber: page)
    }

    /// collection 动词：行在库中才动作（缺行显式 toast）；命中则切收藏页
    /// 并把行 ID 交给视图选中。
    func deepLinkCollection(id: Int64) {
        guard let store = favoritesStore,
              let all = try? store.all(), all.contains(where: { $0.id == id }) else {
            postFavoriteNotice(L10n.deepLinkCollectionMissing)
            return
        }
        sidebarSection = .favorites
        favoriteFocusID = id
    }

    /// 「跳原文」通用入口（高亮列表 / 收藏列表共用）：合成无命中 hit 走既有
    /// select/openGuard 管线（双指纹自动生效；OCR 页自动落到 OCR 文件视图，
    /// 坐标纪律不变：坐标留在相应文件，绝不跨文件映射）。
    /// 成功路径记会话账本（opened＋activated）。
    func openBookPage(bookID: String, pageNumber: Int) async {
        guard let hit = synthesizedHit(bookID: bookID, pageNumber: pageNumber) else { return }
        await select(hit: hit)
    }

    /// 无命中 hit 合成（自 openBookPage 抽出供对照台复用；行为逐字
    /// 不变——bookID/page 不可得返回 nil，不猜）。
    func synthesizedHit(bookID: String, pageNumber: Int) -> SearchHit? {
        guard let s = try? storeOrOpen(),
              let book = try? s.book(byID: bookID),
              let page = try? s.page(bookID: bookID, pageNumber: pageNumber) else { return nil }
        let pairing = try? s.ocrPairing(bookID: bookID)
        let isOCR = pairing?.ocrSourcedPages.contains(pageNumber) ?? false
        return SearchHit(
            bookID: book.id, filePath: book.realPath, fileName: book.fileName,
            fingerprint: book.fingerprint, physicalPage: pageNumber,
            pageLabel: page.label, printedPage: page.printedPage, pageCount: book.pageCount,
            title: book.title, author: book.author, version: book.version, language: book.language,
            matches: [], snippet: "", source: isOCR ? "ocr" : "native",
            ocrFilePath: isOCR ? pairing?.ocrRealPath : nil,
            ocrPage: isOCR ? pairing?.ocrPages[pageNumber] : nil,
            ocrFingerprint: isOCR ? pairing?.ocrFingerprint : nil)
    }

    /// Smart Jump 外链引文跳转：调既有 resolveCitation
    /// 跨库解析（同名书 → 同作者+年份 → 全库检索回退，检索匹配语义零改动），
    /// 命中走 openBookPage 既有管线（select/openGuard/双指纹守卫原样生效）；
    /// 未命中打 3 秒瞬态回执。解析是 SQLite 只读，放后台线程，回主线程落地。
    func smartJumpCitation(_ target: CitationTargetKind) {
        guard let s = try? storeOrOpen() else {
            postFavoriteNotice(L10n.citationNotFound)
            return
        }
        let service = SearchService(store: s, policy: policy)
        let currentBookID = selectedHit?.bookID
        Task.detached(priority: .userInitiated) {
            let resolved = try? service.resolveCitation(target: target, currentBookID: currentBookID)
                await MainActor.run {
                    guard let resolved else {
                        self.postFavoriteNotice(L10n.citationNotFound)
                        return
                    }
                    Task { await self.openBookPage(bookID: resolved.bookID, pageNumber: resolved.pageNumber) }
                }
        }
    }

    /// 高亮列表预览：从索引页原文按 utf16 区间切片（页缺失/越界返回 nil，不猜）。
    func highlightSnippet(bookID: String, pageNumber: Int, range: Range<Int>) -> String? {
        guard let s = try? storeOrOpen(),
              let page = try? s.page(bookID: bookID, pageNumber: pageNumber) else { return nil }
        let utf16 = page.textOriginal.utf16
        guard range.lowerBound >= 0, range.upperBound <= utf16.count,
              range.lowerBound < range.upperBound else { return nil }
        let start = utf16.index(utf16.startIndex, offsetBy: range.lowerBound)
        let end = utf16.index(utf16.startIndex, offsetBy: range.upperBound)
        return String(decoding: utf16[start..<end], as: UTF16.self)
    }

    /// 整页原文（TTS 朗读用；只读索引库 text_original，原书 PDF 不碰）。
    func pageOriginalText(bookID: String, pageNumber: Int) -> String? {
        guard let s = try? storeOrOpen(),
              let page = try? s.page(bookID: bookID, pageNumber: pageNumber) else { return nil }
        return page.textOriginal
    }

    /// 高亮导出 Markdown：三轨页码行复用 HitRouter.threeTrackPageText；
    /// user_highlights 锚定原书物理页，source 恒 native（绝不带 OCR 轨）。
    /// 缺书/缺库/无有效条目返回 nil；切片失效回退 anchorText，不猜。
    /// 返回 (书名, Markdown)——书名为 books.title（未知回退 fileName），供
    /// NSSavePanel 默认文件名与 `# ` 标题行共用同一来源。
    func highlightsExportMarkdown(bookID: String) -> (title: String, markdown: String)? {
        guard let s = try? storeOrOpen(),
              let book = try? s.book(byID: bookID),
              let store = highlightStore else { return nil }
        let highlights = (try? store.verifiedHighlightsForBook(bookID)) ?? []
        guard !highlights.isEmpty else { return nil }
        var entries: [HighlightExportEntry] = []
        var trackCache: [Int: String] = [:]
        for h in highlights {
            let text: String
            if h.anchorVerified == 1,
               let slice = highlightSnippet(bookID: h.bookID, pageNumber: h.pageNumber,
                                            range: h.utf16Start..<h.utf16End), !slice.isEmpty {
                text = slice
            } else if !h.anchorText.isEmpty {
                text = h.anchorText
            } else {
                continue
            }
            let track: String
            if let cached = trackCache[h.pageNumber] {
                track = cached
            } else {
                let page = try? s.page(bookID: bookID, pageNumber: h.pageNumber)
                let hit = SearchHit(bookID: book.id, filePath: book.realPath, fileName: book.fileName,
                                    fingerprint: book.fingerprint, physicalPage: h.pageNumber,
                                    pageLabel: page?.label, printedPage: nil,
                                    pageCount: book.pageCount, title: book.title, author: book.author,
                                    version: book.version, language: book.language,
                                    matches: [], snippet: "", source: "native")
                track = HitRouter.threeTrackPageText(
                    for: hit, printed: printedPage(bookID: bookID, physical: h.pageNumber))
                trackCache[h.pageNumber] = track
            }
            entries.append(HighlightExportEntry(pageNumber: h.pageNumber, pageTrackText: track,
                                                text: text, note: h.note,
                                                colorName: Self.exportColorName(h.color)))
        }
        guard !entries.isEmpty else { return nil }
        let title = book.title ?? book.fileName
        return (title, HighlightExport.markdown(bookTitle: title, entries: entries))
    }

    /// 非隔离静态（detached 导出任务的 colorName 注入也在用；
    /// 纯查表无状态，主线程既有调用不受影响）。
    nonisolated private static func exportColorName(_ color: HighlightColor) -> String {
        switch color {
        case .yellow: return L10n.menuHighlightYellow
        case .green: return L10n.menuHighlightGreen
        case .blue: return L10n.menuHighlightBlue
        case .red: return L10n.menuHighlightRed
        }
    }

    func copyBookCitations(_ books: [CitationSource]) {
        let text = CitationFormatter.bibliography(
            books.map { (fileName: $0.fileName, title: $0.title) },
            style: citationStyle)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func copyBooksBibtex(_ books: [CitationSource]) {
        // 批量导出走 bibtexBatch：同批键冲突自动 -2/-3 消解，导出的 .bib 键唯一
        let text = CitationFormatter.bibtexBatch(books.map {
            ($0.fileName, $0.title, $0.author, $0.language)
        })
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func copyString(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

}
