import Foundation

// MARK: - IndexStore 核心数据类型定义（自 IndexStore.swift 拆分）

extension IndexStore {

    public enum StoreError: Error, CustomStringConvertible {
        case description(String)
        public var description: String {
            switch self {
            case .description(let m): return m
            }
        }
        init(_ m: String) { self = .description(m) }
    }

    /// Test hook: force the LIKE fallback even when FTS5 exists.
    public struct Options {
        public var forceFallbackSearch: Bool
        /// 只读副本形态（iOS 端 WebDAV 下载的索引副本专用）。
        /// 打开走 SQLITE_OPEN_READONLY（SQLiteDatabase.readOnlyFlags 既有），
        /// 跳过 WAL/迁移/自愈/meta 写；schema 门禁特化为「读出版本 ==
        /// currentSchemaVersion 才放行」。默认 false = macOS 现行为逐字节
        /// 不变（生产 macOS 路径从不传 true）。
        public var readOnlyReplica: Bool
        /// Full FTS/quick_check and repair are maintenance operations. They are
        /// deliberately opt-in so opening a multi-GB library never blocks the
        /// SwiftUI main thread on a first launch.
        public var performExpensiveSelfHeal: Bool
        /// 允许开库期内建「全书页统计」覆盖索引
        /// `ft.idx_pages_stats`（migrate 链尾一次，索引已在不重建）。默认
        /// false＝App 路径逐字节不变（不让日常启动多一次整表扫描）；显式
        /// 打开时首次建索引需要一次性扫描，后续每次开库 O(1)
        /// 判别。CLI `search` 默认打开＝true（每进程只查一次，见 main 调用
        /// 点）；基准/长测进程可关。理由与范围见 migrateSchemaV14。
        public var allowPageStatsStatsIndex: Bool
        public init(forceFallbackSearch: Bool = false,
                    readOnlyReplica: Bool = false,
                    performExpensiveSelfHeal: Bool = false,
                    allowPageStatsStatsIndex: Bool = false) {
            self.forceFallbackSearch = forceFallbackSearch
            self.readOnlyReplica = readOnlyReplica
            self.performExpensiveSelfHeal = performExpensiveSelfHeal
            self.allowPageStatsStatsIndex = allowPageStatsStatsIndex
        }
    }

    public enum SearchMode: String {
        case fts5Bigram = "fts5-bigram"
        case fts5Trigram = "fts5-trigram"
        case likeFallback = "like-fallback"
    }

    public struct BookRow {
        public var id: String
        public var realPath: String
        public var rootPath: String
        public var relPath: String
        public var fileName: String
        public var title: String?      // nil = unknown
        public var author: String?     // nil = unknown
        public var version: String?    // nil = unknown
        public var language: String?   // nil = unknown (never detected/guessed)
        public var metaSource: String? // nil | "manual" | "sidecar"
        public var firstFingerprint: String
        public var fingerprint: String
        public var fileSize: Int64
        public var mtime: Double
        public var pageCount: Int
        public var status: String      // "ok" | "error"
        public var error: String?
        public var indexedAt: Double
        /// memberwise 默认值保既有调用点（init 末位带默认值，不破坏现有构造调用）
        public var contentCategory: String = ""
    }

    final class LazyOffsets: @unchecked Sendable {
        let startsBlob: Data
        let endsBlob: Data
        private var cachedStarts: [Int32]?
        private var cachedEnds: [Int32]?

        init(startsBlob: Data, endsBlob: Data) {
            self.startsBlob = startsBlob
            self.endsBlob = endsBlob
        }

        func starts() -> [Int32] {
            if let c = cachedStarts { return c }
            let arr = Self.int32Array(from: startsBlob)
            cachedStarts = arr
            return arr
        }

        func ends() -> [Int32] {
            if let c = cachedEnds { return c }
            let arr = Self.int32Array(from: endsBlob)
            cachedEnds = arr
            return arr
        }

        private static func int32Array(from data: Data) -> [Int32] {
            guard data.count % 4 == 0 else { return [] }
            var out: [Int32] = []
            out.reserveCapacity(data.count / 4)
            data.withUnsafeBytes { raw in
                for i in stride(from: 0, to: raw.count, by: 4) {
                    out.append(raw.loadUnaligned(fromByteOffset: i, as: Int32.self).littleEndian)
                }
            }
            return out
        }
    }

    public struct PageRow {
        public var bookID: String
        public var pageNumber: Int          // 1-based physical
        public var label: String?           // nil = unknown (not guessed)
        public var printedPage: Int?        // nil = unknown (not guessed)
        public var textOriginal: String
        public var textNorm: String
        private var lazyOffsets: LazyOffsets?
        private var _explicitStarts: [Int32]?
        private var _explicitEnds: [Int32]?

        public var normStarts: [Int32] {
            get {
                if let s = _explicitStarts { return s }
                if let lazy = lazyOffsets { return lazy.starts() }
                return []
            }
            set {
                _explicitStarts = newValue
                lazyOffsets = nil
            }
        }

        public var normEnds: [Int32] {
            get {
                if let e = _explicitEnds { return e }
                if let lazy = lazyOffsets { return lazy.ends() }
                return []
            }
            set {
                _explicitEnds = newValue
                lazyOffsets = nil
            }
        }

        public init(bookID: String, pageNumber: Int, label: String? = nil, printedPage: Int? = nil,
                    textOriginal: String, textNorm: String,
                    normStarts: [Int32], normEnds: [Int32]) {
            self.bookID = bookID
            self.pageNumber = pageNumber
            self.label = label
            self.printedPage = printedPage
            self.textOriginal = textOriginal
            self.textNorm = textNorm
            self._explicitStarts = normStarts
            self._explicitEnds = normEnds
            self.lazyOffsets = nil
        }

        public init(bookID: String, pageNumber: Int, label: String? = nil, printedPage: Int? = nil,
                    textOriginal: String, textNorm: String,
                    normStartsBlob: Data, normEndsBlob: Data) {
            self.bookID = bookID
            self.pageNumber = pageNumber
            self.label = label
            self.printedPage = printedPage
            self.textOriginal = textOriginal
            self.textNorm = textNorm
            self._explicitStarts = nil
            self._explicitEnds = nil
            self.lazyOffsets = LazyOffsets(startsBlob: normStartsBlob, endsBlob: normEndsBlob)
        }
    }

    public struct OCRBookRow: Equatable, Sendable {
        public var bookID: String
        public var ocrRealPath: String
        public var ocrFingerprint: String
        public var mappingKind: String   // "same-page-verified" | "explicit"
        public var createdAt: Double

        public init(bookID: String, ocrRealPath: String, ocrFingerprint: String,
                    mappingKind: String, createdAt: Double) {
            self.bookID = bookID
            self.ocrRealPath = ocrRealPath
            self.ocrFingerprint = ocrFingerprint
            self.mappingKind = mappingKind
            self.createdAt = createdAt
        }
    }

    /// One page's OCR text, already mapped to the ORIGINAL physical page.
    public struct OCRPageTextUpdate: Equatable, Sendable {
        public var originalPage: Int
        public var ocrPage: Int
        public var textOriginal: String
        public var textNorm: String
        public var normStarts: [Int32]
        public var normEnds: [Int32]

        public init(originalPage: Int, ocrPage: Int, textOriginal: String, textNorm: String,
                    normStarts: [Int32], normEnds: [Int32]) {
            self.originalPage = originalPage
            self.ocrPage = ocrPage
            self.textOriginal = textOriginal
            self.textNorm = textNorm
            self.normStarts = normStarts
            self.normEnds = normEnds
        }
    }

    /// Everything search/UI needs to know about a book's OCR pairing.
    public struct OCRPairingInfo: Equatable, Sendable {
        public var ocrRealPath: String
        public var ocrFingerprint: String
        public var mappingKind: String
        public var ocrPages: [Int: Int]       // original physical page -> ocr physical page
        public var ocrSourcedPages: Set<Int>  // original pages whose stored text is OCR-derived
    }

    // MARK: Coverage statistics (indexed / no-text awaiting-OCR / error / ...)

    public struct CoverageStats: Equatable {
        public var booksOK: Int
        public var booksError: Int
        public var pages: Int
        public var pagesWithoutText: Int   // indexed but no extractable text; OCR is NOT performed
    }

    /// 补建 `ft.idx_pages_stats` 的结果（刷新批收尾顺带建；面板一行显示）。
    public struct PageStatsIndexResult: Equatable, Sendable {
        public enum Outcome: String, Equatable, Sendable {
            case built
            /// 已存在——`CREATE INDEX IF NOT EXISTS` 判别，O(1)。
            case alreadyPresent
            /// 无处置建：pages 表尚不存在（空库），或只读副本句柄写不了。
            case skipped
            /// 建失败（message 带 SQLite 错误原文）。
            case failed
        }

        public let outcome: Outcome
        /// 失败原文（outcome == .failed 时非 nil）；其余为 nil。
        public let message: String?
        public let seconds: Double

        public var isFailure: Bool { outcome == .failed }
    }

    public struct LightPageRow: Sendable {
        public let rowID: Int64
        public let bookID: String
        public let pageNumber: Int
        public let label: String?
        public let printedPage: Int?
        public let textNorm: String

        public init(rowID: Int64, bookID: String, pageNumber: Int, label: String?, printedPage: Int?, textNorm: String) {
            self.rowID = rowID
            self.bookID = bookID
            self.pageNumber = pageNumber
            self.label = label
            self.printedPage = printedPage
            self.textNorm = textNorm
        }
    }

    public struct QuoteCandidatePage: Sendable {
        public var bookID: String
        public var fileName: String
        public var pageNumber: Int
        public var textOriginal: String
        public var textNorm: String
        public var rootPath: String

        public init(bookID: String, fileName: String, pageNumber: Int, textOriginal: String, textNorm: String, rootPath: String = "") {
            self.bookID = bookID
            self.fileName = fileName
            self.pageNumber = pageNumber
            self.rootPath = rootPath
            self.textOriginal = textOriginal
            self.textNorm = textNorm
        }
    }
}
