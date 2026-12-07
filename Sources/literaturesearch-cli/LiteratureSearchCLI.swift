import Foundation
import PDFKit
import LiteratureCore

// Safe operator CLI over LiteratureCore.
// Every command is explicit — nothing scans a library without a named root or
// named files. Argument values are bounds-checked: a missing value is a usage
// error, never a crash. `pdf-info`/`index-file`/`audit` all go through the same
// exclusion policy as indexing (policy gate BEFORE any content read), so there
// is no bypass. `--summary-only` modes never print body text into logs.
// `import-ocr`/`index-ocr` take TWO explicit allowed roots (original + OCR) and
// a user-authored manifest; both files of every pair are policy-checked and
// fingerprint-verified; original PDFs are read-only and no OCR is performed.

@main
struct LiteratureSearchCLI {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        do {
            try await run(args)
        } catch let error as CLIError {
            FileHandle.standardError.write(Data("error: \(error.message)\n\n\(usage())\n".utf8))
            exit(2)
        } catch {
            FileHandle.standardError.write(Data("error: \(error)\n".utf8))
            exit(2)
        }
    }

    static func usage() -> String {
        """
        literaturesearch-cli — safe, explicit-only operations over LiteratureCore

        USAGE:
          literaturesearch-cli probe
          literaturesearch-cli index <root> --db <path> [--exclusions <config.json>] [--publish-coverage]
                                       [--max-pages <int|none>] [--max-bytes <int|none>]
                                       [--time-budget <seconds>]
                                        （--time-budget：索引队列消费的时间预算，到点即停可续）
                                        （文字源缺省为读取 PDF 文字层）
          literaturesearch-cli index-file <pdf> [<pdf>...] --db <path> [--exclusions <config.json>]
                                          [--max-pages <int|none>] [--max-bytes <int|none>]
                                          （文字源基准同 index——读取 PDF 文字层）
          literaturesearch-cli audit <root> [--exclusions <config.json>]
          literaturesearch-cli search <query> --db <path> [--limit N] [--summary-only] [--phase-timing] [--include-toolbooks]
                                        [--exclusions <config.json>] [--readonly]
                                        （--phase-timing：分相计时，stderr 输出，stdout 不变）
                                        （--readonly：只读通道开库（readOnlyReplica），对索引库
                                         零写（不 PRAGMA journal_mode=WAL、不写 sqlite_version meta、
                                         不建索引）；结果与读写通道一致，只少了 meta 缓存与建索引）
          literaturesearch-cli pdf-info <file.pdf> [--summary-only] [--show-text] [--exclusions <config.json>]
          literaturesearch-cli import-meta --db <path> --sidecar <file.csv|.json>
          literaturesearch-cli import-page-map --db <path> --csv <file.csv>
          literaturesearch-cli import-ocr --manifest <pairs.json> --original-root <dir> --ocr-root <dir>
                                          --db <path> [--exclusions <config.json>]
                                          [--max-pages <int|none>] [--max-bytes <int|none>]
          literaturesearch-cli index-ocr --db <path>
                                         [--manifest <pairs.json> --original-root <dir> --ocr-root <dir>]
                                         [--exclusions <config.json>]
                                         [--max-pages <int|none>] [--max-bytes <int|none>]
          literaturesearch-cli genpdf --out <path.pdf> [--page <line1 NEWLINE line2 ...>]...
          literaturesearch-cli daily-quote --db <path> [--refresh] [--json]
          literaturesearch-cli rebuild-bigram-index --db <path>
          literaturesearch-cli backfill-latin --db <path> [--quiet]
                                       （词级索引回填——text_latin 投影 + pages_wfts，
                                        21 批断点续跑；完成后置 wfts_ready=1 并 'optimize'；
                                        进度走 stderr，stdout 一行 JSON 摘要）
          literaturesearch-cli detect-body-start --db <path> [--book <book_id>] [--apply]
                                       （正文起始物理页探测器；report-only 缺省，
                                        --apply 才把候选写书级 meta 键）
          literaturesearch-cli reindex-book <book_id> --db <path> [--force] [--exclusions <config.json>]
                                       （sha256 脏检查单册重索引；unchanged/updated/missing/error
                                         一行 JSON 摘要；只动这一本，绝不扫描库根）
          literaturesearch-cli webdav-inbox-pull --config <json> --env-password [--into <dir>]
                                         （拉取手机「存到 Mac」分享件；同名幂等跳过、远端不删）
          literaturesearch-cli classify --db <path> [--dry-run] [--rules]
                                       （自动归类——默认全量重跑并写表；
                                        --dry-run 只输出 JSON 不写表；--rules 列规则表。
                                        规则本身用 SQL 在 classification_rules 表增删）
          literaturesearch-cli open --doc <bookID> [--page N] [--hl <id>] [--print]
                                       （经 DeepLink.build 构造深链 URL；
                                        --print 只打印，缺省调 /usr/bin/open 拉起 App；
                                        --hl <id>：批注行高亮定位）
          literaturesearch-cli mcp-serve --db <path> [--exclusions <config.json>]
                                       （token 经环境变量 LIT_MCP_TOKEN 供给（64 位小写 hex）；--token argv 已 deprecated，仅缺 env 时降级处理）
                                       （MCP 只读桥（stdio JSON-RPC 2.0，
                                        docs/LOCAL-API.md）。显式启动即服役、
                                        stdin EOF 即停；五只读工具 search/books/events/page/annotations
                                        （含后两工具）；
                                        每次 tools/list・tools/call 经 _meta.authorization
                                        鉴权（401 语义照 LocalAPI）；审计行走 stderr，
                                        stdout 只出协议响应）
           literaturesearch-cli rebind-renames <receipt.json> --db <path> [--dry-run] [--report <out.json>]
                                        （改名路径重绑定：读改名回执
                                         {"renames":[{"old_path":...,"new_path":...}]}
                                         ——逐行校验后单事务全有或全无回绑 books 四列
                                         ＋OCR 配对路径；书 id 不变；有 REFUSED 即非零退出）

        NOTES:
          - index/search/audit operate only on the explicitly named root; index-file
            only on the explicitly named files (read-only; nothing is copied).
          - The index checks user-configured path exclusions and root boundaries
            before reading files. Renamed copies may require their own rule.
          - index publishes Widget coverage ONLY when --db is the canonical app
            database; pass --publish-coverage to publish from another --db on
            purpose ( indexes never touch the shared snapshot).
          - --max-pages/--max-bytes override the per-file extraction caps
            (defaults 2000 pages / 1 GiB; "none" lifts the cap). Over-limit
            files fail WHOLE — never partially indexed.
          - --summary-only never prints original text (logs stay body-free).
          - genpdf writes synthetic fixtures only; never reads real books.

        OCR PAIRING (import-ocr / index-ocr):
          - Fully manifest-driven and explicit; this tool performs NO OCR itself —
            the OCR PDF must already contain a text layer. The original PDF is
            only ever read, never written.
          - Manifest format (paths relative to the respective root, or absolute):
              {"pairs":[
                {"originalPath":"scan/book.pdf","ocrPath":"scan/book-ocr.pdf",
                 "mapping":{"type":"same-page-verified"}},
                {"originalPath":"scan/other.pdf","ocrPath":"scan/other-ocr.pdf",
                 "mapping":{"type":"explicit","pages":[{"original":1,"ocr":2},{"original":2,"ocr":3}]}}
              ]}
            "same-page-verified" asserts OCR page N == original page N and is
            REJECTED when the two files' page counts differ; "explicit" is
            bounds-checked per entry; duplicates on either side, "fixed-offset"
            mappings and unknown mapping types are rejected outright.
          - Both files of every pair are checked against the SAME exclusion
            policy; if either is excluded the whole pair is rejected.
          - The original must already be indexed and its fingerprint must still
            match; otherwise the pair is refused (stale pairing).
          - OCR text is stored with source='ocr' against the ORIGINAL book's
            physical pages (pages with native text are never overwritten — the
            versions are not mixed). Hits keep physicalPage = original page and
            expose ocrPage/ocrFilePath: highlight coordinates belong to the OCR
            file only; open the original separately at physicalPage.
          - `index-ocr` without --manifest re-verifies all registered pairs
            (both fingerprints + exclusion policy) and purges stale pairings;
            with --manifest it also (re-)imports the manifest's pairs.
        """
    }

    // MARK: bounds-checked argument access

    struct ArgCursor {
        let args: [String]
        var position = 0
        init(_ args: [String]) { self.args = args }

        var isAtEnd: Bool { position >= args.count }
        var current: String? { position < args.count ? args[position] : nil }

        /// Returns the value of a flag; missing value is a usage error, not a crash.
        mutating func value(for flag: String) throws -> String {
            position += 1
            guard position < args.count else {
                throw CLIError("flag \(flag) requires a value")
            }
            return args[position]
        }
    }

    /// Fail-closed: malformed config aborts the command (never permissive).
    static func exclusionConfig(_ path: String?) throws -> ExclusionConfig {
        guard let path else { return ExclusionConfig.conservativeDefaults }
        return try ExclusionConfig.loadForOperation(fileAt: URL(fileURLWithPath: path))
    }

    static func run(_ args: [String]) async throws {
        guard let command = args.first else {
            print(usage()); return
        }
        switch command {
        case "probe":
            try probe()
        case "index":
            try await indexCommand(Array(args.dropFirst()))
        case "index-file":
            try await indexFileCommand(Array(args.dropFirst()))
        case "audit":
            try auditCommand(Array(args.dropFirst()))
        case "search":
            try await searchCommand(Array(args.dropFirst()))
        case "pdf-info":
            try pdfInfoCommand(Array(args.dropFirst()))
        case "import-meta":
            try importMetaCommand(Array(args.dropFirst()))
        case "import-page-map":
            try importPageMapCommand(Array(args.dropFirst()))
        case "import-ocr":
            try importOCRCommand(Array(args.dropFirst()))
        case "index-ocr":
            try indexOCRCommand(Array(args.dropFirst()))
        case "genpdf":
            try genpdf(Array(args.dropFirst()))
        case "rebuild-bigram-index":
            try rebuildBigramIndexCommand(Array(args.dropFirst()))
        case "backfill-latin":
            try backfillLatinCommand(Array(args.dropFirst()))
        case "reindex-book":
            try await reindexBookCommand(Array(args.dropFirst()))
        case "webdav-sync":
            try await webdavSyncCommand(Array(args.dropFirst()))
        case "webdav-inbox-pull":
            try await webdavInboxPullCommand(Array(args.dropFirst()))
        case "daily-quote":
            try await dailyQuoteCommand(Array(args.dropFirst()))
        case "detect-body-start":
            try detectBodyStartCommand(Array(args.dropFirst()))
        case "classify":
            try classifyCommand(Array(args.dropFirst()))
        case "open":
            try openCommand(Array(args.dropFirst()))
        case "mcp-serve":
            try mcpServeCommand(Array(args.dropFirst()))
        case "rebind-renames":
            try rebindRenamesCommand(Array(args.dropFirst()))
        case "help", "--help", "-h":
            print(usage())
        default:
            throw CLIError("unknown command '\(command)'")
        }
    }

    // MARK: probe

    static func probe() throws {
        let caps = FTS5Probe.probeOrDefault()
        print("""
        {
          "sqlite": "\(caps.sqliteVersion)",
          "fts5": \(caps.fts5),
          "trigram": \(caps.trigramTokenizer),
          "unicode61": \(caps.unicode61Tokenizer)
        }
        """)
    }

    // MARK: bounds-checked extraction limit flags ("none" = unlimited)

    static func limitValue(_ raw: String?, flag: String) throws -> Int? {
        guard let raw else { return nil }
        if raw == "none" { return nil }
        guard let n = Int(raw), n > 0 else {
            throw CLIError("\(flag) requires a positive integer or \"none\"")
        }
        return n
    }

    static func byteLimitValue(_ raw: String?, flag: String) throws -> Int64? {
        guard let raw else { return nil }
        if raw == "none" { return nil }
        guard let n = Int64(raw), n > 0 else {
            throw CLIError("\(flag) requires a positive byte count or \"none\"")
        }
        return n
    }

    static func extractionLimits(maxPagesRaw: String?, maxBytesRaw: String?) throws -> PDFExtractionLimits {
        var limits = PDFExtractionLimits()
        if let maxPagesRaw {
            limits.maxPages = try limitValue(maxPagesRaw, flag: "--max-pages")
        }
        if let maxBytesRaw {
            limits.maxFileBytes = try byteLimitValue(maxBytesRaw, flag: "--max-bytes")
        }
        return limits
    }

    // MARK: audit (names/verdicts only; never reads file contents)

    static func auditCommand(_ args: [String]) throws {
        var cursor = ArgCursor(args)
        var root: URL?
        var exclusionsPath: String?
        while let arg = cursor.current {
            switch arg {
            case "--exclusions": exclusionsPath = try cursor.value(for: arg)
            default:
                if root == nil { root = URL(fileURLWithPath: arg, isDirectory: true) }
                else { throw CLIError("unexpected extra argument: \(arg)") }
            }
            cursor.position += 1
        }
        guard let root else { throw CLIError("audit requires <root>") }
        guard FileManager.default.fileExists(atPath: root.path) else {
            throw CLIError("root does not exist: \(root.path)")
        }
        let policy = ExclusionPolicy(config: try exclusionConfig(exclusionsPath))
        let fm = FileManager.default
        let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsPackageDescendants])
        var counts: [String: Int] = [:]
        while let item = enumerator?.nextObject() as? URL {
            var isDir: ObjCBool = false
            _ = fm.fileExists(atPath: item.path, isDirectory: &isDir)
            if isDir.boolValue { continue }
            let verdict = policy.evaluate(candidateFileURL: item, rootURL: root)
            let reason: String
            switch verdict {
            case .allowed: reason = "allowed"
            case .unsupportedFileType: reason = "unsupported(non-pdf)"
            case .excludedByPathSubstring(let s): reason = "excluded[substring:\(s)]"
            case .excludedByGlob(let g): reason = "excluded[glob:\(g)]"
            case .excludedByID(let id): reason = "excluded[id:\(id)]"
            case .symlinkEscape: reason = "rejected[symlink-escape]"
            }
            counts[reason, default: 0] += 1
            print("\(reason)\t\(item.lastPathComponent)")
        }
        print("-- audit totals (no file contents were read) --")
        for (reason, count) in counts.sorted(by: { $0.key < $1.key }) {
            print("\(reason): \(count)")
        }
    }

    // MARK: genpdf

    static func genpdf(_ args: [String]) throws {
        var cursor = ArgCursor(args)
        var out: URL?
        var pageLines: [[String]] = []
        while let arg = cursor.current {
            switch arg {
            case "--out": out = URL(fileURLWithPath: try cursor.value(for: arg))
            case "--page":
                let value = try cursor.value(for: arg)
                pageLines.append(value.components(separatedBy: "\n"))
            default: throw CLIError("unknown flag \(arg)")
            }
            cursor.position += 1
        }
        guard let out, !pageLines.isEmpty else {
            throw CLIError("genpdf requires --out <path> and at least one --page")
        }
        let pages = pageLines.map { SyntheticPDFPage(lines: $0) }
        try SyntheticPDFMaker.write(pages: pages, to: out)
        print("wrote \(out.path) (\(pages.count) pages)")
    }

    // MARK: shared helpers

    static func exitWithFailureCodeIfNeeded(_ summary: IndexRunSummary) {
        if summary.failed > 0 {
            FileHandle.standardError.write(Data("error: \(summary.failed) file(s) failed indexing (see JSON above)\n".utf8))
            exit(3)
        }
    }

    /// Coverage over ALL indexed roots: rootName only for a single root.
    static func refreshSharedCoverage(store: IndexStore) {
        let history = SharedHistoryStore(fileURL: SharedHistoryStore.sharedFileURL())
        guard let books = try? store.allBooks(), let stats = try? store.coverageStats() else { return }
        var pageCount = 0
        for book in books { pageCount += book.pageCount }
        let roots = Set(books.map(\.rootPath))
        history.update(coverage: CoverageSnapshot(
            bookCount: books.count,
            pageCount: pageCount,
            lastIndexedAt: Date(),
            rootName: roots.count == 1
                ? books.first.map { URL(fileURLWithPath: $0.rootPath).lastPathComponent }
                : nil,
            rootCount: roots.count,
            pagesWithoutText: stats.pagesWithoutText,
            errorBooks: stats.booksError
        ))
    }

    static func printSummary(_ summary: IndexRunSummary, store: IndexStore, searchMode: IndexStore.SearchMode) {
        let payload: [String: Any] = [
            "filesScanned": summary.filesScanned,
            "indexedNew": summary.indexedNew,
            "updated": summary.updated,
            "skippedUnchanged": summary.skippedUnchanged,
            "removed": summary.removed,
            "excluded": summary.excluded,
            "unsupported": summary.unsupported,
            "failed": summary.failed,
            "cancelled": summary.wasCancelled,
            "exclusions": summary.exclusions,
            "failures": summary.failures,
            "searchMode": searchMode.rawValue,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
            print(String(data: data, encoding: .utf8) ?? "{}")
        }
    }

    static func policyDescription(_ verdict: ExclusionVerdict) -> String {
        switch verdict {
        case .allowed: return "allowed"
        case .excludedByPathSubstring(let s): return "substring:\(s)"
        case .excludedByGlob(let g): return "glob:\(g)"
        case .excludedByID(let id): return "id:\(id)"
        case .symlinkEscape: return "symlink-escape"
        case .unsupportedFileType: return "not-pdf"
        }
    }
}

struct CLIError: Error, CustomStringConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var description: String { message }
}
