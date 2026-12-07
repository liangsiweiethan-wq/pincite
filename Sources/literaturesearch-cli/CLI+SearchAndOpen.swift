import Foundation
import LiteratureCore

// MARK: - CLI 检索、深链打开、MCP 服务、PDF 信息与每日一句命令

extension LiteratureSearchCLI {

    // MARK: 会话标记（性能优化）

    /// 基准脚本按「一次 exec 一个 bash 会话连跑 N 条命令」调用，会话标记经
    /// 环境变量传给本会话里的每条命令：有标记＝本会话已执行过命令，后续
    /// 命令不再触发建索引（让计时样本干净）；无标记（用户手敲单条）＝首条，
    /// 允许建。标记本身不随命令变化，故不参与任何输出。
    enum SessionMarker {
        static let key = "LIT_SESSION_HAS_RUN"
    }

    // MARK: search

    static func searchCommand(_ args: [String]) async throws {
        var cursor = ArgCursor(args)
        var query: String?
        var dbPath: URL?
        var limit = 20
        var summaryOnly = false
        var exclusionsPath: String?
        var phaseTiming = false
        var includeToolBooks = false   // 工具书默认不含（过滤层，非排序层）
        var readOnly = false           // 只读通道（索引库零写）
        while let arg = cursor.current {
            switch arg {
            case "--db": dbPath = URL(fileURLWithPath: try cursor.value(for: arg))
            case "--limit": limit = Int(try cursor.value(for: arg)) ?? 20
            case "--summary-only": summaryOnly = true
            case "--exclusions": exclusionsPath = try cursor.value(for: arg)
            case "--include-toolbooks": includeToolBooks = true
            case "--phase-timing":
                // 分相计时（stderr；stdout 零改动——不改变既有输出）。
                phaseTiming = true
            case "--readonly":
                // 走既有只读副本通道（SQLITE_OPEN_READONLY；
                // 跳过 WAL/迁移/自愈/meta 写）。默认仍是读写开库＝原行为。
                readOnly = true
            default:
                if query == nil { query = arg }
                else { throw CLIError("unexpected extra argument: \(arg)") }
            }
            cursor.position += 1
        }
        SearchPhaseTiming.forced = phaseTiming
        guard let query, let dbPath else {
            throw CLIError("search requires <query> --db <path>")
        }
        let sessionHasRun = ProcessInfo.processInfo.environment[SessionMarker.key] != nil
        let store = try IndexStore(path: dbPath,
                                   options: IndexStore.Options(readOnlyReplica: readOnly,
                                                               allowPageStatsStatsIndex: !readOnly && !sessionHasRun))
        let policy = ExclusionPolicy(config: try exclusionConfig(exclusionsPath))
        let service = SearchService(store: store, policy: policy) // query-time re-check
        let result = try service.searchDetailed(query, options: SearchOptions(
            limit: limit,
            filter: includeToolBooks ? SearchFilter(includeToolBooks: true) : nil))

        print("total matching pages: \(result.totalPageMatches)\(result.truncated ? " (truncated at \(result.hits.count))" : "")")
        if result.hits.isEmpty {
            print("(no results)")
            return
        }
        for hit in result.hits {
            let ocrLine = hit.source == "ocr"
                ? "  来源: OCR配对 (OCR文件: \(hit.ocrFilePath ?? "未知")  OCR页: \(hit.ocrPage.map(String.init) ?? "未知"))\n"
                : ""
            if summaryOnly {
                // No original text in this mode: provenance + counts only.
                print("""
                ---
                书目: \(hit.fileName) (id: \(hit.bookID))  物理页: \(hit.physicalPage)/\(hit.pageCount)  来源: \(hit.source)
                \(ocrLine)  标题: \(hit.title ?? "未知")  作者: \(hit.author ?? "未知")  版本: \(hit.version ?? "未知")  语言: \(hit.language ?? "未知")
                  标签: \(hit.pageLabel ?? "未知")  印刷页码: \(hit.printedPage.map(String.init) ?? "未知")  命中处数: \(hit.matches.count)  指纹: \(hit.fingerprint)
                """)
            } else {
                print("""
                ---
                书目: \(hit.fileName)  (id: \(hit.bookID))
                  标题: \(hit.title ?? "未知")   作者: \(hit.author ?? "未知")   版本: \(hit.version ?? "未知")   语言: \(hit.language ?? "未知")
                物理页: \(hit.physicalPage)/\(hit.pageCount)   原件页标签: \(hit.pageLabel ?? "未知")   印刷页码: \(hit.printedPage.map(String.init) ?? "未知")   来源: \(hit.source)
                \(ocrLine)  指纹: \(hit.fingerprint)
                  命中词: \(hit.matches.map(\.displayTerm).joined(separator: " | "))
                  片段: \(hit.snippet.replacingOccurrences(of: "\n", with: " "))
                """)
            }
        }
    }

    // MARK: open（深链定位；URL 必经 DeepLink.build，禁手拼）

    /// CLI 层深链构造唯一通道（守卫：CLI 源不含 scheme 字面——防双实现漂移）。
    /// --hl 直通 DeepLink.open 第三参（批注行 ID 高亮定位）。
    static func buildOpenURL(doc: String, page: Int?, highlight: Int64?) -> URL? {
        DeepLink.open(doc: doc, page: page, highlight: highlight).build()
    }

    static func openCommand(_ args: [String]) throws {
        var cursor = ArgCursor(args)
        var doc: String?
        var page: Int?
        var highlight: Int64?
        var printOnly = false
        while let arg = cursor.current {
            switch arg {
            case "--doc": doc = try cursor.value(for: arg)
            case "--page":
                let raw = try cursor.value(for: arg)
                guard let v = Int(raw) else {
                    throw CLIError("--page requires an integer, got: \(raw)")
                }
                page = v
            case "--hl":
                let raw = try cursor.value(for: arg)
                guard let v = Int64(raw) else {
                    throw CLIError("--hl requires an integer (user_highlights.id), got: \(raw)")
                }
                highlight = v
            case "--print": printOnly = true
            default:
                throw CLIError("unexpected argument for open: \(arg)")
            }
            cursor.position += 1
        }
        guard let doc else {
            throw CLIError("open requires --doc <bookID>")
        }
        guard let url = buildOpenURL(doc: doc, page: page, highlight: highlight) else {
            throw CLIError("open could not build a deep link (doc must be non-blank; see docs/URI-SCHEME.md)")
        }
        let urlString = url.absoluteString
        if printOnly {
            print(urlString)
            return
        }
        // CLI target 无 AppKit：经 Foundation Process 调 /usr/bin/open。
        // 真开需要 GUI 会话，CLI 无法验证——失败如实报错不静默。
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = [urlString]
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw CLIError("/usr/bin/open exited with \(p.terminationStatus); deep link: \(urlString)")
        }
    }

    // MARK: mcp-serve（MCP 只读桥的 stdio 壳）
    //
    // LOCAL-API的显式启动面：本命令被显式执行才开始服役（无
    // LaunchAgent、无守护进程、无自动启动——默认关闭语义与 HTTP 面同款）；
    // stdin EOF 即停（App 退出即停服同款）。stdout 是 JSON-RPC 协议通道，
    // 除响应行外零输出；审计行走 stderr（照 LocalAPI 审计语义：端点/状态/
    // 耗时/字节，零查询正文零凭据）。供给链与 CLI search 同一条只读链
    // （同一 exclusions policy），路由器构造与 LocalAPIServer.start 同一套。
    static func mcpServeCommand(_ args: [String]) throws {
        var cursor = ArgCursor(args)
        var dbPath: URL?
        var argvToken: String?
        var exclusionsPath: String?
        while let arg = cursor.current {
            switch arg {
            case "--db": dbPath = URL(fileURLWithPath: try cursor.value(for: arg))
            case "--token": argvToken = try cursor.value(for: arg) // 保留老参数解析：仅作 deprecated 降级处理
            case "--exclusions": exclusionsPath = try cursor.value(for: arg)
            default: throw CLIError("unexpected argument for mcp-serve: \(arg)")
            }
            cursor.position += 1
        }
        guard let dbPath else {
            throw CLIError("mcp-serve requires --db <path>（token 经环境变量 LIT_MCP_TOKEN 供给）")
        }
        // 默认凭据来自环境变量；argv --token 仅在环境变量缺失时降级处理
        let envToken = ProcessInfo.processInfo.environment["LIT_MCP_TOKEN"]
        let provisionedToken: String
        if let envToken {
            if let argvToken = argvToken, envToken != argvToken {
                throw CLIError("mcp-serve token conflict: LIT_MCP_TOKEN and --token differ; keep one source or make them identical")
            }
            provisionedToken = envToken
        } else if let argvToken {
            FileHandle.standardError.write(Data("warning: mcp-serve --token is deprecated; use env LIT_MCP_TOKEN\n".utf8))
            provisionedToken = argvToken
        } else {
            throw CLIError("mcp-serve requires LIT_MCP_TOKEN <64hex>（token 沿用 LocalAPIToken 形制；缺省即拒启，永不无凭据服役）")
        }
        guard MCPBridge.isValidProvisionedToken(provisionedToken) else {
            throw CLIError("LIT_MCP_TOKEN must be 64 lowercase hex chars (LocalAPIToken shape); got \(provisionedToken.count) chars")
        }
        guard FileManager.default.fileExists(atPath: dbPath.path) else {
            throw CLIError("database does not exist: \(dbPath.path)")
        }
        let store = try IndexStore(path: dbPath, options: .init(readOnlyReplica: true))
        let policy = ExclusionPolicy(config: try exclusionConfig(exclusionsPath))
        let service = SearchService(store: store, policy: policy) // query-time re-check（CLI search 同链）
        // 批注库句柄（/annotations 单书只读清单；note 经既有解密读路径）。
        let highlights = HighlightStore(indexStore: store)
        let appVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "dev"
        let router = LocalAPIRouter(token: provisionedToken,
                                    appVersion: appVersion,
                                    schemaVersion: IndexStore.currentSchemaVersion,
                                    providers: .makeLive(store: store, search: service,
                                                         highlights: highlights))
        let bridge = MCPBridge(router: router)
        let input = FileHandle.standardInput
        var buffer = Data()
        var discarding = false
        while true {
            let chunk = input.availableData
            if chunk.isEmpty { break } // EOF：显式停服
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                let lineData = buffer.subdata(in: buffer.startIndex..<newline)
                buffer = buffer.subdata(in: buffer.index(after: newline)..<buffer.endIndex)
                if discarding {
                    // 超限行：丢弃到换行为止（LocalAPIServer 超限掐线同款形制；
                    // 内容零落日志、零响应——流继续服务后续行）。
                    discarding = false
                    FileHandle.standardError.write(Data(
                        "mcp-serve: oversized line dropped (\(lineData.count) bytes)\n".utf8))
                    continue
                }
                if lineData.count > MCPBridge.maxLineBytes {
                    // 完整行已按换行切出：只丢弃该行本身，不置 discarding，避免误吞后续合法行
                    FileHandle.standardError.write(Data(
                        "mcp-serve: oversized line dropped (\(lineData.count) bytes)\n".utf8))
                    continue
                }
                let line = String(data: lineData, encoding: .utf8) ?? ""
                let outcome = bridge.handle(line)
                if let response = outcome.response {
                    FileHandle.standardOutput.write(Data(response.utf8))
                    FileHandle.standardOutput.write(Data("\n".utf8))
                }
                if let audit = outcome.audit {
                    FileHandle.standardError.write(Data((audit.stderrLine + "\n").utf8))
                }
            }
            if buffer.count > MCPBridge.maxLineBytes {
                // 残包已超限：清空并置丢弃态（跳到下个换行），不再无界累积。
                discarding = true
                buffer = Data()
            }
        }
    }

    // MARK: pdf-info (same exclusion policy; no body text by default)

    /// 抽查辅助（只读）：给定 PDF，计算 sha256 指纹并抽取文字层，
    /// 报物理页数、页标签与无文本页对账。不建索引、不写文件——供人工抽检与对账取证。
    static func pdfInfoCommand(_ args: [String]) throws {
        var cursor = ArgCursor(args)
        var path: String?
        var showText = false
        var exclusionsPath: String?
        while let arg = cursor.current {
            switch arg {
            case "--exclusions": exclusionsPath = try cursor.value(for: arg)
            case "--show-text": showText = true
            case "--summary-only": showText = false
            default:
                if path == nil { path = arg }
                else { throw CLIError("unexpected extra argument: \(arg)") }
            }
            cursor.position += 1
        }
        guard let path else { throw CLIError("pdf-info requires <file.pdf>") }
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CLIError("file does not exist: \(url.path)")
        }

        // Same policy gate as indexing, BEFORE reading content. Single files are
        // evaluated against their parent directory (names/IDs/symlinks only).
        let policy = ExclusionPolicy(config: try exclusionConfig(exclusionsPath))
        let verdict = policy.evaluate(candidateFileURL: url, rootURL: url.deletingLastPathComponent())
        guard verdict == .allowed else {
            throw CLIError("file excluded by policy [\(policyDescription(verdict))]; content not read")
        }

        let fingerprint = try Fingerprint.sha256Hex(ofFileAt: url)
        let extraction = try PDFTextExtractor.extract(url: url)
        print("file: \(url.lastPathComponent)")
        print("fingerprint: \(fingerprint)")
        print("physical pages: \(extraction.pageCount)")
        var emptyTextPages = 0
        for page in extraction.pages {
            let charCount = page.text.count
            if charCount == 0 { emptyTextPages += 1 }
            let shown: String
            if showText {
                let preview = page.text.replacingOccurrences(of: "\n", with: " ")
                shown = " text=\"\(preview.count > 40 ? String(preview.prefix(40)) + "…" : preview)\""
            } else {
                shown = "" // consistency reporting without dumping body text
            }
            print("  p\(page.physicalPage) label=\(page.label ?? "未知") printed=\(page.printedPage.map(String.init) ?? "未知") chars=\(charCount)\(shown)")
        }
        print("pages without text (no OCR performed): \(emptyTextPages)")
    }

    // MARK: - daily-quote

    struct DailyQuoteJSON: Codable {
        let sentence: String
        let bookFileName: String
        let physicalPage: Int
        let citation: String
    }

    static func dailyQuoteCommand(_ args: [String]) async throws {
        var cursor = ArgCursor(args)
        var dbPath: URL?
        var refresh = false
        var jsonOutput = false

        while let arg = cursor.current {
            switch arg {
            case "--db":
                dbPath = URL(fileURLWithPath: try cursor.value(for: arg))
            case "--refresh":
                refresh = true
            case "--json":
                jsonOutput = true
            default:
                throw CLIError("unexpected extra argument: \(arg)")
            }
            cursor.position += 1
        }

        guard let dbPath else {
            throw CLIError("daily-quote requires --db <path>")
        }
        guard FileManager.default.fileExists(atPath: dbPath.path) else {
            throw CLIError("database does not exist: \(dbPath.path)")
        }

        let store = try IndexStore(path: dbPath)

        if refresh {
            FileHandle.standardError.write(Data("[daily-quote] 正在扫描书库抽取每日摘录池...\n".utf8))
            let extracted = try QuoteExtractor.extract(from: store)
            FileHandle.standardError.write(Data("[daily-quote] 刷新完成，当前摘录池共 \(extracted.count) 条摘录\n".utf8))
        }

        guard let quote = QuoteExtractor.today(store: store) else {
            throw CLIError("无摘录池，请先 --refresh")
        }

        let rawTitle = try? store.book(byID: quote.bookID)?.title
        let fileBase = quote.fileName.hasSuffix(".pdf")
            ? String(quote.fileName.dropLast(4))
            : quote.fileName
        let hasCJK: (String) -> Bool = { s in
            s.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        }
        let trimmedTitle = rawTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let bookName: String
        if let t = trimmedTitle, !t.isEmpty, !hasCJK(t), !hasCJK(fileBase) {
            bookName = t
        } else {
            bookName = fileBase
        }
        let citation = "\(bookName)，第\(quote.pageNumber)页"

        if jsonOutput {
            let payload = DailyQuoteJSON(
                sentence: quote.sentence,
                bookFileName: quote.fileName,
                physicalPage: quote.pageNumber,
                citation: citation
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(payload)
            if let jsonStr = String(data: data, encoding: .utf8) {
                print(jsonStr)
            }
        } else {
            print("""
            摘录: \(quote.sentence)
            出处: \(citation)
            文件: \(quote.fileName) (第 \(quote.pageNumber) 页)
            """)
        }
    }
}
