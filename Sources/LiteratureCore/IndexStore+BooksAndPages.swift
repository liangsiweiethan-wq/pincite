import Foundation

// MARK: - IndexStore 书目、页行、元数据与 OCR 配对读写（自 IndexStore.swift 拆分）

extension IndexStore {

    /// Explicit metadata edit/import. Only the INDEX is written; original files
    /// are never touched. nil fields leave existing values unchanged.
    public func updateMetadata(bookID: String, title: String?, author: String?, version: String?,
                               language: String?, source: String) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard try bookByIDLocked(bookID) != nil else { return false }
        let stmt = try db.prepare("""
        UPDATE books SET title=COALESCE(?,title), author=COALESCE(?,author), version=COALESCE(?,version),
                         language=COALESCE(?,language), meta_source=?
        WHERE id = ?;
        """)
        if let t = title { try stmt.bindText(1, t) } else { try stmt.bindNull(1) }
        if let a = author { try stmt.bindText(2, a) } else { try stmt.bindNull(2) }
        if let v = version { try stmt.bindText(3, v) } else { try stmt.bindNull(3) }
        if let l = language { try stmt.bindText(4, l) } else { try stmt.bindNull(4) }
        try stmt.bindText(5, source)
        try stmt.bindText(6, bookID)

        try db.exec("BEGIN IMMEDIATE;")
        do {
            try stmt.run()
            let changed = stmt.changes > 0   // 连接级计数，须在 INSERT 前捕获
            try deletePinyinRowLocked(bookID: bookID)
            let src = try db.prepare("SELECT file_name, title, author FROM books WHERE id = ?;")
            try src.bindText(1, bookID)
            var projectionSource = ""
            if try src.step() {
                projectionSource = [src.text(0), src.text(1), src.text(2)]
                    .filter { !$0.isEmpty }.joined(separator: " ")
            }
            let ins = try db.prepare("INSERT OR REPLACE INTO book_pinyin(book_id, pinyin_norm) VALUES(?, ?);")
            try ins.bindText(1, bookID)
            try ins.bindText(2, PinyinNorm.transform(projectionSource))
            try ins.run()
            try db.exec("COMMIT;")
            invalidateAllBooksCacheLocked()
            return changed
        } catch {
            db.tryExec("ROLLBACK;")
            throw error
        }
    }

    // MARK: Books

    public func book(byRealPath realPath: String) throws -> BookRow? {
        lock.lock(); defer { lock.unlock() }
        return try bookByRealPathLocked(realPath)
    }

    public func book(byID id: String) throws -> BookRow? {
        lock.lock(); defer { lock.unlock() }
        return try bookByIDLocked(id)
    }

    public func allBooks() throws -> [BookRow] {
        lock.lock(); defer { lock.unlock() }
        return try allBooksLocked()
    }

    /// Caller must hold `lock`（allBooks 的无锁内核；供持锁上下文复用，
    /// 如 allBooksCached——公有 allBooks 不可重入）。
    func allBooksLocked() throws -> [BookRow] {
        let stmt = try db.prepare("SELECT id, real_path, root_path, rel_path, file_name, title, author, version, language, meta_source, first_fingerprint, fingerprint, file_size, mtime, page_count, status, error, indexed_at, content_category FROM books ORDER BY rel_path;")
        var rows: [BookRow] = []
        while try stmt.step() { rows.append(bookRow(from: stmt)) }
        return rows
    }

    public func upsertBook(_ row: BookRow) throws {
        lock.lock(); defer { lock.unlock() }
        try writeIndexLocked { try upsertBookLocked(row) }
    }

    func saveIndexedBook(_ row: BookRow, pages: [PageRow]) throws {
        lock.lock(); defer { lock.unlock() }
        try writeIndexLocked {
            if let existing = try bookByIDLocked(row.id), existing.realPath != row.realPath {
                throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: row.realPath])
            }
            try upsertBookLocked(row)
            try replacePagesLocked(bookID: row.id, pages)
        }
    }

    private func writeIndexLocked(_ write: () throws -> Void) throws {
        try db.exec("BEGIN IMMEDIATE;")
        do {
            try write()
            try purgeQueryCachesLocked()
            try db.exec("COMMIT;")
        } catch {
            db.tryExec("ROLLBACK;")
            throw error
        }
    }

    private func upsertBookLocked(_ row: BookRow) throws {
        let stmt = try db.prepare("""
        INSERT INTO books(id, real_path, root_path, rel_path, file_name, title, author, version, language, meta_source,
                          first_fingerprint, fingerprint, file_size, mtime, page_count, status, error, indexed_at,
                          content_category)
        VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
        ON CONFLICT(id) DO UPDATE SET
            real_path=excluded.real_path, root_path=excluded.root_path, rel_path=excluded.rel_path,
            file_name=excluded.file_name, fingerprint=excluded.fingerprint, file_size=excluded.file_size,
            mtime=excluded.mtime, page_count=excluded.page_count, status=excluded.status,
            error=excluded.error, indexed_at=excluded.indexed_at,
            content_category=excluded.content_category;
        """)
        try bindBook(stmt, row)
        try stmt.bindText(19, classifyContentCategory(path: row.realPath,
                                                       title: row.title ?? ""))
        try stmt.run()
        try deletePinyinRowLocked(bookID: row.id)
        let src = try db.prepare("SELECT file_name, title, author FROM books WHERE id = ?;")
        try src.bindText(1, row.id)
        var projectionSource = ""
        if try src.step() {
            projectionSource = [src.text(0), src.text(1), src.text(2)]
                .filter { !$0.isEmpty }.joined(separator: " ")
        }
        let ins = try db.prepare("INSERT OR REPLACE INTO book_pinyin(book_id, pinyin_norm) VALUES(?, ?);")
        try ins.bindText(1, row.id)
        try ins.bindText(2, PinyinNorm.transform(projectionSource))
        try ins.run()
    }

    public func deleteBook(id: String) throws {
        lock.lock(); defer { lock.unlock() }
        try deleteBookLocked(id: id)
        try purgeQueryCachesLocked()
    }

    // MARK: Pages

    /// Replaces all pages of a book atomically (single transaction) and keeps FTS in sync.
    ///
    /// Any native re-index replaces the exact content the OCR pairing was
    /// verified against, so the OCR registration is dropped here and must be
    /// re-imported against the new fingerprint. Recreated page rows are
    /// 'native' by default — OCR text never survives a re-index stale.
    public func replacePages(bookID: String, _ pages: [PageRow]) throws {
        lock.lock(); defer { lock.unlock() }
        try writeIndexLocked { try replacePagesLocked(bookID: bookID, pages) }
    }

    private func replacePagesLocked(bookID: String, _ pages: [PageRow]) throws {
        if searchMode == .fts5Trigram {
            let del = try db.prepare("DELETE FROM pages_fts WHERE rowid IN (SELECT rowid FROM pages WHERE book_id = ?);")
            try del.bindText(1, bookID)
            try del.run()
        }
        let delOCR = try db.prepare("DELETE FROM ocr_books WHERE book_id = ?;")
        try delOCR.bindText(1, bookID)
        try delOCR.run()
        let delPages = try db.prepare("DELETE FROM pages WHERE book_id = ?;")
        try delPages.bindText(1, bookID)
        try delPages.run()

        let ins = try db.prepare("""
        INSERT INTO pages(book_id, page_number, label, printed_page, text_original, text_norm, norm_starts, norm_ends, text_latin)
        VALUES(?,?,?,?,?,?,?,?,?);
        """)
        let insFTS = searchMode == .fts5Trigram ? try db.prepare("INSERT INTO pages_fts(rowid, text_bigram) VALUES(?, ?);") : nil
        for page in pages {
            ins.reset(); ins.clearBindings()
            try ins.bindText(1, bookID)
            try ins.bindInt(2, Int64(page.pageNumber))
            if let label = page.label { try ins.bindText(3, label) } else { try ins.bindNull(3) }
            if let printed = page.printedPage { try ins.bindInt(4, Int64(printed)) } else { try ins.bindNull(4) }
            try ins.bindText(5, page.textOriginal)
            try ins.bindText(6, page.textNorm)
            try ins.bindBlob(7, int32ArrayData(page.normStarts))
            try ins.bindBlob(8, int32ArrayData(page.normEnds))
            try ins.bindText(9, LatinProjection.transform(page.textNorm))
            try ins.run()
            if let insFTS {
                insFTS.reset(); insFTS.clearBindings()
                try insFTS.bindInt(1, ins.lastInsertRowid)
                try insFTS.bindText(2, Self.bigramize(page.textNorm))
                try insFTS.run()
            }
        }
        let count = try db.prepare("SELECT COUNT(*) FROM pages WHERE book_id = ?;")
        try count.bindText(1, bookID)
        var total = 0
        if try count.step() { total = Int(count.int(0)) }
        let upd = try db.prepare("UPDATE books SET page_count = ? WHERE id = ?;")
        try upd.bindInt(1, Int64(total))
        try upd.bindText(2, bookID)
        try upd.run()
    }

    public func pageCount(bookID: String) throws -> Int {
        lock.lock(); defer { lock.unlock() }
        return try pageCountLocked(bookID: bookID)
    }

    public func page(bookID: String, pageNumber: Int) throws -> PageRow? {
        lock.lock(); defer { lock.unlock() }
        guard pageNumber >= 1 else { return nil }
        return try pageLocked(bookID: bookID, pageNumber: pageNumber)
    }

    public func pages(rowIDs: [String]) throws -> [PageRow] {
        guard !rowIDs.isEmpty else { return [] }
        lock.lock(); defer { lock.unlock() }

        var byRowID: [Int64: PageRow] = [:]
        var uniqueIDs: [Int64] = []
        var seen = Set<Int64>()
        for raw in rowIDs {
            if let id = Int64(raw), seen.insert(id).inserted {
                uniqueIDs.append(id)
            }
        }
        guard !uniqueIDs.isEmpty else { return [] }

        let chunkSize = 500
        var start = 0
        while start < uniqueIDs.count {
            let end = min(start + chunkSize, uniqueIDs.count)
            let chunk = uniqueIDs[start..<end]
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let stmt = try db.prepare("""
            SELECT p.book_id, p.page_number, p.label, p.printed_page, p.text_original, p.text_norm, p.norm_starts, p.norm_ends, p.rowid
            FROM pages p WHERE p.rowid IN (\(placeholders));
            """)
            for (i, id) in chunk.enumerated() {
                try stmt.bindInt(Int32(i + 1), id)
            }
            while try stmt.step() {
                let rowID = stmt.int(8)
                byRowID[rowID] = pageRow(from: stmt)
            }
            start = end
        }

        var out: [PageRow] = []
        out.reserveCapacity(rowIDs.count)
        for raw in rowIDs {
            if let id = Int64(raw), let row = byRowID[id] {
                out.append(row)
            }
        }
        return out
    }

    /// Lightweight page projection for first-stage candidate verification and counting .
    /// Excludes `text_original`, `norm_starts` and `norm_ends` blobs to avoid heavy I/O
    /// and allocation amplification when scanning large candidate sets.
    public func lightPages(rowIDs: [String]) throws -> [LightPageRow] {
        guard !rowIDs.isEmpty else { return [] }
        lock.lock(); defer { lock.unlock() }

        var byRowID: [Int64: LightPageRow] = [:]
        var uniqueIDs: [Int64] = []
        var seen = Set<Int64>()
        for raw in rowIDs {
            if let id = Int64(raw), seen.insert(id).inserted {
                uniqueIDs.append(id)
            }
        }
        guard !uniqueIDs.isEmpty else { return [] }

        let chunkSize = 500
        var start = 0
        while start < uniqueIDs.count {
            let end = min(start + chunkSize, uniqueIDs.count)
            let chunk = uniqueIDs[start..<end]
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let stmt = try db.prepare("""
            SELECT p.book_id, p.page_number, p.label, p.printed_page, p.text_norm, p.rowid
            FROM pages p WHERE p.rowid IN (\(placeholders));
            """)
            for (i, id) in chunk.enumerated() {
                try stmt.bindInt(Int32(i + 1), id)
            }
            while try stmt.step() {
                let rowID = stmt.int(5)
                byRowID[rowID] = LightPageRow(
                    rowID: rowID,
                    bookID: stmt.text(0),
                    pageNumber: Int(stmt.int(1)),
                    label: stmt.textOrNull(2),
                    printedPage: stmt.intOrNull(3).map(Int.init),
                    textNorm: stmt.text(4)
                )
            }
            start = end
        }

        var out: [LightPageRow] = []
        out.reserveCapacity(rowIDs.count)
        for raw in rowIDs {
            if let id = Int64(raw), let row = byRowID[id] {
                out.append(row)
            }
        }
        return out
    }

    // MARK: OCR Books & Pairing

    public func ocrBook(bookID: String) throws -> OCRBookRow? {
        lock.lock(); defer { lock.unlock() }
        return try ocrBookLocked(bookID)
    }

    public func ocrBookByOCRRealPath(_ realPath: String) throws -> OCRBookRow? {
        lock.lock(); defer { lock.unlock() }
        let stmt = try db.prepare("SELECT book_id, ocr_real_path, ocr_fingerprint, mapping_kind, created_at FROM ocr_books WHERE ocr_real_path = ?;")
        try stmt.bindText(1, realPath)
        defer { stmt.reset() }
        if try stmt.step() { return ocrBookRow(from: stmt) }
        return nil
    }

    public func allOCRBooks() throws -> [OCRBookRow] {
        lock.lock(); defer { lock.unlock() }
        let stmt = try db.prepare("SELECT book_id, ocr_real_path, ocr_fingerprint, mapping_kind, created_at FROM ocr_books ORDER BY book_id;")
        var rows: [OCRBookRow] = []
        while try stmt.step() { rows.append(ocrBookRow(from: stmt)) }
        return rows
    }

    public func deleteOCRBook(bookID: String) throws {
        lock.lock(); defer { lock.unlock() }
        let stmt = try db.prepare("DELETE FROM ocr_books WHERE book_id = ?;")
        try stmt.bindText(1, bookID)
        try stmt.run()
    }

    /// Pairing info for search/UI: the OCR file identity, the page mapping and
    /// which original pages currently carry OCR-derived text.
    public func ocrPairing(bookID: String) throws -> OCRPairingInfo? {
        lock.lock(); defer { lock.unlock() }
        guard let row = try ocrBookLocked(bookID) else { return nil }
        var map: [Int: Int] = [:]
        let m = try db.prepare("SELECT original_page, ocr_page FROM ocr_pages WHERE book_id = ? ORDER BY original_page;")
        try m.bindText(1, bookID)
        while try m.step() { map[Int(m.int(0))] = Int(m.int(1)) }
        var sourced = Set<Int>()
        let s = try db.prepare("SELECT page_number FROM pages WHERE book_id = ? AND source = 'ocr';")
        try s.bindText(1, bookID)
        while try s.step() { sourced.insert(Int(s.int(0))) }
        return OCRPairingInfo(ocrRealPath: row.ocrRealPath, ocrFingerprint: row.ocrFingerprint,
                              mappingKind: row.mappingKind, ocrPages: map, ocrSourcedPages: sourced)
    }

    /// Writes OCR text onto textless page rows of the ORIGINAL book (single
    /// transaction, FTS kept in sync) and records the pairing + page mapping.
    /// Pages with native text are never passed here by the engine — the two
    /// versions are never mixed on one page.
    public func applyOCRPages(bookID: String, ocrBook: OCRBookRow,
                              mapping: [OCRPagePair], updates: [OCRPageTextUpdate]) throws {
        lock.lock(); defer { lock.unlock() }
        guard try bookByIDLocked(bookID) != nil else {
            throw StoreError.description("unknown book: \(bookID)")
        }
        try db.exec("BEGIN IMMEDIATE;")
        do {
            let upBook = try db.prepare("""
            INSERT INTO ocr_books(book_id, ocr_real_path, ocr_fingerprint, mapping_kind, created_at)
            VALUES(?,?,?,?,?)
            ON CONFLICT(book_id) DO UPDATE SET
                ocr_real_path=excluded.ocr_real_path, ocr_fingerprint=excluded.ocr_fingerprint,
                mapping_kind=excluded.mapping_kind, created_at=excluded.created_at;
            """)
            try upBook.bindText(1, ocrBook.bookID)
            try upBook.bindText(2, ocrBook.ocrRealPath)
            try upBook.bindText(3, ocrBook.ocrFingerprint)
            try upBook.bindText(4, ocrBook.mappingKind)
            try upBook.bindDouble(5, ocrBook.createdAt)
            try upBook.run()

            let delMap = try db.prepare("DELETE FROM ocr_pages WHERE book_id = ?;")
            try delMap.bindText(1, bookID)
            try delMap.run()
            let insMap = try db.prepare("INSERT INTO ocr_pages(book_id, original_page, ocr_page) VALUES(?,?,?);")
            for p in mapping {
                insMap.reset(); insMap.clearBindings()
                try insMap.bindText(1, bookID)
                try insMap.bindInt(2, Int64(p.originalPage))
                try insMap.bindInt(3, Int64(p.ocrPage))
                try insMap.run()
            }

            let upd = try db.prepare("""
            UPDATE pages SET text_original=?, text_norm=?, norm_starts=?, norm_ends=?, source='ocr', text_latin=?
            WHERE book_id=? AND page_number=?;
            """)
            let delFTS = searchMode == .fts5Trigram
                ? try db.prepare("DELETE FROM pages_fts WHERE rowid IN (SELECT rowid FROM pages WHERE book_id=? AND page_number=?);")
                : nil
            let insFTS = searchMode == .fts5Trigram
                ? try db.prepare("INSERT INTO pages_fts(rowid, text_bigram) SELECT rowid, ?1 FROM pages WHERE book_id=?2 AND page_number=?3;")
                : nil
            for u in updates {
                if let delFTS {
                    delFTS.reset(); delFTS.clearBindings()
                    try delFTS.bindText(1, bookID)
                    try delFTS.bindInt(2, Int64(u.originalPage))
                    try delFTS.run()
                }
                upd.reset(); upd.clearBindings()
                try upd.bindText(1, u.textOriginal)
                try upd.bindText(2, u.textNorm)
                try upd.bindBlob(3, int32ArrayData(u.normStarts))
                try upd.bindBlob(4, int32ArrayData(u.normEnds))
                try upd.bindText(5, LatinProjection.transform(u.textNorm))
                try upd.bindText(6, bookID)
                try upd.bindInt(7, Int64(u.originalPage))
                try upd.run()
                if let insFTS {
                    insFTS.reset(); insFTS.clearBindings()
                    try insFTS.bindText(1, Self.bigramize(u.textNorm))
                    try insFTS.bindText(2, bookID)
                    try insFTS.bindInt(3, Int64(u.originalPage))
                    try insFTS.run()
                }
            }
            try db.exec("COMMIT;")
        } catch {
            db.tryExec("ROLLBACK;")
            throw error
        }
        try purgeQueryCachesLocked()
    }

    /// Removes the pairing and restores every OCR-sourced page to its honest
    /// textless state ('native', empty text). Called when the original or the
    /// OCR file changed — stale references must die, not linger.
    public func purgeOCR(bookID: String) throws {
        lock.lock(); defer { lock.unlock() }
        var pages: [Int] = []
        let sel = try db.prepare("""
        SELECT original_page FROM ocr_pages
        WHERE book_id = ?
          AND original_page IN (SELECT page_number FROM pages WHERE book_id = ? AND source = 'ocr');
        """)
        try sel.bindText(1, bookID)
        try sel.bindText(2, bookID)
        while try sel.step() { pages.append(Int(sel.int(0))) }
        guard !pages.isEmpty else {
            let del = try db.prepare("DELETE FROM ocr_books WHERE book_id = ?;")
            try del.bindText(1, bookID)
            try del.run()
            return
        }
        try db.exec("BEGIN IMMEDIATE;")
        do {
            let upd = try db.prepare("""
            UPDATE pages SET text_original='', text_norm='', norm_starts=X'', norm_ends=X'', source='native', text_latin=''
            WHERE book_id=? AND page_number=?;
            """)
            let delFTS = searchMode == .fts5Trigram
                ? try db.prepare("DELETE FROM pages_fts WHERE rowid IN (SELECT rowid FROM pages WHERE book_id=? AND page_number=?);")
                : nil
            for p in pages {
                if let delFTS {
                    delFTS.reset(); delFTS.clearBindings()
                    try delFTS.bindText(1, bookID)
                    try delFTS.bindInt(2, Int64(p))
                    try delFTS.run()
                }
                upd.reset(); upd.clearBindings()
                try upd.bindText(1, bookID)
                try upd.bindInt(2, Int64(p))
                try upd.run()
            }
            let delMap = try db.prepare("DELETE FROM ocr_pages WHERE book_id = ?;")
            try delMap.bindText(1, bookID)
            try delMap.run()
            let delBook = try db.prepare("DELETE FROM ocr_books WHERE book_id = ?;")
            try delBook.bindText(1, bookID)
            try delBook.run()
            try db.exec("COMMIT;")
        } catch {
            db.tryExec("ROLLBACK;")
            throw error
        }
        try purgeQueryCachesLocked()
    }

    // MARK: - Internals (assume lock held)

    private func ocrBookLocked(_ bookID: String) throws -> OCRBookRow? {
        let stmt = try db.prepare("SELECT book_id, ocr_real_path, ocr_fingerprint, mapping_kind, created_at FROM ocr_books WHERE book_id = ?;")
        try stmt.bindText(1, bookID)
        defer { stmt.reset() }
        if try stmt.step() { return ocrBookRow(from: stmt) }
        return nil
    }

    private func ocrBookRow(from stmt: SQLiteDatabase.Statement) -> OCRBookRow {
        OCRBookRow(bookID: stmt.text(0), ocrRealPath: stmt.text(1), ocrFingerprint: stmt.text(2),
                   mappingKind: stmt.text(3), createdAt: stmt.double(4))
    }

    private func bookRow(from stmt: SQLiteDatabase.Statement) -> BookRow {
        BookRow(
            id: stmt.text(0), realPath: stmt.text(1), rootPath: stmt.text(2),
            relPath: stmt.text(3), fileName: stmt.text(4),
            title: stmt.textOrNull(5), author: stmt.textOrNull(6), version: stmt.textOrNull(7),
            language: stmt.textOrNull(8), metaSource: stmt.textOrNull(9),
            firstFingerprint: stmt.text(10), fingerprint: stmt.text(11),
            fileSize: stmt.int(12), mtime: stmt.double(13), pageCount: Int(stmt.int(14)),
            status: stmt.text(15), error: stmt.textOrNull(16), indexedAt: stmt.double(17),
            contentCategory: stmt.text(18)
        )
    }

    private func pageRow(from stmt: SQLiteDatabase.Statement) -> PageRow {
        PageRow(
            bookID: stmt.text(0), pageNumber: Int(stmt.int(1)),
            label: stmt.textOrNull(2), printedPage: stmt.intOrNull(3).map(Int.init),
            textOriginal: stmt.text(4), textNorm: stmt.text(5),
            normStartsBlob: stmt.blob(6), normEndsBlob: stmt.blob(7)
        )
    }

    private func bindBook(_ stmt: SQLiteDatabase.Statement, _ row: BookRow) throws {
        try stmt.bindText(1, row.id)
        try stmt.bindText(2, row.realPath)
        try stmt.bindText(3, row.rootPath)
        try stmt.bindText(4, row.relPath)
        try stmt.bindText(5, row.fileName)
        if let t = row.title { try stmt.bindText(6, t) } else { try stmt.bindNull(6) }
        if let a = row.author { try stmt.bindText(7, a) } else { try stmt.bindNull(7) }
        if let v = row.version { try stmt.bindText(8, v) } else { try stmt.bindNull(8) }
        if let l = row.language { try stmt.bindText(9, l) } else { try stmt.bindNull(9) }
        if let m = row.metaSource { try stmt.bindText(10, m) } else { try stmt.bindNull(10) }
        try stmt.bindText(11, row.firstFingerprint)
        try stmt.bindText(12, row.fingerprint)
        try stmt.bindInt(13, row.fileSize)
        try stmt.bindDouble(14, row.mtime)
        try stmt.bindInt(15, Int64(row.pageCount))
        try stmt.bindText(16, row.status)
        if let e = row.error { try stmt.bindText(17, e) } else { try stmt.bindNull(17) }
        try stmt.bindDouble(18, row.indexedAt)
    }

    private func bookByRealPathLocked(_ realPath: String) throws -> BookRow? {
        let stmt = try db.prepare("SELECT id, real_path, root_path, rel_path, file_name, title, author, version, language, meta_source, first_fingerprint, fingerprint, file_size, mtime, page_count, status, error, indexed_at, content_category FROM books WHERE real_path = ?;")
        try stmt.bindText(1, realPath)
        defer { stmt.reset() }
        if try stmt.step() { return bookRow(from: stmt) }
        return nil
    }

    private func bookByIDLocked(_ id: String) throws -> BookRow? {
        let stmt = try db.prepare("SELECT id, real_path, root_path, rel_path, file_name, title, author, version, language, meta_source, first_fingerprint, fingerprint, file_size, mtime, page_count, status, error, indexed_at, content_category FROM books WHERE id = ?;")
        try stmt.bindText(1, id)
        defer { stmt.reset() }
        if try stmt.step() { return bookRow(from: stmt) }
        return nil
    }

    private func deleteBookLocked(id: String) throws {
        // 删书规则保持：先显式 DELETE pages（分离后在 ft；未限定名
        // 解析规则：main 无 pages 表即落 ft，本实现 sqlite 实证）再删 main.books。
        // recursive_triggers=OFF 下级联不触发的既有规则照旧（SCHEMA.md wfts 节）；
        // ft.pages 已去 FK，跨库删序由此显式序＋开库孤儿清扫（sweepOrphanFulltext
        // PagesLocked）双降级处理。
        if searchMode == .fts5Trigram {
            let del = try db.prepare("DELETE FROM pages_fts WHERE rowid IN (SELECT rowid FROM pages WHERE book_id = ?);")
            try del.bindText(1, id)
            try del.run()
        }
        let delPages = try db.prepare("DELETE FROM pages WHERE book_id = ?;")
        try delPages.bindText(1, id)
        try delPages.run()
        let delBook = try db.prepare("DELETE FROM books WHERE id = ?;")
        try delBook.bindText(1, id)
        try delBook.run()
        try? deletePinyinRowLocked(bookID: id)   // 拼音投影同步清理，防孤儿行
        do { let del = try db.prepare("DELETE FROM \(ftQual)book_native_counts WHERE book_id = ?;"); try del.bindText(1, id); try del.run() } catch {}
        invalidateRowidToBookIDCacheLocked()
        invalidateAllBooksCacheLocked()
        invalidatePerBookPageStatsCacheLocked()
    }

    /// 模内可见（AutoTOC 扩展同层使用）。
    func pageCountLocked(bookID: String) throws -> Int {
        let stmt = try db.prepare("SELECT COUNT(*) FROM pages WHERE book_id = ?;")
        try stmt.bindText(1, bookID)
        defer { stmt.reset() }
        if try stmt.step() { return Int(stmt.int(0)) }
        return 0
    }

    private func pageLocked(bookID: String, pageNumber: Int) throws -> PageRow? {
        let stmt = try db.prepare("""
        SELECT book_id, page_number, label, printed_page, text_original, text_norm, norm_starts, norm_ends
        FROM pages WHERE book_id = ? AND page_number = ?;
        """)
        try stmt.bindText(1, bookID)
        try stmt.bindInt(2, Int64(pageNumber))
        defer { stmt.reset() }
        if try stmt.step() { return pageRow(from: stmt) }
        return nil
    }

    // MARK: Blob codecs for the normalization offset maps

    private func int32ArrayData(_ values: [Int32]) -> Data {
        var data = Data(capacity: values.count * 4)
        for v in values {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        return data
    }

    private func int32Array(from data: Data) -> [Int32] {
        guard data.count % 4 == 0 else { return [] }
        var out: [Int32] = []
        out.reserveCapacity(data.count / 4)
        data.withUnsafeBytes { raw in
            for i in stride(from: 0, to: raw.count, by: 4) {
                let v = raw.loadUnaligned(fromByteOffset: i, as: Int32.self).littleEndian
                out.append(v)
            }
        }
        return out
    }
}
