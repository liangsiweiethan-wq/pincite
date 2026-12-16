import Foundation
import SwiftUI
import WidgetKit
import CryptoKit
import LiteratureCore
import LiteratureSearchUI

/// Central app state: indexing (explicit, cancellable, incremental, bounded),
/// search (all occurrences, filters, query-time policy re-check), AI
/// (HTTPS-only, confirmation-gated, per-snippet compare), metadata editing,
/// full coverage statistics and OCR pair import (explicit manifest + two roots).
@MainActor
final class AppState: ObservableObject {
    // Library
    let access = LibraryAccess()
    /// Query/open/AI-time policy re-checks use the same policy as indexing.
    let policy: ExclusionPolicy
    /// Fail-closed: malformed exclusions.json blocks indexing until fixed.
    @Published var policyConfigError: String?
    @Published var rootName: String?
    @Published var progress: IndexProgress?
    @Published var lastSummary: IndexRunSummary?
    @Published var indexing: Bool = false
    @Published var indexError: String?

    // Search
    @Published var query: String = ""
    @Published var hits: [SearchHit] = []
    @Published var searchError: String?
    @Published var searchedOnce: Bool = false
    @Published var isSearching: Bool = false
    @Published var truncatedNotice: String?
    @Published var zeroHitExplanation: ZeroHitExplanation?
    // Filters (positive filters never match unknown/nil metadata)
    @Published var filterAuthor: String = ""
    @Published var filterVersion: String = ""
    @Published var filterLanguage: String = ""
    /// Source-domain filter:  "" = 全部, "book" = 书籍, "paper" = 论文.
    /// 切档即生效——持久化 + query 非空时自动重搜当前检索；
    /// query 为空仅存档不触发检索。didSet 在 init 赋值期间不触发。
    @Published var filterDomain: String = "" {
        didSet {
            UserDefaults.standard.set(filterDomain, forKey: "filterDomain")
            guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            search()
        }
    }
    /// Client-side source filter over the returned hits (""=all, "native", "ocr").
    @Published var sourceFilter: String = ""
    /// Per-book COMPLETE hit lists (loaded on demand via the book-scoped
    /// search); keyed by bookID. Replaces the book's top-N slice in the list.
    @Published var bookFullHits: [String: [SearchHit]] = [:]
    /// Phase-one results: EVERY matching work (version-grouped — 异版/年版
    /// duplicates of one book collapse into a single `BookVersionGroup` whose
    /// `primary` is the best-text variant), each group carrying its hit-page
    /// count (fast aggregate — page rows are never materialized).
    @Published var bookResults: [BookVersionGroup] = []
    @Published var totalMatchingPages: Int = 0
    /// Citation style for display + copy (persisted).
    @Published var citationStyle: CitationStyle {
        didSet { UserDefaults.standard.set(citationStyle.rawValue, forKey: "citationStyle") }
    }
    /// Per-book hit-loading cap for 「本书全部」 (persisted; 0 = unlimited —
    /// bounded in practice by the book's own page count).
    @Published var bookHitsLimit: Int {
        didSet { UserDefaults.standard.set(bookHitsLimit, forKey: "bookHitsLimit") }
    }
    @Published var bookFullTotalPages: [String: Int] = [:]
    @Published var bookFullTruncated: Set<String> = []
    @Published var loadingBookID: String?

    @Published var sidebarSection: SidebarSection = .search {
        didSet { UserDefaults.standard.set(sidebarSection.rawValue, forKey: "sidebarSection") }
    }


    /// 三栏可见性（收起 = false；默认全显，缺省键视为 true）。
    @Published var sidebarColumnVisible = AppState.storedVisible("sidebarColumnVisible") {
        didSet { UserDefaults.standard.set(sidebarColumnVisible, forKey: "sidebarColumnVisible") }
    }
    @Published var resultsColumnVisible = AppState.storedVisible("resultsColumnVisible") {
        didSet { UserDefaults.standard.set(resultsColumnVisible, forKey: "resultsColumnVisible") }
    }
    @Published var detailColumnVisible = AppState.storedVisible("detailColumnVisible") {
        didSet { UserDefaults.standard.set(detailColumnVisible, forKey: "detailColumnVisible") }
    }

    /// 三栏宽度：各自 min/ideal/max（侧栏 180–260、结果栏 440–560、原文栏
    /// 480–1400），两根分隔条各自只改相邻一列，互不联动。
    static let sidebarColumnMin: CGFloat = 180
    static let sidebarColumnMax: CGFloat = 260
    static let resultsColumnMin: CGFloat = 440
    static let resultsColumnMax: CGFloat = 560
    static let detailColumnMin: CGFloat = 480
    @Published var sidebarColumnWidth = AppState.storedWidth("sidebarColumnWidth", fallback: 200,
                                                             min: sidebarColumnMin, max: sidebarColumnMax) {
        didSet { UserDefaults.standard.set(Double(sidebarColumnWidth), forKey: "sidebarColumnWidth") }
    }
    @Published var resultsColumnWidth = AppState.storedWidth("resultsColumnWidth", fallback: 520,
                                                             min: resultsColumnMin, max: resultsColumnMax) {
        didSet { UserDefaults.standard.set(Double(resultsColumnWidth), forKey: "resultsColumnWidth") }
    }

    private static func storedVisible(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) == nil
            ? true
            : UserDefaults.standard.bool(forKey: key)
    }

    private static func storedWidth(_ key: String, fallback: CGFloat, min lo: CGFloat, max hi: CGFloat) -> CGFloat {
        let stored = CGFloat(UserDefaults.standard.double(forKey: key))
        guard stored > 0 else { return fallback }
        return Swift.min(Swift.max(stored, lo), hi)
    }

    /// 动效门：AppState 非 View（无 SwiftUI 环境），读 AppKit
    /// 系统降动效设置；Reduce Motion 开启时三栏切换无动画直接落位。
    var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// 工具栏按钮 / ⌘1 ⌘2 ⌘3 共用的三栏显隐切换。
    func toggleColumn(_ column: Column) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: DS.Motion.duration)) {
            switch column {
            case .sidebar: sidebarColumnVisible.toggle()
            case .results: resultsColumnVisible.toggle()
            case .detail: detailColumnVisible.toggle()
            }
        }
    }
    /// Incremented by the 聚焦搜索 menu command (⌘F); SearchView observes it.
    @Published var focusSearchRequest = 0

    // 每日一句（widget slice）：启动后台挑选（池空才抽取），
    // 选中句写入 AppGroup 共享文件供 Widget 只读。
    @Published var todayQuote: Quote?
    /// 同池轮换备选（前 5 条，排除当日选中）。
    @Published var quoteAlternatives: [Quote] = []
    /// Quote 专用合成 hit（打开原书/AI 预览共用；发送时守卫查找池含它）。
    @Published var quoteHit: SearchHit?
    /// bookID → 书目信息（出处行显示书名/作者）。
    @Published var quoteBooks: [String: QuoteBookInfo] = [:]
    @Published var quoteLoading = false
    /// 每日一句打开被拒的就地原因（不污染检索流的 openBlockedReason）。
    @Published var quoteBlockedReason: String?

    @Published var focusReading = false
    @Published var palettePresented = false
    /// Book groups the user expanded (default: small groups open, large collapsed).
    @Published var expandedGroupIDs: Set<String> = []
    /// Recent searches mirrored from the shared store for the UI (refreshed
    /// after each search / import / on appear).
    @Published var historyEntries: [HistoryEntry] = []
    /// Per-book page stats backing the coverage page (populated together with
    /// the coverage classification on every coverage refresh).
    @Published var perBookStats: [BookPageStat] = []
    /// bookID → file name for honest per-book coverage rows.
    @Published var bookNames: [String: String] = [:]

    // Selection / PDF view
    @Published var selectedHit: SearchHit?
    /// Explicit passage links must re-jump even if the user scrolled away
    /// from the very same hit. Ordinary searches still restore saved pages.
    @Published var passageJump: UInt64 = 0
    var selectionRequest: UInt64 = 0
    /// 最近选中命中的 key（跨 closePDF 保留）与「同一命中重选」
    /// 标记——PDF 原文栏据此区分「重开恢复页码」与「新命中跳转」。
    var lastSelectedHitKey: String?
    var reselectedSameHit = false
    /// 每书阅读位置（页码/缩放）持久化存储。
    let readingPositions = ReadingPositionStore()
    @Published var openBlockedReason: String?

    // Coverage (full categories: indexed / no-text awaiting-OCR / error / excluded / unsupported)
    @Published var coverageStats: IndexStore.CoverageStats?
    @Published var coverageClassification: CoverageClassification?
    @Published var lastRunRecord: IndexingEngine.RunRecord?

    // OCR pair import (explicit manifest + two explicitly chosen roots)
    @Published var ocrManifestName: String?
    @Published var ocrManifestEntryCount: Int?
    @Published var ocrManifestError: String?
    @Published var ocrOriginalRootName: String?
    @Published var ocrOCRRootName: String?
    @Published var ocrImporting: Bool = false
    @Published var ocrImportMessage: String?
    @Published var ocrImportSummary: OCRImportSummary?
    @Published var ocrVerifyMessage: String?

    // Metadata editing for the selected book (writes index only, never originals)
    @Published var metaEditTitle: String = ""
    @Published var metaEditAuthor: String = ""
    @Published var metaEditVersion: String = ""
    @Published var metaEditLanguage: String = ""
    @Published var metaEditMessage: String?

    @Published var previewRows: [PreviewRow] = []
    @Published var previewLoading = false
    @Published var previewTruncatedNotice: String?
    //书内/全库两级分区：书内档（当前书 scope 的 searchDetailed）。
    @Published var bookScopeHits: [SearchHit] = []
    @Published var bookScopeBookID: String?
    @Published var bookScopeTotal = 0
    //命中行上下文（key=Self.key(for:)；命中句→页/节上下文）。
    @Published var hitContexts: [String: SearchService.PageContext] = [:]
    //相似文档推荐。
    @Published var similarBooks: [SimilarBook] = []
    @Published var similarBooksFor: String?
    @Published var similarLoading = false
    //引擎（进程内缓存；索引完成后 invalidate）。
    var similarEngine: SimilarBooksEngine?
    //检索调试面板。
    @Published var showSearchDebug = false
    @Published var lastSearchDiagnostics: QueryDiagnostics?
    /// 一次性学习：当前查询的「上次选择」锚点（结果列表头部锚点
    /// 行数据源；applySearchResults 按当前查询读，无效/关闭态即 nil＝不显示）。
    @Published var lastSelectionAnchor: SearchSelectionAnchor?

    // Cross-device snapshot (export/import; whitelist-only payload)
    @Published var syncMessage: String = ""

    // WebDAV 同步（面板状态。网络一律后台队列，结果回主线程）
    @Published var webdavServerBase: String = ""
    @Published var webdavUsername: String = ""
    /// 内存态编辑副本；保存动作后只进本机钥匙串（SecretStore），不落盘。
    @Published var webdavPassword: String = ""
    @Published var webdavRemoteDir: String = WebDAVSettingsStore.defaultRemoteDir
    @Published var webdavBusy = false
    @Published var webdavStatus = ""
    @Published var webdavLocalRootName: String = WebDAVSettingsStore.defaultLocalFolder
    /// 面板配置持久化（AppSupport JSON，结构与 CLI --config 一致）。
    let webdavSettings = WebDAVSettingsStore()
    /// 密码只进本机钥匙串（独立 service；不进 JSON、不随快照同步）。
    let webdavSecrets: SecretStore = SecurityFrameworkKeyStorage(
        service: SecurityFrameworkKeyStorage.webdavService)

    // AI (default: unconfigured; HTTPS-only)
    @Published var aiServiceURLString: String = ""
    @Published var aiModel: String = ""
    @Published var aiAPIKey: String = ""
    @Published var aiConfigured: Bool = false
    @Published var aiQuestion: String = ""
    @Published var aiPreview: AIPreview?
    @Published var aiAnswer: String?
    @Published var aiDecisions: [ReferenceDecision] = []
    @Published var aiMessage: String = L10n.aiUnconfigured
    // AI 发送进行中标志 + 可取消句柄。「停止」按钮经
    // cancelAISend 取消传输层真中断；完成后句柄由 defer 自清。
    @Published var aiSending = false
    var aiSendTask: Task<Void, Never>?
    var aiCancellationToken: AICancellationToken?
    // AI 配置档案：多档案+按用途路由。legacy 单渠道保留为回退
    //（store 空=legacy 行为不变；有档案但解析失败=fail-closed 中止）。
    let aiProfiles = AIProfilesStore()
    @Published var showAIProfilesSettings = false
    @Published var aiActivePurpose: AIPurpose = .freeChat

    // AI chat transcript: append-only, IN MEMORY ONLY (never persisted).
    // aiAnswer stays as the latest-answer mirror for existing call sites/tests.
    @Published var aiTranscript: [AIChatTurn] = []

    // Multi-snippet compare: every snippet still gets its own preview + its own
    // explicit confirmation; responses resolve references against input IDs only.
    @Published var compareSelectionIDs: Set<String> = []
    @Published var compareQueue: [AIPreview] = []
    @Published var compareResults: [CompareResult] = []

    @Published var aiPreviewKind: PreviewKind = .plain
    var rcsPlan: RCSPlan?
    @Published var rcsOutcome: RCSOutcome?
    let rcsLedger = AICallLedger()
    @Published var speedReadCard: SpeedReadCard?
    @Published var speedReadDroppedChars = 0
    @Published var reviewOutcome: ReviewSelfCheckOutcome?
    let reviewLedger = AICallLedger()

    private var coverageGeneration = 0
    private var indexTask: Task<Void, Never>?
    private var ocrTask: Task<Void, Never>?
    private var ocrManifest: OCRPairManifest?
    var store: IndexStore?
    let ai = AIAssistantService() // internal：跨文件 extension（AppState+HybridEvidence）可达；最小放宽 最小放宽
    // transport 双档拆分。云端照旧；端上档 lazy 构建（探针可用
    // 才建，FoundationModels 专属类型不离开 Core 的工厂函数）。探针仅在
    // 预览/路由/降级判定时按需调用（无 Timer、无轮询）。
    let cloudTransport = URLSessionAITransport()
    lazy var onDeviceTransport: AITransport? = makeOnDeviceAITransport()
    lazy var onDeviceProbe: OnDeviceModelProbe? = makeOnDeviceModelProbe()
    /// 当前路由选档（routeAIForPurpose 更新）：true＝端上。断网降级的
    /// 方向性判定依据（端上→云端自动重试路径不存在）。
    var aiRouteIsOnDevice = false

    let dbURL: URL
    let history: SharedHistoryStore
    /// 一次性学习存储（App 私有；不入 AppGroup widget 共享面）。
    let searchMemory = SearchMemoryStore()
    // 根目录解析降级警告（AppSupportPaths.resolveBase；正常环境
    // 为 nil）。设置页「存储位置」展示。
    @Published var storageWarning: String?
    // 导出目录（UserDefaults 持久化；默认 AppSupport/exports）。
    // 索引库位置本期只读展示不做迁移——迁移涉及库重建，留 + 评估。
    static let exportDirectoryDefaultsKey = "exportDirectory"
    @Published var exportDirectoryPath: String = ""

    // 阅读侧 stores：两个 store 共享同一 IndexStore 实例（索引库未开时
    // lazy 初始化为 nil，全部调用点 fail-closed）。
    lazy var highlightStore: HighlightStore? = {
        guard let s = try? storeOrOpen() else { return nil }
        return HighlightStore(indexStore: s)
    }()
    lazy var favoritesStore: FavoritesStore? = {
        guard let s = try? storeOrOpen() else { return nil }
        return FavoritesStore(indexStore: s)
    }()
    // marks／sessions 同一 storeOrOpen 连接（照 highlightStore 先例，
    // 索引库未开时 lazy 初始化为 nil，全部调用点 fail-closed）；marks 不进
    // user_highlights、sessions 不进既有任何表——均为自有新表。
    lazy var marksStore: MarksStore? = {
        guard let s = try? storeOrOpen() else { return nil }
        return MarksStore(indexStore: s)
    }()
    lazy var sessionStore: ReadingSessionStore? = {
        guard let s = try? storeOrOpen() else { return nil }
        return ReadingSessionStore(indexStore: s)
    }()
    /// 分类规则库句柄（照 favoritesStore lazy 同款；索引库未开时
    /// nil，调用点 fail-closed）。
    lazy var classificationStore: ClassificationRulesStore? = {
        guard let s = try? storeOrOpen() else { return nil }
        return ClassificationRulesStore(indexStore: s)
    }()
    /// 阅读统计句柄（reading_sessions / page_footprints 两表读写；
    /// 事件锚点为 store 内存态，随 App 进程存续——重启后首事件重记起点）。
    lazy var statsStore: ReadingStatsStore? = {
        guard let s = try? storeOrOpen() else { return nil }
        return ReadingStatsStore(indexStore: s)
    }()

    // MARK: 阅读统计喂点（事件驱动，无 Timer 无轮询）

    /// 每日卡统计镜像（主线程 Published；DailyQuoteView 数据源）。
    @Published var dailyReadingStats: ReadingStatsStore.DailyTotals?

    // MARK: 本机只读 API（服务随开关启停；默认关）

    /// 服务壳（App 层 LocalAPIServer：全仓唯一 import Network 宿主；监听/
    /// 路由/审计语义都在壳与 Core 路由内，AppState 只管生命周期）。
    let localAPIServer = LocalAPIServer()

    // MARK: 索引刷新控制台

    lazy var refreshConsole: RefreshConsoleStore = {
        let store = RefreshConsoleStore(dbURL: dbURL)
        store.exportDirectoryProvider = { [weak self] in
            guard let self, !self.exportDirectoryPath.isEmpty else { return nil }
            return URL(fileURLWithPath: self.exportDirectoryPath, isDirectory: true)
        }
        return store
    }()

    /// 设置页开关（UserDefaults 持久化；默认关——新装首启永不自启，Joplin
    /// clipper 先例：服务随开关启停，无守护进程无 LaunchAgent）。
    @Published var localAPIEnabled: Bool = {
        guard UserDefaults.standard.object(forKey: "localAPIEnabled") != nil else { return false }
        return UserDefaults.standard.bool(forKey: "localAPIEnabled")
    }() {
        didSet {
            guard oldValue != localAPIEnabled else { return }
            UserDefaults.standard.set(localAPIEnabled, forKey: "localAPIEnabled")
            applyLocalAPIEnabled()
        }
    }

    // MARK: 快照托盘（会话内浮动窗；零落盘零写回）

    /// 快照窗管理器（窗口生命周期/托盘镜像见 SnapshotWindowController；
    /// NSWindow isReleasedWhenClosed=false＋delegate 出账的悬垂纪律在
    /// 控制器内建）。计数/标题经回调主线程发布。internal：PDFDetailView
    /// 选区操作条快照钮跨文件消费。
    lazy var snapshotController: SnapshotWindowController = {
        let controller = SnapshotWindowController()
        controller.onTrayChanged = { [weak self] count, titles in
            self?.snapshotCount = count
            self?.snapshotWindowTitles = titles
        }
        controller.onError = { [weak self] message in
            self?.postFavoriteNotice(message)
        }
        return controller
    }()
    /// 快照窗计数与标题镜像（主线程更新；ReadingChrome 托盘 popover 数据源）。
    @Published var snapshotCount: Int = 0
    @Published var snapshotWindowTitles: [String] = []

    // MARK: 会话账本（退出写一次＋启动还原一次；无 Timer
    // 无守护进程——位置本就按书连续落盘，账本只补「开着哪些＋谁是活动签」）

    /// 会话账本（SessionLedger 纯值；open/select/close/openWorkbench 各一行
    /// 记账，KOReader 关闭即存盘双保险的对应物）。
    var sessionLedger = SessionLedger()
    /// 还原一次性守卫（onAppear 深链让位判定共用）。
    var sessionRestoreAttempted = false
    /// 对照台窗口槽位。
    var workbenchWindowController: WorkbenchWindowController?

    /// 收藏动作的瞬态回执（各入口共用；3 秒后自动清除）。
    @Published var lastFavoriteNotice: String?
    var favoriteNoticeTask: Task<Void, Never>?
    @Published var highlightsVersion: UInt64 = 0

    // MARK: 批注删除撤销（5 秒 toast 窗口；软删语义见 AnnotationUndo）

    /// 当前待撤销的删除回执（nil = 无窗口）。同时只存在一条：新删除顶替
    /// 旧 notice（旧软删保持墓碑态，不随之恢复）；窗口过期只收 toast，
    /// **不做二次硬删**（墓碑永久保留）。
    @Published var annotationUndo: AnnotationUndoNotice?
    var annotationUndoExpiryTask: Task<Void, Never>?

    // MARK: 批量导出（任务化前台管道；取消即停、同目录重跑续）

    /// 导出进行中的进度回执（AnnotationExportView 进度条）。
    @Published var annotationExportProgress: AnnotationExportProgress?
    /// 最近一次导出的汇总回执（sheet 完成面板/失败汇总）。
    @Published var annotationExportSummary: AnnotationExportPipeline.Summary?
    /// 最近一次导出的失败信息（未识别 state 拒跑等管道外错误）。
    @Published var annotationExportError: String?
    /// 管道在跑（取消/重跑按钮禁用依据）。
    @Published var annotationExportRunning = false
    var annotationExportTask: Task<Void, Never>?

    /// 键位注册表（启动加载 keybindings.json；坏文件 fail-closed
    /// 回默认表 + 告警）。经 RootView 环境注入，按钮侧 registeredShortcut
    @Published var keybindings: KeybindingRegistry = .builtin()

    init() {
        // 键位外置加载（AppSupportPaths 应用目录 keybindings.json，
        // 与 reader-preferences.json 同目录；文件不存在 = 未定制，用默认表）。
        keybindings = KeybindingRegistry.load(userURL: KeybindingRegistry.defaultUserURL())
        // 根目录推导收拢到 AppSupportPaths（消灭 first 强解包；
        // 异常环境降级到家目录降级处理并给出明确警告，落点语义不变）。
        let resolved = AppSupportPaths.resolveBase(
            from: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask))
        storageWarning = resolved.warning
        dbURL = AppSupportPaths.directory(under: resolved.url).appendingPathComponent("index.db")
        exportDirectoryPath = UserDefaults.standard.string(forKey: Self.exportDirectoryDefaultsKey)
            ?? AppSupportPaths.defaultExportDirectory(under: resolved.url).path
        history = SharedHistoryStore(fileURL: SharedHistoryStore.sharedFileURL())
        do {
            policy = ExclusionPolicy(config: try ExclusionConfig.loadForOperation(
                fileAt: dbURL.deletingLastPathComponent().appendingPathComponent("exclusions.json")))
        } catch {
            // Fail closed: baseline + forbidden defaults remain enforced; the
            // malformed file blocks indexing until the user fixes it.
            policy = ExclusionPolicy(config: ExclusionConfig.conservativeDefaults)
            policyConfigError = String(describing: error)
        }
        if let root = access.restoreRoot() {
            rootName = root.lastPathComponent
        }
        ocrOriginalRootName = access.restore(.originalRoot)?.lastPathComponent
        ocrOCRRootName = access.restore(.ocrRoot)?.lastPathComponent
        sidebarSection = SidebarSection(rawValue: UserDefaults.standard.string(forKey: "sidebarSection") ?? "") ?? .search
        citationStyle = CitationStyle(rawValue: UserDefaults.standard.string(forKey: "citationStyle") ?? "") ?? .faxueYinzhuShouce
        let storedLimit = UserDefaults.standard.integer(forKey: "bookHitsLimit")
        bookHitsLimit = storedLimit > 0 ? storedLimit : 2000
        filterDomain = UserDefaults.standard.string(forKey: "filterDomain") ?? ""
        loadWebDAVSettings()
        scheduleCoverageRefresh()
        scheduleDailyQuoteRefresh()
        refreshHistory()
        // 上次启动用户已开启的本机 API 随开关态恢复（服务随开关
        // 启停，无守护进程——只在本 App 进程内存活；storeOrOpen 主线程打开，
        // 与 quote/coverage 启动路径同款）。
        if localAPIEnabled {
            startLocalAPI()
        }
    }

    // MARK: WebDAV 索引上传（方案一：VACUUM INTO 快照 → 白名单 PUT → manifest 提交点）

    /// 审计存储（环形 5 条；测试注入临时目录，生产默认 AppSupport）。
    let webdavUploadAuditStore = WebDAVUploadAuditStore()
    @Published var webdavUploadBusy = false
    @Published var webdavUploadStatus = ""
    @Published var webdavUploadAudit: [WebDAVUploadAuditEntry] = []

    /// 快照工作目录（VACUUM INTO 落点；上传后即清）。
    /// 时需同量级临时磁盘与分钟级耗时——设置页状态行已注明。
    static var indexUploadDirectory: URL {
        AppSupportPaths.appDirectory("webdav-upload-work", ensure: true)
    }


    // MARK: 手机分享拉取（PROPFIND inbox → 白名单 → 幂等落盘）

    @Published var webdavInboxBusy = false
    @Published var webdavInboxStatus = ""

    /// Launch path (external-research slice; Apple launch guidance:
    /// keep heavy work off the first frame). Coverage statistics touch every
    private func scheduleCoverageRefresh() {
        coverageGeneration += 1
        let generation = coverageGeneration
        guard let s = try? storeOrOpen() else { return }
        Task.detached(priority: .userInitiated) { [weak self] in
            let stats = try? s.coverageStats()
            let perBook = try? s.perBookPageStats()
            let books = (try? s.allBooks()) ?? []
            let recordJSON = try? s.metaValue("last_run_summary")
            let record = recordJSON.flatMap { try? JSONDecoder().decode(IndexingEngine.RunRecord.self, from: Data($0.utf8)) }
            await MainActor.run { [weak self] in
                self?.applyCoverage(stats: stats, perBook: perBook, books: books, record: record, generation: generation)
            }
        }
    }

    /// Main-actor application of fetched coverage data (also writes the shared
    /// Widget snapshot — same values as before, just off the launch path).
    private func applyCoverage(stats: IndexStore.CoverageStats?, perBook: [BookPageStat]?,
                               books: [IndexStore.BookRow], record: IndexingEngine.RunRecord?,
                               generation: Int) {
        guard generation == coverageGeneration else { return }
        if let stats { coverageStats = stats }
        if let perBook {
            coverageClassification = CoverageClassification(stats: perBook)
            self.perBookStats = perBook
        }
        if let record { lastRunRecord = record }
        let roots = Set(books.map(\.rootPath))
        bookNames = Dictionary(books.map { ($0.id, $0.fileName) },
                               uniquingKeysWith: { first, _ in first })
        libraryBooks = books.sorted { sortKey($0) < sortKey($1) }
        var pageCount = 0
        for book in books { pageCount += book.pageCount }
        history.update(coverage: CoverageSnapshot(
            bookCount: books.count,
            pageCount: pageCount,
            lastIndexedAt: lastRunRecord?.at,
            rootName: roots.count == 1 ? books.first.map { URL(fileURLWithPath: $0.rootPath).lastPathComponent } : nil,
            rootCount: roots.count,
            pagesWithoutText: coverageStats?.pagesWithoutText,
            errorBooks: coverageStats?.booksError,
            lastRunExcluded: lastRunRecord?.excluded,
            lastRunUnsupported: lastRunRecord?.unsupported,
            lastRunFailed: lastRunRecord?.failed
        ))
    }

    func storeOrOpen() throws -> IndexStore {
        if let store { return store }
        let s = try IndexStore(path: dbURL)
        store = s
        return s
    }

    // MARK: 稳定页码（docs/PAGE-BASIS.md）

    /// 统一取页服务入口：printed 页码两路合成（page_map 表 > pages 列）。
    /// 消费面（引句绑定/命中行引注/详情页轨文本/高亮导出）一律经此取页，
    /// nil = 未知，绝不回退猜测。存储基准恒为物理页（位置记忆契约零改动）。
    func printedPage(bookID: String, physical: Int) -> Int? {
        guard let s = try? storeOrOpen() else { return nil }
        return PageNumberService.forStore(s).printedPage(bookID: bookID, physical: physical)
    }

    // MARK: 元数据在线补全（手动唯一；总开关默认关）

    /// 详情页粘贴的查询标识（只作查询输入，不持久化入库——隐私契约）。
    @Published var fetchDOIInput = ""
    @Published var fetchArxivInput = ""
    @Published var fetchMessage: String?
    @Published var fetchRunning = false

    static let metadataFetchEnabledKey = "metadataFetchEnabled"
    static let metadataFetchSourceKeyPrefix = "metadataFetchSource."

    /// 页码映射 sidecar 手动导入回执（booksSection 入口；NSOpenPanel 同款，
    /// 无任何自动/定时触发）。
    @Published var pageMapImportMessage: String?

    // MARK: 深链定位（open / collection；handleDeepLink 分派）

    /// collection 深链的行焦点（FavoritesView onChange 接住置选中）。
    @Published var favoriteFocusID: Int64?
    /// 设置页归类状态行（「立即归类」结果回执）。
    @Published var classificationMessage: String = ""

    // MARK: Folder

    func chooseFolder() {
        if let url = access.pickFolder() {
            rootName = url.lastPathComponent
        }
    }

    func chooseOriginalRoot() {
        if let url = access.pickFolder(role: .originalRoot, prompt: "选择原件根目录") {
            ocrOriginalRootName = url.lastPathComponent
        }
    }

    func chooseOCRRoot() {
        if let url = access.pickFolder(role: .ocrRoot, prompt: "选择 OCR 根目录") {
            ocrOCRRootName = url.lastPathComponent
        }
    }

    // MARK: OCR manifest (explicit pick + strict parse; nothing auto-detected)

    func pickOCRManifest() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.json]
        panel.prompt = "选择 OCR 配对清单 (JSON)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let manifest = try OCRPairManifest.parse(try Data(contentsOf: url))
            ocrManifest = manifest
            ocrManifestName = url.lastPathComponent
            ocrManifestEntryCount = manifest.entries.count
            ocrManifestError = nil
        } catch {
            ocrManifest = nil
            ocrManifestName = nil
            ocrManifestEntryCount = nil
            ocrManifestError = String(describing: error)
        }
    }

    // MARK: OCR pair import / verification (background, cancellable at run boundary)

    func startOCRImport() {
        guard !ocrImporting else { return }
        guard let manifest = ocrManifest else {
            ocrImportMessage = "尚未选择/解析 OCR 配对清单"
            return
        }
        guard let originalRoot = access.restore(.originalRoot), let ocrRoot = access.restore(.ocrRoot) else {
            ocrImportMessage = "需要先显式选择原件根目录与 OCR 根目录（不会读取未选择的目录）"
            return
        }
        if policyConfigError != nil {
            ocrImportMessage = "排除配置无效（fail-closed）：请修复 exclusions.json 后重试"
            return
        }
        runOCREngine({ engine in
            engine.importManifest(manifest, originalRoot: originalRoot, ocrRoot: ocrRoot)
        }, completion: { summary in
            Self.ocrSummaryText(summary) + (Task.isCancelled ? "（收到取消请求：引擎为单次同步调用，本次运行已完整结束）" : "")
        })
    }

    func cancelOCRImport() {
        ocrTask?.cancel()
        ocrImportMessage = "取消请求已发出（引擎为单次同步调用，当前运行结束后停止）"
    }

    func verifyOCRPairs() {
        guard !ocrImporting else { return }
        if policyConfigError != nil {
            ocrVerifyMessage = "排除配置无效（fail-closed）：请修复 exclusions.json 后重试"
            return
        }
        runOCREngine({ $0.verifyRegisteredPairs() }, completion: { summary in
            "复查完成：验证 \(summary.pairsVerified) 对；失效清除 \(summary.pairsStalePurged) 对" +
            "（文件指纹变化或策略翻转的配对已清除，陈旧引用随之失效）"
        })
    }

    /// Runs one OCR-engine pass off the main thread. Security-scoped access is
    /// held for both roots for the duration (import AND verification read both).
    private func runOCREngine(_ op: @escaping (OCRIndexingEngine) -> OCRImportSummary,
                              completion: @escaping (OCRImportSummary) -> String) {
        guard !ocrImporting else { return }
        do { _ = try storeOrOpen() } catch {
            ocrImportMessage = "索引库打开失败: \(error)"
            return
        }
        guard let store = store else { return }
        let enginePolicy = policy
        ocrImporting = true
        ocrImportMessage = nil
        ocrTask = Task { [weak self] in
            accessStart()
            let summary = await Task.detached(priority: .userInitiated) {
                op(OCRIndexingEngine(store: store, policy: enginePolicy))
            }.value
            // OCR imports replace page content — keep the inverted index fresh.
            // 复查路径只清失效配对（pairsImported==0、
            // pairsStalePurged>0）同样把 OCR 页翻回 native，索引与 native 计数须
            // 同刷；只看导入数会漏掉这条 purge-only 路径（CLI 侧同型修复）。
            if summary.pairsImported > 0 || summary.pairsStalePurged > 0 {
                _ = try? store.ensureBigramIndexFresh()
                _ = try? store.refreshBookNativeCounts()
                _ = try? store.backfillPinyinIfNeeded()
                _ = try? store.ensureWftsReady()   // 词级索引续跑/结算（幂等，ready 即 no-op）
            }
            accessStop()
            guard let self else { return }
            if summary.pairsImported > 0 || summary.pairsStalePurged > 0 {
                self.triggerAutoIndexUploadIfEnabled()
            }
            self.ocrImporting = false
            self.ocrImportSummary = summary
            self.ocrImportMessage = completion(summary)
            self.refreshCoverageFromStore()
        }
        func accessStart() { self.access.startAccess([.originalRoot, .ocrRoot]) }
        func accessStop() { self.access.stopAllAccess() }
    }

    static func ocrSummaryText(_ s: OCRImportSummary) -> String {
        "配对 共\(s.pairsTotal)：导入 \(s.pairsImported) · 未变化 \(s.pairsSkippedUnchanged) · 拒绝 \(s.pairsRejected) · " +
        "失败 \(s.pairsFailed) · 失效清除 \(s.pairsStalePurged)；页：并入 \(s.pagesImported) · 保持原生 \(s.pagesKeptNative) · 无文字 \(s.pagesTextless)"
    }

    // MARK: Indexing (never automatic)

    func startIndexing() {
        guard !indexing else { return }
        if policyConfigError != nil {
            indexError = "排除配置无效（fail-closed）：请修复 exclusions.json 后重试；基线排除仍生效"
            return
        }
        indexing = true
        indexError = nil
        indexTask = Task { [weak self] in
            guard let self else { return }
            defer { self.indexing = false }
            guard let root = self.access.startAccess() else {
                self.indexing = false
                return
            }
            defer { self.access.stopAccess() }
            do {
                let s = try self.storeOrOpen()
                let engine = IndexingEngine(store: s, policy: self.policy,
                                            progress: { [weak self] progress in
                    Task { @MainActor in
                        self?.progress = progress
                    }
                })
                let summary = try await engine.run(rootURL: root)
                self.lastSummary = summary
                let queueEngine = IndexingEngine(store: s, policy: policy)
                _ = try? await queueEngine.runQueued(timeBudget: 2.0)
                // Post-batch maintenance: page content changed, so rebuild the
                // bigram inverted index once (seconds) to keep cold queries on
                // the millisecond inverted-intersection path.
                _ = try? s.ensureBigramIndexFresh()
                _ = try? s.refreshBookNativeCounts()
                _ = try? s.backfillPinyinIfNeeded()
                _ = try? s.ensureWftsReady()   // 词级索引续跑/结算（幂等，ready 即 no-op）
                _ = try? s.rebuildAutoTOCAll()
                // 相似推荐缓存随批失效（下次查询全量重算）。
                self.similarEngine?.invalidate()
                refreshCoverageFromStore()
                triggerAutoIndexUploadIfEnabled()   // 方案一 重建完成且队列结算、新索引就绪后（上传最后）
            } catch {
                self.indexError = "索引失败: \(error)"
            }
        }
    }

    func cancelIndexing() {
        indexTask?.cancel()
    }

    // MARK: - 扫描工具书目录（设置页显式触发，无 Timer 无常驻）
    /// 对书域根（既有 library 授权根）全量 index 扫描一遍：skip-unchanged
    @Published var isScanningToolbooks: Bool = false
    @Published var toolbookScanMessage: String = ""
    private var toolbookScanTask: Task<Void, Never>?

    func scanToolbookDirectory() {
        guard !isScanningToolbooks else { return }
        if policyConfigError != nil {
            toolbookScanMessage = "排除配置无效（fail-closed）：请修复 exclusions.json 后重试；基线排除仍生效"
            return
        }
        isScanningToolbooks = true
        toolbookScanMessage = L10n.scanToolbookRunning
        toolbookScanTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isScanningToolbooks = false }
            guard let root = self.access.startAccess() else {
                self.toolbookScanMessage = L10n.scanToolbookNoRoot
                return
            }
            defer { self.access.stopAccess() }
            do {
                let s = try self.storeOrOpen()
                let engine = IndexingEngine(store: s, policy: self.policy,
                                            progress: { [weak self] progress in
                    Task { @MainActor in
                        guard let self else { return }
                        self.toolbookScanMessage = "\(L10n.scanToolbookRunning) \(progress.filesDone)/\(max(progress.filesTotal, progress.filesDone))"
                    }
                })
                let summary = try await engine.run(rootURL: root)
                // 收尾维护照抄 startIndexing 顺序（队列→倒排→计数→拼音→词级→TOC）。
                let queueEngine = IndexingEngine(store: s, policy: policy)
                _ = try? await queueEngine.runQueued(timeBudget: 2.0)
                _ = try? s.ensureBigramIndexFresh()
                _ = try? s.refreshBookNativeCounts()
                _ = try? s.backfillPinyinIfNeeded()
                _ = try? s.ensureWftsReady()
                _ = try? s.rebuildAutoTOCAll()
                self.similarEngine?.invalidate()
                refreshCoverageFromStore()
                self.toolbookScanMessage = L10n.scanToolbookDone(
                    added: summary.indexedNew, updated: summary.updated,
                    skipped: summary.skippedUnchanged)
            } catch {
                self.toolbookScanMessage = "\(L10n.scanToolbookFailed): \(error)"
            }
        }
    }

    /// Coverage over ALL roots, with explicit categories. rootName is only set
    /// when a single root is indexed — an aggregate is never mislabelled.
    func refreshCoverageFromStore() {
        coverageGeneration += 1
        let generation = coverageGeneration
        guard let s = try? storeOrOpen() else { return }
        let stats = try? s.coverageStats()
        let perBook = try? s.perBookPageStats()
        let recordJSON = try? s.metaValue("last_run_summary")
        let record = recordJSON.flatMap { try? JSONDecoder().decode(IndexingEngine.RunRecord.self, from: Data($0.utf8)) }
        let books = (try? s.allBooks()) ?? []
        applyCoverage(stats: stats, perBook: perBook, books: books, record: record, generation: generation)
    }

    // MARK: Search

    /// 检索代次（detached 化后旧查询可能晚于新查询完成——
    /// 乱序回写守卫，模式照 coverageGeneration）＋在途检索句柄（新搜取消旧搜）。
    var searchGeneration = 0
    var searchTask: Task<Void, Never>?

    // MARK: 书目详情（引用升级切片；只读索引 + 仅索引内编辑）

    /// All indexed books backing the library page list (sorted, refreshed with
    /// coverage). `libraryBookFilter` narrows client-side; nothing auto-scans.
    @Published var libraryBooks: [IndexStore.BookRow] = []
    @Published var libraryBookFilter: String = ""
    @Published var bookDetail: IndexStore.BookRow?
    @Published var bookDetailStat: BookPageStat?
    @Published var bookDetailMetaEdit: (title: String, author: String, version: String, language: String) = ("", "", "", "")
    @Published var bookDetailMessage: String?

    /// 展开代次：迟到的后台回写不得复活已收起的展开区。
    var contextGenerations: [String: UUID] = [:]

}

