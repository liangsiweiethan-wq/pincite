import Foundation

/// SQLite-backed index store.
public final class IndexStore {
    public static let expectedNormalizationVersion = 4
    /// Authoritative compile-time constant for FTS tokenizer version (bigram unicode61 = 2).
    /// Rejects databases with outdated or missing tokenizer version fail-closed.
    public static let expectedFTSTokenizerVersion = 2
    /// 现行索引 schema 迁移版本（与 migrate 末尾写入的
    /// `schema_version` / `index_schema_version` 对齐）。新增迁移时递增。
    public static let currentSchemaVersion = 13
    /// fulltext.db 自有格式版本
    /// （对齐 currentSchemaVersion 惯例）。全文索引库为可再生派生物——
    /// 版本不符/损坏 → 整库删除重建＋全量重排队（补齐缺口），绝不
    /// fail-closed 卡死用户（与 main 库版本门禁的用户数据保护语义相反）。
    public static let currentFulltextFormatVersion = 1
    /// 版本门禁 meta 键。写入现行迁移版本；读侧规则即向前兼容
    /// 语义：库版本 **低于** 应用已知版本 → 正常走既有逐版本迁移（旧索引
    /// 永远可读）；库版本 **高于** 应用已知版本 → 打开即报错提示升级应用
    /// （fail-closed，绝不静默降级读写——未知的新版本列/表语义被误读可能
    /// 损坏数据）。
    static let indexSchemaVersionMetaKey = "index_schema_version"
    /// quick_check 节流间隔。quick_check 对多 GB 库非平凡（遵循
    /// fts_probe_ok_v1 的成本先例：贵检查不每次启动跑）；成功一次记录
    /// 时间戳，超间隔才重跑。表存在性/行数比例 sanity 每次启动都跑。
    static let quickCheckInterval: TimeInterval = 24 * 3600
    /// 页统计覆盖索引名（收尾建索引的探测与 DDL 目标同名；DDL 本体在
    /// migrateSchemaV14）。
    public static let pageStatsIndexName = "idx_pages_stats"
    static let queryCachePrefix = "qc:"
    static let materializeParallelThreshold = 8_000
    static let materializeMaxWorkers = 8

    public private(set) var capabilities: FTS5Capabilities
    public internal(set) var searchMode: SearchMode

    internal let db: SQLiteDatabase
    /// 模内可见（PinyinBookIndex 扩展的同层封装需要）；仍不对模外暴露。
    let lock = NSLock()

    // MARK: - 两库分离
    //
    // 元数据库 index.db（随快照/备份走、含用户数据、损坏不可再生）与全文
    // 索引库 fulltext.db（可再生派生物、不参与快照/备份、损坏可整库重建）
    // 物理分离。单连接 + ATTACH 形态（最小爆炸半径）：ATTACH 后同连接跨库
    // JOIN/SQL 文本基本不变（books 在 main、pages 在 ft，未限定名照常解析；
    // 本实现 sqlite3 实证：未限定 SELECT 解析 ft、未限定 CREATE 落 main——
    // 故 ft 侧懒建表全部显式 ft. 限定）。跨库事务不保证原子（main 为 WAL），
    // 沿用 persist 写序纪律，不引入跨库事务假设。
    /// ft 侧限定前缀（split="" 的 legacy 与 "ft." 的分离形态二态）。
    /// 模内可见（migrations/queue 扩展同层使用）。
    var ftQual: String { fulltextAttached ? "ft." : "" }
    /// fulltext.db 当前是否已 ATTACH（split 形态 true；legacy 单库 false）。
    /// setter internal：migrations 扩展的搬迁函数需跨文件置位（同层封装先例）。
    var fulltextAttached = false
    /// fulltext.db 落点（init 推导或显式注入；快照/备份天然不含）。
    public private(set) var fulltextURL: URL?

    // MARK: Lifecycle

    /// 只读副本形态标记（setMetaValueLocked 卫语句读它）。
    private let readOnlyReplica: Bool
    private let performExpensiveSelfHeal: Bool
    /// migrateSchemaV14 是否可建页统计覆盖索引（见 Options 注释）。
    /// 改为 var——**唯一**写点是 `ensurePageStatsIndex`
    /// （锁内临时置真、调完还原），供刷新批收尾复用同一条 DDL 通道；开库
    /// 迁移仍按 Options 原值判定，App 日常启动行为逐字节不变。
    var allowPageStatsStatsIndex: Bool
    /// 只读守卫：队列消费循环据此直接返回空队列（消费白做不发起；
    /// 队列写本身已在 IndexStore+IndexQueue.swift 逐函数卫语句 no-op）。
    var isReadOnlyReplica: Bool { readOnlyReplica }

    // MARK: In-Memory Caches (internal for IndexStore+CandidateCache)

    var rowidToBookIDCache: [Int64: String]? = nil
    var allBooksCache: [String: BookRow]? = nil
    /// 全书页统计缓存（perBookPageStats 结果；失效点与上两件同款）。
    var perBookPageStatsCache: [BookPageStat]? = nil

    /// fulltextURL 传 nil 时由 init 内推导（index.db 同目录 fulltext.db）
    public init(path: URL, options: Options = Options(), fulltextURL: URL? = nil) throws {
        let __tOpen = Date()
        var __handleMs = 0.0, __migrateMs = 0.0, __selfhealMs = 0.0, __metaMs = 0.0
        if path.pathComponents.count > 1 {
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        // fulltext 落点推导——默认 index.db 同目录 fulltext.db，
        // AppState 等既有调用点零改动。legacy 单库形态下仅作记录不 ATTACH。
        self.fulltextURL = fulltextURL
            ?? path.deletingLastPathComponent().appendingPathComponent("fulltext.db")
        // 只读分支：副本文件走 SQLITE_OPEN_READONLY 在句柄层保证
        // 拿不到写权限（SQLiteDatabase.readOnlyFlags 既有， 快照源库
        // 同款——「绝不回退读写打开」契约互引）；默认路径 convenience 逐字
        // 不变（RW|CREATE|FULLMUTEX）。
        readOnlyReplica = options.readOnlyReplica
        performExpensiveSelfHeal = options.performExpensiveSelfHeal
        allowPageStatsStatsIndex = options.allowPageStatsStatsIndex
        if options.readOnlyReplica {
            db = try SQLiteDatabase(path: path.path, flags: SQLiteDatabase.readOnlyFlags)
        } else {
            db = try SQLiteDatabase(path: path.path)
        }
        __handleMs = Date().timeIntervalSince(__tOpen) * 1000
        let caps = FTS5Probe.probeOrDefault()
        capabilities = caps
        searchMode = (caps.fts5 && caps.trigramTokenizer && !options.forceFallbackSearch) ? .fts5Trigram : .likeFallback

        lock.lock()
        defer { lock.unlock() }
        if options.readOnlyReplica {
            try db.exec("PRAGMA foreign_keys=ON;")
            try db.exec("PRAGMA mmap_size=1073741824;")
            try db.exec("PRAGMA cache_size=-65536;")
            // schema 门禁（只读特化）：读出版本必须 == currentSchemaVersion
            // 才放行。高于 → 提示升级 App；低于/缺失 → 提示回 Mac 重建上传。
            // 只读端不做任何迁移（副本文件对句柄层只读，迁移本就不可行）。
            let stored = try? metaValueLocked(Self.indexSchemaVersionMetaKey)
            guard let stored, let v = Int(stored) else {
                throw StoreError.description(
                    "只读副本缺少 schema 版本标记（index_schema_version），无法确认版本兼容。" +
                    "请回 Mac 端重建索引并重新上传副本。")
            }
            guard v == Self.currentSchemaVersion else {
                throw StoreError.description(
                    v > Self.currentSchemaVersion
                        ? "索引副本 schema 版本 v\(v) 高于本应用支持的最高版本 v\(Self.currentSchemaVersion)，" +
                          "请升级 App 后再打开（fail-closed，不静默降级）。"
                        : "索引副本 schema 版本 v\(v) 低于本应用支持的版本 v\(Self.currentSchemaVersion)，" +
                          "请回 Mac 端重建索引并重新上传（只读端不做任何迁移）。")
            }
            if let storedVer = try metaValueLocked("normalization_version") {
                if let v = Int(storedVer), v != Self.expectedNormalizationVersion {
                    FileHandle.standardError.write(Data("[IndexStore] Warning: normalization version mismatch (found '\(storedVer)', expected '\(Self.expectedNormalizationVersion)'). Queries will be rejected until index is rebuilt.\n".utf8))
                }
            }
            try attachFulltextForReplicaLocked()
            __metaMs = Date().timeIntervalSince(__tOpen) * 1000 - __handleMs
            SearchPhaseTiming.emit("open total=\(SearchPhaseTiming.ms(Date().timeIntervalSince(__tOpen) * 1000))ms " +
                                   "handle=\(SearchPhaseTiming.ms(__handleMs))ms meta=\(SearchPhaseTiming.ms(__metaMs))ms readonly=true")
            return
        }
        try db.exec("PRAGMA journal_mode=WAL;")
        try db.exec("PRAGMA foreign_keys=ON;")
        // Query-latency tuning:  multi-GB libraries scan large btree
        // ranges for 2-char CJK LIKE fallbacks; mmap avoids per-page memcpy and
        // a bigger page cache keeps the hot range resident across queries.
        try db.exec("PRAGMA mmap_size=1073741824;")
        try db.exec("PRAGMA cache_size=-65536;")
        // 版本门禁（先于迁移）：库版本高于应用已知版本 → 明确报错
        // 提示升级应用，不做任何写操作；低于 → 正常走既有逐版本迁移。
        try enforceSchemaVersionGateLocked()
        // 双库装配：legacy 判定 / ATTACH / 格式门禁 / 损坏整库重建。
        // 必须先于 migrate——迁移的 baseline DDL 与全文 DDL 路由依赖
        // fulltextAttached 态。
        try setupFulltextLocked()
        let __tMigrate = Date()
        try migrate()
        __migrateMs = Date().timeIntervalSince(__tMigrate) * 1000
        // 启动自检：倒排表 sanity（表存在 + 行数比例 + 节流
        // quick_check），异常自动重建并把原因记入 meta。
        let __tHeal = Date()
        // Expensive FTS integrity scans and repair are maintenance-only. The
        // normal app path performs schema/version checks and O(1) probes during
        // open, then remains responsive; callers doing maintenance must opt in
        // explicitly with Options(performExpensiveSelfHeal: true).
        if performExpensiveSelfHeal {
            try selfHealIfNeededLocked()
        }
        __selfhealMs = Date().timeIntervalSince(__tHeal) * 1000
        let storedMode = try metaValueLocked("search_mode")
        if storedMode != nil && storedMode != searchMode.rawValue {
            // Mode is decided by the machine's SQLite + Options at creation time;
            // keep it stable afterwards so index contents stay interpretable.
            searchMode = SearchMode(rawValue: storedMode!) ?? searchMode
        } else if storedMode == nil {
            try setMetaValueLocked("search_mode", searchMode.rawValue)
        }
        if (try? metaValueLocked("sqlite_version")) != capabilities.sqliteVersion {
            try setMetaValueLocked("sqlite_version", capabilities.sqliteVersion)
        }
        if let storedVer = try metaValueLocked("normalization_version") {
            if let v = Int(storedVer), v != Self.expectedNormalizationVersion {
                FileHandle.standardError.write(Data("[IndexStore] Warning: normalization version mismatch (found '\(storedVer)', expected '\(Self.expectedNormalizationVersion)'). Queries will be rejected until index is rebuilt.\n".utf8))
            }
        }
        __metaMs = Date().timeIntervalSince(__tOpen) * 1000 - __handleMs - __migrateMs - __selfhealMs
        // 开库分阶段计时（探针激活才输出 stderr）：total=handle+migrate+
        // selfheal+meta；用于观察 quick_check 节流与 fts_probe_ok_v1 状态。
        SearchPhaseTiming.emit("open total=\(SearchPhaseTiming.ms(Date().timeIntervalSince(__tOpen) * 1000))ms " +
                               "handle=\(SearchPhaseTiming.ms(__handleMs))ms migrate=\(SearchPhaseTiming.ms(__migrateMs))ms " +
                               "selfheal=\(SearchPhaseTiming.ms(__selfhealMs))ms meta=\(SearchPhaseTiming.ms(__metaMs))ms readonly=false")
    }

    // MARK: 共享连接的统一执行入口

    /// 持本类 `lock` 执行一整段共享连接访问。
    internal func withSharedConnection<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    // MARK: Coverage statistics (indexed / no-text awaiting-OCR / error / ...)

    public func coverageStats() throws -> CoverageStats {
        lock.lock(); defer { lock.unlock() }
        var stats = CoverageStats(booksOK: 0, booksError: 0, pages: 0, pagesWithoutText: 0)
        let books = try db.prepare("SELECT status, COUNT(*) FROM books GROUP BY status;")
        while try books.step() {
            if books.text(0) == "error" { stats.booksError = Int(books.int(1)) }
            else { stats.booksOK += Int(books.int(1)) }
        }
        let pages = try db.prepare("SELECT COUNT(*) FROM pages;")
        if try pages.step() { stats.pages = Int(pages.int(0)) }
        let noText = try db.prepare("SELECT COUNT(*) FROM pages WHERE TRIM(text_norm) = '';")
        if try noText.step() { stats.pagesWithoutText = Int(noText.int(0)) }
        return stats
    }

    /// Per-book page statistics for honest coverage classification
    /// (full / partial / needs-ocr / unknown — see BookPageStat.coverage) and
    /// for zero-hit explanation. One row per book, including error books
    /// (indexedPages 0) via the LEFT JOIN.
    public func perBookPageStats() throws -> [BookPageStat] {
        lock.lock(); defer { lock.unlock() }
        if let cached = perBookPageStatsCache {
            return cached
        }
        var out: [BookPageStat] = []
        let stmt = try db.prepare("""
        SELECT b.id, b.status,
               COALESCE(pg.n, 0),
               COALESCE(tx.m, 0)
        FROM books b
        LEFT JOIN (SELECT book_id, COUNT(page_number) AS n
                     FROM \(ftQual)pages GROUP BY book_id) pg ON pg.book_id = b.id
        LEFT JOIN (SELECT book_id,
                          COALESCE(SUM(CASE WHEN TRIM(text_norm) = '' THEN 0 ELSE 1 END), 0) AS m
                     FROM \(ftQual)pages GROUP BY book_id) tx ON tx.book_id = b.id
        ORDER BY b.rel_path;
        """)
        while try stmt.step() {
            out.append(BookPageStat(bookID: stmt.text(0), status: stmt.text(1),
                                    indexedPages: Int(stmt.int(2)), pagesWithText: Int(stmt.int(3))))
        }
        perBookPageStatsCache = out
        return out
    }

    // MARK: - 页统计覆盖索引：按需补建

    /// 补建页统计覆盖索引（**复用 `migrateSchemaV14` 的同一条 DDL 通道**，
    /// 不另写 SQL）。设计取舍：
    ///
    /// - 该索引是性能增益，不是任何结果的正确性前提；因此本方法永不抛出——失败只以 `.failed` 如实
    @discardableResult
    public func ensurePageStatsIndex() -> PageStatsIndexResult {
        lock.lock(); defer { lock.unlock() }
        let started = Date()
        func outcome(_ o: PageStatsIndexResult.Outcome, _ msg: String? = nil) -> PageStatsIndexResult {
            PageStatsIndexResult(outcome: o, message: msg,
                                 seconds: Date().timeIntervalSince(started))
        }
        if readOnlyReplica { return outcome(.skipped) }
        guard hasSqliteObjectLocked(type: "table", name: "pages") else { return outcome(.skipped) }
        if hasSqliteObjectLocked(type: "index", name: Self.pageStatsIndexName) {
            return outcome(.alreadyPresent)
        }
        let previous = allowPageStatsStatsIndex
        allowPageStatsStatsIndex = true
        defer { allowPageStatsStatsIndex = previous }
        do {
            try migrateSchemaV14()
        } catch {
            return outcome(.failed, String(describing: error))
        }
        guard hasSqliteObjectLocked(type: "index", name: Self.pageStatsIndexName) else {
            return outcome(.failed, "CREATE INDEX 未报错但索引仍不存在")
        }
        return outcome(.built)
    }

    // MARK: Meta

    public var storedNormalizationVersion: Int? {
        lock.lock(); defer { lock.unlock() }
        guard let str = try? metaValueLocked("normalization_version") else { return nil }
        return Int(str)
    }

    public var isNormalizationVersionValid: Bool {
        lock.lock(); defer { lock.unlock() }
        return isNormalizationVersionValidLocked()
    }

    private func isNormalizationVersionValidLocked() -> Bool {
        guard let str = try? metaValueLocked("normalization_version"), let v = Int(str) else { return false }
        return v == Self.expectedNormalizationVersion
    }

    public func setNormalizationVersion(_ version: Int? = nil) throws {
        lock.lock(); defer { lock.unlock() }
        try setMetaValueLocked("normalization_version", String(version ?? Self.expectedNormalizationVersion))
    }

    public func metaValue(_ key: String) throws -> String? {
        lock.lock(); defer { lock.unlock() }
        return try metaValueLocked(key)
    }

    public func setMetaValue(_ key: String, _ value: String) throws {
        lock.lock(); defer { lock.unlock() }
        try setMetaValueLocked(key, value)
    }

    func metaValueLocked(_ key: String) throws -> String? {
        let stmt = try db.prepare("SELECT value FROM meta WHERE key = ?;")
        try stmt.bindText(1, key)
        defer { stmt.reset() }
        if try stmt.step() { return stmt.textOrNull(0) }
        return nil
    }

    func setMetaValueLocked(_ key: String, _ value: String) throws {
        // 只读纪律的关键一句：只读副本句柄上一切 meta 写（qc:/qt:
        // 查询级缓存、quickcheck 节流、search_mode 记录等）就地变 no-op，
        // 不抛错（检索路径调用点多带 try?，抛错反而破坏结果；放弃的只是
        // 缓存与记录——重复查询速度略降，结果零影响）。这句在即只读连接
        // 上永远不会真正写库。
        guard !readOnlyReplica else { return }
        let stmt = try db.prepare("INSERT INTO meta(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value;")
        try stmt.bindText(1, key)
        try stmt.bindText(2, value)
        try stmt.run()
    }

    // MARK: - Daily Quotes & Candidate Page Extraction

    /// Iterates through candidate pages (status='ok' books, non-empty text_norm) for quote extraction.
    public func forEachCandidatePage(block: (QuoteCandidatePage) throws -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        let stmt = try db.prepare("""
        SELECT p.book_id, b.file_name, p.page_number, p.text_original, p.text_norm, b.root_path
        FROM pages p
        JOIN books b ON b.id = p.book_id
        WHERE b.status = 'ok' AND TRIM(p.text_norm) != ''
        ORDER BY b.id, p.page_number;
        """)
        defer { stmt.reset() }
        while try stmt.step() {
            let page = QuoteCandidatePage(
                bookID: stmt.text(0),
                fileName: stmt.text(1),
                pageNumber: Int(stmt.int(2)),
                textOriginal: stmt.text(3),
                textNorm: stmt.text(4),
                rootPath: stmt.text(5)
            )
            try block(page)
        }
    }

    /// Idempotently writes quotes for the given date (deletes existing for date, then inserts).
    public func insertDailyQuotes(_ quotes: [Quote], forDate dateString: String) throws {
        lock.lock(); defer { lock.unlock() }
        try db.exec("BEGIN IMMEDIATE;")
        do {
            let del = try db.prepare("DELETE FROM daily_quotes WHERE quote_date = ?;")
            try del.bindText(1, dateString)
            try del.run()

            let ins = try db.prepare("""
            INSERT INTO daily_quotes(book_id, page_number, sentence, quote_date)
            VALUES(?, ?, ?, ?);
            """)
            for q in quotes {
                ins.reset(); ins.clearBindings()
                try ins.bindText(1, q.bookID)
                try ins.bindInt(2, Int64(q.pageNumber))
                try ins.bindText(3, q.sentence)
                try ins.bindText(4, dateString)
                try ins.run()
            }
            try db.exec("COMMIT;")
        } catch {
            db.tryExec("ROLLBACK;")
            throw error
        }
    }

    /// Returns all daily quotes from the store ordered by ID ascending.
    public func allDailyQuotes() throws -> [Quote] {
        lock.lock(); defer { lock.unlock() }
        let stmt = try db.prepare("""
        SELECT q.id, q.book_id, COALESCE(b.file_name, ''), q.page_number, q.sentence, q.quote_date
        FROM daily_quotes q
        LEFT JOIN books b ON b.id = q.book_id
        ORDER BY q.id ASC;
        """)
        defer { stmt.reset() }
        var rows: [Quote] = []
        while try stmt.step() {
            rows.append(Quote(
                id: stmt.int(0),
                bookID: stmt.text(1),
                fileName: stmt.text(2),
                pageNumber: Int(stmt.int(3)),
                sentence: stmt.text(4),
                quoteDate: stmt.text(5)
            ))
        }
        return rows
    }

    /// Returns the total number of rows in daily_quotes.
    public func dailyQuotesCount() throws -> Int {
        lock.lock(); defer { lock.unlock() }
        let stmt = try db.prepare("SELECT COUNT(*) FROM daily_quotes;")
        defer { stmt.reset() }
        if try stmt.step() { return Int(stmt.int(0)) }
        return 0
    }
}

extension SQLiteDatabase.Statement {
    // intOrNull lives inside SQLiteDatabase.Statement (see SQLiteDatabase.swift).
}
