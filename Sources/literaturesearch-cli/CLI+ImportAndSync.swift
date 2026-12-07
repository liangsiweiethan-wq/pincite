import Foundation
import LiteratureCore

// MARK: - CLI 元数据/页码/OCR 导入与 WebDAV 同步命令

extension LiteratureSearchCLI {

    // MARK: import-meta

    static func importMetaCommand(_ args: [String]) throws {
        var cursor = ArgCursor(args)
        var dbPath: URL?
        var sidecarPath: URL?
        while let arg = cursor.current {
            switch arg {
            case "--db": dbPath = URL(fileURLWithPath: try cursor.value(for: arg))
            case "--sidecar": sidecarPath = URL(fileURLWithPath: try cursor.value(for: arg))
            default: throw CLIError("unexpected extra argument: \(arg)")
            }
            cursor.position += 1
        }
        guard let dbPath, let sidecarPath else {
            throw CLIError("import-meta requires --db <path> --sidecar <file.csv|.json>")
        }
        guard FileManager.default.fileExists(atPath: sidecarPath.path) else {
            throw CLIError("sidecar does not exist: \(sidecarPath.path)")
        }
        let store = try IndexStore(path: dbPath)
        let data = try Data(contentsOf: sidecarPath)
        let records: [MetadataRecord]
        switch sidecarPath.pathExtension.lowercased() {
        case "json": records = try MetadataImporter.parseJSON(data)
        case "csv": records = try MetadataImporter.parseCSV(data)
        default: throw CLIError("sidecar must be .csv or .json")
        }
        let report = MetadataImporter.apply(records, store: store)
        print("applied: \(report.applied) / \(report.totalRecords)")
        for skip in report.skipped {
            print("skipped: \(skip.file) — \(skip.reason)")
        }
    }

    // MARK: import-page-map (稳定页码 sidecar；声明制，绝不猜)

    /// 与 import-meta 同构：显式 --db --csv，逐行校验计数进报告；
    /// page_map upsert + printed_page 回填（只填 NULL 行，非空不覆盖）。
    static func importPageMapCommand(_ args: [String]) throws {
        var cursor = ArgCursor(args)
        var dbPath: URL?
        var csvPath: URL?
        while let arg = cursor.current {
            switch arg {
            case "--db": dbPath = URL(fileURLWithPath: try cursor.value(for: arg))
            case "--csv": csvPath = URL(fileURLWithPath: try cursor.value(for: arg))
            default: throw CLIError("unexpected extra argument: \(arg)")
            }
            cursor.position += 1
        }
        guard let dbPath, let csvPath else {
            throw CLIError("import-page-map requires --db <path> --csv <file.csv>")
        }
        guard FileManager.default.fileExists(atPath: csvPath.path) else {
            throw CLIError("csv does not exist: \(csvPath.path)")
        }
        let store = try IndexStore(path: dbPath)
        let data = try Data(contentsOf: csvPath)
        let (books, report) = try store.importPageMapSidecar(data)
        print("imported books: \(books), accepted rows: \(report.acceptedRows)")
        for name in report.offsetBooks {
            print("offset book: \(name)")
        }
        for name in report.unmatchedBooks {
            print("unmatched book: \(name) — skipped (unknown stays unknown)")
        }
        for reject in report.rejected {
            print("rejected line \(reject.line): \(reject.reason)")
        }
    }

    // MARK: import-ocr (manifest-driven OCR pairing; two explicit roots)

    static func importOCRCommand(_ args: [String]) throws {
        var cursor = ArgCursor(args)
        var manifestPath: URL?
        var originalRoot: URL?
        var ocrRoot: URL?
        var dbPath: URL?
        var exclusionsPath: String?
        var maxPagesRaw: String?
        var maxBytesRaw: String?
        while let arg = cursor.current {
            switch arg {
            case "--manifest": manifestPath = URL(fileURLWithPath: try cursor.value(for: arg))
            case "--original-root": originalRoot = URL(fileURLWithPath: try cursor.value(for: arg), isDirectory: true)
            case "--ocr-root": ocrRoot = URL(fileURLWithPath: try cursor.value(for: arg), isDirectory: true)
            case "--db": dbPath = URL(fileURLWithPath: try cursor.value(for: arg))
            case "--exclusions": exclusionsPath = try cursor.value(for: arg)
            case "--max-pages": maxPagesRaw = try cursor.value(for: arg)
            case "--max-bytes": maxBytesRaw = try cursor.value(for: arg)
            default: throw CLIError("unexpected argument for import-ocr: \(arg)")
            }
            cursor.position += 1
        }
        guard let manifestPath, let originalRoot, let ocrRoot, let dbPath else {
            throw CLIError("import-ocr requires --manifest <pairs.json> --original-root <dir> --ocr-root <dir> --db <path>")
        }
        guard FileManager.default.fileExists(atPath: manifestPath.path) else {
            throw CLIError("manifest does not exist: \(manifestPath.path)")
        }
        guard FileManager.default.fileExists(atPath: originalRoot.path) else {
            throw CLIError("original root does not exist: \(originalRoot.path)")
        }
        guard FileManager.default.fileExists(atPath: ocrRoot.path) else {
            throw CLIError("ocr root does not exist: \(ocrRoot.path)")
        }

        let manifest = try OCRPairManifest.parse(try Data(contentsOf: manifestPath))
        let policy = ExclusionPolicy(config: try exclusionConfig(exclusionsPath))
        let store = try IndexStore(path: dbPath)
        let limits = try extractionLimits(maxPagesRaw: maxPagesRaw, maxBytesRaw: maxBytesRaw)
        let engine = OCRIndexingEngine(store: store, policy: policy, limits: limits)
        let summary = engine.importManifest(manifest, originalRoot: originalRoot, ocrRoot: ocrRoot)
        printOCRSummary("import-ocr", summary)
        try rebuildBigramIndexIfNeeded(store: store)
        if summary.pairsFailed > 0 { ocrFailureExit(summary) }
    }

    // MARK: index-ocr (staleness sweep over registered pairs; optional re-import)

    static func indexOCRCommand(_ args: [String]) throws {
        var cursor = ArgCursor(args)
        var manifestPath: URL?
        var originalRoot: URL?
        var ocrRoot: URL?
        var dbPath: URL?
        var exclusionsPath: String?
        var maxPagesRaw: String?
        var maxBytesRaw: String?
        while let arg = cursor.current {
            switch arg {
            case "--manifest": manifestPath = URL(fileURLWithPath: try cursor.value(for: arg))
            case "--original-root": originalRoot = URL(fileURLWithPath: try cursor.value(for: arg), isDirectory: true)
            case "--ocr-root": ocrRoot = URL(fileURLWithPath: try cursor.value(for: arg), isDirectory: true)
            case "--db": dbPath = URL(fileURLWithPath: try cursor.value(for: arg))
            case "--exclusions": exclusionsPath = try cursor.value(for: arg)
            case "--max-pages": maxPagesRaw = try cursor.value(for: arg)
            case "--max-bytes": maxBytesRaw = try cursor.value(for: arg)
            default: throw CLIError("unexpected argument for index-ocr: \(arg)")
            }
            cursor.position += 1
        }
        guard let dbPath else {
            throw CLIError("index-ocr requires --db <path>")
        }
        let trioGiven = manifestPath != nil || originalRoot != nil || ocrRoot != nil
        if trioGiven {
            guard let manifestPath, let originalRoot, let ocrRoot else {
                throw CLIError("index-ocr: --manifest, --original-root and --ocr-root must be provided together")
            }
            guard FileManager.default.fileExists(atPath: manifestPath.path) else {
                throw CLIError("manifest does not exist: \(manifestPath.path)")
            }
            guard FileManager.default.fileExists(atPath: originalRoot.path) else {
                throw CLIError("original root does not exist: \(originalRoot.path)")
            }
            guard FileManager.default.fileExists(atPath: ocrRoot.path) else {
                throw CLIError("ocr root does not exist: \(ocrRoot.path)")
            }
        }

        let policy = ExclusionPolicy(config: try exclusionConfig(exclusionsPath))
        let store = try IndexStore(path: dbPath)
        let limits = try extractionLimits(maxPagesRaw: maxPagesRaw, maxBytesRaw: maxBytesRaw)
        let engine = OCRIndexingEngine(store: store, policy: policy, limits: limits)

        // 1. Verification sweep: both fingerprints + policy; stale pairs are purged.
        let sweep = engine.verifyRegisteredPairs()
        printOCRSummary("index-ocr verification sweep", sweep)
        if sweep.pairsFailed > 0 { ocrFailureExit(sweep) }

        // 纯巡检路径也刷新相关状态。
        // purgeOCR 把 OCR 页翻回 native（native_count 只增），book_native_counts
        // 不刷则 nativeTextPages 低报至下个索引批末；此处即时刷新收窄自愈窗口。
        // refreshBookNativeCounts 为幂等全量重算；与下方 manifest 导入同跑时
        // 至多多刷一次（导入路径 rebuildBigramIndexIfNeeded 内含同款刷新），可接受。
        if sweep.pairsStalePurged > 0 {
            try store.refreshBookNativeCounts()
        }

        // 2. Optional manifest (re-)import.
        if let manifestPath, let originalRoot, let ocrRoot {
            let manifest = try OCRPairManifest.parse(try Data(contentsOf: manifestPath))
            let summary = engine.importManifest(manifest, originalRoot: originalRoot, ocrRoot: ocrRoot)
            printOCRSummary("index-ocr manifest import", summary)
            try rebuildBigramIndexIfNeeded(store: store)
            if summary.pairsFailed > 0 { ocrFailureExit(summary) }
        }
    }

    static func printOCRSummary(_ label: String, _ s: OCRImportSummary) {
        let payload: [String: Any] = [
            "command": label,
            "pairsTotal": s.pairsTotal,
            "pairsImported": s.pairsImported,
            "pairsSkippedUnchanged": s.pairsSkippedUnchanged,
            "pairsRejected": s.pairsRejected,
            "pairsStalePurged": s.pairsStalePurged,
            "pairsVerified": s.pairsVerified,
            "pairsFailed": s.pairsFailed,
            "pagesImported": s.pagesImported,
            "pagesKeptNative": s.pagesKeptNative,
            "pagesTextless": s.pagesTextless,
            "outcomes": s.outcomes.map { o in
                [
                    "original": o.originalPath,
                    "ocr": o.ocrPath,
                    "status": o.status,
                    "detail": o.detail,
                    "pagesImported": o.pagesImported,
                    "pagesKeptNative": o.pagesKeptNative,
                    "pagesTextless": o.pagesTextless,
                ] as [String: Any]
            },
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
            print(String(data: data, encoding: .utf8) ?? "{}")
        }
    }

    static func ocrFailureExit(_ summary: OCRImportSummary) -> Never {
        FileHandle.standardError.write(Data("error: \(summary.pairsFailed) pair(s) failed (see JSON above)\n".utf8))
        exit(3)
    }

    // MARK: webdav-inbox-pull（Mac 侧收取手机「存到 Mac」分享）
    //
    // 编排全在 Core ShareInboxPuller（合成测试离线覆盖；本命令是薄壳）：
    // PROPFIND inbox 前缀 → 文件名白名单过滤 → 逐文件下载（单文件 ≤1MiB、
    // 总量 ≤64MiB）→ 落 AppSupport/LiteratureSearch/inbox/（或 --into）。
    // 同名幂等跳过；远端不删（无删除语义）。凭据缺失明确报错不静默。

    static func webdavInboxPullCommand(_ args: [String]) async throws {
        var cursor = ArgCursor(args)
        var configPath: URL?
        var password: String?
        var into: URL?
        while let arg = cursor.current {
            switch arg {
            case "--config": configPath = URL(fileURLWithPath: try cursor.value(for: arg))
            case "--password": password = try cursor.value(for: arg)
            case "--env-password": password = ProcessInfo.processInfo.environment["WEBDAV_PASSWORD"]
            case "--into": into = URL(fileURLWithPath: try cursor.value(for: arg), isDirectory: true)
            default: throw CLIError("unexpected argument for webdav-inbox-pull: \(arg)")
            }
            cursor.position += 1
        }
        guard let configPath else {
            throw CLIError("webdav-inbox-pull requires --config <json> --env-password [--into <dir>]")
        }
        let raw = try Data(contentsOf: configPath)
        guard let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
              let serverBase = obj["serverBase"] as? String,
              let username = obj["username"] as? String else {
            throw CLIError("webdav-inbox-pull 配置格式：{serverBase, username}")
        }
        // 凭据守卫（与合成测试共用同一条；webdav-sync 先例同形）。
        try ShareInboxPuller.validateCredentials(username: username,
                                                 password: password ?? "")
        // 安全约束：serverBase 代码级强制（HTTPS、无内嵌 userinfo）。
        let client = try WebDAVClient(serverBase: WebDAVClient.validatedBase(serverBase),
                                      username: username, password: password ?? "")
        let target = into ?? AppSupportPaths.appDirectory("inbox", ensure: true)
        let puller = ShareInboxPuller(loader: WebDAVShareInboxLoader(client: client), into: target)
        let outcome = try await puller.pull()
        print("INBOX \(ShareInbox.prefixDirectory) → \(target.path): 下载 \(outcome.downloaded.count) · 跳过已存在 \(outcome.skippedExisting.count) · 超限 \(outcome.skippedOversize.count) · 怪名 \(outcome.foreignSkipped)\(outcome.stoppedForBudget ? " · 预算停止" : "")")
        for name in outcome.downloaded { print("  ↓ \(name)") }
        for name in outcome.skippedExisting { print("  = \(name)（已存在）") }
        for name in outcome.skippedOversize { print("  ✗ \(name)（超单文件上限）") }
    }

    // MARK: webdav-sync（WebDAV → 本地库根 → 索引）

    static func webdavSyncCommand(_ args: [String]) async throws {
        var cursor = ArgCursor(args)
        var configPath: URL?
        var password: String?
        var dryRun = false
        var indexDB: URL?
        while let arg = cursor.current {
            switch arg {
            case "--config": configPath = URL(fileURLWithPath: try cursor.value(for: arg))
            case "--password": password = try cursor.value(for: arg)
            case "--env-password": password = ProcessInfo.processInfo.environment["WEBDAV_PASSWORD"]
            case "--dry-run": dryRun = true
            case "--index-db": indexDB = URL(fileURLWithPath: try cursor.value(for: arg))
            default: throw CLIError("unexpected argument for webdav-sync: \(arg)")
            }
            cursor.position += 1
        }
        guard let configPath else {
            throw CLIError("webdav-sync requires --config <json> [--password <pw>|--env-password] [--dry-run] [--index-db <path>]")
        }
        let raw = try Data(contentsOf: configPath)
        guard let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
              let serverBase = obj["serverBase"] as? String,
              let username = obj["username"] as? String,
              let rulesRaw = obj["rules"] as? [[String: Any]] else {
            throw CLIError("webdav-sync 配置格式：{serverBase, username, rules:[{remoteDir, localRoot}], extensions?}")
        }
        let rules = try rulesRaw.map { r in
            guard let rd = r["remoteDir"] as? String, let lr = r["localRoot"] as? String else {
                throw CLIError("rule 需要 remoteDir + localRoot")
            }
            return WebDAVSyncRule(remoteDir: rd, localRoot: URL(fileURLWithPath: lr, isDirectory: true))
        }
        let exts = (obj["extensions"] as? [String]) ?? [".pdf"]
        let config = WebDAVSyncConfig(serverBase: serverBase, username: username, rules: rules, extensions: exts)
        guard let password, !password.isEmpty else { throw WebDAVError.credentialMissing }

        // 安全约束：serverBase 代码级强制（HTTPS、无内嵌 userinfo），非法明确报错。
        let client = try WebDAVClient(serverBase: WebDAVClient.validatedBase(serverBase),
                                      username: username, password: password)
        var total = WebDAVSyncOutcome()
        for rule in rules {
            let out = try await WebDAVSyncEngine.sync(rule: rule, config: config, password: password,
                                                       client: client, dryRun: dryRun)
            if dryRun {
                print("DRY \(rule.remoteDir) → \(rule.localRoot.path): \(out.pendingDownloads.count) 个待下载文件")
                for file in out.pendingDownloads { print("  \(file.fileName) (\(file.size) B)") }
            } else {
                print("SYNC \(rule.remoteDir): 下载 \(out.downloaded.count) · 跳过 \(out.skipped) · 失败 \(out.failed.count)")
            }
            for f in out.failed { FileHandle.standardError.write(Data("  ✗ \(f)\n".utf8)) }
            total.downloaded += out.downloaded
            total.skipped += out.skipped
            total.failed += out.failed
        }
        // 显式指定 --index-db 时，为落地的新文件更新索引。
        if let indexDB, !total.downloaded.isEmpty {
            let store = try IndexStore(path: indexDB)
            let policy = ExclusionPolicy()
            let engine = IndexingEngine(store: store, policy: policy)
            for rule in rules {
                let summary = try await engine.run(rootURL: rule.localRoot)
                print("INDEX \(rule.localRoot.path): 新 \(summary.indexedNew) · 更新 \(summary.updated) · 未变 \(summary.skippedUnchanged) · 失败 \(summary.failed)")
                try rebuildBigramIndexIfNeeded(store: store)
                exitWithFailureCodeIfNeeded(summary)
            }
        }
        if !total.failed.isEmpty {
            throw CLIError("WebDAV: \(total.failed.count) 个文件未能下载，详见上面的错误")
        }
    }
}
