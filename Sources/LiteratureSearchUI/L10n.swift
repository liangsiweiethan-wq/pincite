import Foundation

/// UI strings (zh-CN) kept in one table, deliberately separated from any
/// explanatory text returned by the core. The UI never embeds conclusions
/// about model identity — the model name shown is exactly what the user
/// configured, or "未配置". Lives in the importable UI-logic module so both
/// the app and the synthetic test suite share the exact same strings.
/// 注：本文件禁 import LiteratureCore——iOS 单模块直编形态下 UI 与 Core 源
/// 并入同一 target（iOSCompileGate 基准），同模块互 import 即挂 iOS 门。
public enum L10n {
    public static let appTitle = "PinCite"
    public static let chooseFolder = "选择文献目录…"
    public static let startIndexing = "开始索引"
    public static let cancelIndexing = "取消索引"
    public static let indexingStatus = "索引中…"
    public static let searchPlaceholder = "搜索（支持中文子串与英文，空格分隔多个关键词）"
    public static let search = "搜索"
    public static let history = "搜索历史"

    public static let labelUnknown = "页码标签未知"
    public static let printedPageUnknown = "印刷页码未知"

    public static let aiSection = "AI 助手（可选，默认未配置）"
    public static let aiServiceURL = "服务地址"
    public static let aiModel = "模型标识（由你填写）"
    public static let aiAPIKey = "API 密钥（仅保存在内存，不落盘）"
    public static let aiConfigure = "保存配置"
    public static let aiUnconfigured = "AI 未配置：不会发出任何网络请求"
    public static let aiConfirmSend = "确认发送（仅此一次）"
    public static let aiCancelSend = "取消"
    public static let aiPreviewTitle = "将要发送的内容预览"

    public static let staleReference = "原件内容已变化（指纹不匹配），已拒绝打开。若这是 App 升级后首次出现，请重启 App 重试；仍失败则对该书重新索引一次"
    public static let zeroRequestsNote = "未确认时不发出任何请求"

    // MARK: AI 配置探活（入册：探活 prompt 原为视图内硬编码，收进 L10n）

    public static let aiProfilesProbePrompt = "请回复：连通正常"

    // MARK: 三栏导航（前端重构；纯字符串——本文件被 iOS/watch/Widget target 直接编译）

    public static let navSearch = "检索"
    public static let navHistory = "历史"
    public static let navCoverage = "覆盖"
    public static let navLibrary = "书库与导入"
    public static let navMenu = "导航"
    public static let focusSearch = "聚焦搜索"
    public static let closeDetail = "关闭详情"

    // MARK: 三栏外壳（列宽不联动 + 三栏独立收起）

    public static let columnSidebarTooltip = "侧栏（⌘1）"
    public static let columnResultsTooltip = "结果列表（⌘2）"
    public static let columnDetailTooltip = "原文栏（⌘3）"
    public static let columnDividerAccessibility = "栏宽分隔条（拖动调宽，双击复位）"

    // MARK: AI 升级（PaperQA2 式综合 / 快捷指令模板）

    public static let quickTranslateZH = "翻译为中文"
    public static let quickTranslateEN = "翻译为英文"
    public static let quickSummarize = "总结此片段"
    public static let quickExplain = "解释此片段"
    public static let addToSynthesis = "加入综合证据"
    public static let synthesisButton = "综合所选证据"
    public static let synthesisNeedsTwo = "综合至少需要 2 条证据"
    // AI 可取消 + 过程折叠
    public static let aiStopGenerating = "停止"
    public static let aiSendCancelled = "已停止：可直接重新发送"
    public static let aiAlreadySending = "已有请求进行中：请先停止或等待完成"
    public static func synthesisEvidenceCollapsed(_ count: Int) -> String {
        "证据列表（共 \(count) 条，展开逐条查看）"
    }
    public static let synthesisEvidenceExpanded = "收起证据列表"
    public static let detailPlaceholder = "在左侧结果中选择一条命中查看原文（只读；OCR 命中默认显示 OCR 页）"
    public static let detailPlaceholderEmpty = "尚无选中结果"

    // MARK: 空态引导（三步开始）

    public static let onboardingTitle = "三步开始检索"
    public static let onboardingStep1 = "选择文献目录"
    public static let onboardingStep1Hint = "选择存放 PDF 的文件夹；不会扫描未选择的目录"
    public static let onboardingStep2 = "建立索引"
    public static let onboardingStep2Hint = "提取文字层并建立全文索引；只写索引库，不改动原件"
    public static let onboardingStep3 = "输入一个词，回车"
    public static let onboardingStep3Hint = "检索框在上方；零命中时会逐书说明原因"

    // MARK: 检索页

    public static let recentSearches = "最近检索"
    public static let filterLabel = "筛选"
    public static let filterAuthor = "作者包含"
    public static let filterVersion = "版本包含"
    public static let filterLanguage = "语言"
    public static let filterUnknownNote = "未知字段不参与匹配"
    public static let sourceFilterAll = "来源: 全部"
    public static let domainAll = "类型: 全部"
    public static let domainBook = "著作"
    public static let domainPaper = "论文"
    public static let sourceFilterNative = "来源: 原文"
    public static let sourceFilterOCR = "来源: OCR"
    public static let physicalPageTrack = "物理页"
    public static let printedPageTrack = "印刷页"
    public static let pageLabelTrack = "标签"
    public static let matchCountSuffix = "处"
    public static let pageUnit = "页"
    public static let booksUnit = "本"
    public static let resultSummaryHits = "共命中"
    public static let viewingOriginal = "正在查看原件（只读）"
    public static let askAI = "问 AI"
    public static let addToCompare = "加入对比"
    public static let buildComparePreviews = "生成对比预览"
    public static let compareSectionTitle = "多片段对比（每片段独立确认后发送）"
    public static let aiQuestionPlaceholder = "问题（可空，默认：解释选中片段）"
    public static let metadataNote = "元数据（仅写入索引，不改动原件；未知不猜）"
    public static let metadataOpenButton = "编辑元数据"
    public static let aiSectionTitle = "AI 助手"
    public static let aiSectionExpandHint = "展开后可提问、对比与综合；发送前始终逐次确认"
    public static let focusReadingEnter = "专注阅读"
    public static let focusReadingExit = "退出专注阅读"
    public static let zeroHitCoverageLink = "在「覆盖」页查看全貌"
    public static let historyPageTitle = "检索历史"
    public static let historyLimitNote = "最多保留 20 条"
    public static let clearHistory = "清空历史"
    public static let historyCleared = "已清空"
    public static let historyEmpty = "尚无检索历史"
    public static let coverageSectionTitle = "覆盖统计"
    public static let coverageBooksLine = "已索引书目"
    public static let coveragePagesLine = "页面"
    public static let coverageNoTextLine = "无文本页（未OCR，保持无文本）"
    public static let coverageErrorBooksLine = "错误书目"
    public static let coverageNotBuilt = "尚未建立索引"
    public static let coverageLastRunPrefix = "上次运行："
    public static let coveragePerBookDetail = "分类明细（逐书）"

    // MARK: 视觉打磨补充（纯字符串常量，供空态构图复用）

    public static let emptySearchTitle = "检索你的文献库"
    public static let emptySearchDetail = "支持中文子串与英文，空格分隔多个关键词；零命中时会逐书说明原因"
    public static let historyEmptyDetail = "执行一次检索后，这里会自动记录最近 20 条"
    public static let onboardingWelcome = "一个安静的文献检索工具：只读检索，不改动原件"

    // MARK: 检索反馈（纯字符串）

    public static let searchingStatus = "检索中…"
    public static let pdfLoading = "正在打开原文…"

    // MARK: 结果列表

    public static let collapseAll = "收合全部"
    public static func hitsBadgeCollapsed(actual: Int, total: Int) -> String {
        "命中 \(actual) 页 / 全书 \(total) 页"
    }

    // MARK: 浮层导航条（纯字符串）

    public static let showReadingChrome = "显示阅读工具栏"
    public static let shortcutPrevMatch = "⇧⌘G"
    public static let shortcutNextMatch = "⌘G"

    // MARK: AI 面板（纯字符串）

    public static let copyAnswer = "复制回答"

    // MARK: 逐视图打磨与错误恢复（纯字符串）

    public static let zeroHitRetry = "修改关键词"
    public static let indexRetryTitle = "建立索引时出现问题"
    public static let indexRetryButton = "重试建立索引"
    public static let indexRetryNote = "原件未被改动；可重试或更换文献目录"

    // MARK: 每日一句（widget slice；纯字符串；Widget 侧文案随
    // RecentSearches 先例内联在 app/Widget，widget target 不链接 UI 库）

    public static let navQuote = "每日一句"
    public static let quotePreparing = "正在准备今日摘录…"
    public static let quoteEmptyTitle = "今日暂无摘录"
    public static let quoteEmptyDetail = "建立索引后，应用会在后台从文献库抽取当日的法学长句"
    /// 出处行：引注复用 CitationFormatter.bookCitation + 页码（与 CLI 引注串同形）。
    public static func quoteCitation(_ book: String, page: Int) -> String {
        "\(book)，第\(page)页"
    }
    public static let quoteOpenBook = "打开原书此页"
    // 三按钮：翻译 / 解释 / 语法拆解，各走既有 AI 确认门
    // （openGuard → 零 I/O 预览 → 逐次确认发送，未确认前零请求），仅预填 prompt 不同。
    public static let quoteTranslate = "翻译"
    public static let quoteExplain = "解释"
    public static let quoteGrammar = "语法拆解"
    /// 翻译预填 prompt（原文段落由 selection 上下文携带）。
    public static let quoteAITranslatePrompt = "将以下英文段落翻译为中文，保留术语原文："
    /// 解释预填 prompt。
    public static let quoteAIExplainPrompt = "解释以下段落的核心论点与学术背景："
    /// 语法拆解预填 prompt。
    public static let quoteAIGrammarPrompt = "对以下英文段落做语法结构拆解（主句/从句/修饰关系），并给出关键术语释义："
    public static let quoteAlternativesTitle = "备选摘录"
    public static let quoteBookMissing = "该摘录对应的书目或页面已不在索引中，无法打开原书"

    // MARK: 每日卡阅读统计＋整卡朗读（纯字符串）

    public static let dailyStatsTitle = "今日阅读"
    /// 统计行：分钟/翻页次数。分钟基准与 Core DailyCardComposer.minutesText
    /// 同规（<10 保一位小数、≥10 四舍五入取整）——iOS 单模块直编形态下 UI
    /// 不能 import Core，两处按同规各写一份，parity 由合成测试断言固定防漂移。
    public static func dailyStatsLine(minutes: Double, pages: Int) -> String {
        let oneDecimalOrWhole: String
        if minutes >= 10 {
            oneDecimalOrWhole = String(format: "%.0f", minutes.rounded(.toNearestOrAwayFromZero))
        } else {
            let oneDecimal = String(format: "%.1f", minutes)
            oneDecimalOrWhole = oneDecimal.hasSuffix(".0") ? String(oneDecimal.dropLast(2)) : oneDecimal
        }
        return "\(oneDecimalOrWhole) 分钟 · 翻页 \(pages) 次"
    }
    public static let dailyStatsEmpty = "今日暂无阅读记录"
    public static let dailyCardSpeak = "朗读今日卡片"
    public static let dailyCardStop = "停止朗读"

    // MARK: 足迹图例（如实命名：圆点＝翻到即记，不称「已精读」）

    public static let overviewFootprintLegend = "圆点＝已翻到的页"

    // MARK: - AI Chat

    public static let aiClearChat = "清空对话"
    public static let aiCitationNone = "（本次回答未附可核验引用）"
    public static func aiCitationLine(_ fileName: String, _ page: Int) -> String {
        "《\(fileName)》物理页 \(page)"
    }
    public static let aiChatUserBubble = "我的提问"
    public static let aiChatAssistantBubble = "AI 回答"

    // MARK: - 命令面板（纯字符串）

    public static let paletteTitle = "命令面板"
    public static let palettePlaceholder = "输入以过滤命令…"
    public static let paletteEmpty = "无匹配命令"
    public static let paletteCmdFocusSearch = "聚焦搜索"
    public static let paletteCmdFocusReading = "切换专注阅读"
    public static let paletteCmdTheme = "轮换主题（跟随系统 → 墨灰 → 玄青）"
    public static let paletteCmdLibrary = "前往书库与导入"
    public static let paletteCmdCoverage = "前往覆盖统计"
    public static let paletteCmdHistory = "前往检索历史"
    public static let paletteCmdQuote = "前往每日一句"
    public static let paletteCmdFavorites = "前往收藏"

    // AI 配置：任务用途路由显示名（AIProfilesStore.AIPurpose）
    public static let purposeTranslate = "翻译为中文/英文"
    public static let purposeSummarize = "总结此片段"
    public static let purposeExplain = "解释此片段"
    public static let purposeGrammar = "语法拆解"
    public static let purposeDailyQuote = "每日一句解析"
    public static let purposeFreeChat = "自由问答"
    public static let purposeSpeedRead = "四段式速读"

    //MARK: - AI 增强批（端上档／ RCS／ 速读／ 综述自检）

    //端上模型档
    public static let aiProfileOnDeviceName = "设备端（Apple Foundation Models）"
    public static let aiProfileKindLabel = "档案类型"
    public static let aiProfileKindCloud = "云端"
    public static let aiProfileKindOnDevice = "端上"
    public static let aiProfilesOnDeviceBadge = "（端上）"
    public static let aiOnDeviceHealthTitle = "端上模型体检"
    public static let aiOnDevicePrivacyNote = "设备端模型：数据不出本机"
    public static let aiOnDevicePerfNote = "设备端模型响应为数秒级；生成参数仅映射系统框架可表达子集，其余显式忽略"
    public static func aiOnDeviceContextTokens(_ tokens: Int) -> String {
        "上下文窗 \(tokens) tokens"
    }
    public static func aiOnDeviceBlockLine(_ label: String, _ guidance: String) -> String {
        "\(label)：\(guidance)"
    }
    public static func aiDegradeNotice(_ reason: String) -> String {
        "云端不可达（\(reason)）：本次应答已改由设备端模型生成；此前发往云端的请求可能已到达，无法撤回。"
    }

    //RCS 逐块评分
    public static let rcsButton = "逐块评分"
    public static let rcsNeedsSelection = "逐块评分需要至少一条证据：请先在结果上「加入综合证据」"
    public static let rcsCardTitle = "逐块评分结果"
    public static let rcsAllFilteredNote = "全部块低于相关性阈值，未发送综合请求"
    public static func rcsBlockScoreLine(_ index: Int, _ score: Int) -> String {
        "块 \(index) · 评分 \(score)"
    }
    public static let rcsPlanDisclosureTitle = "流程计划"
    public static func rcsParseFailureCount(_ count: Int) -> String {
        "评分响应解析失败 \(count) 块（按 0 分出局）"
    }

    //综述自检（续）
    public static func reviewVerdictSummary(_ total: Int, _ unsupported: Int) -> String {
        "逐断言检查：共 \(total) 条，其中无支撑 \(unsupported) 条"
    }
    public static func reviewRetrievedQueries(_ queries: Int, _ supplemented: Int) -> String {
        "回检索 \(queries) 问，补入证据 \(supplemented) 块"
    }

    //四段式速读
    public static let speedReadButton = "四段速读"
    public static let speedReadNeedsSelection = "四段速读需要至少一条证据：请先在结果上「加入综合证据」"
    public static let speedReadCardTitle = "速读卡"
    public static let speedReadSectionMissing = "模型未给出该段"
    public static func speedReadBudgetDropped(_ count: Int) -> String {
        "已按预算裁剪，截去 \(count) 字符"
    }
    public static let pageUnknownLabel = "页码未知"

    //综述自检
    public static let reviewButton = "综述"
    public static let reviewNeedsSelection = "综述需要至少一条证据：请先在结果上「加入综合证据」"
    public static let reviewCardTitle = "综述自检报告"
    public static let reviewFinalDraftLabel = "最终稿"
    public static let reviewAdopt = "采用"
    public static let reviewDiscard = "弃用"
    public static let reviewAdoptedNote = "已采用（仅写入对话与剪贴板，未写批注库）"
    public static let reviewDiscardedNote = "已弃用"
    public static func reviewRoundLabel(_ round: Int) -> String {
        "第 \(round) 轮"
    }
    public static let reviewCitationNote = "对话引用脚注按你确认的草稿载荷解析；最终稿引用以正文 [n] 标注为准。"
    public static let aiProfilesAdd = "新增"
    public static let aiProfilesDefaultBadge = "（默认）"
    public static let aiProfilesDelete = "删除"
    public static let aiProfilesFieldKey = "API 密钥"
    public static let aiProfilesFieldModel = "模型"
    public static let aiProfilesFieldName = "名称"
    public static let aiProfilesFieldURL = "服务地址（https）"
    public static let aiProfilesFollowDefault = "跟随默认"
    public static let aiProfilesKeyFileMissing = "密钥文件缺失"
    public static let aiProfilesKeyFileOK = "密钥文件在位（权限 600）"
    public static let aiProfilesKeyFilePerms = "密钥文件权限过宽（应 600）"
    public static let aiProfilesKeyFileTitle = "密钥文件"
    public static let aiProfilesKeyMissing = "未配置"
    public static let aiProfilesKeySet = "已配置"
    public static let aiProfilesNewName = "新档案名称"
    public static let aiProfilesRoutingTitle = "按用途路由"
    public static let aiProfilesSaveKey = "保存密钥"
    public static let aiProfilesSectionTitle = "服务档案"
    public static let aiProfilesSetDefault = "设为默认"
    public static let aiProfilesSettingsTitle = "AI 配置"
    public static let aiProfilesTest = "测试连通"
    public static let aiProfilesTestBadURL = "地址无效（需 https）"
    public static let aiProfilesTestFail = "失败"
    public static let aiProfilesTestOK = "连通正常"
    public static let aiProfilesTesting = "测试中…"
    public static let commonDone = "完成"
    public static let aiProfileInvalidURLError = "baseURL 无效（需 https:// 开头）"
    public static let aiProfileKeyMissingError = "API 密钥缺失（Keychain 读取失败）"

    // MARK: - 无障碍走查补缺（VoiceOver 语义标签与状态值）

    /// 版本行主版徽章（勾选圆标）语义。
    public static let versionPrimaryBadge = "主版本"
    /// 引导步骤完成勾语义。
    public static let stepDoneBadge = "已完成"
    /// 收藏条目类型语义（书 / 页 / 检索式）。
    public static let favoriteKindBook = "收藏类型：书"
    public static let favoriteKindPage = "收藏类型：页"
    public static let favoriteKindQuery = "收藏类型：检索式"
    /// 分组展开/收起状态值。
    public static let groupExpandedState = "已展开"
    public static let groupCollapsedState = "已收起"
    /// 版本选中状态值。
    public static let versionSelectedState = "当前显示版本"
    public static let versionUnselectedState = "备选版本"

    //── 检索增强批（语法层 预览 分区 上下文 相似 调试面板）──

    //查询语法帮助（分派基准与字段集如实写明）
    public static let syntaxHelp = "语法：作者: 书名: 语言: 版本: 标签: 来源: 限定字段；值= 精确，值~正则（大小写不敏感，超时1秒按不命中）；\"短语\" 整体匹配；多个词隐式 AND。无以上符号的查询按普通关键词搜索。全角冒号不触发语法。"

    //命中页预览
    public static let previewOpen = "命中页预览"
    public static let previewLoading = "预览加载中…"
    public static let previewEmpty = "无命中页可预览"
    public static let physicalPageShort = "第 "
    public static func previewTruncated(_ shown: Int, _ total: Int) -> String {
        "预览已截断：显示 \(shown) / 共 \(total) 页命中（每书最多 4 页）"
    }

    //书内/全库两级分区
    public static let scopeSectionBook = "当前书内"
    public static let scopeSectionBookEmpty = "当前书内无命中"
    public static func bookScopeCount(_ hits: Int, _ total: Int) -> String {
        "书内命中 \(hits) 行（复核后 \(total) 页）"
    }

    //上下文扩展
    public static let contextToggle = "上下文"
    public static let contextSectionTitle = "页/节上下文"
    public static let contextNoTOC = "无目录"
    public static let contextPrev = "前页"
    public static let contextNext = "后页"
    public static let contextSectionLabel = "所在节"

    //相似文档
    public static let similarBooksTitle = "相似文档"
    public static let similarBooksLoading = "计算中…"
    public static let similarBooksEmpty = "暂无相似文档（倒排索引未建或文本过短）"
    public static func similarScore(_ v: Double) -> String { String(format: "%.3f", v) }

    //检索调试面板（诊断面；无写动作）
    public static let debugPanelEntry = "检索调试"
    public static let debugPanelTitle = "检索调试面板"
    public static let debugPanelLastQuery = "最近一次查询"
    public static let debugPanelQuery = "查询串"
    public static let debugPanelAST = "语法概要"
    public static let debugPanelTermCandidates = "各词候选数"
    public static let debugPanelIntersection = "交集候选页"
    public static let debugPanelPagesLoaded = "物化页数"
    public static let debugPanelTotal = "复核后命中"
    public static let debugPanelPhases = "分相耗时"
    public static let debugPanelTruncated = "已截断"
    public static let debugPanelYes = "是"
    public static let debugPanelNo = "否"
    public static let debugPanelRegexTimeout = "本次查询发生过正则超时（>1.0s 的正则按不命中处理，如实标注）"
    public static let debugPanelNoQuery = "尚未检索（无诊断数据）"
    public static let debugPanelFieldOnlyNote = "字段限定查询：书级过滤命中不产生页级词命中，页级检索计 0 页（如实基准）。"
    public static let debugPanelCountCaliber = "基准"
    public static let countCaliberCharacter = "字符级（CJK/拼音）"
    public static let countCaliberWord = "拉丁词级（整词）"
    public static let countCaliberWordNote = "整词匹配，词内片段（如 copyrights 中的 rights）不计入。"
    public static let debugPanelRoutedTerms = "词项路由"

    // C 线「从检索生成证据」（hybridEvidenceButton/Help，段级向量重排）随 退役
    // App 轻量向量层从 AI 面板移除；三个 hybridNeeds*/NoEvidence 文案随之不再被引用，
    // 键保留不删（历史版本与快照回放可能仍读到），也不新增。

    // MARK: - 检索体验（本节只增键，既有
    // 任何键零改动——l10n-drift-check 验证基准）

    // 输入候选/历史补全条
    public static let completionHint = "选中后回填为检索词"
    public static let completionNavHint = "↑↓ 选择 · Enter 检索 · Esc 收起（* 为前缀建议，按字面检索）"
    public static func completionA11yPrefix(_ query: String) -> String {
        "前缀建议 \(query)，选中后回填为检索词"
    }
    public static func completionA11yHistory(_ query: String, _ hitCount: Int) -> String {
        "历史检索 \(query)，命中 \(hitCount) 页，选中后回填"
    }

    // 「上次选择」锚点行
    public static let anchorRowTitle = "上次选择"
    public static let anchorRowJump = "跳转"
    public static let anchorRowHelp = "回到本查询上一次选中的页面（不计入结果数与排序）"
    public static let anchorRowHint = "跳转到上次选中的页面"
    public static func anchorRowA11y(_ book: String, _ page: Int) -> String {
        "上次选择：\(book) 第 \(page) 页，双击跳转"
    }
}
