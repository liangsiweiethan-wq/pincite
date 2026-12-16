import Foundation

// MARK: - Deep links
//
// Scheme: literaturesearch://search?q=<url-encoded query>
//         literaturesearch://quote
// literaturesearch://open?doc=<bookID>&page=<N>
// literaturesearch://open?doc=<bookID>&hl=<id>（高亮定位）
// literaturesearch://collection?id=<rowID>
// literaturesearch://passage?doc=<bookID>&page=<N>&start=<utf16>&end=<utf16>&proof=<sha256>
// The widget uses these to open the app with a search field prefilled, or to
// jump to the daily-quote section. The widget itself never runs searches and
// never displays original text.
// 规格原书：docs/URI-SCHEME.md（五动词一一对应本文件，逐条对照）。

public enum DeepLink: Equatable {
    case search(query: String)
    /// Daily-quote section (DailyQuoteWidget tap target).
    case quote
    /// 定位一本书（doc = books.id 内容寻址，防库重建失效）；
    /// page 可缺省（nil = 只选书不开页）。
    case open(doc: String, page: Int?, highlight: Int64?)
    /// 定位收藏夹一行（id = favorites.id，正整数）。
    case collection(id: Int64)

    /// A passage is not a permissive .open: dropping a bad proof or range
    /// must never turn a citation into a different (unverified) destination.
    case passage(Passage)

    public struct Passage: Equatable, Sendable {
        public let doc: String
        public let page: Int
        public let range: Range<Int>
        public let proof: String

        init?(doc: String, page: Int, start: Int, end: Int, proof: String) {
            // Only index-generated opaque IDs, never file paths or user text.
            func hex(_ s: String, _ count: Int) -> Bool {
                s.utf8.count == count && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
            }
            guard doc.hasPrefix("b"), hex(String(doc.dropFirst()), 20), page > 0,
                  start >= 0, end > start, hex(proof, 64) else { return nil }
            self.doc = doc
            self.page = page
            self.range = start..<end
            self.proof = proof
        }
    }

    public static let scheme = "literaturesearch"

    public static func parse(_ url: URL) -> DeepLink? {
        guard url.scheme?.lowercased() == scheme.lowercased() else { return nil }
        switch url.host?.lowercased() {
        case "search":
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let query = comps?.queryItems?.first(where: { $0.name == "q" })?.value ?? ""
            return .search(query: query)
        case "quote":
            return .quote
        case "open":
            // doc 空白 → 整体 nil（fail-closed，照 .search 空查询惯例）；
            // page 非法或缺失 → nil（只选书不开页），不猜；
            // hl 非法或缺失 → nil（只按 page/书级打开），不猜（宽容侧照 page）。
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let doc = comps?.queryItems?.first(where: { $0.name == "doc" })?.value ?? ""
            guard !doc.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            var page: Int? = nil
            if let raw = comps?.queryItems?.first(where: { $0.name == "page" })?.value {
                page = Int(raw)
            }
            var highlight: Int64? = nil
            if let raw = comps?.queryItems?.first(where: { $0.name == "hl" })?.value {
                highlight = Int64(raw)
            }
            return .open(doc: doc, page: page, highlight: highlight)
        case "passage":
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  components.user == nil, components.password == nil, components.port == nil,
                  components.path.isEmpty, components.fragment == nil,
                  let items = components.queryItems, items.count == 5 else { return nil }
            func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
            guard let doc = value("doc"), let proof = value("proof"),
                  let page = value("page").flatMap(Int.init),
                  let start = value("start").flatMap(Int.init),
                  let end = value("end").flatMap(Int.init),
                  let target = Passage(doc: doc, page: page, start: start, end: end, proof: proof)
            else { return nil }
            return .passage(target)
        case "collection":
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            guard let raw = comps?.queryItems?.first(where: { $0.name == "id" })?.value,
                  let id = Int64(raw), id > 0 else { return nil }
            return .collection(id: id)
        default:
            return nil
        }
    }

    /// Building with an empty/whitespace query returns nil — callers (widget)
    /// must not produce a meaningless deep link and fall back to file:/// URLs.
    /// `.quote` has no parameters and always builds.
    public func build() -> URL? {
        switch self {
        case .search(let query):
            guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            var comps = URLComponents()
            comps.scheme = Self.scheme
            comps.host = "search"
            comps.queryItems = [URLQueryItem(name: "q", value: query)]
            return comps.url
        case .quote:
            var comps = URLComponents()
            comps.scheme = Self.scheme
            comps.host = "quote"
            return comps.url
        case .open(let doc, let page, let highlight):
            // doc 空白 fail-closed（与 parse 对称）；page／hl 非 nil 才带
            // 参数（percentEncoding 由 URLComponents 天然处理）。
            guard !doc.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            var comps = URLComponents()
            comps.scheme = Self.scheme
            comps.host = "open"
            var items = [URLQueryItem(name: "doc", value: doc)]
            if let page { items.append(URLQueryItem(name: "page", value: String(page))) }
            if let highlight { items.append(URLQueryItem(name: "hl", value: String(highlight))) }
            comps.queryItems = items
            return comps.url
        case .passage(let target):
            var comps = URLComponents()
            comps.scheme = Self.scheme
            comps.host = "passage"
            comps.queryItems = [
                URLQueryItem(name: "doc", value: target.doc),
                URLQueryItem(name: "page", value: String(target.page)),
                URLQueryItem(name: "start", value: String(target.range.lowerBound)),
                URLQueryItem(name: "end", value: String(target.range.upperBound)),
                URLQueryItem(name: "proof", value: target.proof)
            ]
            return comps.url
        case .collection(let id):
            guard id > 0 else { return nil }
            var comps = URLComponents()
            comps.scheme = Self.scheme
            comps.host = "collection"
            comps.queryItems = [URLQueryItem(name: "id", value: String(id))]
            return comps.url
        }
    }

    // highlightPage(in:id:) 移至 HighlightStore.swift 末尾的
    // extension DeepLink——widget target 只直编 Foundation-only 自包含的
    // DeepLink/SharedHistoryStore/SharedQuoteState 三件，高亮行模型在
    // HighlightStore.swift（不在 widget 清单），原位放置在 emit-module 时断裂。
}
