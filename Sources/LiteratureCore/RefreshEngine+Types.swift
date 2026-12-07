import Foundation

// MARK: - RefreshEngine 类型定义（自 RefreshEngine.swift 拆分）

extension RefreshEngine {

    public enum Phase: String, Equatable, Sendable {
        case idle
        case backingUp
        case running
        case paused
        case stopped
        case completed
        case completedWithResidue
    }

    public enum BatchKind: String, Sendable {
        case ledger
        case syncRepair = "sync-repair"
    }

    /// 计划内单书（终账行 ↔ 库内书行的配对结果）。
    public struct PlanBook: Equatable, Sendable {
        public let bookID: String
        public let src: String
        public let shaExpect: String?
        public let declaredPages: Int?
        public let fileName: String
        public let title: String?

        /// 展示名（标题缺省回文件名——与书目列表同基准）。
        public var displayName: String { title ?? fileName }

        public init(bookID: String, src: String, shaExpect: String?,
                    declaredPages: Int?, fileName: String, title: String?) {
            self.bookID = bookID
            self.src = src
            self.shaExpect = shaExpect
            self.declaredPages = declaredPages
            self.fileName = fileName
            self.title = title
        }
    }

    public struct BatchPlan: Equatable, Sendable {
        public let ledgerPath: String
        public let books: [PlanBook]
        /// 终账有行、库里无对应书行的 src（只展示，不进刷新清单）。
        public let unresolvedSources: [String]

        public var pagesTotal: Int { books.reduce(0) { $0 + ($1.declaredPages ?? 0) } }

        public init(ledgerPath: String, books: [PlanBook], unresolvedSources: [String]) {
            self.ledgerPath = ledgerPath
            self.books = books
            self.unresolvedSources = unresolvedSources
        }
    }

    /// 失败书行（错误清单，可从面板复制或导出）。
    public struct BookFailure: Equatable, Sendable {
        public let bookID: String
        public let fileName: String
        public let message: String
    }

    // MARK: 同步对账（同步只读检查）

    /// 单书对账结果。issue=nil 即一致；差异＝issue 非 nil。
    public struct SyncAuditRow: Equatable, Sendable {
        public enum Issue: String, Equatable, Sendable {
            /// 盘上 sha256 ≠ 库内 fingerprint——窗口期红条书（可修复）。
            case mismatch
            /// 盘上文件缺失（不可由重索引修复，如实列）。
            case missingFile
            /// 文件不可读/哈希失败（如实列）。
            case readError
        }

        public let bookID: String
        public let fileName: String
        public let title: String?
        public let realPath: String
        public let dbFingerprint: String
        public let diskFingerprint: String?
        public let pageCount: Int
        public let issue: Issue?

        public var isDifference: Bool { issue != nil }
        /// 指纹前 8 位（差异清单展示基准）。
        public var dbSha8: String { String(dbFingerprint.prefix(8)) }
        public var diskSha8: String? { diskFingerprint.map { String($0.prefix(8)) } }
    }

    public struct SyncAuditResult: Equatable, Sendable {
        public let audited: Int
        public let rows: [SyncAuditRow]
        public var matched: Int { rows.filter { !$0.isDifference }.count }
        public var differences: [SyncAuditRow] { rows.filter(\.isDifference) }
        /// 可修复＝指纹失配书（missingFile/readError 不在修复范围）。
        public var repairable: [SyncAuditRow] { rows.filter { $0.issue == .mismatch } }
        public var missingFiles: [SyncAuditRow] { rows.filter { $0.issue == .missingFile } }
    }

    // MARK: 收尾三向对账

    public struct FinalCheckRow: Equatable, Sendable {
        public let bookID: String
        public let fileName: String
        public let ledgerSha8: String?
        public let dbSha8: String?
        public let diskSha8: String?
        public let pagesLedger: Int?
        public let pagesDB: Int?
        public let pagesDisk: Int?
        public let ok: Bool
        public let reasons: [String]
    }

    public struct FinalCheckResult: Equatable, Sendable {
        public let rows: [FinalCheckRow]
        /// 批间抽验失败残留（非空则整批不判 PASS）。
        public let probeFailures: [String]
        public var pass: Bool { rows.allSatisfy(\.ok) && probeFailures.isEmpty }
        public var booksOk: Int { rows.filter(\.ok).count }
        public var booksFailed: Int { rows.count - booksOk }
        /// 盘上 sha ≠ 库内 fingerprint 的行数（窗口期残留量）。
        public var shaMismatch: Int { rows.filter { $0.dbSha8 != $0.diskSha8 }.count }

        public init(rows: [FinalCheckRow], probeFailures: [String] = []) {
            self.rows = rows
            self.probeFailures = probeFailures
        }
    }

    public struct ResumableBatch: Equatable, Sendable {
        public let batchID: String
        public let kind: BatchKind
        public let plan: BatchPlan
        public let completedBookIDs: Set<String>
        public let failures: [BookFailure]
        public let succeededBookIDs: Set<String>
        /// 已终态书按 journal 落盘序（抽验样本取最近结算书）。
        public let settledOrder: [String]
        /// 上次运行的批间抽验失败原文，用于跨启动保留；续跑后重新通过
        /// 重新通过抽验，残留持续拖住收尾 PASS）。
        public let probeFailures: [String]
        public let pendingCount: Int
    }

    /// 进度快照（批/书/页三层计数＋ETA—— 基准）。
    public struct Progress: Equatable, Sendable {
        public var phase: Phase = .idle
        public var batchID: String?
        public var batchKind: String?
        public var booksTotal: Int = 0
        public var booksDone: Int = 0
        public var booksFailed: Int = 0
        public var currentBookName: String?
        public var currentBookIndex: Int = 0
        // 页级进度（当前书）。
        public var currentBookPages: Int?
        public var currentBookPagesDone: Int?
        public var pagesSettled: Int = 0
        public var pagesPlanTotal: Int = 0
        public var ratePagesPerSecond: Double?
        public var etaSeconds: Int?
        public var elapsedActiveSeconds: Double = 0
        public var failed: [BookFailure] = []
        public var succeededBookIDs: Set<String> = []
        public var journalLines: Int = 0
        public var finalCheck: FinalCheckResult?
        /// 收尾顺带建页统计覆盖索引的结果（did/已建/已跳过/已失败）。
        public var pageStatsIndex: IndexStore.PageStatsIndexResult?
        /// 引擎级错误（备份失败/写 journal 失败等；batch 不开跑的直接原因）。
        public var lastError: String?

        public init() {}
    }
}
