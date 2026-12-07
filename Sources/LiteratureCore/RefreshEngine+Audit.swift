import Foundation
import PDFKit

// MARK: - RefreshEngine 对账与抽验（同步只读检查 / 批间抽验 / 收尾三向对账）

extension RefreshEngine {

    // MARK: 同步对账（只读半步，句柄层零写）

    /// 全库只读对账：逐书比盘上 sha256 与库内 fingerprint（＋sha8 展示与
    /// OCR 配对无关的如实基准：missingFile/readError 如实列）。全程
    /// SQLITE_OPEN_READONLY——不开 IndexStore、句柄层拿不到写权限。
    public func auditLibrary(onProgress: (@Sendable (Int, Int) -> Void)? = nil) throws -> SyncAuditResult {
        let db = try SQLiteDatabase(path: dbURL.path, flags: SQLiteDatabase.readOnlyFlags)
        let stmt = try db.prepare(
            "SELECT id, real_path, file_name, title, fingerprint, page_count FROM books ORDER BY file_name;")
        var rows: [SyncAuditRow] = []
        while try stmt.step() {
            let id = stmt.text(0)
            let realPath = stmt.text(1)
            let fileName = stmt.text(2)
            let title = stmt.textOrNull(3)
            let fingerprint = stmt.text(4)
            let pageCount = Int(stmt.int(5))
            var issue: SyncAuditRow.Issue?
            var diskFP: String?
            let url = URL(fileURLWithPath: realPath)
            if !FileManager.default.fileExists(atPath: url.path) {
                issue = .missingFile
            } else if let sha = try? Fingerprint.sha256Hex(ofFileAt: url) {
                diskFP = sha
                if sha != fingerprint { issue = .mismatch }
            } else {
                issue = .readError
            }
            rows.append(SyncAuditRow(bookID: id, fileName: fileName, title: title,
                                     realPath: realPath, dbFingerprint: fingerprint,
                                     diskFingerprint: diskFP, pageCount: pageCount,
                                     issue: issue))
            onProgress?(rows.count, -1)
        }
        return SyncAuditResult(audited: rows.count, rows: rows)
    }

    /// 批间只读抽验（借 IndexReplicaManager「校验过了才继续」纪律）：
    func runAuditProbe(store: IndexStore, plan: BatchPlan, writer: RefreshJournal.Writer) throws {
        lock.lock()
        let sampleIDs = Array(settledOrder.suffix(auditProbeSampleSize))
        lock.unlock()
        let byID = Dictionary(uniqueKeysWithValues: plan.books.map { ($0.bookID, $0) })
        var errors: [String] = []

        for id in sampleIDs {
            let display = byID[id]?.displayName ?? id
            do {
                guard let row = try store.book(byID: id) else {
                    errors.append("抽验不过：\(display)——库内无书行")
                    continue
                }
                let url = URL(fileURLWithPath: row.realPath)
                guard FileManager.default.fileExists(atPath: url.path) else {
                    errors.append("抽验不过：\(display)——盘上文件缺失")
                    continue
                }
                let sha = try Fingerprint.sha256Hex(ofFileAt: url)
                if sha != row.fingerprint {
                    errors.append("抽验不过：\(display)——指纹不一致（库 \(String(row.fingerprint.prefix(8))) ≠ 盘 \(String(sha.prefix(8)))）")
                }
                do {
                    let countStmt = try store.db.prepare(
                        "SELECT COUNT(*) FROM \(store.ftQual)pages WHERE book_id = ?;")
                    try countStmt.bindText(1, id)
                    var pageRows = 0
                    if try countStmt.step() { pageRows = Int(countStmt.int(0)) }
                    if pageRows != row.pageCount {
                        errors.append("抽验不过：\(display)——页行数 \(pageRows) ≠ 声明 \(row.pageCount)")
                    }
                } catch {
                    errors.append("抽验不过：\(display)——页行数查询失败：\(error)")
                }
            } catch {
                errors.append("抽验不过：\(display)——\(error)")
            }
        }

        // FTS 探针：样本首页取词真检索，返回须非空；取词/检索
        // 抛错计入失败——仅「确认无文本」才明确跳过）。
        var probeTerm: String?
        do {
            for id in sampleIDs {
                let stmt = try store.db.prepare(
                    "SELECT text_norm FROM \(store.ftQual)pages WHERE book_id = ? AND page_number = 1 LIMIT 1;")
                try stmt.bindText(1, id)
                if try stmt.step() {
                    probeTerm = Self.firstSearchTerm(in: stmt.text(0))
                    if probeTerm != nil { break }
                }
            }
        } catch {
            errors.append("抽验不过：FTS 探针取词失败：\(error)")
        }
        if let term = probeTerm {
            do {
                let service = SearchService(store: store, policy: policy)
                let result = try service.searchDetailed(term, options: SearchOptions(limit: 1))
                if result.totalPageMatches == 0 {
                    errors.append("抽验不过：FTS 探针零命中（词「\(term)」）")
                }
            } catch {
                errors.append("抽验不过：FTS 探针执行失败（词「\(term)」）：\(error)")
            }
        }

        if errors.isEmpty {
            try append(writer) {
                RefreshJournalEvent(event: RefreshJournalEventName.auditPass,
                                    batchID: currentBatchIDNonNil(),
                                    checked: sampleIDs.count)
            }
        } else {
            // 单条合并残留（bookID 恒 "audit-probe"——错误清单行的稳定 id，
            // 消息内逐条列出；多条分裂会造成清单重复 id）。
            lock.lock()
            failures.append(BookFailure(bookID: "audit-probe",
                                        fileName: "批间抽验",
                                        message: errors.joined(separator: "；")))
            progress.failed = failures
            pauseRequested = true
            lock.unlock()
            publishLocked()
            try append(writer) {
                RefreshJournalEvent(event: RefreshJournalEventName.auditFail,
                                    batchID: currentBatchIDNonNil(),
                                    error: errors.joined(separator: "；"),
                                    checked: sampleIDs.count)
            }
        }
    }

    /// 从首页规范文本取一个可检索词（CJK 双字优先，退而拉丁词）。
    static func firstSearchTerm(in normalized: String) -> String? {
        let chars = Array(normalized)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.unicodeScalars.count == 1,
               let sc = c.unicodeScalars.first,
               (0x4E00...0x9FFF).contains(sc.value), i + 1 < chars.count,
               let next = chars[i + 1].unicodeScalars.first,
               (0x4E00...0x9FFF).contains(next.value) {
                return String(chars[i...i + 1])
            }
            if c.isLetter, c.isASCII {
                var j = i
                while j < chars.count, chars[j].isLetter || chars[j].isNumber, chars[j].isASCII { j += 1 }
                if j - i >= 2 { return String(chars[i..<j]).lowercased() }
                i = j
                continue
            }
            i += 1
        }
        return nil
    }

    /// 收尾三向对账：逐书核 清单 sha_after ＝ 库 fingerprint ＝
    /// 盘上 sha256；页数 清单声明 ＝ 库 page_count ＝ 盘上 PDF 页数；
    /// 失败书（verdict missing/error）一律 ok=false。差异如实列不静默。
    func finalThreeWayCheck(plan: BatchPlan, store: IndexStore) -> FinalCheckResult {
        var rows: [FinalCheckRow] = []
        let failureByID = Dictionary(failures.map { ($0.bookID, $0.message) },
                                     uniquingKeysWith: { first, _ in first })
        lock.lock()
        let probeFailures = failures.filter { $0.bookID == "audit-probe" }.map(\.message)
        lock.unlock()
        for book in plan.books {
            var reasons: [String] = []
            let dbRow = try? store.book(byID: book.bookID)
            let dbFP = (dbRow?.fingerprint).map { String($0.prefix(8)) }
            let dbPages = dbRow?.pageCount
            var diskFP: String?
            var diskPages: Int?
            let url = URL(fileURLWithPath: book.src)
            if FileManager.default.fileExists(atPath: url.path) {
                diskFP = (try? Fingerprint.sha256Hex(ofFileAt: url)).map { String($0.prefix(8)) }
                diskPages = PDFDocument(url: url)?.pageCount
            }
            if let message = failureByID[book.bookID] {
                reasons.append("批次内失败：\(message)")
            }
            if dbRow == nil { reasons.append("库内无书行") }
            if diskFP == nil { reasons.append("盘上文件缺失或不可读") }
            if let diskFP, let dbFP, diskFP != dbFP {
                reasons.append("库指纹 \(dbFP) ≠ 盘上 \(diskFP)")
            }
            if let expect = book.shaExpect.map({ String($0.prefix(8)) }) {
                let ledgerSha = expect
                if let diskFP, ledgerSha != diskFP { reasons.append("清单 \(ledgerSha) ≠ 盘上 \(diskFP)") }
                if let dbFP, ledgerSha != dbFP { reasons.append("清单 \(ledgerSha) ≠ 库 \(dbFP)") }
            }
            if let declared = book.declaredPages, let dbPages, declared != dbPages {
                reasons.append("页数：清单 \(declared) ≠ 库 \(dbPages)")
            }
            if let diskPages, let dbPages, diskPages != dbPages {
                reasons.append("页数：盘上 \(diskPages) ≠ 库 \(dbPages)")
            }
            if let declared = book.declaredPages, let diskPages, declared != diskPages {
                reasons.append("页数：清单 \(declared) ≠ 盘上 \(diskPages)")
            }
            rows.append(FinalCheckRow(bookID: book.bookID,
                                      fileName: book.fileName,
                                      ledgerSha8: book.shaExpect.map { String($0.prefix(8)) },
                                      dbSha8: dbFP,
                                      diskSha8: diskFP,
                                      pagesLedger: book.declaredPages,
                                      pagesDB: dbPages,
                                      pagesDisk: diskPages,
                                      ok: reasons.isEmpty,
                                      reasons: reasons))
        }
        return FinalCheckResult(rows: rows, probeFailures: probeFailures)
    }
}
