import Foundation
import LiteratureCore

// MARK: - CLI 索引、分类、投影回填、正文探测与改名重绑定命令

/// 顶层壳在 CLI 侧解（回执由外部改名工具产出；相对路径一律按给定串解析，
/// 不做静默规范化）。
struct RenameReceiptFile: Decodable {
    let renames: [RenameReceipt]

    enum CodingKeys: String, CodingKey {
        case renames
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        renames = try container.decodeIfPresent([RenameReceipt].self, forKey: .renames) ?? []
    }
}

extension LiteratureSearchCLI {

    // MARK: index (whole explicit root)

    static func indexCommand(_ args: [String]) async throws {
        var cursor = ArgCursor(args)
        var root: URL?
        var dbPath: URL?
        var exclusionsPath: String?
        var publishCoverage = false
        var maxPagesRaw: String?
        var maxBytesRaw: String?
        var timeBudget: Double?
        while let arg = cursor.current {
            switch arg {
            case "--db": dbPath = URL(fileURLWithPath: try cursor.value(for: arg))
            case "--exclusions": exclusionsPath = try cursor.value(for: arg)
            case "--publish-coverage": publishCoverage = true
            case "--max-pages": maxPagesRaw = try cursor.value(for: arg)
            case "--max-bytes": maxBytesRaw = try cursor.value(for: arg)
            case "--time-budget":
                let raw = try cursor.value(for: arg)
                guard let v = Double(raw), v >= 0 else {
                    throw CLIError("--time-budget requires a non-negative number of seconds")
                }
                timeBudget = v
            default:
                if root == nil { root = URL(fileURLWithPath: arg, isDirectory: true) }
                else { throw CLIError("unexpected extra argument: \(arg)") }
            }
            cursor.position += 1
        }
        guard let root, let dbPath else {
            throw CLIError("index requires <root> --db <path>")
        }
        guard FileManager.default.fileExists(atPath: root.path) else {
            throw CLIError("root does not exist: \(root.path)")
        }

        let policy = ExclusionPolicy(config: try exclusionConfig(exclusionsPath))
        let store = try IndexStore(path: dbPath)
        let engine = IndexingEngine(store: store, policy: policy,
                                    limits: try extractionLimits(maxPagesRaw: maxPagesRaw,
                                                                 maxBytesRaw: maxBytesRaw),
                                    progress: { progress in
            if let file = progress.currentFile {
                FileHandle.standardError.write(Data("[\(progress.phase)] \(progress.filesDone)/\(progress.filesTotal) \(file)\n".utf8))
            }
        })
        let summary = try await engine.run(rootURL: root)
        printSummary(summary, store: store, searchMode: store.searchMode)
        if let timeBudget {
            let consumed = try await engine.runQueued(timeBudget: timeBudget)
            let elapsed = String((consumed.elapsedSeconds * 10).rounded() / 10)
            let queueLine = "[queue] considered=\(consumed.considered) indexed=\(consumed.indexed) " +
                "unavailable=\(consumed.unavailable) missing=\(consumed.missing) " +
                "budgetExhausted=\(consumed.exhaustedBudget) elapsed=\(elapsed)s\n"
            FileHandle.standardError.write(Data(queueLine.utf8))
        }
        try rebuildBigramIndexIfNeeded(store: store)
        // 入库批末自动归类（两处显式时机之一——无常驻
        // 无轮询；失败如实报错不静默）。
        try runClassificationBatch(store: store)
        // Scratch/synthetic databases must never clobber the Widget-facing
        // snapshot; only the canonical app database (or an explicit request)
        // publishes coverage.
        if CoveragePublication.shouldPublish(dbURL: dbPath, explicit: publishCoverage) {
            refreshSharedCoverage(store: store)
        }
        exitWithFailureCodeIfNeeded(summary)
    }

    // MARK: index-file (explicit single files; read-only; no scan; no deletion)

    static func indexFileCommand(_ args: [String]) async throws {
        var cursor = ArgCursor(args)
        var files: [URL] = []
        var dbPath: URL?
        var exclusionsPath: String?
        var maxPagesRaw: String?
        var maxBytesRaw: String?
        while let arg = cursor.current {
            switch arg {
            case "--db": dbPath = URL(fileURLWithPath: try cursor.value(for: arg))
            case "--exclusions": exclusionsPath = try cursor.value(for: arg)
            case "--max-pages": maxPagesRaw = try cursor.value(for: arg)
            case "--max-bytes": maxBytesRaw = try cursor.value(for: arg)
            default: files.append(URL(fileURLWithPath: arg))
            }
            cursor.position += 1
        }
        guard !files.isEmpty, let dbPath else {
            throw CLIError("index-file requires <pdf> [<pdf>...] --db <path>")
        }
        for file in files where !FileManager.default.fileExists(atPath: file.path) {
            throw CLIError("file does not exist: \(file.path)")
        }

        let policy = ExclusionPolicy(config: try exclusionConfig(exclusionsPath))
        let store = try IndexStore(path: dbPath)
        let engine = IndexingEngine(store: store, policy: policy,
                                    limits: try extractionLimits(maxPagesRaw: maxPagesRaw,
                                                                 maxBytesRaw: maxBytesRaw))
        let summary = try await engine.indexExplicitFiles(urls: files)
        printSummary(summary, store: store, searchMode: store.searchMode)
        try rebuildBigramIndexIfNeeded(store: store)
        // 入库批末自动归类（两处显式时机之一）。
        try runClassificationBatch(store: store)
        exitWithFailureCodeIfNeeded(summary)
    }

    // MARK: reindex-book（sha256 一致性检查与单册重索引）

    /// 单册重索引：定位 book → 重算 sha256 → 与库内指纹比对（unchanged /
    /// updated / missing / error），输出一行 JSON 摘要。只动这一本，绝不
    /// 扫描库根。`--force` 对指纹一致的书也强制重建页行（内容恒等）。
    static func reindexBookCommand(_ args: [String]) async throws {
        var cursor = ArgCursor(args)
        var bookID: String?
        var dbPath: URL?
        var force = false
        var exclusionsPath: String?
        while let arg = cursor.current {
            switch arg {
            case "--db": dbPath = URL(fileURLWithPath: try cursor.value(for: arg))
            case "--force": force = true
            case "--exclusions": exclusionsPath = try cursor.value(for: arg)
            default:
                if bookID == nil { bookID = arg }
                else { throw CLIError("unexpected extra argument: \(arg)") }
            }
            cursor.position += 1
        }
        guard let bookID, let dbPath else {
            throw CLIError("reindex-book requires <book_id> --db <path> [--force]")
        }
        let policy = ExclusionPolicy(config: try exclusionConfig(exclusionsPath))
        let store = try IndexStore(path: dbPath)
        let engine = IndexingEngine(store: store, policy: policy)
        let result = try await engine.reindexBook(bookID: bookID, force: force)
        // 一行 JSON 摘要。
        // 补控制字符转义——message 含换行/回车/
        // 制表符时旧转义产出非法 JSON（一行摘要被截断成多行）。
        let message = result.message?
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t") ?? ""
        print("""
        {"book_id": "\(result.bookID)", "verdict": "\(result.verdict.rawValue)", "pages": \(result.pages), "seconds": \(String(format: "%.3f", result.seconds)), "message": "\(message)"}
        """)
        if result.verdict == .updated {
            try rebuildBigramIndexIfNeeded(store: store)
        }
        if result.verdict == .missing || result.verdict == .error {
            throw CLIError("reindex-book: \(result.verdict.rawValue) — \(result.message ?? "")")
        }
    }

    /// 批末归类（index / index-file 共用收尾）。规则表为空时
    /// 零输出零开销（空规则 = 用户未配置，不算事件）。归类失败**降级为
    @discardableResult
    static func runClassificationBatch(store: IndexStore) throws -> ClassifyReport? {
        let rulesStore = ClassificationRulesStore(indexStore: store)
        guard !(try rulesStore.rules()).isEmpty else { return nil }
        do {
            let report = try rulesStore.classifyAll()
            let line = "[classify] classified=\(report.classified) unclassified=\(report.unclassified) " +
                "disabledSkipped=\(report.disabledSkipped) invalidSkipped=\(report.invalidSkipped)\n"
            FileHandle.standardError.write(Data(line.utf8))
            return report
        } catch {
            FileHandle.standardError.write(Data(
                "[classify] WARNING: classification failed after indexing (batch result unaffected): \(error)\n".utf8))
            return nil
        }
    }

    // MARK: classify（规则表全量重跑；规则本身经 SQL 管理或设置页）

    static func classifyCommand(_ args: [String]) throws {
        var cursor = ArgCursor(args)
        var dbPath: URL?
        var dryRun = false
        var listRules = false
        while let arg = cursor.current {
            switch arg {
            case "--db": dbPath = URL(fileURLWithPath: try cursor.value(for: arg))
            case "--dry-run": dryRun = true
            case "--rules": listRules = true
            default:
                throw CLIError("unexpected argument for classify: \(arg)")
            }
            cursor.position += 1
        }
        guard let dbPath else {
            throw CLIError("classify requires --db <path>")
        }
        guard FileManager.default.fileExists(atPath: dbPath.path) else {
            throw CLIError("database does not exist: \(dbPath.path)")
        }

        let store = try IndexStore(path: dbPath)
        let rulesStore = ClassificationRulesStore(indexStore: store)
        let rules = try rulesStore.rules()

        struct RuleJSON: Encodable {
            let id: Int64
            let name: String
            let algorithm: String
            let target: String
            let enabled: Bool
            let position: Int
        }
        struct ReportJSON: Encodable {
            var classified: Int
            var unclassified: Int
            let rules: Int
            var disabledSkipped: Int
            var invalidSkipped: Int
            var perBook: [PerBook]?
            struct PerBook: Encodable {
                let bookID: String
                let category: String
            }
        }

        var report = ReportJSON(classified: 0, unclassified: 0, rules: rules.count,
                                disabledSkipped: 0, invalidSkipped: 0, perBook: nil)
        if listRules {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let ruleJSON = rules.map {
                RuleJSON(id: $0.id, name: $0.name, algorithm: $0.algorithm.rawValue,
                         target: $0.targetCategory, enabled: $0.enabled, position: $0.position)
            }
            print(String(decoding: try encoder.encode(ruleJSON), as: UTF8.self))
            return
        }
        let result = try rulesStore.classifyAll(dryRun: dryRun)
        report.classified = result.classified
        report.unclassified = result.unclassified
        report.disabledSkipped = result.disabledSkipped
        report.invalidSkipped = result.invalidSkipped
        if dryRun {
            report.perBook = (result.perBook ?? []).map {
                ReportJSON.PerBook(bookID: $0.bookID, category: $0.category)
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try encoder.encode(report), as: UTF8.self))
    }

    /// Post-batch maintenance: rebuild the bigram inverted index when page
    /// content changed (bidx_dirty) so the next cold query takes the
    /// millisecond inverted-intersection path instead of 20s+ FTS MATCH.
    static func rebuildBigramIndexIfNeeded(store: IndexStore) throws {
        let t0 = Date()
        if try store.ensureBigramIndexFresh() {
            let dt = Date().timeIntervalSince(t0)
            FileHandle.standardError.write(Data(String(format: "bigram inverted index rebuilt in %.1fs\n", dt).utf8))
        }
        // 新书目拼音投影补齐（缺行才写，毫秒级）+ 原生页数影子刷新
        // + 自动目录批生成（只处理缺目录/页数变化的书）。
        try store.refreshBookNativeCounts()
        _ = try store.backfillPinyinIfNeeded()
        let tocRebuilt = try store.rebuildAutoTOCAll()
        if tocRebuilt > 0 {
            FileHandle.standardError.write(Data("auto TOC generated for \(tocRebuilt) book(s)\n".utf8))
        }
    }

    // MARK: rebuild-bigram-index (explicit one-shot over an existing database)

    static func rebuildBigramIndexCommand(_ args: [String]) throws {
        var cursor = ArgCursor(args)
        var dbPath: URL?
        while let arg = cursor.current {
            switch arg {
            case "--db": dbPath = URL(fileURLWithPath: try cursor.value(for: arg))
            default: throw CLIError("unexpected argument for rebuild-bigram-index: \(arg)")
            }
            cursor.position += 1
        }
        guard let dbPath else {
            throw CLIError("rebuild-bigram-index requires --db <path>")
        }
        let store = try IndexStore(path: dbPath)
        let t0 = Date()
        try store.rebuildBigramInvertedIndex()
        try rebuildBigramIndexIfNeeded(store: store)   // 拼音投影 + 自动目录同批收尾
        let dt = Date().timeIntervalSince(t0)
        print(String(format: "{\"command\":\"rebuild-bigram-index\",\"seconds\":%.2f}", dt))
    }

    /// 词级索引回填：分批回填 text_latin 投影
    /// 并经触发器自动进 pages_wfts；断点续跑（中断重跑即从 checkpoint 续）；
    /// 完成后 'optimize' 一次＋置 wfts_ready=1。进度走 stderr（每批一行），
    /// stdout 只出一行 JSON 摘要。已就绪（wfts_ready=1）时 no-op 如实报告。
    static func backfillLatinCommand(_ args: [String]) throws {
        var cursor = ArgCursor(args)
        var dbPath: URL?
        var quiet = false
        while let arg = cursor.current {
            switch arg {
            case "--db": dbPath = URL(fileURLWithPath: try cursor.value(for: arg))
            case "--quiet": quiet = true
            default: throw CLIError("unexpected argument for backfill-latin: \(arg)")
            }
            cursor.position += 1
        }
        guard let dbPath else {
            throw CLIError("backfill-latin requires --db <path>")
        }
        let store = try IndexStore(path: dbPath)
        let t0 = Date()
        let readyBefore = (try? store.metaValue("wfts_ready")) == "1"
        let n = try store.backfillLatinProjection(progress: { done, total in
            guard !quiet else { return }
            FileHandle.standardError.write(Data(
                String(format: "[backfill-latin] %d/%d 页 (%.1f%%)\n", done, total,
                       total > 0 ? Double(done) / Double(total) * 100 : 100).utf8))
        })
        let dt = Date().timeIntervalSince(t0)
        let ready = (try? store.metaValue("wfts_ready")) == "1"
        print(String(format: "{\"command\":\"backfill-latin\",\"backfilled\":%d,\"seconds\":%.2f,\"ready_before\":%@,\"ready\":%@}",
                     n, dt, readyBefore ? "true" : "false", ready ? "true" : "false"))
    }

    // MARK: detect-body-start（前置页探测器；离线批处理基准）

    /// 扫描书（缺省全书目）前 40 物理页，输出正文起始页候选与命中信号；
    /// report-only 缺省，--apply 才把候选写书级 meta 键（body_start_page:）。
    /// 探测的是书级页号属性而非页码数据表——文献数据生产边界内。
    static func detectBodyStartCommand(_ args: [String]) throws {
        var cursor = ArgCursor(args)
        var dbPath: URL?
        var bookFilter: String?
        var apply = false
        while let arg = cursor.current {
            switch arg {
            case "--db": dbPath = URL(fileURLWithPath: try cursor.value(for: arg))
            case "--book": bookFilter = try cursor.value(for: arg)
            case "--apply": apply = true
            default: throw CLIError("detect-body-start: unknown argument \(arg)")
            }
            // value(for:) 只推进到"值"上；与全文件其余解析循环一致，
            // 循环底统一补一步跳过值（缺此行：带值旗标的值会被当旗标
            // 抛 unknown argument，纯布尔旗标则 position 停滞死循环）。
            cursor.position += 1
        }
        guard let dbPath else { throw CLIError("detect-body-start: --db required") }
        let store = try IndexStore(path: dbPath)
        let books = try store.allBooks().filter { bookFilter == nil || $0.id == bookFilter }
        var detected = 0
        for book in books {
            // 零页书（status=ok pageCount=0）此前
            // 构 `1...0` 越界 fatal；无页可扫的书直接跳过。
            guard book.status == "ok", book.pageCount >= 1 else { continue }
            let scanUpTo = min(book.pageCount, 40)
            var pageTexts: [String] = []
            pageTexts.reserveCapacity(scanUpTo)
            for page in 1...scanUpTo {
                guard let row = try? store.page(bookID: book.id, pageNumber: page) else { break }
                pageTexts.append(row.textOriginal)
            }
            let detection = BodyStartDetector.detect(pageTexts: pageTexts)
            let existing = FrontMatterFilter.readBodyStartPage(store: store, bookID: book.id)
            let title = book.title ?? book.fileName
            if let candidate = detection.bodyStartPage {
                detected += 1
                print("[\(book.id)] \(title) → 候选正文起始物理页 \(candidate)（现值 \(existing.map(String.init) ?? "未设置")）；信号: \(detection.signals.joined(separator: "；"))")
                if apply {
                    try FrontMatterFilter.writeBodyStartPage(candidate, store: store, bookID: book.id)
                    print("[\(book.id)] 已写入 meta（--apply）")
                }
            } else {
                print("[\(book.id)] \(title) → 无把握不猜；信号: \(detection.signals.joined(separator: "；"))")
            }
        }
        print("detect-body-start: \(books.count) 本书扫描，\(detected) 本有候选\(apply ? "（已 --apply 写入）" : "（report-only；--apply 才写入）")")
    }

    // MARK: rebind-renames（改名路径重绑定）

    static func rebindRenamesCommand(_ args: [String]) throws {
        var cursor = ArgCursor(args)
        var receiptPath: String?
        var dbPath: URL?
        var dryRun = false
        var reportPath: URL?
        while let arg = cursor.current {
            switch arg {
            case "--db": dbPath = URL(fileURLWithPath: try cursor.value(for: arg))
            case "--dry-run": dryRun = true
            case "--report": reportPath = URL(fileURLWithPath: try cursor.value(for: arg))
            default:
                if receiptPath == nil { receiptPath = arg }
                else { throw CLIError("unexpected extra argument for rebind-renames: \(arg)") }
            }
            cursor.position += 1
        }
        guard let receiptPath, let dbPath else {
            throw CLIError("rebind-renames requires <receipt.json> --db <path>")
        }
        guard FileManager.default.fileExists(atPath: receiptPath) else {
            throw CLIError("receipt file does not exist: \(receiptPath)")
        }
        guard FileManager.default.fileExists(atPath: dbPath.path) else {
            throw CLIError("database does not exist: \(dbPath.path)")
        }

        let data = try Data(contentsOf: URL(fileURLWithPath: receiptPath))
        let receiptFile = try JSONDecoder().decode(RenameReceiptFile.self, from: data)
        guard !receiptFile.renames.isEmpty else {
            throw CLIError("receipt contains no renames")
        }
        for receipt in receiptFile.renames {
            guard !receipt.oldPath.isEmpty, !receipt.newPath.isEmpty else {
                throw CLIError("receipt entry has an empty path")
            }
        }

        let store = try IndexStore(path: dbPath)
        let report = try store.rebindRenamedBooks(receiptFile.renames, dryRun: dryRun)
        for result in report.results {
            print("\(result.status): \(result.reason) (\(result.oldPath) → \(result.newPath))")
        }
        print("rebind-renames: up=\(report.upReboundCount) already=\(report.alreadyReboundCount) "
            + "dryRunHits=\(report.dryRunHitCount) refused=\(report.refusedCount) failed=\(report.failed)")
        if let reportPath {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            try encoder.encode(report).write(to: reportPath)
            print("report: \(reportPath.path)")
        }
        if report.failed {
            throw CLIError("rebind-renames: \(report.refusedCount) refused row(s); nothing was written")
        }
    }
}
