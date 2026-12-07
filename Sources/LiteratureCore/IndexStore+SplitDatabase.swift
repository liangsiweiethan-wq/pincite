import Foundation

// MARK: - IndexStore 两库分离装配、Schema 门禁与启动自愈（自 IndexStore.swift 拆分）

extension IndexStore {

    // MARK: — schema 版本门禁与启动自愈

    /// 门禁（init 已持锁调用）：库内 index_schema_version 高于应用已知版本
    /// 时抛错拒绝打开（明确提示升级应用，不静默降级）；无键（新库/老版本
    /// 库）或低于 → 放行，由 migrate 正常迁移。
    func enforceSchemaVersionGateLocked() throws {
        guard let stored = try? metaValueLocked(Self.indexSchemaVersionMetaKey),
              let v = Int(stored) else { return }
        guard v <= Self.currentSchemaVersion else {
            throw StoreError.description(
                "索引 schema 版本 v\(v) 高于本应用支持的最高版本 v\(Self.currentSchemaVersion)。" +
                "请升级应用后再打开该索引库（为防新版表/列语义被误读，拒绝静默降级）。")
        }
    }

    // MARK: - 两库分离装配/门禁/整库重建
    //
    // 切分边界：fulltext.db 承载 pages、pages_fts、bigram_index、pages_wfts
    // （FTS5 external-content 同库约束）、book_native_counts、ft_meta；index.db
    // 留全部用户/声明制数据（books/user_highlights/favorites/daily_quotes/
    // ocr_*/page_map/index_queue/index_pending/classification/reading_*/…）。
    // legacy 单库形态通过 main.pages 表是否存在判定。
    // 迁移命令延后到写通道就绪，避免引入时序耦合。

    /// main 侧 pages 表存在性（legacy 单库形态判定；O(1) sqlite_master 探针）。
    /// internal（migrations 扩展跨文件使用；搬移先例同款扩级）。
    func mainPagesTableExistsLocked() -> Bool {
        guard let stmt = try? db.prepare("SELECT 1 FROM main.sqlite_master WHERE type='table' AND name='pages';") else {
            return false
        }
        return (try? stmt.step()) == true
    }

    /// 读写形态装配（init 已持锁；先于 migrate）：legacy → 不 ATTACH 走
    /// 旧读路；split → ATTACH＋格式门禁，任何不符走整库重建（可再生语义，
    /// 与 main 版本门禁的 fail-closed 用户数据保护相反）。
    func setupFulltextLocked() throws {
        guard let ftURL = fulltextURL else { return }
        if mainPagesTableExistsLocked() {
            // legacy 单库（尚未迁移的旧格式）：绝不 ATTACH——main.pages
            // 会遮蔽 ft.pages 的未限定名解析，双份存在即语义事故。全量重排队
            // 等重建语义全部不适用（数据就在 main）。
            return
        }
        if FileManager.default.fileExists(atPath: ftURL.path) {
            do {
                try attachFulltextLocked(url: ftURL)
            } catch {
                // ATTACH 失败（文件损坏/半写）→ 整库重建（删件重来）。
                try rebuildFulltextLocked(reason: "ATTACH 失败: \(error)")
                return
            }
            if !fulltextSchemaValidLocked() {
                try rebuildFulltextLocked(reason: "fulltext 格式版本不符或 schema 缺失")
                return
            }
        } else {
            try createFulltextSchemaLocked()
            try requeueAllBooksForFulltextRebuildLocked()
        }
    }

    /// 副本形态装配（init 已持锁；只读连接）。三态见调用点注释。
    func attachFulltextForReplicaLocked() throws {
        guard let ftURL = fulltextURL else { return }
        if FileManager.default.fileExists(atPath: ftURL.path) {
            try attachFulltextLocked(url: ftURL)   // 失败即抛：副本不可自愈重建
            guard fulltextSchemaValidLocked() else {
                throw StoreError.description(
                    "索引副本 fulltext.db 格式版本不符（期望 v\(Self.currentFulltextFormatVersion)）。" +
                    "请回 Mac 端重建索引并重新上传副本（只读端不做重建）。")
            }
        } else if mainPagesTableExistsLocked() {
            // 旧副本（分离前快照）：不 ATTACH 走旧读路。
            return
        } else {
            throw StoreError.description(
                "索引副本缺少 fulltext.db 且 index.db 无页行，无法检索。" +
                "请回 Mac 端重新生成并上传副本（fail-closed，不假装可搜）。")
        }
    }

    /// ATTACH fulltext.db（本实现 sqlite 实证：ATTACH 接受绑定参数；读写连接
    /// 上附带件同连接可写，只读连接上一切写 SQLITE_READONLY——句柄层纪律）。
    func attachFulltextLocked(url: URL) throws {
        let stmt = try db.prepare("ATTACH DATABASE ? AS ft;")
        try stmt.bindText(1, url.path)
        try stmt.run()
        fulltextAttached = true
        if !isReadOnlyReplica {
            try db.exec("PRAGMA ft.journal_mode=WAL;")
        }
    }

    /// fulltext schema 有效性（每次开库 O(1) 探针）：ft_meta 版本键＋
    /// pages/pages_fts 存在性。
    private func fulltextSchemaValidLocked() -> Bool {
        guard let v = (try? ftMetaValueLocked("fulltext_format_version")) ?? nil,
              let ver = Int(v), ver == Self.currentFulltextFormatVersion else { return false }
        return hasFulltextObjectLocked(type: "table", name: "pages")
            && hasFulltextObjectLocked(type: "table", name: "pages_fts")
    }

    /// ft 侧对象存在性探针（照 LatinProjection.hasSqliteObjectLocked 同构）。
    func hasFulltextObjectLocked(type: String, name: String) -> Bool {
        guard let stmt = try? db.prepare("SELECT 1 FROM ft.sqlite_master WHERE type = ? AND name = ?;") else {
            return false
        }
        do {
            try stmt.bindText(1, type)
            try stmt.bindText(2, name)
        } catch { return false }
        return (try? stmt.step()) == true
    }

    /// ft_meta 读写（fulltext.db 自有元数据——独立表，不与 main.meta 混名）。
    func ftMetaValueLocked(_ key: String) throws -> String? {
        let stmt = try db.prepare("SELECT value FROM ft.ft_meta WHERE key = ?;")
        try stmt.bindText(1, key)
        defer { stmt.reset() }
        if try stmt.step() { return stmt.textOrNull(0) }
        return nil
    }

    /// 建空 fulltext schema（新装/重建共用；DDL 全量 ft. 限定——未限定
    /// CREATE 恒落 main，本实现 sqlite 实证）。ft.pages 去 FK：跨库下
    /// REFERENCES books ON DELETE CASCADE 不成立，删书靠既有显式删序
    /// （先 pages 后 books）＋开库孤儿清扫降级处理（文档化）。
    func createFulltextSchemaLocked() throws {
        guard let ftURL = fulltextURL else { return }
        if ftURL.pathComponents.count > 1 {
            try? FileManager.default.createDirectory(at: ftURL.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
        }
        try attachFulltextLocked(url: ftURL)
        try db.exec("""
        CREATE TABLE IF NOT EXISTS ft.ft_meta(
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS ft.pages(
            book_id TEXT NOT NULL,
            page_number INTEGER NOT NULL,
            label TEXT,
            printed_page INTEGER,
            text_original TEXT NOT NULL,
            text_norm TEXT NOT NULL,
            norm_starts BLOB NOT NULL,
            norm_ends BLOB NOT NULL,
            source TEXT NOT NULL DEFAULT 'native',
            text_latin TEXT NOT NULL DEFAULT '',
            PRIMARY KEY(book_id, page_number)
        );
        CREATE INDEX IF NOT EXISTS ft.idx_pages_book_source ON pages(book_id, source);
        CREATE TABLE IF NOT EXISTS ft.bigram_index(
            bigram TEXT PRIMARY KEY,
            rowids BLOB NOT NULL
        ) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS ft.book_native_counts(
            book_id TEXT PRIMARY KEY,
            native_count INTEGER NOT NULL
        ) WITHOUT ROWID;
        """)
        if searchMode == .fts5Trigram {
            let ok = db.tryExec("""
            CREATE VIRTUAL TABLE IF NOT EXISTS ft.pages_fts USING fts5(
                text_bigram,
                tokenize='unicode61',
                detail='none'
            );
            """)
            if !ok {
                searchMode = .likeFallback
                try setMetaValueLocked("search_mode", searchMode.rawValue)
            }
            _ = db.tryExec("""
            CREATE VIRTUAL TABLE IF NOT EXISTS ft.pages_wfts USING fts5(
                text_latin,
                content='pages',
                content_rowid='rowid',
                tokenize='unicode61'
            );
            CREATE TRIGGER IF NOT EXISTS ft.pages_wfts_ai AFTER INSERT ON pages BEGIN
                INSERT INTO pages_wfts(rowid, text_latin) VALUES (new.rowid, new.text_latin);
            END;
            CREATE TRIGGER IF NOT EXISTS ft.pages_wfts_ad AFTER DELETE ON pages BEGIN
                INSERT INTO pages_wfts(pages_wfts, rowid, text_latin) VALUES ('delete', old.rowid, old.text_latin);
            END;
            CREATE TRIGGER IF NOT EXISTS ft.pages_wfts_au AFTER UPDATE ON pages
                WHEN old.text_latin IS NOT new.text_latin BEGIN
                INSERT INTO pages_wfts(pages_wfts, rowid, text_latin) VALUES ('delete', old.rowid, old.text_latin);
                INSERT INTO pages_wfts(rowid, text_latin) VALUES (new.rowid, new.text_latin);
            END;
            """)
        }
        try db.exec("INSERT OR REPLACE INTO ft.ft_meta(key, value) VALUES('fulltext_format_version', '\(Self.currentFulltextFormatVersion)');")
    }

    /// 整库重建（缺口补齐）：DETACH → 删 fulltext.db 三件套 → 重建空
    /// schema → 全量重排队。重建失败如实抛错（pages 查询将不可用，坏搜索
    /// 好过静默假搜索）；重排队由 runQueued 在下一显式触发点逐册重抽取
    /// （缓存命中者近免费）。
    private func rebuildFulltextLocked(reason: String) throws {
        if fulltextAttached {
            _ = db.tryExec("DETACH DATABASE ft;")
            fulltextAttached = false
        }
        if let ftURL = fulltextURL {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: ftURL.path + suffix)
            }
        }
        try createFulltextSchemaLocked()
        try requeueAllBooksForFulltextRebuildLocked()
        try setMetaValueLocked("fulltext_rebuilt_at", String(Date().timeIntervalSince1970))
        try setMetaValueLocked("fulltext_rebuilt_reason", reason)
        FileHandle.standardError.write(Data(
            "[IndexStore] fulltext.db 已整库重建（\(reason)）；全部书已重排队。\n".utf8))
    }

    /// 全量重排队（已持锁；books 空＝新装零操作）。照既有基准
    /// enqueueBook 全部 books、queued_version=currentPipelineVersion。
    /// 卫语句：books 表尚未建（全新安装 init 期 setupFulltextLocked 先于
    /// migrate 的 baseline DDL 到达本点）→ 零操作直接返回——无书可排，
    /// 且 meta 表同样未建不能落痕。
    private func requeueAllBooksForFulltextRebuildLocked() throws {
        guard !isReadOnlyReplica else { return }
        let booksTableExists: Bool
        if let stmt = try? db.prepare("SELECT 1 FROM main.sqlite_master WHERE type='table' AND name='books';") {
            booksTableExists = (try? stmt.step()) == true
        } else {
            booksTableExists = false
        }
        guard booksTableExists else { return }
        let books = try allBooksLocked()
        for b in books {
            try enqueueBookLocked(b.id)
        }
        if !books.isEmpty {
            try setMetaValueLocked("fulltext_requeued_at", String(Date().timeIntervalSince1970))
        }
    }

    /// 快照恢复后的全文库作废重建（公开 API；
    /// 恢复旧 index.db 与现 fulltext.db 指纹错位：unchanged 文件由确定性
    /// 抽取天然一致，changed 文件的队列行多为 indexed@current 不在到期集，
    /// 被动收敛不完备）。App 恢复路径（restore 完成后）显式调用：删 ft 三
    /// 件套→重建空 schema→全量重排队（books 有实时抽取需求，缓存命中者
    public func invalidateFulltextAfterRestore() throws {
        lock.lock(); defer { lock.unlock() }
        guard !isReadOnlyReplica else { return }
        if fulltextAttached || FileManager.default.fileExists(atPath: fulltextURL?.path ?? "") {
            try rebuildFulltextLocked(reason: "快照恢复后全文库作废重建")
        }
    }

    /// ft 侧完整性自愈（selfHealIfNeededLocked 头部调用；已持锁）：
    /// 节流 quick_check（24h 同惯例，独立节流键）失败 → 整库重建。
    private func selfHealFulltextIfNeededLocked() throws {
        guard fulltextAttached else { return }
        let lastRaw = (try? metaValueLocked("ft_quickcheck_ok_at")) ?? nil
        let lastOK = lastRaw.flatMap { TimeInterval($0) } ?? 0
        guard Date().timeIntervalSince1970 - lastOK > Self.quickCheckInterval else { return }
        var verdict = ""
        if let stmt = try? db.prepare("PRAGMA ft.quick_check(1);") {
            if let hasRow = try? stmt.step(), hasRow { verdict = stmt.text(0) }
        }
        if verdict == "ok" {
            try setMetaValueLocked("ft_quickcheck_ok_at", String(Date().timeIntervalSince1970))
        } else {
            try rebuildFulltextLocked(reason: "PRAGMA ft.quick_check 异常: \(verdict.isEmpty ? "无结果" : verdict)")
            // 重建后 schema 全新：本周期不再二次自愈。
            try setMetaValueLocked("ft_quickcheck_ok_at", String(Date().timeIntervalSince1970))
        }
    }

    /// 孤儿清扫（删书规则的降级处理）：ft.pages 中 book_id 不在 main.books 的
    /// 行为可再生数据，清扫安全；随 quickCheck 节流同频（24h）低频执行。
    /// internal（FulltextSplitTests 清扫路径测试直呼；节流键由调用方置 0）。
    func sweepOrphanFulltextPagesLocked() throws {
        guard fulltextAttached, !isReadOnlyReplica else { return }
        let lastRaw = (try? metaValueLocked("orphan_sweep_at")) ?? nil
        let lastOK = lastRaw.flatMap { TimeInterval($0) } ?? 0
        guard Date().timeIntervalSince1970 - lastOK > Self.quickCheckInterval else { return }
        try db.exec("DELETE FROM ft.pages WHERE book_id NOT IN (SELECT id FROM main.books);")
        try setMetaValueLocked("orphan_sweep_at", String(Date().timeIntervalSince1970))
    }

    /// 启动自检（init 已持锁调用）：对 bigram 倒排表做轻量 sanity——
    func selfHealIfNeededLocked() throws {
        // ft 侧文件级完整性（节流 quick_check 失败 → 整库重建）
        // 与孤儿页清扫——均先于 LIKE 模式早退（与倒排表自愈正交）。
        try selfHealFulltextIfNeededLocked()
        try sweepOrphanFulltextPagesLocked()
        try selfHealWftsIfNeededLocked()   // 词级索引自愈（探针 O(1)，ready/dirty 键节流；见 LatinProjection.swift）
        guard searchMode == .fts5Trigram else { return }   // LIKE 模式无倒排表
        // 探针辅助：语句存在首行返回 true（O(1)，找到即停）。
        func hasRow(_ sql: String) -> Bool {
            guard let stmt = try? db.prepare(sql) else { return false }
            return (try? stmt.step()) == true
        }
        var reason: String?
        // 两库分离：bigram_index 随 pages 迁 ft——存在性探针必须 schema
        // 感知（未限定 sqlite_master 恒指 main，split 形态会误判缺失 →
        // DROP ft 侧真表＋在 main 误建影子，倒排路径整体断裂；本实现冒烟
        // 实证过该断裂形态后修复）。DROP/CREATE 同步 ft. 限定。
        let bidxSchema = fulltextAttached ? "ft" : "main"
        let tableExists = hasRow("SELECT name FROM \(bidxSchema).sqlite_master WHERE type='table' AND name='bigram_index';")
        if !tableExists {
            reason = "bigram_index 表缺失（外部删除或存储损坏）"
        } else {
            let built = (try? metaValueLocked("bidx_built_at")) != nil
            let dirty = (try? metaValueLocked("bidx_dirty")) == "1"
            if built, !dirty,
               !hasRow("SELECT 1 FROM bigram_index LIMIT 1;"),
               hasRow("SELECT 1 FROM pages WHERE TRIM(text_norm) != '' LIMIT 1;") {
                reason = "bigram_index 已建成未标脏但为空，而 pages 存在文本页"
            }
            if reason == nil {
                // quick_check 节流窗口（quickcheck_ok_at）：窗口内不重跑。
                let lastRaw = (try? metaValueLocked("quickcheck_ok_at")) ?? nil
                let lastOK = lastRaw.flatMap { TimeInterval($0) } ?? 0
                if Date().timeIntervalSince1970 - lastOK > Self.quickCheckInterval {
                    var verdict = ""
                    if let stmt = try? db.prepare("PRAGMA quick_check(1);") {
                        if let hasRow = try? stmt.step(), hasRow { verdict = stmt.text(0) }
                    }
                    if verdict == "ok" {
                        try setMetaValueLocked("quickcheck_ok_at", String(Date().timeIntervalSince1970))
                    } else {
                        reason = "PRAGMA quick_check 异常: \(verdict.isEmpty ? "无结果" : verdict)"
                    }
                }
            }
        }
        guard let reason else { return }
        do {
            _ = db.tryExec("DROP TABLE IF EXISTS \(ftQual)bigram_index;")
            guard db.tryExec("""
            CREATE TABLE IF NOT EXISTS \(ftQual)bigram_index(
                bigram TEXT PRIMARY KEY,
                rowids BLOB NOT NULL
            ) WITHOUT ROWID;
            """) else {
                throw StoreError.description("重建 bigram_index 的 DDL 执行失败")
            }
            try rebuildBigramInvertedIndexLocked()
        } catch {
            // 重建失败：置脏让下一次 ensureBigramIndexFresh 重试；查询侧
            // （candidatePageIDsViaInvertedIndexLocked）见脏标即走 FTS/LIKE。
            try? setMetaValueLocked("bidx_dirty", "1")
            try? setMetaValueLocked("last_selfheal_reason", "\(reason)；重建失败: \(error)")
            try? setMetaValueLocked("last_selfheal_at", String(Int(Date().timeIntervalSince1970)))
            try? setMetaValueLocked("last_selfheal_ok", "0")
            FileHandle.standardError.write(Data("[IndexStore] 自愈重建失败（搜索退化为 FTS/LIKE）: \(error)\n".utf8))
            return
        }
        try setMetaValueLocked("last_selfheal_at", String(Int(Date().timeIntervalSince1970)))
        try setMetaValueLocked("last_selfheal_reason", reason)
        try setMetaValueLocked("last_selfheal_ok", "1")
        FileHandle.standardError.write(Data("[IndexStore] 索引自愈完成: \(reason)\n".utf8))
    }
}
