import Foundation
import LiteratureCore
import LiteratureSearchUI

extension AppState {
    // Navigation (three-column shell). Selection persists across launches.
    // 新增 excerpts（批注区）。rawValue 持久化向后兼容——旧值
    // 照常解析，新增 case 只增不改。
    enum SidebarSection: String, CaseIterable, Identifiable, Hashable {
        case search, history, coverage, library, favorites, quote, excerpts
        var id: String { rawValue }
    }
    enum Column: String, CaseIterable {
        case sidebar, results, detail
    }

    struct QuoteBookInfo: Equatable {
        var title: String?
        var author: String?
    }
    // ── 检索增强批 ──
    //全库结果命中页预览（limit 上限 200＋perBookLimit 4 防刷屏）。
    struct PreviewRow: Identifiable {
        let id = UUID()
        let fileName: String
        let physicalPage: Int
        let isOCR: Bool
        let matchCount: Int
        let snippet: SnippetHighlighter.HighlightedSnippet
    }
    public enum AIChatRole {
        case user, assistant
    }

    /// One citable (book file, physical page) pair. Derived ONLY from the sent
    /// preview's own selections / accepted reference decisions — never invented.
    public struct AICitation: Equatable {
        public let fileName: String
        public let page: Int
        public var isValid: Bool
        public var bookID: String?
        public var expectedFingerprint: String?

        public init(fileName: String, page: Int, isValid: Bool = true, bookID: String? = nil, expectedFingerprint: String? = nil) {
            self.fileName = fileName
            self.page = page
            self.isValid = isValid
            self.bookID = bookID
            self.expectedFingerprint = expectedFingerprint
        }
    }

    public struct AIChatTurn: Identifiable, Equatable {
        public let id: Int
        public let role: AIChatRole
        public let text: String
        public let citations: [AICitation]
    }

    // MARK: AI 增强批注预览分型与结果态（全内存，不持久化）

    /// 当前预览所属流程（sendAIConfirmed 据此分派；.plain＝单发问答）。
    enum PreviewKind: Equatable {
        case plain, synthesis, rcs, speedRead, review
    }
    struct CompareResult: Identifiable, Equatable {
        var id: UUID { preview.id }
        var preview: AIPreview
        var answer: String
        var decisions: [ReferenceDecision]
    }

    /// 每日一句 AI 三按钮模式：翻译 / 解释 / 语法拆解，
    /// 仅决定预填 prompt，确认门与发送管线完全一致。
    enum QuoteAIMode: Equatable {
        case translate, explain, grammar

        var prompt: String {
            switch self {
            case .translate: return L10n.quoteAITranslatePrompt
            case .explain: return L10n.quoteAIExplainPrompt
            case .grammar: return L10n.quoteAIGrammarPrompt
            }
        }
    }

    // MARK: 批量引用（书目引注 / BibTeX — 全部来自索引元数据，未知不猜）

    typealias CitationSource = (fileName: String, title: String?, author: String?, language: String?)

}

extension ExclusionConfig {
    /// Loads user exclusion rules from `<db-dir>/exclusions.json` when present.
    static func loadOrDefault(at dbURL: URL) -> ExclusionConfig {
        let url = dbURL.deletingLastPathComponent().appendingPathComponent("exclusions.json")
        if FileManager.default.fileExists(atPath: url.path) {
            return ExclusionConfig.load(from: url)
        }
        return ExclusionConfig.conservativeDefaults
    }
}

