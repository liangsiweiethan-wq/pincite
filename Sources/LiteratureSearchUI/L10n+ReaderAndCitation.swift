import Foundation

// MARK: - L10n 阅读、引文、批注与导出文案（自 L10n.swift 拆分）

extension L10n {

    public static let openOriginalPage = "打开原件原页"
    public static let backToOCRView = "返回 OCR 页视图"
    public static let closePDF = "关闭"

    // MARK: 三栏阅读条与引文按钮

    public static func bookHitsTruncated(_ limit: Int) -> String {
        "本书命中超过 \(limit) 页，已显示前 \(limit) 页（可在「书库与导入 → 引用与检索」调高上限）"
    }
    public static let prevHit = "上一处"
    public static let nextHit = "下一处"
    public static let copyCitationFaxue = "复制引用（中文引注手册体例）"
    public static let copyCitationZGF = "复制引用（中文期刊体例 A）"
    public static let docSearchPlaceholder = "在本文内搜索（不截断）"
    public static let docSearchRun = "搜索本文"
    /// L10n 内部拼接件：被同文件 docSearchOccurrence 复用，非零引用（不可按外部引用删）。
    public static let docSearchHitUnit = "处"
    public static let docSearchNoMatch = "本文无此内容"

    // MARK: 引用升级与书目详情

    public static let citationStyleLabel = "引注体例"
    public static let bookHitsLimitLabel = "单书命中加载上限"
    public static let bookHitsLimitUnlimited = "不设限（整本书全部命中）"
    public static let copyBookCitationCurrent = "复制书目引注（当前体例）"
    public static let copyAllBookCitations = "复制全部书目引注"
    public static func copyBookHitsCitationsLoaded(_ n: Int) -> String {
        "复制本书命中引注（已加载 \(n) 条）"
    }
    public static let bibliographyStyleNote = "两体例著作类形态一致；批量书目引注同形"

    // MARK: PDF 选区右键引用
    public static let menuQuotationFaxue = "复制直接引文（中文引注手册体例）"
    public static let menuQuotationZGF = "复制直接引文（中文期刊体例 A）"
    public static let menuSourceCitation = "复制出处（书名，第N页）"
    public static let copyVerifiedQuote = "复制核验引文"
    public static let verifyingQuote = "正在核对 PDF 原件和选区…"
    public static let quoteCopied = "已复制原文、上下文、页码依据和回链"
    public static let quoteOriginalOnly = "请先打开原件原页，再选取文字。不能用 OCR 副本核验原文。"
    public static let quoteSingleSelection = "请在原件同一页连续选择一段文字。"
    public static let quoteSourceChanged = "无法核对原件或配对文件，请重新打开文献。"
    public static let quoteTextChanged = "原页文字或位置与选区不一致，未复制。请重新选取。"
    public static let quoteClipboardChanged = "核验期间剪贴板已有新内容，未覆盖。"
    public static let quotePasteFailed = "剪贴板写入失败，请重试。"
    public static let passageUnavailable = "这条引文与当前原件或文字位置不符，已停止跳转。"

    public static func verifiedQuote(exact: String, prefix: String, suffix: String,
                                     title: String?, fileName: String, physical: Int,
                                     label: String?, printed: Int?, link: URL) -> String {
        func line(_ text: String) -> String {
            text.split(whereSeparator: { $0.isNewline }).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let heading = line(title ?? "")
        let name = heading.isEmpty || heading.hasPrefix("/") || heading.hasPrefix("file:")
            ? line((fileName as NSString).lastPathComponent) : heading
        let pdfLabel = line(label ?? "")
        let printTrack = printed.flatMap { $0 > 0 ? "印刷页（已登记）\($0)" : nil }
        var lines = ["原文：\(exact)"]
        if !prefix.isEmpty { lines.append("前文：\(prefix)") }
        if !suffix.isEmpty { lines.append("后文：\(suffix)") }
        lines.append("出处：\(name)")
        lines.append(["PDF 物理页 \(physical)", pdfLabel.isEmpty ? labelUnknown : "PDF 页标签 \(pdfLabel)",
                      printTrack ?? printedPageUnknown].joined(separator: " · "))
        lines.append(link.absoluteString)
        return lines.joined(separator: "\n")
    }

    public static let menuCopySelectedText = "复制选中文本"
    public static func hitsBadgeLoaded(actual: Int, candidate: Int, total: Int) -> String {
        actual == candidate
            ? "命中 \(actual) 页 / 全书 \(total) 页"
            : "命中 \(actual) 页（候选 \(candidate)）/ 全书 \(total) 页"
    }
    public static let copyBibtex = "复制 BibTeX"
    public static let copyAllBibtex = "复制全部书目 BibTeX"
    public static let citationSettingsSection = "引用与检索"
    public static let booksSection = "书目（全部）"
    public static let searchBooksPlaceholder = "按文件名 / 标题 / 作者筛选"
    public static let bookDetailTitle = "书目详情"
    public static let bookDetailOpen = "书目详情"
    public static let metaFieldTitle = "标题"
    public static let metaFieldAuthor = "作者"
    public static let metaFieldVersion = "版本"
    public static let metaFieldLanguage = "语言"
    public static let metaSourceLabel = "元数据来源"
    public static let bookFileFacts = "文件与索引"
    public static let bookFactFileName = "文件名"
    public static let bookFactSize = "大小"
    public static let bookFactPhysicalPages = "物理页"
    public static let bookFactIndexedAt = "索引时间"
    public static let bookFactStatus = "状态"
    public static let bookStatusOK = "正常"
    public static let bookFactUnknown = "未知"
    public static let bookDetailMissing = "书目不存在或索引不可读"
    public static let bibtexNote = "BibTeX 仅含真实存在的字段；缺失字段省略，绝不编造；批量导出时重复键自动加序号"
    public static func bookCoverageFull(pagesWithText: Int, indexedPages: Int) -> String {
        "全文可检索（\(pagesWithText)/\(indexedPages) 页有文字层）"
    }
    public static func bookCoveragePartial(pagesWithText: Int, indexedPages: Int) -> String {
        "部分可检索（\(pagesWithText)/\(indexedPages) 页有文字层）"
    }
    public static let bookCoverageNeedsOCR = "待 OCR（0 页有文字层，整本暂不可检索）"
    public static let bookCoverageUnknown = "无法评估"
    public static let bookCoverageLine = "文字层覆盖"
    public static let bookSaveMeta = "保存到索引"

    // MARK: 无障碍标签（图标按钮；浮层导航条）

    public static let bookDetailInfoHint = "书目详情"
    public static let closePDFButton = "关闭 PDF"
    public static let prevMatchButton = "上一处页内命中"
    public static let nextMatchButton = "下一处页内命中"
    public static let docSearchPrevButton = "上一处本文搜索结果"
    public static let docSearchNextButton = "下一处本文搜索结果"

    public static let clearFilter = "清除过滤"
    public static let filterActiveHint = "正在按此分类过滤下方明细"

    // MARK: 详情栏守卫文案入册（逐字迁移自原硬编码；判定逻辑零改动）

    public static func viewingOriginalPage(_ physicalPage: Int) -> String {
        "正在查看：原件第 \(physicalPage) 物理页（无高亮——命中坐标属于 OCR 文件）"
    }
    public static func viewingOCRPage(_ page: Int) -> String {
        "正在查看：OCR 文件第 \(page) 页（高亮仅在 OCR 页上）"
    }
    public static let pairingDenied = "该 OCR 命中缺少配对信息（OCR 文件/页/指纹缺失），已拒绝显示"

    // MARK: 浮层导航条计数文案入册（打磨；逐字迁移自 ReadingChrome 硬编码）

    public static func docSearchOccurrence(_ current: Int, _ total: Int) -> String {
        "第 \(current)/\(total) \(docSearchHitUnit)"
    }
    public static func pageMatchCounter(_ current: Int, _ total: Int) -> String {
        "命中 \(current)/\(total)"
    }
    public static let importSidecar = "导入 sidecar…"

    // MARK: - Highlights

    public static let menuAddHighlight = "添加高亮"
    public static let menuHighlightYellow = "黄色高亮"
    public static let menuHighlightGreen = "绿色高亮"
    public static let menuHighlightBlue = "蓝色高亮"
    public static let menuHighlightRed = "红色高亮"
    public static let menuAddPageFavorite = "添加到收藏"
    public static let highlightsButton = "我的高亮"
    public static let highlightsPopoverTitle = "本书高亮"
    public static let highlightsEmpty = "本书还没有高亮；在原文里选中文字后右键即可添加"
    public static func highlightsPageLabel(_ page: Int) -> String {
        "第 \(page) 页"
    }
    public static let highlightsNotePlaceholder = "备注（回车保存）"
    public static let highlightsDeleteConfirmTitle = "删除此高亮？"
    public static let highlightsDeleteConfirmMessage = "删除后不可恢复。"
    public static let highlightsUpdated = "已更新"
    public static let highlightsColorAccessibility = "高亮颜色"

    // MARK: - Favorites

    public static let navFavorites = "收藏"
    public static let favoriteBook = "收藏此书"
    public static let favoritePage = "收藏此页"
    public static let favoriteQuote = "收藏此句"
    public static let favoriteSearch = "收藏此检索式"
    public static let favoriteAddedBook = "已收藏此书"
    public static let favoriteAddedPage = "已收藏此页"
    public static let favoriteAddedQuote = "已收藏此句"
    public static let favoriteAddedSearch = "已收藏此检索式"
    public static let favoriteAddFailed = "收藏失败"
    public static let favoritesEmpty = "还没有收藏；在检索结果、每日一句或原文选区菜单里都可以收藏"
    public static let favoritesFilterPlaceholder = "筛选收藏（标题 / 文件 / 内容 / 分类 / 标签）"
    public static let favoritesModeAll = "全部"
    public static let favoritesModeCategories = "分类"
    public static let favoritesModeTags = "标签"
    public static let favoritesUncategorized = "未分类"
    public static let favoritesOrganize = "整理"
    public static let favoritesOrganizeDone = "完成"
    public static let favoritesNewCategoryPlaceholder = "新分类（留空则用所选分类）"
    public static let favoritesCategoryApply = "设为分类"
    public static let favoritesTagsPlaceholder = "加标签（逗号分隔）"
    public static let favoritesTagsApply = "加标签"
    public static let favoritesOpenBook = "打开"
    public static let favoritesJumpToPage = "跳原文"
    public static let favoritesCopyCitation = "复制引注"
    public static let favoritesRerunSearch = "重跑此检索"
    public static let actionDelete = "删除"
    public static func favoritesPageLine(_ page: Int) -> String {
        "第 \(page) 页"
    }

    // MARK: - 智能收藏（动态集合：存条件，打开现算）

    public static let favoriteSearchSmart = "存为智能集合"
    public static let favoriteAddedSmartSearch = "已存为智能集合（打开时按当前库现算）"
    /// 条件摘要（副标题；空条件 = 只按查询串）。
    public static func smartCollectionSummary(_ conditions: String) -> String {
        conditions.isEmpty ? "智能集合（无过滤条件）" : "智能集合 · \(conditions)"
    }
    public static func smartCollectionCondAuthor(_ a: String) -> String { "作者含 \(a)" }
    public static func smartCollectionCondVersion(_ v: String) -> String { "版本含 \(v)" }
    public static func smartCollectionCondLanguage(_ l: String) -> String { "语言 \(l)" }
    public static let smartCollectionCondPaper = "仅论文"
    public static let smartCollectionCondBook = "仅著作"
    /// 表格圈选错误（非 UI 文案面也走 L10n——l10n 门零硬编码）。
    public static let tableCaptureRenderFailed = "页位图渲染失败"
    public static let tableCaptureNoContent = "圈内无可识别内容"

    // MARK: - 表格圈选→拷贝 TSV

    public static let tableCopyAction = "拷贝表格 TSV"
    public static func tableCopiedTextLayer(_ rows: Int) -> String {
        "已拷贝表格 TSV（\(rows) 行，来源：文字层）"
    }
    public static let tableCopiedImageFallback = "已拷贝识别文本（图像识别：无表格结构，未做列对齐）"
    public static let tableCopyFailed = "表格识别失败：圈内无可识别内容"
    public static let tableImageFallbackAction = "识别本页文本（图像识别）"

    // MARK: - 深链定位（open / collection）

    public static let deepLinkBookMissing = "深链指向的书不在库中"
    public static let deepLinkPageMissing = "深链指向的页不在该书中"
    public static let deepLinkCollectionMissing = "深链指向的收藏行不在了"
    /// open 深链 hl 指向的批注行不在（显式提示不静默）。
    public static let deepLinkHighlightMissing = "深链指向的批注行不在了"

    // MARK: - 前端批（高亮导出 / 划词翻译 / TTS / 缩略图栏）

    public static let highlightsExportButton = "导出 Markdown"
    public static let highlightsExportFailed = "导出失败"
    public static func translatePromptZH(_ text: String) -> String {
        "将以下文本翻译为中文：\n\(text)"
    }
    public static func translatePromptEN(_ text: String) -> String {
        "将以下文本翻译为英文：\n\(text)"
    }
    public static let ttsSpeak = "朗读此页"
    public static let ttsStop = "停止"
    public static let ttsSpeaking = "朗读中…"
    public static let thumbnailsToggle = "缩略图"

    // MARK: - 阅读功能（目录侧栏/常驻阅读位置/双页对开）

    public static let outlineToggle = "目录"
    public static let outlineEmptyLabel = "（无标题）"
    /// 自动目录回退：侧栏小字标注来源（原生书签书不显示）。
    public static let outlineAutoGenerated = "自动目录"

    public static let twoPageEnter = "双页对开"
    public static let twoPageExit = "单页连续"
    public static let highlightsStaleSnippet = "原文本已变化"
    public static func highlightsExportFileName(_ title: String) -> String {
        "\(title)-高亮.md"
    }
    public static let aiCitationStaleSuffix = "（出处已失效）"

    // MARK: - 阅读增强（历史回跳/锁定锚点/概览弹窗）

    public static let historyBack = "返回上一位置（⌘[）"
    public static let historyForward = "前进（⌘]）"
    public static let historyLockPosition = "锁定当前位置"
    public static let historyUnlockPosition = "取消锁定"
    public static func anchorBadge(_ page: Int) -> String {
        "锚点 P\(page)"
    }
    public static let overviewToggle = "概览（⌘O）"
    public static let overviewTitle = "页面概览"

    // MARK: - Smart Jump（引文接线；纯字符串）

    public static let citationNotFound = "库内未找到该引文对应文献"

    // MARK: - 批（纯字符串）

    public static let styleGroupChinese = "中文"
    public static let styleGroupEnglish = "英文国际"
    public static let styleGroupOther = "其他"
    public static func otherVersions(_ count: Int) -> String {
        "另有 \(count) 个版本"
    }
    public static let chooseVersionTitle = "选择版本"
    public static let highlightAction = "高亮"
    public static let underlineAction = "下划线"
    public static let changeToUnderline = "改为下划线"
    public static let changeToHighlight = "改为高亮"

    // MARK: - 批注体验批（侧边批注面板/AI 纳入批注）

    /// 工具条批注入口 + 侧栏可访问性标签。
    public static let annotationsToggle = "批注"
    public static let annotationsSidebarEmpty = "本书暂无批注"
    /// 快速批注输入框占位：有选区 = 锚选区，无选区 = 整页批注。
    public static let annotationsQuickPlaceholder = "就此选段批注，回车保存…"
    /// 条目来源/形态标记。
    public static let annotationsPageNoteBadge = "整页批注"
    public static let annotationsSourceOriginal = "原件视图"
    public static let annotationsSourceOCR = "OCR 视图"
    public static func annotationsCount(_ count: Int) -> String {
        "\(count) 条批注"
    }
    /// 侧栏条目备注编辑占位。
    public static let annotationsNotePlaceholder = "备注（回车保存）"
    /// 写入失败提示（store 缺失 / 页码未落地均不静默）。
    public static let annotationsStoreUnavailable = "批注库不可用，无法保存"
    public static let annotationsPageUnavailable = "页码未落地，无法整页批注"
    public static let annotationsSaved = "已保存"
    /// AI 回答存为批注按钮与回执。
    public static let annotationSaveAIAnswer = "存为批注"
    public static let annotationAISaved = "回答已存为批注"
    public static let annotationAIEmpty = "没有可保存的回答内容"

    //── 读后出口批（摘录板 总列表+删除撤销 每日回顾 批量导出）──

    //批注区（侧栏 + 三模式壳）
    public static let navExcerpts = "批注"
    public static let excerptModeBoard = "摘录板"
    public static let excerptModeList = "总列表"
    public static let excerptModeReview = "每日回顾"
    public static let annotationExportOpen = "导出…"
    public static let excerptUnknownSource = "未知来源"
    public static let excerptLoadMore = "加载更多"
    public static func annotationLoadedTotal(_ loaded: Int, _ total: Int) -> String {
        "已加载 \(loaded) / 共 \(total) 条"
    }
    public static let annotationsLibraryEmpty = "全库暂无批注"

    //删除撤销 toast
    public static let annotationDeletedToast = "已删除批注"
    public static let annotationUndoButton = "撤销"

    //每日回顾
    public static let reviewPresetYesterday = "昨日"
    public static let reviewPresetLast7 = "近7日"
    public static let reviewPresetLast30 = "近30日"
    public static let reviewPresetCustom = "自定义"
    public static let reviewCustomStart = "开始日期"
    public static let reviewCustomEnd = "结束日期"
    public static let reviewEmptyYesterday = "昨日无批注"
    public static let reviewEmptyRange = "所选区间无批注"

    //批量导出
    public static let annotationExportTitle = "批量导出批注与引注"
    public static let annotationExportAnnotationsMD = "批注 Markdown（每书一文件）"
    public static let annotationExportAnnotationsCSV = "批注 CSV（全库单文件）"
    /// 批注导出补缺两格式（默认关，不破旧调用）。
    public static let annotationExportAnnotationsHTML = "批注 HTML（全库单文件）"
    public static let annotationExportAnnotationsTXT = "批注 TXT（全库单文件）"
    public static let annotationExportCitationsMD = "引注 Markdown"
    public static let annotationExportCitationsCSV = "引注 CSV"
    public static let annotationExportStart = "开始导出"
    public static let annotationExportCancel = "取消导出"
    public static func annotationExportProgressLine(_ done: Int, _ total: Int, _ failed: Int) -> String {
        "已处理 \(done) / 共 \(total) 本书（失败 \(failed)）"
    }
    public static func annotationExportCurrentBook(_ book: String) -> String {
        "正在导出：\(book)"
    }
    public static let annotationExportDirectoryHint = "导出目录（在书库页「更改导出目录」可改）"
    public static let annotationExportResumeHint = "检测到未完成的导出：续跑将跳过已完成书目，从失败/未处理处继续"
    public static let annotationExportResume = "续跑上次目录"
    public static func annotationExportDoneLine(_ files: Int, _ rows: Int) -> String {
        "完成：\(files) 个文件，\(rows) 条批注记录"
    }
    public static func annotationExportCancelledLine(_ files: Int) -> String {
        "已取消：已写 \(files) 个文件保留，同目录续跑可补齐"
    }
    public static let annotationExportFailedBooks = "失败书目："
    public static let annotationExportStoreUnavailable = "批注库不可用，无法导出"
    public static let annotationExportAllFailed = "导出失败：全部书目处理失败，详见失败书目列表"

    //── 阅读器批（单字符 Marks 会话恢复 快照窗 f 键
    //角标 对照工作台）——五件全部新文案一键区，照 惯例 ──

    //marks（armed 提示与回执；未命中如实提示不静默）
    public static let marksArmSet = "标记字母…（小写本书 · 大写全库）"
    public static let marksArmJump = "跳转到…（字母）"
    public static func markSetDone(_ symbol: String) -> String {
        "已设标记 \(symbol)"
    }
    public static let markNotFound = "无此标记"
    public static let markTargetMissing = "标记指向的书不在当前库"
    public static let marksStoreUnavailable = "批注库不可用，标记功能不可用"

    //follow（角标＋轮换降级处理横幅）
    public static let followNoCandidates = "本页无引文候选"
    public static func followBanner(total: Int, current: Int) -> String {
        "候选 \(current)/\(total) ◀▶ 轮换 · 回车选定 · ESC 取消"
    }

    //快照窗（选区操作条第四钮＋托盘）
    public static let snapshotAction = "快照"
    public static func snapshotWindowTitle(_ title: String, _ page: Int) -> String {
        "\(title) · P\(page)"
    }
    public static let snapshotRenderFailed = "快照渲染失败（选区或页面不可用）"
    public static let snapshotTrayTitle = "快照窗"
    public static let snapshotTrayEmpty = "无快照窗"
    public static let snapshotTrayRaise = "前置"

    public static func readingProgressBadge(_ read: Int, _ total: Int, _ percent: Int) -> String {
        "已读 P\(read)/\(total)（\(percent)%）"
    }
    public static let snapshotCloseAll = "全部关闭"
    public static func snapshotTrayCount(_ count: Int) -> String {
        "\(count) 个快照窗"
    }

    //对照工作台（搜索分组版本行入口）
    public static let workbenchButton = "对照"
    public static let workbenchCompareHint = "与组内选中版本开对照工作台"
    public static let workbenchWindowTitle = "对照工作台"
    public static let workbenchLinkedHint = "滚动联动：主视图 → 对照视图（单向）"
    public static let workbenchPrimaryBadge = "主"
    public static let workbenchSecondaryBadge = "对照"
    public static let workbenchSelfCompareDenied = "同一版本不能自对照"
    public static let workbenchUnavailable = "对照工作台不可用（库未开或书缺失）"

    //会话恢复（还原失败一次显式提示，不阻塞启动）
    public static let sessionRestoreUnavailable = "上次会话还原失败（书目缺失或库不可用），已跳过"

    // 烧录导出（书详情导出菜单；导出=副本，原件永不写）
    public static let burnExportEntry = "导出含批注的 PDF 副本…"
    public static func burnExportFailed(_ reason: String) -> String { "导出失败：\(reason)" }
    public static func burnExportDoneWithCount(_ name: String, applied: Int, skipped: Int) -> String {
        "已导出副本：\(name)（原件未改动；高亮/下划线 \(applied)，跳过 \(skipped)）"
    }
    public static let burnExportOriginalMissing = "本机无该书原件，无法导出"
    public static let burnExportNote = "导出 = 副本出口（-annotated 后缀，绝不覆盖既有文件）；原书原件与自有批注库都不改动。"

    // 前置页检索屏蔽（默认关；查询后过滤）
    public static let frontMatterToggle = "跳过目录/版权等前置页"
    public static func frontMatterBlockedCount(_ n: Int) -> String { "已屏蔽前置页命中 \(n) 页" }
    public static func frontMatterZeroHitHint(_ n: Int) -> String { "有 \(n) 页命中位于前置页，关闭「跳过前置页」可见" }
    public static let bodyStartFieldLabel = "正文起始物理页"
    public static let bodyStartFieldPlaceholder = "如 15（留空 = 未设置）"
    public static let bodyStartFieldHint = "目录/版权/摘要等前置页的检索命中可被「跳过前置页」屏蔽；正文第一页填这里。"
    public static let bodyStartSaved = "正文起始页已保存"
    public static let bodyStartCleared = "正文起始页已清除"
    public static let bodyStartInvalid = "页码须为 ≥1 的整数"
}
