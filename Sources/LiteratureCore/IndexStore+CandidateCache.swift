import Foundation

// MARK: - IndexStore 候选缓存、倒排索引、内存映射与下推过滤（自 IndexStore.swift 拆分）

extension IndexStore {

    // MARK: Query candidate cache (persisted; latency slice)
    //
    // A 2-char CJK term cannot use the trigram index (3-gram minimum) and falls
    // back to a full LIKE scan of the pages btree — seconds on multi-GB
    // libraries. The INTERSECTED candidate row-id set for a normalized query is
    // cached in the meta namespace and reused verbatim; ANY write that can
    // change page content purges the whole namespace (writes are rare, purge is
    // one DELETE).

    public func cachedCandidateRowIDs(normalizedQuery: String) throws -> [String]? {
        lock.lock(); defer { lock.unlock() }
        guard let raw = try metaValueLocked(Self.queryCachePrefix + normalizedQuery),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode([String].self, from: data)
    }

    public func storeCandidateRowIDsCache(normalizedQuery: String, rowIDs: [String]) throws {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? JSONEncoder().encode(rowIDs),
              let json = String(data: data, encoding: .utf8) else { return }
        try setMetaValueLocked(Self.queryCachePrefix + normalizedQuery, json)
    }

    public func purgeQueryCaches() throws {
        lock.lock(); defer { lock.unlock() }
        try purgeQueryCachesLocked()
    }

    /// All page row-ids of one book — cheap scoping for book-filtered searches:
    /// intersecting the (cached) query candidates with this set before loading
    /// page rows avoids materializing the whole library for one book's view.
    public func candidateRowIDs(bookID: String) throws -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        let stmt = try db.prepare("SELECT rowid FROM pages WHERE book_id = ?;")
        try stmt.bindText(1, bookID)
        var out = Set<String>()
        while try stmt.step() {
            out.insert(stmt.text(0))
        }
        return out
    }

    /// Caller must hold the lock. internal（migrations 扩展搬迁收尾复用；
    /// 跨文件 extension 同层封装先例）。
    func purgeQueryCachesLocked() throws {
        try db.exec("DELETE FROM meta WHERE key LIKE 'qc:%';")
        try db.exec("DELETE FROM meta WHERE key LIKE 'qt:%';")
        // Any content write invalidates the bigram inverted index; the next
        // ensureBigramIndexFresh (post-batch) rebuilds it once.
        try setMetaValueLocked("bidx_dirty", "1")
        invalidateRowidToBookIDCacheLocked()
        invalidateAllBooksCacheLocked()
        invalidatePerBookPageStatsCacheLocked()
    }

    /// Candidate pages whose normalized text contains the given normalized term.
    /// Uses FTS5 trigram MATCH when the term is >= 3 chars and FTS mode is active;
    /// otherwise (and as an automatic fallback) an escaped SQL LIKE scan.
    public func candidatePageIDs(term: String) throws -> [String] {
        // Term-level cache:  a 2-char CJK term's LIKE fallback scans
        // the whole pages btree (~seconds); caching per-term rowids makes
        // repeated terms (the dominant query vocabulary) millisecond-fast.
        // Purged with the query cache on any content write.
        lock.lock(); defer { lock.unlock() }
        if let cached = try cachedTermRowIDsLocked(term) { return cached }
        let ids: [String]
        if searchMode == .fts5Trigram, term.count >= 2 {
            // 首选自建倒排表（bigram AND 交集 2.6ms 级）；FTS5 MATCH 对高频
            // bigram 冷查询 23.5s，仅作倒排表缺失时的退化路径。
            let chars = Array(term)
            guard chars.count >= 2 else {
                ids = try candidatePagesLike(term: term)
                if !ids.isEmpty { try storeTermRowIDsCacheLocked(term, ids) }
                return ids
            }
            var grams: [String] = []
            for i in 0..<(chars.count - 1) { grams.append(String(chars[i]) + String(chars[i + 1])) }
            if let viaIndex = try candidatePageIDsViaInvertedIndexLocked(bigrams: grams) {
                ids = viaIndex
            } else {
                do { ids = try candidatePagesFTS(term: term) }
                catch { ids = try candidatePagesLike(term: term) }
            }
        } else {
            ids = try candidatePagesLike(term: term)
        }
        if !ids.isEmpty {
            try storeTermRowIDsCacheLocked(term, ids)
        }
        return ids
    }

    // MARK: Term candidate cache (per-term rowids; purged on content writes)

    private func cachedTermRowIDsLocked(_ term: String) throws -> [String]? {
        guard let raw = try metaValueLocked("qt:" + term),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode([String].self, from: data)
    }

    private func storeTermRowIDsCacheLocked(_ term: String, _ rowIDs: [String]) throws {
        guard let data = try? JSONEncoder().encode(rowIDs),
              let json = String(data: data, encoding: .utf8) else { return }
        try setMetaValueLocked("qt:" + term, json)
    }

    /// 英文短词快路：高频 bigram 词直接走 FTS5 AND 交集一次
    /// SQL 出 per-book 计数（亚秒级），绕过海量 rowid 字符串化+temp 灌装
    /// （57s）。语义=与 bigram 交集同候选集（unicode61 词法=bigram token 集
    public func candidateBookCountsViaFTS(term: String) throws -> [String: Int]? {
        lock.lock(); defer { lock.unlock() }
        let built = (try? metaValueLocked("bidx_built_at")) != nil
        let dirty = (try? metaValueLocked("bidx_dirty")) == "1"
        if ProcessInfo.processInfo.environment["LITERATURESEARCH_SEARCH_TRACE"] == "1" {
            FileHandle.standardError.write(Data("[fastpath] term=\(term) built=\(built) dirty=\(dirty) mode=\(searchMode.rawValue)\n".utf8))
        }
        guard built, !dirty, searchMode == .fts5Trigram, term.count >= 2,
              term.allSatisfy({ $0.isASCII }) else { return nil }
        let chars = Array(term)
        guard chars.count >= 2 else { return nil }
        var grams: [String] = []
        for i in 0..<(chars.count - 1) { grams.append(String(chars[i]) + String(chars[i + 1])) }
        var totalBytes = 0
        let sel = try db.prepare("SELECT length(rowids) FROM bigram_index WHERE bigram = ?;")
        for g in grams {
            sel.reset(); sel.clearBindings()
            try sel.bindText(1, g)
            guard try sel.step() else { return [:] }
            totalBytes += Int(sel.int(0))
        }
        guard totalBytes > 2_000_000 else { return nil }
        let ftsQuery = grams.joined(separator: " AND ")
        let stmt = try db.prepare("SELECT p.book_id, COUNT(*) FROM pages p JOIN pages_fts f ON f.rowid = p.rowid WHERE pages_fts MATCH ? GROUP BY p.book_id;")
        stmt.reset(); stmt.clearBindings()
        try stmt.bindText(1, ftsQuery)
        var out: [String: Int] = [:]
        while try stmt.step() { out[stmt.text(0)] = Int(stmt.int(1)) }
        return out
    }

    /// 英文高频词检索确定性快路预筛：返回该词的候选页 rowid 有序数组（[Int64]，严格单调递增），
    /// 走 FTS5 AND 交集（~0.08s）。仅当：索引已建未脏、mode=fts5Trigram、
    /// 词全 ASCII 且 ≥2 字符、各 bigram 在 bigram_index 的 blob 总量超 2MB（高频词才值得绕）。
    /// 不满足任一条件返回 nil=调用方回落常规路径。
    public func candidateRowIDsViaFTS(term: String) throws -> [Int64]? {
        lock.lock(); defer { lock.unlock() }
        let built = (try? metaValueLocked("bidx_built_at")) != nil
        let dirty = (try? metaValueLocked("bidx_dirty")) == "1"
        guard built, !dirty, searchMode == .fts5Trigram, term.count >= 2,
              term.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        let chars = Array(term)
        guard chars.count >= 2 else { return nil }
        var grams: [String] = []
        for i in 0..<(chars.count - 1) { grams.append(String(chars[i]) + String(chars[i + 1])) }
        var totalBytes = 0
        let sel = try db.prepare("SELECT length(rowids) FROM bigram_index WHERE bigram = ?;")
        for g in grams {
            sel.reset(); sel.clearBindings()
            try sel.bindText(1, g)
            guard try sel.step() else { return [] }
            totalBytes += Int(sel.int(0))
        }
        guard totalBytes > 2_000_000 else { return nil }
        let ftsQuery = grams.joined(separator: " AND ")
        // 【为何与既有 CLI 输出逐字节等价·候选全集】：任何包含 term 的页面必然包含其全部 bigram，
        // FTS5 MATCH 产出的候选集真阳性覆盖率 100%，假阴性（False Negative）严格为 0。
        // ORDER BY rowid ASC 保证输出流单调递增，消除 Swift 运行时 String 哈希随机化，
        // 直出有序 [Int64] 承接，与 SQLite 物理行升序严格同构。
        let ftsSel = try db.prepare("SELECT rowid FROM pages_fts WHERE pages_fts MATCH ? ORDER BY rowid ASC;")
        ftsSel.reset(); ftsSel.clearBindings()
        try ftsSel.bindText(1, ftsQuery)
        var out: [Int64] = []
        while try ftsSel.step() { out.append(ftsSel.int(0)) }
        return out
    }

    // MARK: - In-Memory Cache

    func invalidateRowidToBookIDCacheLocked() {
        rowidToBookIDCache = nil
    }

    func invalidateAllBooksCacheLocked() {
        allBooksCache = nil
    }

    func invalidatePerBookPageStatsCacheLocked() {
        perBookPageStatsCache = nil
    }

    /// 扩级 private → internal（LatinProjection.swift 的词路计数包装
    /// rowidToBookIDMappingCached 复用； 搬移批同款扩级先例，
    /// 行为零变化）。
    /// Caller must hold the lock.
    func ensureRowidToBookIDMappingLocked() throws -> [Int64: String] {
        if let cached = rowidToBookIDCache {
            return cached
        }
        let stmt = try db.prepare("SELECT rowid, book_id FROM pages;")
        var map: [Int64: String] = [:]
        while try stmt.step() {
            map[stmt.int(0)] = stmt.text(1)
        }
        rowidToBookIDCache = map
        return map
    }

    public func allBooksCached() throws -> [String: BookRow] {
        lock.lock(); defer { lock.unlock() }
        if let cached = allBooksCache { return cached }
        // 修订：此处持锁中，禁止再调公有的 allBooks
        // （其内部自取同一把非递归锁 ⇒ 自死锁；ClassificationRules.swift
        // 对该约束早有记载）。改走调用方须持锁的 allBooksLocked。
        let books = try allBooksLocked()
        var dict: [String: BookRow] = [:]
        dict.reserveCapacity(books.count)
        for b in books { dict[b.id] = b }
        allBooksCache = dict
        return dict
    }

    /// Aggregate per-book matching-page counts for the given page row-ids.
    /// 内存映射快查：常驻 `rowid -> bookID` 紧凑字典，避免候选集上的
    /// TEMP 表建表、写入与低效 JOIN。
    public func matchingPageCounts(rowIDs: [String]) throws -> [String: Int] {
        lock.lock(); defer { lock.unlock() }
        guard !rowIDs.isEmpty else { return [:] }
        let mapping = try ensureRowidToBookIDMappingLocked()
        var counts: [String: Int] = [:]
        counts.reserveCapacity(min(rowIDs.count, 4096))
        var seen = Set<Int64>()
        for raw in rowIDs {
            guard let id = Int64(raw), seen.insert(id).inserted, let bid = mapping[id] else { continue }
            counts[bid, default: 0] += 1
        }
        return counts
    }

    /// Count of pages whose text layer came from the ORIGINAL pdf (source
    /// 'native' — never OCR-sourced). Drives version-group primary choice:
    /// the variant with the most native text is the best representative.
    public func nativeTextPageCount(bookID: String) throws -> Int {
        lock.lock(); defer { lock.unlock() }
        let stmt = try db.prepare("SELECT COUNT(*) FROM pages WHERE book_id=? AND source='native';")
        try stmt.bindText(1, bookID)
        guard try stmt.step() else { return 0 }
        return Int(stmt.int(0))
    }

    /// Native text-page counts for EVERY book in one GROUP BY pass. Replaces
    /// the per-book `nativeTextPageCount` loop in book-level search (one query
    /// instead of one per book — repeated queries add avoidable latency).
    public func nativeTextPageCountsByBook() throws -> [String: Int] {
        lock.lock(); defer { lock.unlock() }
        // 提速：聚合结果预存 book_native_counts 影子表（批末刷新），
        // 查询时 O(书数) 直读，免每次全 pages 表扫描。
        // 影子表随 pages 迁 ft——必须显式 ft. 限定（未限定 CREATE
        // 恒落 main，分离后会把影子建成 main 侧空表；legacy 形态 ftQual=""）。
        _ = try? db.exec("CREATE TABLE IF NOT EXISTS \(ftQual)book_native_counts(book_id TEXT PRIMARY KEY, native_count INTEGER NOT NULL) WITHOUT ROWID;")
        var out: [String: Int] = [:]
        let stmt = try db.prepare("SELECT book_id, native_count FROM \(ftQual)book_native_counts;")
        while try stmt.step() { out[stmt.text(0)] = Int(stmt.int(1)) }
        guard !out.isEmpty else {
            // 首次（影子未建）：现算一次并落影子。
            let full = try db.prepare("SELECT book_id, COUNT(*) FROM pages WHERE source='native' GROUP BY book_id;")
            var fresh: [String: Int] = [:]
            while try full.step() { fresh[full.text(0)] = Int(full.int(1)) }
            try db.exec("BEGIN IMMEDIATE;")
            let ins = try db.prepare("INSERT OR REPLACE INTO \(ftQual)book_native_counts VALUES(?,?);")
            for (k, v) in fresh {
                ins.reset(); ins.clearBindings()
                try ins.bindText(1, k); try ins.bindInt(2, Int64(v)); try ins.run()
            }
            try db.exec("COMMIT;")
            return fresh
        }
        return out
    }

    /// 批末刷新影子聚合（索引/导入后调用；删档同步删行）。
    public func refreshBookNativeCounts() throws {
        lock.lock(); defer { lock.unlock() }
        // 影子表随 pages 迁 ft（ft. 限定理由见 nativeTextPageCountsByBook）。
        _ = try? db.exec("CREATE TABLE IF NOT EXISTS \(ftQual)book_native_counts(book_id TEXT PRIMARY KEY, native_count INTEGER NOT NULL) WITHOUT ROWID;")
        try db.exec("DELETE FROM \(ftQual)book_native_counts;")
        try db.exec("INSERT INTO \(ftQual)book_native_counts(book_id, native_count) SELECT book_id, COUNT(*) FROM pages WHERE source='native' GROUP BY book_id;")
    }

    /// 阶段一下推物化（确定性快路专用）
    /// 利用 TEMP 表 + SQLite C 层 `p.text_norm LIKE ? ESCAPE '\'` 谓词下推，
    /// 将 80%+ 的假候选在 SQLite 遍历 B 树记录时直接短路淘汰；
    /// Swift 侧仅接收确认命中的轻量元数据行（零 textNorm 跨桥复制与堆分配），
    /// 且输出严格按 `c.id ASC`（rowid ASC）单调递增，保证输出确定性与页级契约同构。
    public func lightPagesFiltered(rowIDs: [Int64], term: String) throws -> [LightPageRow] {
        guard !rowIDs.isEmpty else { return [] }
        lock.lock(); defer { lock.unlock() }

        // 确定性命中行序的唯一来源＝输入 rowid 升序。先按序去重（相邻等值
        // 折叠，O(n)）：临时表主键与输出 ORDER BY c.id ASC 在去重后与旧
        // `INSERT OR IGNORE` 的集合语义完全一致。
        var uniqueRowIDs: [Int64] = []
        uniqueRowIDs.reserveCapacity(rowIDs.count)
        var previous: Int64?
        for id in rowIDs where id != previous {
            uniqueRowIDs.append(id)
            previous = id
        }

        // 确定性不变量（补证）：灌装输入必须按 rowid 非降——
        // 来源链＝上游 candidateRowIDsViaFTS 的 `ORDER BY rowid ASC`（严格
        // 单调契约）＋本函数书域 filter 保序（Array.filter 依序保留元素）；
        // 输出序终由 `ORDER BY c.id ASC` 锁定。断言仅 debug 编译，release
        // 零开销。
        #if DEBUG
        var prev = Int64.min
        for id in uniqueRowIDs {
            assert(id >= prev, "temp_candidates 灌装输入必须按 rowid 非降（有序契约被破坏）")
            prev = id
        }
        #endif

        let workerCount = min(Self.materializeMaxWorkers,
                              max(2, ProcessInfo.processInfo.activeProcessorCount),
                              uniqueRowIDs.count)
        if uniqueRowIDs.count >= Self.materializeParallelThreshold, workerCount >= 2 {
            let mainPath = db.path
            let ftPath = fulltextAttached ? fulltextURL : nil
            let ftAttached = fulltextAttached
            let termCopy = term
            let shardCount = workerCount
            let base = uniqueRowIDs.count / shardCount
            let remainder = uniqueRowIDs.count % shardCount
            var bounds: [(Int, Int)] = []
            bounds.reserveCapacity(shardCount)
            var cursor = 0
            for i in 0..<shardCount {
                let size = base + (i < remainder ? 1 : 0)
                bounds.append((cursor, cursor + size))
                cursor += size
            }
            // 每片独占自己的槽位（行或错误），并发写互不相交，无共享读改写。
            struct ShardOutcome {
                var rows: [LightPageRow] = []
                var error: Error?
            }
            let slots = UnsafeMutablePointer<ShardOutcome>.allocate(capacity: shardCount)
            slots.initialize(repeating: ShardOutcome(), count: shardCount)
            defer {
                slots.deinitialize(count: shardCount)
                slots.deallocate()
            }
            DispatchQueue.concurrentPerform(iterations: shardCount) { i in
                let slice = Array(uniqueRowIDs[bounds[i].0..<bounds[i].1])
                do {
                    slots[i].rows = try Self.materializeShard(
                        mainPath: mainPath, fulltextPath: ftPath,
                        fulltextAttached: ftAttached,
                        rowIDs: slice, term: termCopy)
                } catch {
                    slots[i].error = error
                }
            }
            var merged: [LightPageRow] = []
            merged.reserveCapacity(uniqueRowIDs.count)
            for i in 0..<shardCount {
                if let error = slots[i].error { throw error }
                merged.append(contentsOf: slots[i].rows)
            }
            return merged
        }

        // 1. 确保并重置临时表
        try db.exec("CREATE TEMP TABLE IF NOT EXISTS temp_candidates(id INTEGER PRIMARY KEY) WITHOUT ROWID;")
        try db.exec("DELETE FROM temp_candidates;")

        // 2. 批量将有序 rowids 灌入 temp_candidates
        do {
            try db.exec("BEGIN TRANSACTION;")
            let ins = try db.prepare("INSERT OR IGNORE INTO temp_candidates(id) VALUES (?);")
            for id in uniqueRowIDs {
                ins.reset()
                try ins.bindInt(1, id)
                try ins.run()
            }
            try db.exec("COMMIT;")
        } catch {
            _ = db.tryExec("ROLLBACK;")
            throw error
        }

        // 3. 执行下推校验查询：
        // 【为何与既有 CLI 输出逐字节等价·充要条件判定】：
        // term 已小写规范化；SQLite 内置 LIKE 在 ESCAPE '\\' 下执行标准字节子串扫描，
        // 与 Swift 侧 Self.firstRange 在输入输出域上完全同构。
        // ORDER BY c.id ASC 确保流式输出的 rowid 序列与 orderedRowIDs 升序严格 100% 同构。
        let escapedTerm = escapeForLike(term)
        let pattern = "%\(escapedTerm)%"
        // 拼音检索候选裁剪：INNER JOIN 可能让 SQLite 先扫描 pages，
        // 再逐项查找 temp_candidates，使大型库上的候选物化明显变慢。
        // CROSS JOIN 固定为先扫描 temp_candidates（候选集），再按 rowid
        // 精确查找 pages。ON 子句仍是相同的 rowid 等值条件，结果集不变；
        // ORDER BY c.id ASC 与 candidateRowIDsViaFTS 的 rowid 升序契约不变。
        let stmt = try db.prepare("""
        SELECT p.rowid, p.book_id, p.page_number, p.label, p.printed_page
        FROM temp_candidates c
        CROSS JOIN pages p ON p.rowid = c.id
        WHERE p.text_norm LIKE ? ESCAPE '\\'
        ORDER BY c.id ASC;
        """)
        try stmt.bindText(1, pattern)
        defer { stmt.reset() }

        var out: [LightPageRow] = []
        out.reserveCapacity(min(rowIDs.count, 32768))
        while try stmt.step() {
            out.append(LightPageRow(
                rowID: stmt.int(0),
                bookID: stmt.text(1),
                pageNumber: Int(stmt.int(2)),
                label: stmt.textOrNull(3),
                printedPage: stmt.intOrNull(4).map(Int.init),
                textNorm: "" // SQLite C 层已完成 LIKE 过滤，空串杜绝长文本跨 C-Swift 桥无谓复制
            ))
        }
        return out
    }

    private static func materializeShard(mainPath: String, fulltextPath: URL?,
                                         fulltextAttached: Bool,
                                         rowIDs: [Int64], term: String) throws -> [LightPageRow] {
        guard !rowIDs.isEmpty else { return [] }
        let worker = try SQLiteDatabase(path: mainPath, flags: SQLiteDatabase.readOnlyFlags)
        try worker.exec("PRAGMA foreign_keys=ON;")
        try worker.exec("PRAGMA mmap_size=268435456;")
        try worker.exec("PRAGMA cache_size=-16384;")
        let pagesTable: String
        if fulltextAttached, let ft = fulltextPath {
            let attach = try worker.prepare("ATTACH DATABASE ? AS ft;")
            try attach.bindText(1, ft.path)
            try attach.run()
            attach.reset()
            pagesTable = "ft.pages"
        } else {
            pagesTable = "pages"
        }
        try worker.exec("CREATE TEMP TABLE temp_candidates(id INTEGER PRIMARY KEY) WITHOUT ROWID;")
        do {
            try worker.exec("BEGIN TRANSACTION;")
            let ins = try worker.prepare("INSERT OR IGNORE INTO temp_candidates(id) VALUES (?);")
            for id in rowIDs {
                ins.reset()
                try ins.bindInt(1, id)
                try ins.run()
            }
            try worker.exec("COMMIT;")
        } catch {
            _ = worker.tryExec("ROLLBACK;")
            throw error
        }
        let pattern = "%\(escapeForLike(term))%"
        let stmt = try worker.prepare("""
        SELECT p.rowid, p.book_id, p.page_number, p.label, p.printed_page
        FROM temp_candidates c
        CROSS JOIN \(pagesTable) p ON p.rowid = c.id
        WHERE p.text_norm LIKE ? ESCAPE '\\'
        ORDER BY c.id ASC;
        """)
        try stmt.bindText(1, pattern)
        defer { stmt.reset() }
        var out: [LightPageRow] = []
        out.reserveCapacity(min(rowIDs.count, 32768))
        while try stmt.step() {
            out.append(LightPageRow(
                rowID: stmt.int(0),
                bookID: stmt.text(1),
                pageNumber: Int(stmt.int(2)),
                label: stmt.textOrNull(3),
                printedPage: stmt.intOrNull(4).map(Int.init),
                textNorm: ""))
        }
        return out
    }

    // MARK: 自建倒排表（FTS5 bigram 查询的快速候选路径）

    /// Rebuilds the bigram inverted index from the pages table (one pass).
    /// Call after any batch of page writes (indexing/import) or explicitly.
    public func rebuildBigramInvertedIndex() throws {
        lock.lock(); defer { lock.unlock() }
        try rebuildBigramInvertedIndexLocked()
    }

    /// Must be called with `lock` already held.
    func rebuildBigramInvertedIndexLocked() throws {
        // bigram_index 随形态限定（未限定写恒落 main；split 后真表在 ft）。
        try db.exec("DELETE FROM \(ftQual)bigram_index;")
        try db.exec("BEGIN IMMEDIATE;")
        do {
            let rows = try db.prepare("SELECT rowid, text_norm FROM pages WHERE TRIM(text_norm) != '' ORDER BY rowid;")
            // 内存聚合：bigram → rowid 数组（大型库一次装入，峰值内存仍可控）
            var index: [String: [UInt32]] = [:]
            while try rows.step() {
                let rowid = UInt32(max(0, rows.int(0)))
                let text = rows.text(1)
                let chars = Array(text)
                guard chars.count >= 2 else { continue }
                for i in 0..<(chars.count - 1) {
                    let g = String(chars[i]) + String(chars[i + 1])
                    index[g, default: []].append(rowid)
                }
            }
            let ins = try db.prepare("INSERT OR REPLACE INTO \(ftQual)bigram_index VALUES(?, ?);")
            for (g, ridsIn) in index {
                var rids = ridsIn
                rids.sort()
                var blob = Data(capacity: rids.count * 4)
                for r in rids {
                    withUnsafeBytes(of: r.bigEndian) { blob.append(contentsOf: $0) }
                }
                ins.reset(); ins.clearBindings()
                try ins.bindText(1, g)
                try ins.bindBlob(2, blob)
                try ins.run()
            }
            try setMetaValueLocked("bidx_dirty", "0")
            try setMetaValueLocked("bidx_built_at", String(Int(Date().timeIntervalSince1970)))
            try db.exec("COMMIT;")
        } catch {
            db.tryExec("ROLLBACK;")
            throw error
        }
    }

    /// Rebuilds the inverted index only when it is empty or stale (any page
    /// write sets `bidx_dirty` via purgeQueryCachesLocked). Idempotent.
    /// Returns true when a rebuild actually ran.
    @discardableResult
    public func ensureBigramIndexFresh() throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        let dirty = (try metaValueLocked("bidx_dirty")) == "1"
        let built = (try? metaValueLocked("bidx_built_at")) != nil
        guard dirty || !built else { return false }
        try rebuildBigramInvertedIndexLocked()
        return true
    }

    /// Candidates via the inverted index: per-bigram rowid sets intersected
    /// left-to-right. Returns nil when the index is empty or stale so the
    /// caller falls back to FTS/LIKE.
    public func candidatePageIDsViaInvertedIndex(bigrams: [String]) throws -> [String]? {
        lock.lock(); defer { lock.unlock() }
        return try candidatePageIDsViaInvertedIndexLocked(bigrams: bigrams)
    }

    /// Must be called with `lock` already held (candidatePageIDs holds it —
    /// a nested NSLock.lock on the same thread deadlocks).
    private func candidatePageIDsViaInvertedIndexLocked(bigrams: [String]) throws -> [String]? {
        // Built marker + dirty flag (meta lookups, O(1)) instead of a
        // COUNT(*) over the whole bigram table per term resolution.
        let built = (try? metaValueLocked("bidx_built_at")) != nil
        let dirty = (try? metaValueLocked("bidx_dirty")) == "1"
        guard built, !dirty else { return nil }   // not built / stale
        var current: Set<UInt32>? = nil
        let sel = try db.prepare("SELECT rowids FROM bigram_index WHERE bigram = ?;")
        // 英文短词优化：全 ASCII 词拆出的高频 bigram（re/ea/as/so/on 类）
        // 单 blob 很大，多路解压求交在大型库上会慢到数十秒。先查各 blob 总量，超 2MB 且全 ASCII 时改走 FTS5 AND
        // 交集预筛（unicode61 词法下与 bigram 同 token 集，快一到两个数量级）；页级
        // 精确匹配仍由调用方页内扫描承担——语义与既有实现一致。
        var totalBytes = 0
        var blobs: [Data?] = []
        for g in bigrams {
            sel.reset(); sel.clearBindings()
            try sel.bindText(1, g)
            guard (try sel.step()) else { return [] }
            let blob = sel.blob(0)
            if blob.isEmpty { return [] }
            totalBytes += blob.count
            blobs.append(Data(blob))
        }
        if totalBytes > 2_000_000, bigrams.allSatisfy({ $0.allSatisfy { $0.isASCII } }) {
            let ftsQuery = bigrams.joined(separator: " AND ")
            let ftsSel = try db.prepare("SELECT p.rowid FROM pages p JOIN pages_fts f ON f.rowid = p.rowid WHERE pages_fts MATCH ?;")
            ftsSel.reset(); ftsSel.clearBindings()
            try ftsSel.bindText(1, ftsQuery)
            var ftsSet = Set<UInt32>()
            while try ftsSel.step() {
                let rowid = ftsSel.int(0)
                if rowid > 0 { ftsSet.insert(UInt32(rowid)) }
            }
            return ftsSet.map { String($0) }
        }
        for blobData in blobs {
            guard let blobData, !blobData.isEmpty else { return [] }
            blobData.withUnsafeBytes { raw in
                var set = Set<UInt32>(minimumCapacity: raw.count / 4)
                for i in stride(from: 0, to: raw.count, by: 4) {
                    set.insert(raw.loadUnaligned(fromByteOffset: i, as: UInt32.self).bigEndian)
                }
                if let cur = current {
                    current = cur.intersection(set)
                } else {
                    current = set
                }
            }
            if current!.isEmpty { return [] }
        }
        return current!.map { String($0) }
    }

    /// Overlapping 2-gram serialization for the bigram FTS tokenizer
    /// (unicode61 splits on spaces; detail=none keeps the index small).
    /// Single characters pass through unchanged.
    public static func bigramize(_ text: String) -> String {
        let chars = Array(text)
        guard chars.count >= 2 else { return text }
        var out: [String] = []
        out.reserveCapacity(chars.count - 1)
        for i in 0..<(chars.count - 1) {
            out.append(String(chars[i]) + String(chars[i + 1]))
        }
        return out.joined(separator: " ")
    }

    /// Converts a search term to its bigram AND query form for the bigram FTS
    /// index: each overlapping 2-gram becomes a quoted token, joined with AND.
    public static func bigramQuery(_ term: String) -> String {
        let chars = Array(term)
        guard chars.count >= 2 else { return "\"\(term)\"" }
        var grams: [String] = []
        for i in 0..<(chars.count - 1) {
            let g = String(chars[i]) + String(chars[i + 1])
            grams.append("\"\(g)\"")
        }
        return grams.joined(separator: " AND ")
    }

    private func candidatePagesFTS(term: String) throws -> [String] {
        let stmt = try db.prepare("SELECT rowid FROM pages_fts WHERE pages_fts MATCH ? ORDER BY rowid;")
        try stmt.bindText(1, Self.bigramQuery(term))
        defer { stmt.reset() }
        var ids: [String] = []
        while try stmt.step() { ids.append(String(stmt.int(0))) }
        return ids
    }

    private func candidatePagesLike(term: String) throws -> [String] {
        let stmt = try db.prepare("SELECT rowid FROM pages WHERE text_norm LIKE ? ESCAPE '\\' ORDER BY rowid;")
        try stmt.bindText(1, "%\(escapeForLike(term))%")
        defer { stmt.reset() }
        var ids: [String] = []
        while try stmt.step() { ids.append(String(stmt.int(0))) }
        return ids
    }
}
