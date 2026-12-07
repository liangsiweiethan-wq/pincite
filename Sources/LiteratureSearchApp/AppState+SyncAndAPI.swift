import AppKit
import Foundation
import LiteratureCore
import LiteratureSearchUI

extension AppState {
    /// 翻页喂点（PDFDetailView currentPage onChange 唯一入口）：统计＋足迹
    /// 同一事件点不双记。写失败向 stderr 记录且不影响阅读（persistSession 先例）。
    func recordReadingPageTurn(bookID: String, page: Int) {
        assert(Thread.isMainThread, "reading stats feed must run on the main thread")
        guard let store = statsStore else { return }
        do {
            try store.recordPageTurn(bookID: bookID, page: page,
                                     now: Date().timeIntervalSince1970)
        } catch {
            Self.logReadingStatsFailure(error)
            return
        }
        refreshDailyReadingStats()
    }

    /// 阅读视图出现/消失喂点（DetailChromeView onAppear/onDisappear）：只
    /// 入账分钟差分，不动翻页计数与足迹。
    func recordReadingActive(bookID: String) {
        assert(Thread.isMainThread, "reading stats feed must run on the main thread")
        guard let store = statsStore else { return }
        do {
            try store.recordActiveEvent(bookID: bookID, now: Date().timeIntervalSince1970)
        } catch {
            Self.logReadingStatsFailure(error)
            return
        }
        refreshDailyReadingStats()
    }

    /// 概览九宫格足迹快照（PageOverviewView 徽标数据源；本视图保持无 store
    /// 依赖，弹窗打开时取一次集合）。读失败时把原因写入 stderr 日志后返回空集，
    /// 徽标面降级也不静默吞错——保持可观测，且与写路径共用同一日志通道。
    func readFootprints(bookID: String) -> Set<Int> {
        assert(Thread.isMainThread, "reading stats feed must run on the main thread")
        guard let store = statsStore else {
            return []
        }
        do {
            return Set(try store.footprints(bookID: bookID).map(\.pageNumber))
        } catch {
            Self.logReadingStatsFailure(error)
            return []
        }
    }

    /// 每日卡统计刷新（今日合计；nil = 当日无行 → UI 显式空态，不造数）。
    /// 读失败不再静默假空态——与写路径同通道向 stderr 记录后
    /// 维持 nil（UX 与既有基准一致，可观测性补齐，不假称无数据）。
    func refreshDailyReadingStats() {
        assert(Thread.isMainThread, "reading stats feed must run on the main thread")
        guard let store = statsStore else {
            dailyReadingStats = nil
            return
        }
        let day = ReadingStatsStore.dayKey(for: Date())
        do {
            dailyReadingStats = try store.dailyTotals(day: day)
        } catch {
            Self.logReadingStatsFailure(error)
            dailyReadingStats = nil
        }
    }

    private static func logReadingStatsFailure(_ error: Error) {
        FileHandle.standardError.write(Data("reading stats write failed: \(error)\n".utf8))
    }

    func applyLocalAPIEnabled() {
        if localAPIEnabled {
            startLocalAPI()
        } else {
            localAPIServer.stop()
        }
    }

    /// 启动本机 API（主线程纪律照 snapshotController 同款）：索引库未就绪
    /// → 壳 fail-closed 显式报错回设置页，不静默不假称运行。
    func startLocalAPI() {
        assert(Thread.isMainThread, "local API start must run on the main thread")
        guard let s = try? storeOrOpen() else {
            localAPIServer.failStart(L10n.localAPIStoreUnavailable)
            return
        }
        // 检索面与 CLI search 同一条只读调用链（同 policy 装配）；句柄在
        // 主线程解析后交给壳（网络队列上零 lazy 初始化）。批注库
        // 句柄一并传入（/annotations 单书只读清单，note 经既有解密读路径）。
        let service = SearchService(store: s, policy: policy)
        guard let highlights = highlightStore else {
            localAPIServer.failStart(L10n.localAPIStoreUnavailable)
            return
        }
        localAPIServer.start(store: s, search: service, highlights: highlights)
    }

    /// 托盘行「前置」。
    func raiseSnapshot(at index: Int) {
        assert(Thread.isMainThread, "snapshot tray must run on the main thread")
        snapshotController.raise(at: index)
    }

    /// 托盘「全部前置」。
    func raiseAllSnapshots() {
        assert(Thread.isMainThread, "snapshot tray must run on the main thread")
        snapshotController.raiseAll()
    }

    /// 托盘「全部关闭」。
    func closeAllSnapshots() {
        assert(Thread.isMainThread, "snapshot tray must run on the main thread")
        snapshotController.closeAll()
    }

    /// 退出钩子入口（AppDelegate.applicationShouldTerminate 调用）：账本逐项
    /// 读 ReadingPositionStore 现值组行 → 整表替换落库。写失败不问题退出、
    /// 向 stderr 记录（诚实呈现；无常驻进程、无轮询）。
    func persistSession() {
        guard let store = sessionStore else { return }
        var positions: [String: Int] = [:]
        for entry in sessionLedger.entries where positions[entry.bookID] == nil {
            positions[entry.bookID] = readingPositions.position(for: entry.bookID)?.page ?? 1
        }
        let rows = sessionLedger.rows(positions: positions,
                                      updatedAt: Date().timeIntervalSince1970)
        do {
            try store.writeSession(rows)
        } catch {
            fputs("AppState.persistSession: 会话落库失败（不阻断退出）\(error)\n", stderr)
        }
    }

    /// 启动还原（WindowGroup onAppear 一次性守卫调用）。深链让位的唯一真
    func restoreSessionOnce() async {
        guard !sessionRestoreAttempted else { return }
        sessionRestoreAttempted = true
        guard selectedHit == nil else { return }
        guard let store = sessionStore else { return }
        let rows: [SessionRow]
        do {
            rows = try store.readSession()
        } catch {
            postFavoriteNotice(L10n.sessionRestoreUnavailable)
            return
        }
        guard !rows.isEmpty else { return }
        let active = rows.first { $0.isActive } ?? rows[0]
        switch active.tabType {
        case "pdf":
            await openBookPage(bookID: active.bookID, pageNumber: max(active.page, 1))
            if selectedHit == nil {
                // 目标书缺失（库已变化）→ 一次显式提示，不静默不崩。
                postFavoriteNotice(L10n.sessionRestoreUnavailable)
            }
        case "workbench":
            guard let secondary = active.secondaryBookID else {
                postFavoriteNotice(L10n.sessionRestoreUnavailable)
                return
            }
            await openWorkbench(primaryBookID: active.bookID, secondaryBookID: secondary)
        default:
            break
        }
    }

    /// 深链让位登记（onAppear 深链分支调用；还原一次性守卫照样烧掉——
    func skipSessionRestore() {
        sessionRestoreAttempted = true
    }

    // MARK: 双文档对照工作台（单窗口单工作台；异版对屏＋单向联动）

    /// 开对照台：主＝组当前选中版本、对照＝该行版本（SearchResultListView
    /// 版本行入口）；同书自对照拒绝（提示，不建窗）。两 hit 走既有合成管线
    /// （openGuard/双指纹守卫原样生效）。
    func openWorkbench(primaryBookID: String, secondaryBookID: String) async {
        assert(Thread.isMainThread, "workbench must run on the main thread")
        guard primaryBookID != secondaryBookID else {
            postFavoriteNotice(L10n.workbenchSelfCompareDenied)
            return
        }
        guard let primaryHit = synthesizedHit(bookID: primaryBookID, pageNumber: 1),
              let secondaryHit = synthesizedHit(bookID: secondaryBookID, pageNumber: 1) else {
            postFavoriteNotice(L10n.workbenchUnavailable)
            return
        }
        // (a)：openGuard 已 async——`??` 右侧是 @autoclosure 不容
        // async 调用，改为顺序短路判定（主 hit 先判，未拦再判对照 hit）。
        var workbenchBlocked = await openGuard(for: primaryHit)
        if workbenchBlocked == nil {
            workbenchBlocked = await openGuard(for: secondaryHit)
        }
        if let reason = workbenchBlocked {
            postFavoriteNotice(reason)
            return
        }
        // 单工作台顶替：旧窗先显式出账再 performClose。windowWillClose 异步落地时新 controller 已占槽位——
        // 旧窗 onClose 现携带闭窗身份（window 指针），非槽位窗（=旧窗）的
        // 关闭只走这里的显式出账，不再触碰槽位与新账（顶替双重出账一并
        // 消除：异步路径身份不符直接跳过）。
        if let existing = workbenchWindowController {
            sessionLedger.closed(existing.primaryBookID, tabType: "workbench")
            existing.window.performClose(nil)
            workbenchWindowController = nil
        }
        let controller = WorkbenchWindowController(
            primaryHit: primaryHit, secondaryHit: secondaryHit, state: self,
            onClose: { [weak self] closedWindow in
                guard let self else { return }
                guard self.workbenchWindowController?.window === closedWindow else { return }
                self.sessionLedger.closed(primaryBookID, tabType: "workbench")
                self.workbenchWindowController = nil
            })
        workbenchWindowController = controller
        sessionLedger.opened(primaryBookID, secondary: secondaryBookID,
                             tabType: "workbench")
        sessionLedger.activated(primaryBookID, tabType: "workbench")
        controller.show()
    }
    // MARK: WebDAV 同步（仿既有 Task.detached → MainActor.run 模式）

    /// 启动时装载：配置 JSON（坏档回默认）+ 钥匙串密码预填（仅内存）。
    func loadWebDAVSettings() {
        if let config = webdavSettings.load() {
            webdavServerBase = config.serverBase
            webdavUsername = config.username
            webdavRemoteDir = config.rules.first?.remoteDir ?? WebDAVSettingsStore.defaultRemoteDir
            webdavLocalRootName = config.rules.first?.localRoot.lastPathComponent
                ?? WebDAVSettingsStore.defaultLocalFolder
        }
        webdavPassword = webdavSecrets.read(account: Self.webdavSecretAccount) ?? ""
    }

    /// 本机钥匙串 account（独立 service，见 webdavSecrets）。
    static let webdavSecretAccount = "webdav.password"

    /// 字段 → 配置（HTTPS 强制：Basic 凭据不得走明文）；非法置状态行返 nil。
    private func buildWebDAVConfig() -> WebDAVSyncConfig? {
        let base = webdavServerBase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: base), url.scheme?.lowercased() == "https", url.host != nil else {
            webdavStatus = L10n.webdavInvalidURL
            return nil
        }
        let remoteDir = webdavRemoteDir.trimmingCharacters(in: .whitespacesAndNewlines)
        let rule = WebDAVSyncRule(remoteDir: remoteDir.isEmpty ? WebDAVSettingsStore.defaultRemoteDir : remoteDir,
                                  localRoot: AppSupportPaths.appDirectory(WebDAVSettingsStore.defaultLocalFolder))
        return WebDAVSyncConfig(serverBase: base,
                                username: webdavUsername.trimmingCharacters(in: .whitespacesAndNewlines),
                                rules: [rule])
    }

    /// 动作前置：校验 + 先持久化（配置 JSON + 钥匙串密码）。失败置状态行。
    private func validatedWebDAVInputs() -> (config: WebDAVSyncConfig, password: String)? {
        guard let config = buildWebDAVConfig() else { return nil }
        let password = webdavPassword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !config.username.isEmpty, !password.isEmpty else {
            webdavStatus = L10n.webdavCredentialsMissing
            return nil
        }
        do {
            try webdavSecrets.save(password, account: Self.webdavSecretAccount)
            try webdavSettings.save(config)
            webdavLocalRootName = config.rules.first?.localRoot.lastPathComponent
                ?? WebDAVSettingsStore.defaultLocalFolder
        } catch {
            webdavStatus = "\(L10n.webdavSaveFailedPrefix)\(error)"
            return nil
        }
        return (config, password)
    }

    /// 连接测试：PROPFIND depth1 只验可达+鉴权，状态行显示远端条目数。
    func testWebDAVConnection() {
        guard let inputs = validatedWebDAVInputs() else { return }
        webdavBusy = true
        webdavStatus = L10n.webdavWorking
        let config = inputs.config
        let password = inputs.password
        Task.detached(priority: .userInitiated) { [weak self] in
            let result: Result<Int, Error>
            do {
                // 安全约束：serverBase 代码级强制（HTTPS/无 userinfo），
                // 非法=明确报错（假 URL 降级处理已废除）。
                let base = try WebDAVClient.validatedBase(config.serverBase)
                let client = WebDAVClient(serverBase: base, username: config.username, password: password)
                let entries = try await client.list(directory: config.rules.first?.remoteDir ?? "/")
                result = .success(entries.count)
            } catch {
                result = .failure(error)
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.webdavBusy = false
                switch result {
                case .success(let count):
                    self.webdavStatus = L10n.webdavConfigSaved + L10n.webdavTestOK(count)
                case .failure(let error):
                    self.webdavStatus = "\(L10n.webdavTestFailedPrefix)\(error)"
                }
            }
        }
    }

    /// 预览同步（dry-run）：远端清单 vs 本地账本，显示将下载文件数与总大小。
    func previewWebDAVSync() {
        guard let inputs = validatedWebDAVInputs() else { return }
        webdavBusy = true
        webdavStatus = L10n.webdavWorking
        let config = inputs.config
        let password = inputs.password
        Task.detached(priority: .userInitiated) { [weak self] in
            let result: Result<WebDAVSyncOutcome, Error>
            do {
                var merged = WebDAVSyncOutcome()
                for rule in config.rules {
                    let outcome = try await WebDAVSyncEngine.sync(rule: rule, config: config,
                                                                  password: password, dryRun: true)
                    merged.skipped += outcome.skipped
                    merged.pendingDownloads += outcome.pendingDownloads
                    merged.failed += outcome.failed
                }
                result = .success(merged)
            } catch {
                result = .failure(error)
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.webdavBusy = false
                switch result {
                case .success(let outcome):
                    let bytes = outcome.pendingDownloads.reduce(Int64(0)) { $0 + $1.size }
                    self.webdavStatus = L10n.webdavConfigSaved
                        + L10n.webdavPreviewOK(outcome.pendingDownloads.count,
                                               ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                    if let firstFailure = outcome.failed.first {
                        self.webdavStatus += "\n\(L10n.webdavPreviewFailedPrefix)\(firstFailure)"
                    }
                case .failure(let error):
                    self.webdavStatus = "\(L10n.webdavPreviewFailedPrefix)\(error)"
                }
            }
        }
    }

    /// 立即同步：真跑 sync，状态行显示新增/跳过/失败计数（失败附前两条明细）。
    func syncWebDAVNow() {
        guard let inputs = validatedWebDAVInputs() else { return }
        webdavBusy = true
        webdavStatus = L10n.webdavWorking
        let config = inputs.config
        let password = inputs.password
        Task.detached(priority: .userInitiated) { [weak self] in
            let result: Result<WebDAVSyncOutcome, Error>
            do {
                var merged = WebDAVSyncOutcome()
                for rule in config.rules {
                    let outcome = try await WebDAVSyncEngine.sync(rule: rule, config: config,
                                                                  password: password)
                    merged.downloaded += outcome.downloaded
                    merged.skipped += outcome.skipped
                    merged.failed += outcome.failed
                }
                result = .success(merged)
            } catch {
                result = .failure(error)
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.webdavBusy = false
                switch result {
                case .success(let outcome):
                    var line = L10n.webdavConfigSaved
                        + L10n.webdavSyncOK(outcome.downloaded.count, outcome.skipped, outcome.failed.count)
                    if !outcome.failed.isEmpty {
                        let detail = outcome.failed.prefix(2).joined(separator: "；")
                        line += "（\(detail)\(outcome.failed.count > 2 ? " …" : "")）"
                    }
                    self.webdavStatus = line
                case .failure(let error):
                    self.webdavStatus = "\(L10n.webdavSyncFailedPrefix)\(error)"
                }
            }
        }
    }

    func pullShareInbox() {
        guard !webdavInboxBusy else { return }
        guard let inputs = validatedWebDAVInputs() else { return }
        webdavInboxBusy = true
        webdavInboxStatus = L10n.iosInboxPulling
        let config = inputs.config
        let password = inputs.password
        Task.detached(priority: .userInitiated) { [weak self] in
            let line: String
            do {
                let base = try WebDAVClient.validatedBase(config.serverBase)
                let client = WebDAVClient(serverBase: base, username: config.username, password: password)
                let puller = ShareInboxPuller(loader: WebDAVShareInboxLoader(client: client),
                                              into: AppSupportPaths.appDirectory("inbox", ensure: true))
                let outcome = try await puller.pull()
                line = L10n.iosInboxPulled(outcome.downloaded.count,
                                           outcome.skippedExisting.count,
                                           outcome.skippedOversize.count + outcome.foreignSkipped)
            } catch {
                line = L10n.iosInboxPullFailed(String(describing: error))
            }
            await MainActor.run { [weak self] in
                self?.webdavInboxBusy = false
                self?.webdavInboxStatus = line
            }
        }
    }

    func reloadWebDAVUploadAudit() {
        webdavUploadAudit = webdavUploadAuditStore.entries()
    }

    /// 「上传索引到 WebDAV」（手动）：先走既有凭据门（未配置→状态行
    /// 明确报错不静默），再只读 PROPFIND 连接测试，通过后
    /// 快照+上传。网络与磁盘重活全部在后台，状态回主线程。
    func uploadIndexToWebDAV() {
        guard !webdavUploadBusy else { return }
        guard let inputs = validatedWebDAVInputs() else { return }   // 未配置凭据：明确报错
        webdavUploadBusy = true
        webdavUploadStatus = L10n.webdavUploadInProgress
        let config = inputs.config
        let password = inputs.password
        let dbPath = dbURL
        let workDir = Self.indexUploadDirectory
        let auditStore = webdavUploadAuditStore
        let cleanupEnabled = WebDAVUploadOptions.cleanupEnabled(UserDefaults.standard)
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
            as? String ?? "dev"
        Task.detached(priority: .userInitiated) { [weak self] in
            let result: Result<WebDAVUploadOutcome, Error>
            do {
                let base = try WebDAVClient.validatedBase(config.serverBase)
                let client = WebDAVClient(serverBase: base, username: config.username, password: password)
                // 连接测试只读先行：PROPFIND 上传前缀（未配置凭据/网络
                // 不通在这里显式失败，不产生任何写动作）。
                _ = try await client.list(directory: WebDAVIndexPaths.uploadPrefixDirectory)
                defer { try? FileManager.default.removeItem(at: workDir) }
                let snapshot = try WebDAVIndexUploader.buildSnapshot(
                    dbPath: dbPath, workDir: workDir, appVersion: appVersion)
                let outcome = try await WebDAVIndexUploader.uploadAll(
                    client: client, snapshot: snapshot,
                    cleanupEnabled: cleanupEnabled, audit: auditStore)
                result = .success(outcome)
            } catch {
                auditStore.append(kind: "upload", result: "failed", detail: String(describing: error))
                result = .failure(error)
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.webdavUploadBusy = false
                self.reloadWebDAVUploadAudit()
                switch result {
                case .success(let outcome):
                    var line = L10n.webdavUploadOK(outcome.volumesTotal, outcome.volumesSkipped,
                                                   ByteCountFormatter.string(fromByteCount: outcome.totalBytes,
                                                                             countStyle: .file),
                                                   L10n.webdavUploadDurationSeconds(outcome.durationSeconds))
                    if let cleanupError = outcome.cleanupError {
                        line += L10n.webdavUploadCleanupFailedPrefix + cleanupError
                            + L10n.webdavUploadCleanupFailedSuffix
                    }
                    self.webdavUploadStatus = line
                case .failure(let error):
                    self.webdavUploadStatus = "\(L10n.webdavUploadFailedPrefix)\(error)"
                }
            }
        }
    }

    func triggerAutoIndexUploadIfEnabled() {
        guard WebDAVUploadOptions.autoUploadEnabled(UserDefaults.standard) else { return }
        uploadIndexToWebDAV()
    }

    /// 总开关（UserDefaults，默认关）。关闭时详情页按钮禁用 + 零请求。
    var metadataFetchEnabled: Bool {
        UserDefaults.standard.bool(forKey: Self.metadataFetchEnabledKey)
    }

    func setMetadataFetchEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.metadataFetchEnabledKey)
        objectWillChange.send()
    }

    func metadataFetchSourceEnabled(_ source: MetadataSource) -> Bool {
        UserDefaults.standard.bool(forKey: Self.metadataFetchSourceKeyPrefix + source.rawValue)
    }

    func setMetadataFetchSource(_ source: MetadataSource, enabled: Bool) {
        UserDefaults.standard.set(enabled,
                                  forKey: Self.metadataFetchSourceKeyPrefix + source.rawValue)
        objectWillChange.send()
    }

    var metadataFetchEnabledSources: Set<MetadataSource> {
        Set(MetadataSource.allCases.filter { metadataFetchSourceEnabled($0) })
    }

    /// 手动触发（详情页按钮）：链序每源至多一次、零重试、超时 15s；
    /// 只填 nil 字段；报告落 AppSupportPaths 下 fetch-report.json（环形 10）。
    func fetchMetadataForBookDetail() {
        guard let book = bookDetail else { return }
        guard metadataFetchEnabled else {
            fetchMessage = L10n.metadataFetchMasterOff
            return
        }
        guard !fetchRunning else { return }
        guard let store = try? storeOrOpen() else { return }
        fetchRunning = true
        fetchMessage = nil
        let service = MetadataFetchService(loader: URLSessionMetadataLoader())
        let reportURL = AppSupportPaths.appDirectory(ensure: true)
            .appendingPathComponent("fetch-report.json", isDirectory: false)
        let enabled = metadataFetchEnabledSources
        let doi = fetchDOIInput.trimmingCharacters(in: .whitespaces)
        let arxiv = fetchArxivInput.trimmingCharacters(in: .whitespaces)
        let bookID = book.id
        let fileName = book.fileName
        let title = book.title ?? (book.fileName as NSString).deletingPathExtension
        let author = book.author
        Task { @MainActor in
            let report = await service.fetch(bookID: bookID, fileName: fileName,
                                             doi: doi.isEmpty ? nil : doi,
                                             arxivID: arxiv.isEmpty ? nil : arxiv,
                                             title: title, author: author,
                                             store: store,
                                             enabled: enabled,
                                             reportURL: reportURL)
            let requestedSources = report.outcomes.filter(\.requested).count
            fetchMessage = L10n.metadataFetchDone(report.appliedFields.count, requestedSources)
            fetchRunning = false
            reloadBookDetailFields()
            if !query.trimmingCharacters(in: .whitespaces).isEmpty { search() }
        }
    }

    func importPageMapSidecar() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        panel.prompt = L10n.pageMapImportPrompt
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let s = try storeOrOpen()
            let data = try Data(contentsOf: url)
            let (books, report) = try s.importPageMapSidecar(data)
            pageMapImportMessage = L10n.pageMapImportDone(books, report.acceptedRows,
                                                          report.rejected.count,
                                                          report.unmatchedBooks.count)
            search() // 命中行轨文本/引注按新映射刷新
        } catch {
            pageMapImportMessage = L10n.pageMapImportFailurePrefix + "\(error)"
        }
    }

    /// 自动目录回退：只读索引库 auto_toc 表（生成由索引批末
    /// rebuildAutoTOCAll 负责，这里只读）；库未开/无目录返回空数组。
    /// UI 层经 autoTOCProvider 闭包调用，Coordinator 不持 IndexStore。
    func autoTOC(for bookID: String) -> [AutoTOCEntry] {
        (try? storeOrOpen().autoTOC(for: bookID)) ?? []
    }

    // MARK: Cross-device snapshot (whitelist-only export / history-only import)
    //
    // Export: builds the versioned SyncSnapshot from the index. The payload is
    // whitelist-only by construction (no paths, no fingerprints, no full text,
    // no AI configuration) — see SyncModels.
    // Import: applies ONLY the query history (and shows the book count). The
    // index itself is never rewritten from another device's metadata: without
    // the original files, paths/pages cannot exist on this machine anyway.
    // Cloud transport stays unconfigured (personal team) — nothing uploads.

    func exportSnapshot() {
        do {
            let s = try storeOrOpen()
            let snapshot = try SyncSnapshotBuilder.build(store: s, history: history.history())
            let data = try SyncSnapshotCodec.encode(snapshot)
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "literature-sync-v\(snapshot.schemaVersion).json"
            panel.allowedContentTypes = [.json]
            panel.prompt = L10n.syncExport
            // 导出动作走用户配置的导出目录（设置页可改，默认
            // AppSupport/exports）；目录缺失时先建（atomic 写需要）。
            try FileManager.default.createDirectory(at: exportDirectoryURL,
                                                    withIntermediateDirectories: true)
            panel.directoryURL = exportDirectoryURL
            guard panel.runModal() == .OK, let url = panel.url else {
                syncMessage = L10n.syncCancelled
                return
            }
            try data.write(to: url, options: .atomic)
            syncMessage = "\(L10n.syncExportedOK)：书目 \(snapshot.books.count)，历史 \(snapshot.history.count) 条（仅白名单字段）"
        } catch {
            syncMessage = "\(L10n.syncExportFailed)\(error)"
        }
    }

    func importSnapshot() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.json]
        panel.prompt = L10n.syncImport
        guard panel.runModal() == .OK, let url = panel.url else {
            syncMessage = L10n.syncCancelled
            return
        }
        do {
            let data = try Data(contentsOf: url)
            let snapshot = try SyncSnapshotCodec.decode(data)
            // record dedups by query and keeps the original timestamps.
            for entry in snapshot.history {
                history.record(query: entry.query, hitCount: entry.hitCount, now: entry.at)
            }
            syncMessage = "\(L10n.syncImportedOK)：v\(snapshot.schemaVersion)，书目 \(snapshot.books.count)（只读展示），历史合并 \(snapshot.history.count) 条"
        } catch {
            syncMessage = "\(L10n.syncImportFailed)\(error)"
        }
    }

}
