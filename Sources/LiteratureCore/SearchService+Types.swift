import Foundation

// MARK: - Search over the index (types & diagnostics)

public struct SearchHit: Equatable, Hashable {
    public struct TermMatch: Equatable, Hashable {
        public var term: String                 // normalized term actually matched
        public var displayTerm: String          // the substring of the original text (verbatim)
        public var originalUTF16Range: Range<Int>

        public init(term: String, displayTerm: String, originalUTF16Range: Range<Int>) {
            self.term = term
            self.displayTerm = displayTerm
            self.originalUTF16Range = originalUTF16Range
        }
    }

    public var bookID: String
    public var filePath: String                 // real (resolved) path of the ORIGINAL pdf at index time
    public var fileName: String
    public var fingerprint: String              // content the page came from (ORIGINAL file)
    public var physicalPage: Int                // 1-based physical page of the ORIGINAL pdf
    public var pageLabel: String?               // nil = unknown
    public var printedPage: Int?                // nil = unknown (not guessed)
    public var pageCount: Int
    public var title: String?                   // nil = unknown
    public var author: String?                  // nil = unknown
    public var version: String?                 // nil = unknown
    public var language: String?                // nil = unknown
    public var matches: [TermMatch]             // ALL occurrences on the page
    public var snippet: String                  // from the page's stored text, verbatim
    public var source: String                   // "native" | "ocr"
    public var ocrFilePath: String?             // paired OCR pdf (nil = native hit)
    public var ocrPage: Int?                    // physical page inside the OCR pdf
    public var ocrFingerprint: String?          // OCR file content the text came from

    public init(bookID: String, filePath: String, fileName: String, fingerprint: String,
                physicalPage: Int, pageLabel: String?, printedPage: Int?, pageCount: Int,
                title: String?, author: String?, version: String?, language: String?,
                matches: [TermMatch], snippet: String,
                source: String = "native", ocrFilePath: String? = nil,
                ocrPage: Int? = nil, ocrFingerprint: String? = nil) {
        self.bookID = bookID
        self.filePath = filePath
        self.fileName = fileName
        self.fingerprint = fingerprint
        self.physicalPage = physicalPage
        self.pageLabel = pageLabel
        self.printedPage = printedPage
        self.pageCount = pageCount
        self.title = title
        self.author = author
        self.version = version
        self.language = language
        self.matches = matches
        self.snippet = snippet
        self.source = source
        self.ocrFilePath = ocrFilePath
        self.ocrPage = ocrPage
        self.ocrFingerprint = ocrFingerprint
    }
}

/// Metadata filters. Positive filters NEVER match unknown (nil) fields —
/// "unknown" is not silently treated as a match.
public struct SearchFilter: Equatable {
    public var authorContains: String?
    public var versionContains: String?
    public var languageEquals: String?
    /// Restricts the search to one book (used by "load all hits of this book").
    /// Positive filter: only exact bookID matches survive.
    public var bookIDEquals: String?
    /// Source-domain filter (selectable 论文/书籍):
    /// "book" keeps hits from the 书 library root, "paper" from the 论文 root.
    public var sourceDomain: String?
    /// 工具书开关：默认 false 不含工具书；不并入 isActive——纯放行开关，无字段过滤义。
    public var includeToolBooks: Bool = false

    public init(authorContains: String? = nil, versionContains: String? = nil,
                languageEquals: String? = nil, bookIDEquals: String? = nil,
                sourceDomain: String? = nil, includeToolBooks: Bool = false) {
        self.authorContains = authorContains
        self.versionContains = versionContains
        self.languageEquals = languageEquals
        self.bookIDEquals = bookIDEquals
        self.sourceDomain = sourceDomain
        self.includeToolBooks = includeToolBooks
    }

    public var isActive: Bool {
        authorContains != nil || versionContains != nil || languageEquals != nil || bookIDEquals != nil || sourceDomain != nil
    }

    public static func domain(ofPath path: String) -> String {
        let folders = ContentCategoryFolders.current
        if contentCategoryPathMatches(path, folders.papers) { return "paper" }
        return "book"
    }

    func allows(_ hit: SearchHit) -> Bool {
        if let needle = authorContains {
            guard let author = hit.author, author.localizedCaseInsensitiveContains(needle) else { return false }
        }
        if let needle = versionContains {
            guard let version = hit.version, version.localizedCaseInsensitiveContains(needle) else { return false }
        }
        if let lang = languageEquals {
            guard let hitLanguage = hit.language, hitLanguage.caseInsensitiveCompare(lang) == .orderedSame else { return false }
        }
        if let bookID = bookIDEquals {
            guard hit.bookID == bookID else { return false }
        }
        if let domain = sourceDomain {
            guard Self.domain(ofPath: hit.filePath) == domain else { return false }
        }
        return true
    }
}

/// 书级工具书过滤（probe 处调用；与 filter.allows 语义分立——
/// 本判定不依赖 isActive，纯类别放行开关）。
func toolbookExcluded(category: String, filter: SearchFilter?) -> Bool {
    category == ContentCategory.toolbook.rawValue && !(filter?.includeToolBooks ?? false)
}

public struct SearchOptions {
    public var limit: Int
    public var filter: SearchFilter?
    /// Per-book page quota for the returned slice. When set (e.g. 10), the
    /// slice is filled ROUND-ROBIN across books (page 1 of each book, then
    /// page 2 of each book, ...) so high-frequency terms surface many books
    /// instead of letting one book fill the whole window. `totalPageMatches`
    /// and `truncated` still describe the UNQUOTED total. nil = legacy flat
    /// top-N behavior.
    public var perBookLimit: Int?

    public init(limit: Int = 100, filter: SearchFilter? = nil, perBookLimit: Int? = nil) {
        self.limit = max(1, limit)
        self.filter = filter
        self.perBookLimit = perBookLimit
    }
}

public struct SearchResult: Equatable {
    public var hits: [SearchHit]
    /// Pages matching (after policy re-check + filter) before the limit cut.
    public var totalPageMatches: Int
    /// True when totalPageMatches exceeded options.limit.
    public var truncated: Bool
    /// Non-nil EXACTLY when zero pages matched: per-book honest reason
    /// (no text layer / term not matched / excluded by policy / not
    /// assessable). Never claims OCR has been performed.
    public var zeroHitExplanation: ZeroHitExplanation?
    public var countCaliber: CountCaliber

    public init(hits: [SearchHit], totalPageMatches: Int, truncated: Bool,
                zeroHitExplanation: ZeroHitExplanation? = nil,
                countCaliber: CountCaliber = .characterLevel) {
        self.hits = hits
        self.totalPageMatches = totalPageMatches
        self.truncated = truncated
        self.zeroHitExplanation = zeroHitExplanation
        self.countCaliber = countCaliber
    }
}

public enum CountCaliber: Equatable {
    case characterLevel
    case wordLevel
}

public enum SearchError: Error, Equatable, CustomStringConvertible {
    case emptyQuery
    case description(String)
    public var description: String {
        switch self {
        case .emptyQuery: return "empty query"
        case .description(let m): return m
        }
    }
    public static func == (a: SearchError, b: SearchError) -> Bool { "\(a)" == "\(b)" }
}

// MARK: - 分相计时探针（默认关；输出一律走 stderr，stdout 零改动）

public enum SearchPhaseTiming {
    /// CLI --phase-timing 进程内置位（环境变量等效；测试可直接控制）。
    public static var forced = false

    public static var isActive: Bool {
        forced || ProcessInfo.processInfo.environment["LITERATURESEARCH_PHASE_TIMING"] == "1"
    }

    /// 最后一次 searchDetailed 的四相记录（测试/调试面板读取；stderr 之外
    public struct Record: Equatable {
        public var queryMs: Double = 0
        public var materializeMs: Double = 0
        public var verifyMs: Double = 0
        public var candidates: Int = 0
        public var pagesLoaded: Int = 0
        public var totalPageMatches: Int = 0
        /// 两阶段物化探针：阶段一轻量扫描的候选行数（不再全量
        /// 物化；理论上＝候选数）。
        public var lightRowsScanned: Int = 0
        /// 性能门探针：全量物化页数。两阶段下恒＝结果切片长度
        /// ＝min(totalPageMatches, limit)（perBookLimit 提前耗尽轮次时更小），
        /// 不会扩大到全部候选集。
        public var pagesFullyMaterialized: Int = 0
        /// 第五相：零命中诊断（explainZeroHit：全书页统计＋逐书归类）。
        /// 零命中查询才走；有命中的查询恒 0（该相不在其路径上）。此相在
        /// 既有四相之后执行，旧探针看不到它——这正是部分慢查询中
        /// 「四相耗时之和明显小于墙钟时间」的原因。
        public var zeroHintMs: Double = 0
    }

    public private(set) static var lastSearchRecord: Record?

    static func emit(_ line: String) {
        guard isActive else { return }
        FileHandle.standardError.write(Data("[phase] \(line)\n".utf8))
    }

    /// 最近一次 emit 的那行：命中的查询在四相当场就 emit 并在第五相处
    /// 追加；零命中的查询要等 explainZeroHit 跑完才 emit 整行（否则第五相
    /// 在同一次调用里后到，找不到可增补的行）。每次 recordSearch 置位/清空，
    /// 跨调用不残留。
    private static var lastEmittedLine: String?

    static func recordSearch(_ record: Record) {
        lastSearchRecord = record
        if record.totalPageMatches == 0 {
            lastEmittedLine = nil
            return
        }
        let line = "search query=\(Self.ms(record.queryMs))ms materialize=\(Self.ms(record.materializeMs))ms " +
            "verify=\(Self.ms(record.verifyMs))ms candidates=\(record.candidates) " +
            "pages=\(record.pagesLoaded) hits=\(record.totalPageMatches)"
        lastEmittedLine = line
        emit(line)
    }

    /// 零命中诊断相收尾（由 zeroHitExplanation /
    /// recordZeroHintSkip 在拿到结果后调用）。本函数只补 zeroHintMs 字段并
    /// 追加同一行；其余字段不动。零命中的查询在 recordSearch 里没 emit，
    /// 故此处按记录重新排版整行（与 recordSearch 同为一行，只多尾部一相）。
    static func recordZeroHint(ms: Double) {
        guard var record = lastSearchRecord else { return }
        record.zeroHintMs = ms
        lastSearchRecord = record
        let line: String
        if let prior = lastEmittedLine {
            line = prior + " zero_hint=\(Self.ms(ms))ms"
        } else {
            line = "search query=\(Self.ms(record.queryMs))ms materialize=\(Self.ms(record.materializeMs))ms " +
                "verify=\(Self.ms(record.verifyMs))ms candidates=\(record.candidates) " +
                "pages=\(record.pagesLoaded) hits=\(record.totalPageMatches) zero_hint=\(Self.ms(ms))ms"
        }
        lastEmittedLine = line
        emit(line)
    }

    static func ms(_ v: Double) -> String { String(format: "%.1f", v) }
}

/// 检索调试面板的数据结构（SearchService 每次查询填 light 计数；
/// 语法查询的语法层再补充 term 级候选数与正则超时标注）。
public struct QueryDiagnostics: Equatable {
    public var normalizedQuery: String = ""
    public var terms: [String] = []
    /// 各 term 的候选页数（语法层填；现行路径只记交集总数）。
    public var termCandidates: [String: Int] = [:]
    /// 交集后候选页数。
    public var intersectionCount: Int = 0
    public var pagesLoaded: Int = 0
    public var totalPageMatches: Int = 0
    public var truncated: Bool = false
    /// 四相耗时（毫秒）。
    public var queryMs: Double = 0
    public var materializeMs: Double = 0
    public var verifyMs: Double = 0
    /// 语法层：正则超时发生过（调试面板如实标注）。
    public var regexTimedOut: Bool = false
    /// 语法层：AST 概要（无语法查询为空串）。
    public var syntaxSummary: String = ""
    /// 语法层：字段-only 且无正则（——页级计 0 如实基准的提示
    /// 判据；diag.terms 是原串分词恒非空，不能作判据）。
    public var fieldOnlyQuery: Bool = false
    public var countCaliber: CountCaliber = .characterLevel
    public var routedTerms: [String: String] = [:]

    public init() {}
}

public struct CitationResolvedTarget: Equatable, Sendable {
    public let bookID: String
    public let filePath: String
    public let fileName: String
    public let pageNumber: Int
    public let title: String?
    public let author: String?
    public let snippet: String

    public init(bookID: String, filePath: String, fileName: String, pageNumber: Int,
                title: String?, author: String?, snippet: String) {
        self.bookID = bookID
        self.filePath = filePath
        self.fileName = fileName
        self.pageNumber = pageNumber
        self.title = title
        self.author = author
        self.snippet = snippet
    }
}

extension IndexStore.PageRow {
    /// Maps a normalized-text range back to a UTF-16 range in the original text
    /// using the stored offset maps.
    func normalizedOriginalRange(normalizedRange: Range<String.Index>) -> Range<Int>? {
        let chars = textNorm
        guard normalizedRange.lowerBound >= chars.startIndex, normalizedRange.upperBound <= chars.endIndex else { return nil }
        let lowerDistance = chars.distance(from: chars.startIndex, to: normalizedRange.lowerBound)
        let upperDistance = chars.distance(from: chars.startIndex, to: normalizedRange.upperBound)
        guard lowerDistance < normStarts.count else { return nil }
        let upperIdx = min(max(upperDistance - 1, 0), normEnds.count - 1)
        return Int(normStarts[lowerDistance])..<Int(normEnds[upperIdx])
    }
}

// MARK: - SearchService 嵌套公开/内部类型

extension SearchService {

    /// Book-level search phase (fast): per-book matching-page counts with book
    /// metadata, policy re-check and metadata filter applied — WITHOUT
    /// materializing page rows. Phase one of the two-phase flow: the overview
    /// lists EVERY matching book; phase two (book-scoped searchDetailed) loads
    /// one book's full hits on demand.
    public struct BookHitSummary: Equatable {
        public let bookID: String
        public let fileName: String
        public let title: String?
        public let author: String?
        public let version: String?
        public let language: String?
        public let pageCount: Int
        public let matchingPages: Int
        /// Pages with a native (original-pdf) text layer — the quality signal
        public let nativeTextPages: Int

        public init(bookID: String, fileName: String, title: String?, author: String?,
                    version: String?, language: String?, pageCount: Int, matchingPages: Int,
                    nativeTextPages: Int) {
            self.bookID = bookID
            self.fileName = fileName
            self.title = title
            self.author = author
            self.version = version
            self.language = language
            self.pageCount = pageCount
            self.matchingPages = matchingPages
            self.nativeTextPages = nativeTextPages
        }
    }

    // MARK: 父子块检索：命中句 → 页/节上下文扩展（只读加法）

    /// 上下文扩展返回结构。prevPage/nextPage nil＝书边界（首页无 prev、
    /// 末页无 next）；sectionLabel nil＝auto_toc 无该书记录（如实「无目录」，
    /// 不猜）。
    public struct PageContext: Equatable {
        public struct PageText: Equatable {
            public let bookID: String
            public let pageNumber: Int            // 1-based physical
            public let label: String?             // nil = unknown
            public let printedPage: Int?          // nil = unknown
            public let text: String               // original（verbatim；不回写任何文件）
            public init(bookID: String, pageNumber: Int, label: String?, printedPage: Int?, text: String) {
                self.bookID = bookID
                self.pageNumber = pageNumber
                self.label = label
                self.printedPage = printedPage
                self.text = text
            }
        }
        public let prevPage: PageText?
        public let page: PageText
        public let nextPage: PageText?
        /// 命中页所在节（auto_toc 中 page ≤ 命中页的最后一个 entry 的
        /// label/level）；无记录为 nil。
        public let sectionLabel: String?
        public let sectionLevel: Int?
    }

    struct SearchCandidateSelection {
        let isFastPath: Bool
        let fastOrderedRowIDs: [Int64]
        let rowIDs: Set<String>?
        let count: Int
    }

    struct NarrowedSearchCandidates {
        let isFastPath: Bool
        let fastOrderedRowIDs: [Int64]
        let regularOrderedRowIDs: [String]
    }

    struct SearchStage1Scan {
        let stage1: [Stage1Hit]
        let lightRows: [IndexStore.LightPageRow]
        let preparedTerms: [PreparedSearchTerm]
        let startedAt: Date
    }

    /// 阶段一轻量命中记录：足够驱动 round-robin 仲裁与最终
    /// SearchHit 组装（书行＋页轻行＋OCR 配对），不携带重文本与坐标 blob。
    struct Stage1Hit {
        let rowID: Int64
        let book: IndexStore.BookRow
        let page: IndexStore.LightPageRow
        let isOCR: Bool
        let ocrPath: String?
        let ocrPage: Int?
        let ocrFingerprint: String?
    }

    struct PreparedSearchTerm {
        let term: String
        let normalizedText: String
        let utf8Bytes: [UInt8]

        init(term: String) {
            self.term = term
            let norm = normalizeForSearch(term)
            self.normalizedText = norm.text
            self.utf8Bytes = Array(norm.text.utf8)
        }
    }
}
