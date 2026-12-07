import Foundation

// MARK: - L10n 设置、同步、OCR、刷新控制台与跨端文案（自 L10n.swift 拆分）

extension L10n {

    // MARK: OCR 配对（显式清单导入）

    public static let ocrSection = "OCR 配对（显式清单导入；不自动扫描、不自动配对）"
    public static let chooseOCRManifest = "选择 OCR 配对清单…"
    public static let chooseOriginalRoot = "选择原件根目录…"
    public static let chooseOCRRoot = "选择 OCR 根目录…"
    public static let importOCRPairs = "导入 OCR 配对"
    public static let verifyOCRPairs = "复查已登记配对"
    public static let cancelOCRImport = "取消导入"
    public static let ocrNotSelected = "未选择 OCR 配对清单"

    public static let sourceNative = "原文"
    public static let sourceOCR = "OCR"
    public static let ocrFilePage = "OCR 文件页"
    public static let coverageRefresh = "刷新覆盖统计"

    // MARK: 跨设备快照（白名单导出 / 仅历史导入）

    public static let syncSection = "跨设备快照（白名单字段：无路径、无密钥、无原文）"
    public static let syncExport = "导出快照…"
    public static let syncImport = "导入快照…"
    public static let syncCancelled = "已取消"
    public static let syncExportedOK = "快照已导出"
    public static let syncExportFailed = "导出失败: "
    public static let syncImportedOK = "快照已导入"
    public static let syncImportFailed = "导入失败: "

    // MARK: WebDAV 同步（1a：远端文献下载进本库；凭据只进本机钥匙串）

    public static let webdavSection = "WebDAV 同步（远端文献下载进本库）"
    public static let webdavPanelNote = "从 WebDAV 把远端文献拉到本地。密码仅存本机钥匙串，不随快照同步、不落盘；点击任一按钮即保存当前配置。"
    public static let webdavServerURL = "服务器 URL（如 https://dav.example.com/webdav）"
    public static let webdavUsername = "用户名"
    public static let webdavPassword = "密码（仅存本机钥匙串）"
    public static let webdavRemoteDir = "远端目录（如 /Books）"
    public static let webdavTestConnection = "连接测试"
    public static let webdavPreviewSync = "预览同步（dry-run）"
    public static let webdavSyncNow = "立即同步"
    public static let webdavWorking = "正在连接远端…"
    public static let webdavInvalidURL = "服务器地址无效：必须是 HTTPS（Basic 凭据不得走明文 HTTP）"
    public static let webdavCredentialsMissing = "请先填写服务器 URL、用户名与密码"
    public static let webdavConfigSaved = "配置已保存（密码仅存本机钥匙串）· "
    public static let webdavSaveFailedPrefix = "配置保存失败: "
    public static func webdavTestOK(_ entries: Int) -> String {
        "连接成功：远端目录共 \(entries) 个条目"
    }
    public static let webdavTestFailedPrefix = "连接失败: "
    public static func webdavPreviewOK(_ count: Int, _ size: String) -> String {
        "将下载 \(count) 个文件，共 \(size)（预演：未下载、未写账本）"
    }
    public static let webdavPreviewFailedPrefix = "预览失败: "
    public static func webdavSyncOK(_ downloaded: Int, _ skipped: Int, _ failed: Int) -> String {
        "同步完成：新增 \(downloaded) · 跳过 \(skipped) · 失败 \(failed)"
    }
    public static let webdavSyncFailedPrefix = "同步失败: "
    public static func webdavLocalTarget(_ name: String) -> String {
        "下载落点：Application Support/LiteratureSearch/\(name)（新文件进检索需对该目录再跑一次索引）"
    }

    // MARK: WebDAV 索引上传（Mac 上传索引快照，供 iOS 只读副本拉取）

    public static let webdavUploadGroupTitle = "索引上传"
    public static let webdavUploadIndex = "上传索引到 WebDAV"
    public static let webdavAutoUploadToggle = "索引重建后自动上传"
    public static let webdavCleanupToggle = "上传后清理未引用旧快照（保留最近 2 份；单次至多删 8 个）"
    public static let webdavUploadInProgress = "正在生成索引快照并上传…（大库首次生成需数分钟）"
    /// 安全约束：sha256 仅表示完整性校验（防损坏与传输错误）。
    public static let webdavUploadPrivacyNote = "上传会发送完整数据库快照，其中可能包含本机文件路径、提取的全文和笔记。WebDAV 服务商可读取快照及清单，HTTPS 只保护传输过程。"
    public static let webdavUploadAuditTitle = "最近操作（至多保留 5 条）"
    public static let webdavUploadAuditEmpty = "尚无上传/删除记录"
    public static func webdavUploadOK(_ volumes: Int, _ skipped: Int, _ size: String, _ seconds: String) -> String {
        "上传完成：\(volumes) 个分卷（幂等跳过 \(skipped)）· 共 \(size) · 用时 \(seconds)"
    }
    public static let webdavUploadFailedPrefix = "索引上传失败: "
    public static let webdavUploadCleanupFailedPrefix = "（上传已提交；旧快照清理失败: "
    public static let webdavUploadCleanupFailedSuffix = "）"
    public static func webdavUploadAuditLine(_ time: String, _ detail: String) -> String {
        "\(time) · \(detail)"
    }
    public static func webdavUploadAuditUpload(_ volumes: Int, _ size: String, _ duration: String, _ result: String) -> String {
        "上传 \(volumes) 个分卷 · 共 \(size) · 用时 \(duration) · \(result)"
    }
    public static func webdavUploadAuditCleanup(_ name: String, _ result: String) -> String {
        "清理旧快照 \(name) · \(result)"
    }
    public static func webdavUploadAuditFailed(_ detail: String) -> String {
        "上传失败 · \(detail)"
    }
    public static func webdavUploadDurationSeconds(_ value: Double) -> String {
        String(format: "%.1f 秒", value)
    }

    // MARK: 存储位置与书库

    public static let storageSection = "存储位置"
    public static let storageIndexDBLabel = "索引库"
    public static let storageIndexDBNote = "索引库位置为只读展示；迁移涉及库重建，留待后续版本评估"
    public static let storageExportDirLabel = "导出目录"
    public static let storageChooseExportDir = "更改导出目录"
    public static let librarySection = "书库"
    public static let noRootSelected = "未选择目录"

    // MARK: 主题与阅读态（设计系统；纯字符串）

    public static let appearanceSection = "外观"
    public static let themeSystem = "跟随系统"
    public static let themeGraphite = "墨灰"
    public static let themeObsidian = "玄青"
    public static let readingSerifLabel = "阅读正文使用宋体（Songti SC）"
    public static let readingSerifNote = "仅作用于命中摘要与详情正文；界面控件保持黑体"

    // MARK: 设置分组与 OCR 状态

    public static let settingsGroupLabel = "设置分组"
    public static let settingsGroupAppearance = "外观"
    public static let settingsGroupLibrary = "书库与书目"
    public static let settingsGroupCitationOCR = "引用·检索与 OCR"
    public static let settingsGroupAISync = "AI 与同步"
    public static let bookHitsLimitNote = "调高后「本书全部」可一次加载更多命中；截断提示始终如实显示"
    /// L10n 内部拼接件：被同文件 ocrOriginalRootStatus／ocrOCRRootStatus 复用，非零引用（不可按外部引用删）。
    public static let notSelected = "未选择"
    public static func ocrManifestStatus(_ name: String, pairs: Int?) -> String {
        let base = "清单: \(name)"
        if let pairs { return base + "（\(pairs) 对）" }
        return base
    }
    public static func ocrOriginalRootStatus(_ name: String?) -> String {
        "原件根: \(name ?? notSelected)"
    }
    public static func ocrOCRRootStatus(_ name: String?) -> String {
        "OCR根: \(name ?? notSelected)"
    }
    public static let ocrImportingStatus = "导入中…"
    public static func ocrManifestParseFailed(_ error: String) -> String {
        "清单解析失败: \(error)"
    }
    public static let syncSnapshotNote = "导出仅含白名单元数据；导入只合并检索历史。无云同步（个人签名限制，云侧仅协议占位）。"

    public static let settingsGroupAbout = "关于"
    public static let aboutTagline = "PinCite · 本地优先的书房式文献精查工具"

    // MARK: 本机只读 API（纯字符串）

    public static let localAPISection = "本机 API"
    public static let localAPIEnable = "启用本机只读接口"
    public static let localAPIRunning = "运行中"
    public static let localAPIStopped = "已停止"
    public static let localAPIPortLabel = "监听地址"
    public static let localAPITokenLabel = "访问令牌"
    public static let localAPICopy = "复制令牌"
    public static let localAPICopied = "已复制"
    public static let localAPIAudit = "最近请求"
    public static let localAPIAuditEmpty = "暂无请求记录"
    /// 说明行：默认关/仅本机/token 生命周期（代价＝脚本每次启动需重读）。
    public static let localAPIExplain = "默认关闭；仅本机 127.0.0.1 可访问；每次重启 App 后令牌更换，脚本需从本页重新复制。令牌只随 Authorization 头传递。"
    public static let localAPIStoreUnavailable = "索引库未就绪，本机接口未能启动"
    public static let localAPIStartFailedPrefix = "启动失败："
    public static let localAPIInvalidPort = "启动失败：端口值非法"
    /// 审计行：端点/状态码/耗时/字节数（不含查询正文不含令牌）。
    public static func localAPIAuditLine(_ endpoint: String, status: Int, milliseconds: Double, bytes: Int) -> String {
        String(format: "%@ · %d · %.1f ms · %d B", endpoint, status, milliseconds, bytes)
    }

    // MARK: - 自动归类（设置页区块）

    public static let classificationSection = "自动归类"
    public static let classificationHint = "规则按顺序匹配书名/作者/目录，先中先得；入库批末与「立即归类」时执行。未知（空缺）字段不参与匹配、不计为命中。"
    public static let classificationRunNow = "立即归类"
    public static let classificationAddRule = "添加规则"
    public static let classificationNamePlaceholder = "规则名"
    public static let classificationMatchPlaceholder = "匹配文本（any=空格分词；exact=title=X 或 author=X；prefix_dir=/目录/）"
    public static let classificationCategoryPlaceholder = "目标分类"
    public static let classificationEmpty = "还没有规则"
    public static let classificationMoveUp = "上移"
    public static let classificationMoveDown = "下移"
    public static func classificationStatus(_ rules: Int, _ classified: Int, _ unclassified: Int) -> String {
        "\(rules) 条规则 · \(classified) 书已归类 · \(unclassified) 未归类"
    }
    public static func classificationResult(_ classified: Int, _ unclassified: Int, _ skipped: Int) -> String {
        "已归类 \(classified) · 未归类 \(unclassified) · 跳过 \(skipped)"
    }
    public static let classificationFailed = "归类失败"

    // MARK: - 批注加密（设置页「批注」区块）

    public static let annotationEncryptionSection = "批注"
    public static let annotationEncryptionToggle = "加密存储批注"
    /// 开关语义说明：开=新批注加密存储＋既有批注自动迁移（幂等）；关=旧密
    /// 文批注显示占位。占位串本体在核心层（AnnotationCrypto），此处不重复。
    public static let annotationEncryptionNote = "开启后，新批注将以加密形式存储在本机，并自动迁移既有批注；密钥保存在本机钥匙串。关闭后，已加密的批注将显示为［已加密批注］，重新开启即可恢复显示。"

    // MARK: - 元数据写入回执（原 AppState 硬编码文案迁移，逐字不变）

    /// 元数据写入成功回执（索引写入，原件永不改动）。
    public static let metaWriteSuccess = "已写入索引（原件未改动）"
    /// 写入目标书目不存在。
    public static let metaWriteMissingBook = "书目不存在"
    /// 元数据写入失败前缀（后接错误描述）。
    public static let metaWriteFailurePrefix = "写入失败: "

    // MARK: - 稳定页码（docs/PAGE-BASIS.md；sidecar 手动导入）

    /// 页码映射 sidecar 选择面板提示。
    public static let pageMapImportPrompt = "选择页码映射 sidecar（CSV）"
    /// 导入完成回执（审计记录：接受/拒收/未匹配逐项计数）。
    public static func pageMapImportDone(_ books: Int, _ accepted: Int,
                                         _ rejected: Int, _ unmatched: Int) -> String {
        "页码映射导入完成：\(books) 本，接受 \(accepted) 行，拒收 \(rejected) 行，未匹配书 \(unmatched) 本（未匹配不猜测）"
    }
    /// 导入失败前缀（后接错误描述）。
    public static let pageMapImportFailurePrefix = "页码映射导入失败: "
    /// booksSection 导入入口按钮。
    public static let pageMapImportButton = "导入页码映射（CSV）"
    /// 语义注记：印刷页码为声明制（sidecar 导入），存储基准恒为物理页。
    public static let pageMapImportNote = "印刷页码仅来自声明（sidecar CSV），存储基准恒为物理页；未声明的页如实显示未知"

    // MARK: - 元数据抓取（手动唯一；总开关默认关）

    public static let metadataSection = "元数据在线补全"
    public static let metadataFetchToggle = "允许在线查询（默认关）"
    public static let metadataFetchToggleNote = "手动查询会发送标识符或标题和作者。缺少标题时，使用整理后的文件名。每源最多一次，不发送完整路径、指纹或批注。"
    public static let metadataSourceCrossref = "Crossref（DOI）"
    public static let metadataSourceArxiv = "arXiv"
    public static let metadataSourceDBLP = "DBLP（标题）"
    public static let metadataSourceSS = "Semantic Scholar（标题）"
    /// 功能扩展：第五源 OpenLibrary（公开免钥；模糊回退链尾）。
    public static let metadataSourceOpenLibrary = "Open Library（标题）"
    public static let metadataFetchButton = "在线补全元数据"
    public static let metadataDOIPlaceholder = "DOI（可选，粘贴）"
    public static let metadataArxivPlaceholder = "arXiv ID（可选，粘贴）"
    public static let metadataFetchDisabledNote = "先在设置的「元数据在线补全」打开总开关"
    public static let metadataFetchMasterOff = "总开关未开，未发送任何请求"
    public static func metadataFetchDone(_ filled: Int, _ sources: Int) -> String {
        "补全完成：新填 \(filled) 个字段，涉及 \(sources) 个来源；既有值一律未覆盖"
    }

    // MARK: - 键位外置（诊断面板；重启生效）

    public static let keybindingsSection = "键盘快捷键"
    public static let keybindingsSourceBuiltin = "内置"
    public static let keybindingsSourceUser = "用户覆盖"
    public static let keybindingsDisabledBadge = "已禁绑"
    public static let keybindingsConflictBadge = "冲突"
    public static let keybindingsOpenFile = "打开 keybindings.json"
    public static let keybindingsRestartNote = "修改 keybindings.json 后重启应用生效；文件只写差异条目，未知动作会被忽略并记录告警"
    public static let keybindingsContextApp = "应用"
    public static let keybindingsContextReader = "阅读器"

    // MARK: iOS/iPadOS 版（副本/阅读器/批注涂画/回传）

    public static let iosTabLibrary = "书库"
    public static let iosTabSettings = "设置"
    public static let iosReadOnlyDeviceNotice = "iPhone 为只读端：不提供批注与涂画；iPad 可写。"
    public static let iosBookMissing = "该书目已不在当前副本中（副本可能已更新）。"

    public static let iosReplicaSection = "检索索引副本（Mac 上传 → 本端只读）"
    public static let iosReplicaMissingTitle = "还没有检索副本"
    public static let iosReplicaMissingDetail = "在下方「检索索引副本」填入 WebDAV 配置并点「下载副本」；Mac 端先在设置里上传索引。"
    public static let iosReplicaFailedTitle = "副本打开失败"
    public static let iosWebDAVUsername = "用户名"
    public static let iosWebDAVPassword = "密码（只存本机钥匙串）"
    public static let iosWebDAVNotConfigured = "WebDAV 未配置（需服务地址、用户名与本机钥匙串密码）"
    public static let iosPasswordSaved = "密码已存本机钥匙串"
    public static let iosReplicaDownloadNow = "下载副本"
    public static let iosReplicaDownloading = "下载中…"
    public static let iosReplicaUpToDate = "副本已是最新（同内容指纹，跳过下载）"
    public static func iosReplicaDownloaded(volumes: Int, hash: String) -> String {
        "副本已更新（\(volumes) 卷，校验 \(hash)…）"
    }
    public static func iosReplicaDownloadFailed(_ reason: String) -> String { "副本下载失败：\(reason)" }
    public static let iosReplicaPrivacyNote = "副本含全部书名与检索倒排；校验失败一律拒收且保留旧副本。"

    // Share Extension 入站收录回执。
    public static let iosShareInboxUnavailable = "收录收件箱不可用（App Group 未授权）"
    public static func iosShareInboxMerged(pdf: Int, captures: Int, failed: Int) -> String {
        var parts: [String] = []
        if pdf > 0 { parts.append("收录 PDF \(pdf)") }
        if captures > 0 { parts.append("收录链接 \(captures)") }
        if failed > 0 { parts.append("失败 \(failed)") }
        return parts.joined(separator: " · ")
    }

    public static let iosAnnotationsSection = "批注与涂画（独立库；iPad 可写）"
    public static let iosAnnotationsImport = "导入批注包（JSON）…"
    public static let iosAnnotationsExport = "导出批注包（含删除记录，可完整重建）…"
    public static func iosAnnotationsImported(_ inserted: Int, _ skipped: Int) -> String {
        "合并完成：新增 \(inserted)，幂等跳过 \(skipped)"
    }
    public static func iosAnnotationsExported(_ name: String) -> String { "已导出 \(name)（用分享面板发送）" }
    public static func iosAnnotationFailed(_ reason: String) -> String { "批注操作失败：\(reason)" }

    public static let iosLibraryRootSection = "书库 WebDAV 根路径（按需下载原件用；默认空=禁用）"
    public static let iosLibraryRootPlaceholder = "如 /Library（远端目录）"
    public static let iosLibraryRootNote = "原件下载后逐字节核对指纹；不符即删除并报错，绝不打开存疑副本。"
    public static let iosWebDAVLibraryRootMissing = "书库 WebDAV 根路径未配置：请先在设置里填写库根远端目录"

    public static func iosBookPages(_ n: Int) -> String { "页 \(n)" }
    public static let iosBookOriginalReady = "原件已就绪"
    public static func iosBookHits(_ n: Int) -> String { "命中 \(n) 页" }

    public static let iosSearchEmptyTitle = "输入关键词开始检索"
    public static let iosSearchEmptyDetail = "检索与 Mac 端同一引擎，结果全等（只读）。"
    public static func iosHitPageOnly(_ page: Int) -> String { "（第 \(page) 页命中）" }
    public static func iosHitPageLabel(_ page: Int) -> String { "物理页 \(page)" }

    public static func iosOriginalMissing(_ title: String) -> String {
        "「\(title)」的原件不在本机。通过文件导入或 WebDAV 按需下载获取；原件只读、永不写入。"
    }
    public static let iosOriginalImportFromFiles = "从「文件」导入…"
    public static let iosOriginalDownloadFromWebDAV = "从 WebDAV 下载原件"
    public static let iosOriginalPrivacyNote = "导入件按指纹与书目关联；不匹配则保留文件但不关联（不猜测）。"
    public static let iosOriginalImportUnmatched = "已导入文件，但指纹与任何书目不匹配（保留未关联）"
    public static let iosOriginalImportMatched = "已导入并关联到对应书目"
    public static func iosOriginalImportFailed(_ reason: String) -> String { "导入失败：\(reason)" }
    public static let iosOriginalDownloadOK = "原件已下载并校验通过"
    public static func iosOriginalDownloadFailed(_ reason: String) -> String { "下载失败：\(reason)" }

    public static func iosReaderPage(_ current: Int, _ total: Int) -> String { "第 \(current) / \(total) 页" }
    public static let iosHighlightSaved = "高亮已存（独立批注库）"

    public static let iosShareQueued = "已入待发队列并发送（WebDAV 就绪时）"
    public static let iosShareQueuedOffline = "已入待发队列（WebDAV 未配置，稍后手动发送）"
    public static func iosShareSent(_ n: Int) -> String { "已发送 \(n) 条到 Mac 收件箱" }
    public static let iosShareNothingToSend = "暂无待发件"
    public static func iosShareFailed(_ reason: String) -> String { "回传失败：\(reason)" }
    public static let iosInboxGroupTitle = "手机分享收取（LiteratureSearch/sync/inbox/；同名跳过、远端不删）"
    public static let iosInboxPullNow = "拉取手机分享"
    public static let iosInboxPulling = "拉取中…"
    public static func iosInboxPulled(_ downloaded: Int, _ existing: Int, _ filtered: Int) -> String {
        "下载 \(downloaded) · 已存在跳过 \(existing) · 白名单/上限滤除 \(filtered)"
    }
    public static func iosInboxPullFailed(_ reason: String) -> String { "拉取失败：\(reason)" }

    // 手表伴侣（今日一句 + 阅读进度；applicationContext 合并推送）
    public static let iosWatchPushCompanion = "推送今日一句与进度"
    public static func iosWatchCompanionSent(_ what: String) -> String { "已向手表推送：\(what)（摘要一并携带）" }
    public static let iosWatchCompanionNothing = "暂无可推送内容：今日一句与阅读进度均为空"
    public static func iosWatchCompanionFailed(_ reason: String) -> String { "今日一句与进度未推送：\(reason)" }

    // MARK: - 内容类别：术语＋工具书开关＋扫描工具书目录

    /// 设置页「内容类别」区块。
    public static let contentCategorySection = "内容类别"
    public static let includeToolBooksToggle = "检索含工具书"
    /// 说明行（用户基准：工具书=引注手册/辞典/百科等参考书，默认不入检索结果）。
    public static let includeToolBooksNote = "工具书（引注手册、辞典、百科等参考书）默认不入检索结果；打开后参与检索，无需重新索引。"
    /// 对书域根全量重扫（skip-unchanged 语义自动补回清退的工具书；
    /// 补回的行 content_category 判为工具书→开关关闭时仍不入结果）。
    public static let scanToolbookButton = "扫描工具书目录"
    public static let scanToolbookNote = "对书域根做一次全量索引扫描（未变更的文件自动跳过），把本次清退的工具书补回索引库；补回后仍受上方开关控制。"
    public static let scanToolbookRunning = "扫描中…"
    public static let scanToolbookNoRoot = "未授权书域根目录：请先在书库页选择文献目录"
    public static let scanToolbookFailed = "扫描失败"
    public static func scanToolbookDone(added: Int, updated: Int, skipped: Int) -> String {
        "扫描完成：新增 \(added)，更新 \(updated)，跳过未变更 \(skipped)"
    }

    public static let librarySnapshotSection = "库快照（本机索引库）"
    public static let librarySnapshotBackup = "立即备份"
    public static let librarySnapshotRestore = "恢复"
    /// 说明行（基准：SQLite backup API 热备活库安全；恢复有安全网；重启生效）。
    public static let librarySnapshotNote = "对索引库做热备份（SQLite backup API，活库安全，不落半成品）；快照存于 Application Support/LiteratureSearch/snapshots/，默认保留最近 1 份。恢复前自动把当前库再备一份（pre-restore 安全网）；恢复落盘后需重启 App 生效。"
    public static let librarySnapshotWorking = "正在备份索引库…"
    public static let librarySnapshotRestoreWorking = "正在恢复索引库…"
    public static let librarySnapshotEmpty = "暂无快照"
    public static let librarySnapshotFailedPrefix = "操作失败："
    public static func librarySnapshotBackupOK(_ name: String) -> String {
        "已备份快照 \(name)"
    }
    public static func librarySnapshotRestoreOK(_ name: String) -> String {
        "已从 \(name) 恢复（重启 App 后生效）"
    }

    // MARK: - 索引刷新控制台文案
    // 本节只新增键，不改动既有键。

    public static let indexRefreshSection = "索引刷新（重建批次重索引）"
    /// 说明行：按终账逐书重对账；开跑前自动备份，备份失败不开跑。
    public static let indexRefreshNote = "读重建批次终账（jsonl），逐书重对账重索引。开跑前自动备份索引库（SQLite 热备份，只保留最近 1 份）；备份失败不开跑。此后每本书一个事务，暂停/停止只落在书边界。"
    public static let indexRefreshLifecycleNote = "批次在本 App 进程内运行：关闭设置窗不影响运行；App 退出批次即停，已完成部分有流水账可查，重开后可一键续跑。"
    /// 空态引导（无终账时的安全文案——不因空清单误扫索引库）。
    /// 空索引状态的标题文案。
    public static let indexRefreshNoLedgerTitle = "尚未载入终账。"
    public static let indexRefreshNoLedger = "重建批次终账生成后，用「选择终账…」载入生成批次计划；在此之前本面板只做只读展示。"
    public static let indexRefreshChooseLedger = "选择终账…"
    public static let indexRefreshReloadLedger = "重载清单"
    public static let indexRefreshRefreshDisplay = "刷新显示"
    public static func indexRefreshPlanLoaded(_ books: Int, _ pages: Int, _ unresolved: Int) -> String {
        "已生成批次计划：\(books) 本 · 约 \(pages) 页" + (unresolved > 0 ? " · \(indexRefreshUnresolvedNote(unresolved))" : "")
    }
    /// 未配对行文案（unresolved>0 时拼接进计划摘要行）。
    static func indexRefreshUnresolvedNote(_ n: Int) -> String { "另有 \(n) 条终账行在库内无对应书目（不进刷新清单）" }
    public static let indexRefreshPlanEmpty = "终账已载入，但没有可刷新的书（无 sha_after 行或全部未配对）。请换用较新的终账后重载。"
    public static let indexRefreshStart = "开启批次…"
    public static let indexRefreshPause = "暂停"
    public static let indexRefreshPausedStatus = "已暂停（停在书边界）：点「继续」从下一本接着跑"
    public static let indexRefreshResume = "继续"
    public static let indexRefreshStop = "停止批次"
    public static let indexRefreshStarting = "正在开跑前备份…（备份失败不开跑）"
    public static let indexRefreshFailedPrefix = "操作失败："
    public static let indexRefreshLedgerFailedPrefix = "载入终账失败："
    public static let indexRefreshConfirmTitle = "确认批次计划"
    public static let indexRefreshConfirmNote = "开跑前将先自动备份索引库（唯一快照，建新删旧只留最近 1 份）；此后每本书一个事务。点「开跑」才动库。"
    public static let indexRefreshConfirmRun = "开跑"
    public static let indexRefreshCancel = "取消"
    public static func indexRefreshBatchProgress(_ done: Int, _ total: Int) -> String {
        "批次：\(done) / \(total) 本"
    }
    public static func indexRefreshCurrentBook(_ name: String, _ index: Int, _ total: Int) -> String {
        "当前书（\(index)/\(total)）：\(name)"
    }
    /// 索引刷新记录列表标题。
    public static let indexRefreshJournalTitle = "批次流水账（只读）"
    public static func indexRefreshJournalInterrupted(_ pending: Int) -> String {
        "检测到未完成批次（上次未收尾，约 \(pending) 本待跑）。可点「继续上次批次」一键续跑。"
    }
    public static func indexRefreshJournalSettled(_ file: String, _ lastEvent: String) -> String {
        "上次批次 \(file) 已收尾（末事件 \(lastEvent)）。"
    }
    public static let indexRefreshJournalNone = "暂无批次流水账（从未开过批次）。"
    public static func indexRefreshFailedCount(_ n: Int) -> String {
        n > 0 ? "错误 \(n) 本" : ""
    }

    // MARK: - 索引刷新控制台（续跑与对账文案；只增键）

    /// 跨启动续跑（崩溃三态恢复）。
    public static let indexRefreshResumeLastButton = "继续上次批次"
    public static let indexRefreshResumingLast = "正在按流水账重建批次（无快照会先补备）…"
    public static let indexRefreshResumedLast = "已从上次批次的断点继续。"
    public static let indexRefreshResumeLastUnavailable = "没有可续的未完成批次（或终账与流水账均不可读）。"

    /// 窗口期横幅（全局顶栏＋红条旁就地说明；自动显隐）。
    public static let indexRefreshWindowBannerTitle = "重建批次加工中：此期间打开书看到的「指纹失配」提示是预期状态，刷新完成后自动消失。"
    public static let indexRefreshWindowBannerOpen = "查看"
    public static let indexRefreshStaleWindowNote = "索引刷新窗口期：指纹失配提示属预期状态，重建批次刷新完成后自动消失。"
    public static func indexRefreshWindowPeriodProgress(_ done: Int, _ total: Int) -> String {
        "第 \(done)/\(total) 本"
    }
    public static func indexRefreshWindowPeriodPending(_ pending: Int) -> String {
        pending > 0 ? "约 \(pending) 本待跑" : ""
    }

    /// 同步对账（只读半步＋整批一次确认修复半步）。
    public static let indexRefreshSyncAuditButton = "同步对账…"
    public static let indexRefreshAuditRunning = "正在只读对账（逐书核对盘上指纹与库内记录，不写库）…"
    public static func indexRefreshAuditProgress(_ done: Int) -> String {
        "对账中：已核 \(done) 本（只读，不写库）"
    }
    public static func indexRefreshAuditClean(_ audited: Int) -> String {
        "对账完成：\(audited) 本全部一致，无需修复。"
    }
    public static func indexRefreshAuditFound(_ diffs: Int, _ audited: Int) -> String {
        "对账完成：\(audited) 本中 \(diffs) 本有差异（清单见下；修复前红条属预期状态）。"
    }
    public static let indexRefreshAuditFailedPrefix = "对账失败："
    public static let indexRefreshAuditIssueMismatch = "盘上文件指纹与库内记录不一致（窗口期红条书，可修复）"
    public static let indexRefreshAuditIssueMissing = "盘上文件缺失（重索引无法修复，请先补回文件）"
    public static let indexRefreshAuditIssueReadError = "文件不可读或哈希失败"
    public static let indexRefreshAuditSha8None = "—"
    public static func indexRefreshAuditShaPair(_ db: String, _ disk: String) -> String {
        "〔库 \(db) · 盘 \(disk)〕"
    }
    public static let indexRefreshAuditRepairedMark = "〔已修复〕"
    /// 修复确认表（整批一次确认）。
    public static let indexRefreshRepairConfirmTitle = "确认修复差异"
    public static func indexRefreshRepairConfirmNote(_ n: Int) -> String {
        "将对 \(n) 本指纹失配书逐本重新索引（重新配对指纹，消红条）。开跑前自动备份索引库（只留最近 1 份）；此后每本一个事务。文件缺失书不在修复范围。"
    }
    public static func indexRefreshRepairRunButton(_ n: Int) -> String {
        "修复 \(n) 本"
    }
    public static func indexRefreshRepairStarting(_ n: Int) -> String {
        "修复批次开跑（\(n) 本，开跑前自动备份；备份失败不开跑）…"
    }
    public static func indexRefreshRepairDone(_ ok: Int, _ failed: Int) -> String {
        failed == 0 ? "修复完成：\(ok) 本已重新配对。" : "修复收尾：\(ok) 本已重新配对，\(failed) 本失败（见错误清单）。"
    }

    /// 页级进度、ETA 与错误清单文案。
    public static func indexRefreshPageProgress(_ done: Int?, _ total: Int?) -> String {
        switch (done, total) {
        case (let d?, let t?): return "该书已索引 \(d)/\(t) 页"
        case (let d?, nil): return "该书已索引 \(d) 页"
        default: return ""
        }
    }
    public static func indexRefreshEtaLine(_ rate: String, _ eta: String, _ elapsed: String, _ lines: Int) -> String {
        "\(rate) · 预计剩余 \(eta) · 已运行 \(elapsed) · 流水账已落 \(lines) 行"
    }
    public static let indexRefreshCopyButton = "复制清单"
    public static let indexRefreshExportButton = "导出…"
    /// 导出件默认文件名（错误清单/差异清单/三向总表）与速率单位。
    public static let indexRefreshExportErrorsFileName = "索引刷新错误清单"
    public static let indexRefreshExportAuditFileName = "同步对账差异清单"
    public static let indexRefreshExportFinalFileName = "收尾三向对账总表"
    public static func indexRefreshRateText(_ rate: Double) -> String {
        String(format: "%.1f 页/秒", rate)
    }
    public static let indexRefreshCopied = "已复制到剪贴板。"
    public static func indexRefreshExportDone(_ path: String) -> String {
        "已导出：\(path)"
    }
    public static func indexRefreshExportErrorsHeader(_ batchID: String) -> String {
        "索引刷新错误清单（批次 \(batchID.isEmpty ? "—" : batchID)）"
    }
    public static let indexRefreshExportEmpty = "（无错误）"
    public static func indexRefreshExportAuditHeader(_ audited: Int) -> String {
        "同步对账差异清单（共核 \(audited) 本）"
    }
    public static func indexRefreshExportFinalHeader(_ ok: Int, _ failed: Int, _ mismatch: Int) -> String {
        "收尾三向对账总表：\(ok) 本全绿 · \(failed) 本有差异 · 指纹失配 \(mismatch) 本"
    }
    public static let indexRefreshFinalPassLine = "三向对账 PASS：清单＝库内＝盘上。"
    public static let indexRefreshProbeLabel = "批间抽验"

    /// 收尾三向对账文案。
    public static let indexRefreshFinalCheckTitle = "收尾三向对账（清单 / 库内 / 盘上）"
    public static func indexRefreshFinalCheckSummary(_ ok: Int, _ failed: Int, _ mismatch: Int) -> String {
        "三向对账：\(ok) 本全绿 · \(failed) 本有差异 · 指纹失配 \(mismatch) 本。"
    }
    public static let indexRefreshFinalResidueStatus = "批次已完成但收尾对账有残留（差异如实列出，窗口期提示不消）。"
    public static let indexRefreshFinalPassStatus = "收尾对账 PASS：窗口期提示已消失。"
    public static let indexRefreshFinalViewTableButton = "查看差异总表"
    /// 三向对账总表列头（清单/库内/盘上 sha8＋页数三方）。
    public static let indexRefreshFinalColBook = "书目"
    public static let indexRefreshFinalColLedger = "清单"
    public static let indexRefreshFinalColDB = "库内"
    public static let indexRefreshFinalColDisk = "盘上"
    public static let indexRefreshFinalColPages = "页数 清单/库/盘"

    /// 刷新批收尾顺带建页统计覆盖索引（idx_pages_stats）。
    public static let indexRefreshStatsIndexTitle = "页统计索引（零命中诊断加速）"
    public static let indexRefreshStatsIndexBuilt = "已建：本次收尾建好，之后零命中诊断走覆盖索引。"
    public static let indexRefreshStatsIndexAlready = "已存在：无需重建（判别为 O(1)）。"
    public static let indexRefreshStatsIndexSkipped = "已跳过：库内无页表或当前为只读副本，无处建。"
    public static func indexRefreshStatsIndexFailed(_ error: String) -> String {
        "未建成：\(error)。这不影响本次结论——该索引只买时间，不是正确性前提；下次刷新批收尾会再试一次。"
    }
    public static func indexRefreshStatsIndexSeconds(_ seconds: Double) -> String {
        String(format: "耗时 %.1f 秒", seconds)
    }

    // 设置节「检索与渲染（调试）」
    public static let searchRenderSection = "检索与渲染（调试）"
    public static let renderCacheCountLimit = "概览缩略缓存条数上限"
    public static let renderCacheCostLimit = "概览缩略缓存字节上限"
    public static let renderPrefetchRadius = "概览预取半径（页）"
    public static let renderPixelTier = "概览缩略图像素档"
    public static let renderDefaultUnlimited = "不限（默认）"
    public static let renderPrefetchOff = "关（默认）"
    public static let renderPrefetch1 = "±1 页"
    public static let renderPrefetch2 = "±2 页"
    public static let renderPrefetch3 = "±3 页"
    public static let renderPixelStandard = "标准 320×420（默认）"
    public static let renderPixelHigh = "高清 480×630"
    public static let renderParamsNote = "各项默认＝现行为；缓存上限改大会增加内存占用（档位制硬封顶，无自由输入）。设置即生效，下次打开概览弹窗起作用。"
    public static let habitLearningToggle = "检索习惯学习（上次选择锚点＋输入候选）"
    public static let habitLearningNote = "默认开。学习数据只影响「上次选择」锚点行与输入候选排序，从不改动检索结果列表的排序与计数；数据存本机 Application Support，可随时关闭（关闭即不记录不显示）。"

    // 调试面板只读节（渲染参数当前生效值＋缩略内存估算）
    public static let debugRenderSection = "渲染参数（当前生效值）"
    public static let debugRenderCacheCount = "缩略缓存条数上限"
    public static let debugRenderCacheBytes = "缩略缓存字节上限"
    public static let debugRenderPrefetch = "预取半径"
    public static let debugRenderPixel = "缩略像素档"
    public static let debugRenderThumbBytes = "单页缩略内存（估算）"
    public static let debugRenderCapEstimate = "缓存内存上限（估算）"
    public static let debugHabitLearning = "检索习惯学习"
    public static let debugRenderEngine = "检索引擎（注册表解析）"
    public static let debugRenderUnlimitedDefault = "不限（默认＝现行为）"
    public static let debugRenderOffDefault = "关（默认＝现行为）"
    public static func debugRenderPages(_ n: Int) -> String { "±\(n) 页" }
    public static let debugRenderPixelStandard = "标准 320×420（默认）"
    public static let debugRenderPixelHigh = "高清 480×630"
    public static func debugRenderBytesKB(_ kb: Int) -> String { "≈ \(kb) KB/页（RGBA 估算）" }
    public static func debugRenderBytesMB(_ mb: Int) -> String { "≈ \(mb) MB（按上限档估算）" }
    public static let debugRenderCapNone = "不限（未设上限，无估算基准）"
}
