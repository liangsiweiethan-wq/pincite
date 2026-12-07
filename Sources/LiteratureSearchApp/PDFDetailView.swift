import SwiftUI
import AppKit
import PDFKit
import LiteratureCore
import LiteratureSearchUI

/// Paper placeholder shown while the fingerprint check + PDF parse run in
private struct PDFLoadingPlaceholder: View {
    @Environment(\.colorScheme) private var scheme
    @AppStorage("dsTheme") private var dsTheme = DS.Theme.system.rawValue

    var body: some View {
        let theme = DS.Theme.storage(dsTheme)
        return VStack(spacing: DS.Spacing.sm) {
            Image(systemName: "hourglass")
                .font(.system(size: 24))
                .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
            Text(L10n.pdfLoading)
                .font(.caption)
                .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DS.Color.paper(theme, scheme))
    }
}

/// PDF display + programmatic jump with ALL matched ranges highlighted.
/// Fail-closed fingerprint binding: the spec carries the expected fingerprint
/// of the file being shown and — for OCR-sourced hits — of the companion
/// original file; if EITHER drifts, the view renders nothing and raises the
/// stale flag. Highlight coordinates belong to the file named in the spec:
/// HitRouter never maps OCR-page ranges onto the original page, and the
/// "original page" view shows the original WITHOUT highlights.
///
/// SwiftUI shell around the PDFView: paper placeholder overlay during the
/// background load window only; the representable (and its Coordinator
/// state machine) is untouched by the overlay.
struct PDFDetailView: View {
    /// 选区操作条删除上抛全局 toast 撤销通道用（软删语义在 AppState；
    /// environmentObject 由 RootView 全树注入）。
    @EnvironmentObject var state: AppState
    let spec: HitRouter.OpenSpec
    /// 是否「查看原件」视图。true = 原件视图（操作条/高亮层写
    /// viewSource='original'，页码锚原件物理页）；false = 默认视图（写 'ocr'）。
    let isOriginalView: Bool
    /// Citation context for the selection context menu (the book the file
    /// belongs to; title may be nil — unknown stays unknown).
    let bookFileName: String
    let bookTitle: String?
    /// reader stores + book identity for user highlights / favorites.
    let bookID: String?
    let highlightStore: HighlightStore?
    let favoritesStore: FavoritesStore?
    @Binding var staleReference: Bool
    /// Index of the match to bring into view (within spec.highlightRanges).
    /// The page highlights ALL matches; the cursor only scrolls/selects.
    @Binding var matchCursor: Int
    /// Sioyek-style whole-document search: query + trigger token in,
    /// match count + cursor back.
    let docSearchText: String
    @Binding var docSearchToken: Int
    @Binding var docSearchCursor: Int
    @Binding var docSearchCount: Int
    @Binding var highlightsVersion: UInt64
    /// 每书阅读位置存取（页码/缩放持久）。
    let positionStore: ReadingPositionStore?
    /// 同一命中重选时恢复上次阅读页码（新命中仍为命中页跳转）。
    let restoreSavedPage: Bool
    /// 阅读器桥接状态（加载占位 + 目录树 + 跳页回调），由详情栏
    /// 持有并传入，目录侧栏与占位浮层共用同一实例。
    @ObservedObject var readerState: PDFReaderState
    /// 划词翻译：AI 已配置才允许（未配置菜单项禁用+提示）；闭包由详情栏
    /// 注入——预填 prompt 进既有 AI 确认门（预览→逐次确认，零请求不变）。
    let aiTranslateEnabled: Bool
    let onTranslate: ((String, Bool) -> Void)?
    /// Smart Jump：外链引文（externalCitation）点击回调，由详情栏注入
    /// （AppState 解析 + 跳目标书/无命中回执）；sameBookPage 就地 go(to:)。
    let onCitationTarget: ((CitationTargetKind) -> Void)?
    /// 自动目录回退：照 bookIDProvider 模式由详情栏注入（AppState 只读
    /// 入口）；Coordinator 只持闭包、不持 IndexStore（nil = 不回退）。
    let autoTOCProvider: ((String) -> [AutoTOCEntry])?
    /// 浮动操作条当前选定的颜色（黄/绿/蓝/红）。全局记忆
    /// 「上次所用色」——@AppStorage rawValue 存取，用色动作（操作条四色）
    /// 落盘；非法存储值回退 .yellow（fail-closed，解析纯函数
    /// HighlightColor.memorized 在 Core，合成测试直测）。
    /// HighlightColor 四值既有，零 schema 改动。
    @AppStorage("lastHighlightColor") private var lastHighlightColorRaw: String = HighlightColor.yellow.rawValue
    private var barColor: HighlightColor {
        HighlightColor.memorized(lastHighlightColorRaw)
    }
    private var barColorBinding: Binding<HighlightColor> {
        Binding(get: { barColor },
                set: { lastHighlightColorRaw = $0.rawValue })
    }
    /// marks 自有表（nil = 键入时如实提示不可用，不静默）。
    let marksStore: MarksStore?
    /// 大写 marks 跨书跳转回调（bookID, 物理页）——走既有
    /// openBookPage 管线（openGuard/双指纹守卫生效）。
    let onOpenBookPage: ((String, Int) -> Void)?

    var body: some View {
        ZStack {
            PDFDetailRepresentable(spec: spec, isOriginalView: isOriginalView,
                                   bookFileName: bookFileName, bookTitle: bookTitle,
                                   bookID: bookID,
                                   printedPageResolver: { [weak state, bookID] physical in
                                       guard let bookID else { return nil }
                                       return state?.printedPage(bookID: bookID, physical: physical)
                                   },
                                   highlightStore: highlightStore,
                                   favoritesStore: favoritesStore,
                                   staleReference: $staleReference, matchCursor: $matchCursor,
                                   docSearchText: docSearchText, docSearchToken: $docSearchToken,
                                   docSearchCursor: $docSearchCursor, docSearchCount: $docSearchCount,
                                   highlightsVersion: $highlightsVersion,
                                   positionStore: positionStore, restoreSavedPage: restoreSavedPage,
                                   loadState: readerState,
                                   aiTranslateEnabled: aiTranslateEnabled,
                                   onTranslate: onTranslate,
                                   onCitationTarget: onCitationTarget,
                                   autoTOCProvider: autoTOCProvider,
                                   onAnnotationDelete: { state.requestAnnotationDelete(id: $0) },
                                   marksStore: marksStore,
                                   onOpenBookPage: onOpenBookPage)
            if !readerState.loaded {
                PDFLoadingPlaceholder()
            }
            selectionActionBarOverlay
            imageTableCaptureOverlay
            readerHintOverlay
        }
        .onChange(of: readerState.currentPage) { page in
            guard let bookID = bookID, page >= 1 else { return }
            let previous = readerState.lastStatsFedBookID == bookID
                ? readerState.lastStatsFedPage : 0
            readerState.lastStatsFedBookID = bookID
            readerState.lastStatsFedPage = page
            guard previous >= 1 else { return }
            state.recordReadingPageTurn(bookID: bookID, page: page)
        }
    }

    /// 无文字层页（扫描页）在 PDFView 结构上无可选文字 → 选区操作条永不
    /// 出现，圈选交互不可达。此入口**仅当前页无文字层时**显示：点击对
    /// 当前页整页跑图像识别（transcript 进剪贴板，提示如实标注无表格
    /// 结构）——范围是收紧不是扩张（扫描页无法框选是 PDFKit 结构限制）。
    @ViewBuilder
    private var imageTableCaptureOverlay: some View {
        if readerState.loaded, currentPageHasNoTextLayer {
            VStack {
                Spacer()
                Button(L10n.tableImageFallbackAction) {
                    makeFullPageImageTableCopy()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(.bottom, DS.Spacing.lg)
            }
            .frame(maxWidth: .infinity)
            .allowsHitTesting(true)
        }
    }

    /// 当前页无文字层判定（page.string 为空/nil；loadState.currentPage 物理 1 起）。
    private var currentPageHasNoTextLayer: Bool {
        guard let view = readerState.pdfView,
              let document = view.document,
              readerState.currentPage >= 1,
              readerState.currentPage <= document.pageCount,
              let page = document.page(at: readerState.currentPage - 1) else { return false }
        return TableCapture.pageHasNoTextLayer(page)
    }

    private func makeFullPageImageTableCopy() {
        guard let view = readerState.pdfView,
              let document = view.document,
              readerState.currentPage >= 1,
              readerState.currentPage <= document.pageCount,
              let page = document.page(at: readerState.currentPage - 1) else { return }
        let captureRect = page.bounds(for: .cropBox)
        let appState = state
        let reader = readerState
        Task.detached(priority: .userInitiated) {
            do {
                let transcript = try await TableCapture.imageFallbackTranscript(
                    page: page, captureRect: captureRect)
                await MainActor.run {
                    appState.copyString(transcript)
                    reader.postHint(L10n.tableCopiedImageFallback)
                }
            } catch {
                await MainActor.run {
                    reader.postHint(L10n.tableCopyFailed)
                }
            }
        }
    }

    /// 选中即出的浮动操作条（高亮/四色/下划线/条件删除）。
    /// 容器禁用命中测试，只有条本身可点；条外点击自然落到 PDFView
    /// （清选区 → KVO 置 nil → 条消失）。
    @ViewBuilder
    private var selectionActionBarOverlay: some View {
        if readerState.selectionInfo != nil {
            GeometryReader { geo in
                if let info = readerState.selectionInfo {
                    SelectionActionBar(
                        color: barColorBinding,
                        canDelete: info.overlappingID != nil,
                        onHighlight: { applyBarAction(.highlight(barColor)) },
                        onUnderline: { applyBarAction(.underline(barColor)) },
                        onDelete: { applyBarAction(.delete) },
                        onSnapshot: { makeSelectionSnapshot() },
                        onTableCopy: { makeTableCopy() })
                        .position(barPosition(for: info, in: geo.size))
                }
            }
            .allowsHitTesting(false)
        }
    }

    private func barPosition(for info: PDFSelectionInfo, in size: CGSize) -> CGPoint {
        // AppKit rect（原点左下）→ SwiftUI 坐标（原点左上），条置于选区上方。
        let top = size.height - info.viewRect.maxY
        let x = min(max(info.viewRect.midX, 90), max(size.width - 90, 90))
        let y = min(max(top - 26, 22), size.height - 22)
        return CGPoint(x: x, y: y)
    }

    private enum SelectionBarAction {
        case highlight(HighlightColor)
        case underline(HighlightColor)
        case delete
    }

    /// 操作条动作唯一写盘点——仅在用户点按后落库（选中本身零写入）；
    /// 完成后 +1 版本号重贴标注、清选区收起操作条。写入带当前
    /// 视图来源（默认 'ocr' / 原件 'original'），并把选中文本作为抗漂移锚点
    /// （与右键菜单 addHighlight 同款——不再回退索引库切片，OCR 文件页码与
    /// 索引页码可能错位，锚定材料必须来自产生选区的同一文本）。
    private func applyBarAction(_ action: SelectionBarAction) {
        defer {
            readerState.selectionInfo = nil
            readerState.pdfView?.clearSelection()
        }
        guard let info = readerState.selectionInfo,
              let store = highlightStore, let bookID else { return }
        let viewSource = isOriginalView ? HighlightStore.viewSourceOriginal : HighlightStore.viewSourceOCR
        let anchor = readerState.pdfView?.currentSelection?.string
            .map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)) } ?? ""
        switch action {
        case .highlight(let color):
            _ = try? store.add(bookID: bookID, pageNumber: info.pageNumber,
                               utf16Start: info.utf16Range.lowerBound,
                               utf16End: info.utf16Range.upperBound,
                               color: color, anchorText: anchor, style: "highlight",
                               viewSource: viewSource)
            highlightsVersion &+= 1
        case .underline(let color):
            _ = try? store.add(bookID: bookID, pageNumber: info.pageNumber,
                               utf16Start: info.utf16Range.lowerBound,
                               utf16End: info.utf16Range.upperBound,
                               color: color, anchorText: anchor, style: "underline",
                               viewSource: viewSource)
            highlightsVersion &+= 1
        case .delete:
            guard let id = info.overlappingID else { return }
            // 软删 + toast 撤销（唯一通道；版本号在 AppState 内 bump，
            // 内存标注层重贴与撤销恢复共用同一驱动）。
            state.requestAnnotationDelete(id: id)
        }
    }

    // MARK: 快照（选区 → 独立浮动窗；复用概览缩略图渲染管线）

    /// 选区快照：页 bounds 与选区 bounds 同在页坐标系 → SnapshotGeometry.
    /// cropRatio 归一 → controller.makeSnapshot（异步渲染，零落盘零写回）。
    /// 完成即清选区收条（defer 惯例同 applyBarAction）；选区/视图不可得时
    /// 静默早退（按钮只在 selectionInfo != nil 时可见，竞态窗口极小）；
    /// 几何退化（零面积选区）同样不进渲染（SnapshotGeometry 返 nil 拒绝）。
    private func makeSelectionSnapshot() {
        defer {
            readerState.selectionInfo = nil
            readerState.pdfView?.clearSelection()
        }
        guard let view = readerState.pdfView,
              let selection = view.currentSelection,
              let page = selection.pages.first else { return }
        let controller = state.snapshotController
        let pageBounds = page.bounds(for: .cropBox)
        let selectionBounds = selection.bounds(for: page)
        guard let ratio = SnapshotGeometry.cropRatio(pageBounds: pageBounds,
                                                     selectionRect: selectionBounds) else { return }
        let pageNumber = view.document.map { $0.index(for: page) + 1 } ?? readerState.currentPage
        let title = bookTitle ?? CitationFormatter.cleanFileName(bookFileName)
        controller.makeSnapshot(page: page, cropRatio: ratio,
                                sourceTitle: title, pageNumber: pageNumber)
    }

    // MARK: 表格圈选→拷贝 TSV（文字层主路线＋VisionKit 图像回退）

    /// 圈选区（矩形拖选 bounds，页坐标系）→ 两档：
    ///   文字层：圈内词 → TableGridGeometry 聚类 → TSV 进剪贴板；
    ///   词数为 0（无文字层）：页位图 → VisionKit 图像识别 → transcript
    ///   原样进剪贴板，提示显式标注「无表格结构，未做列对齐」。
    /// 完成即清选区收条（defer 同 makeSelectionSnapshot）。识别放后台，
    /// 回执主线程（主线程纪律）。
    private func makeTableCopy() {
        defer {
            readerState.selectionInfo = nil
            readerState.pdfView?.clearSelection()
        }
        guard let view = readerState.pdfView,
              let selection = view.currentSelection,
              let page = selection.pages.first else { return }
        let captureRect = selection.bounds(for: page)
        let appState = state
        let reader = readerState
        if let result = TableCapture.textLayerTSV(page: page, captureRect: captureRect) {
            appState.copyString(result.tsv)
            reader.postHint(L10n.tableCopiedTextLayer(result.rows))
            return
        }
        // 图像回退档：异步识别（页位图渲染＋VisionKit 都不在主线程）。
        Task.detached(priority: .userInitiated) {
            do {
                let transcript = try await TableCapture.imageFallbackTranscript(
                    page: page, captureRect: captureRect)
                await MainActor.run {
                    appState.copyString(transcript)
                    reader.postHint(L10n.tableCopiedImageFallback)
                }
            } catch {
                await MainActor.run {
                    reader.postHint(L10n.tableCopyFailed)
                }
            }
        }
    }

    // 页内提示胶囊（armed 提示/marks 回执/follow 横幅）。沉底
    /// 居中（阅读器桥既有 mini capsule 同区），容器禁用命中测试——不打断
    /// PDFView 交互；位置选择注：页头被 ReadingChrome 占据且键入活动期
    /// 常驻，提示放底部避免重叠（原位置与
    /// 实现记录说明）。
    @ViewBuilder
    private var readerHintOverlay: some View {
        if let hint = readerState.readerHint {
            ReaderHintCapsule(text: hint)
                .allowsHitTesting(false)
        }
    }
}

private struct ReaderHintCapsule: View {
    @Environment(\.colorScheme) private var scheme
    @AppStorage("dsTheme") private var dsTheme = DS.Theme.system.rawValue
    let text: String

    var body: some View {
        let theme = DS.Theme.storage(dsTheme)
        Text(text)
            .font(.caption)
            .foregroundStyle(DS.Color.ink(theme, scheme))
            .padding(.horizontal, DS.Spacing.sm)
            .padding(.vertical, DS.Spacing.xxs)
            .background(Capsule().fill(DS.Color.surface(theme)))
            .overlay(Capsule().stroke(DS.Color.stroke(theme, scheme), lineWidth: 1))
            .padding(.bottom, DS.Spacing.lg)
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: .bottom)
    }
}

/// 浮动操作条本体。「高亮」按当前点色落地，「下划线」同色下划线，
/// 「删除」仅在与既有高亮重叠时出现；全部文案取 L10n 键。
private struct SelectionActionBar: View {
    @Environment(\.colorScheme) private var scheme
    @AppStorage("dsTheme") private var dsTheme = DS.Theme.system.rawValue
    @Binding var color: HighlightColor
    let canDelete: Bool
    let onHighlight: () -> Void
    let onUnderline: () -> Void
    let onDelete: () -> Void
    /// 选区快照（第四钮，与高亮/下划线同排；canDelete 恒 false 时
    /// 也可见——快照不依赖与既有高亮重叠）。
    let onSnapshot: () -> Void
    /// 表格圈选→拷贝 TSV（第五钮；矩形拖选 bounds 语义与快照同源）。
    let onTableCopy: () -> Void

    private let dotLabels: [(HighlightColor, String)] = [
        (.yellow, L10n.menuHighlightYellow), (.green, L10n.menuHighlightGreen),
        (.blue, L10n.menuHighlightBlue), (.red, L10n.menuHighlightRed),
    ]

    var body: some View {
        let theme = DS.Theme.storage(dsTheme)
        let palette = DS.Color.palette(theme, scheme)
        return HStack(spacing: DS.Spacing.xs) {
            Button(L10n.highlightAction) { onHighlight() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            ForEach(dotLabels, id: \.0) { entry in
                Button {
                    color = entry.0
                } label: {
                    Circle()
                        .fill(swatch(entry.0))
                        .frame(width: 14, height: 14)
                        .overlay(
                            Circle()
                                .stroke(color == entry.0 ? Color(palette.ink) : .clear, lineWidth: 1.5)
                                .frame(width: 18, height: 18))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(entry.1)
            }
            Button(L10n.underlineAction) { onUnderline() }
                .buttonStyle(.bordered)
                .controlSize(.small)
            // 选区快照（独立浮动窗，Skim 语义）。
            Button(L10n.snapshotAction) { onSnapshot() }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel(L10n.snapshotAction)
            // 表格圈选→拷贝 TSV（文字层主路线；VisionKit 图像回退
            // 在 TableCapture 内部分档）。
            Button(L10n.tableCopyAction) { onTableCopy() }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel(L10n.tableCopyAction)
            if canDelete {
                Button(L10n.actionDelete) { onDelete() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, DS.Spacing.sm)
        .padding(.vertical, DS.Spacing.xs)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(palette.paper))
                .shadow(color: .black.opacity(0.18), radius: 4, y: 2))
        .allowsHitTesting(true)
    }

    private func swatch(_ highlightColor: HighlightColor) -> Color {
        var s = highlightColor.colorHex
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return .yellow }
        return Color(.sRGB,
                     red: Double((v >> 16) & 0xFF) / 255,
                     green: Double((v >> 8) & 0xFF) / 255,
                     blue: Double(v & 0xFF) / 255)
    }
}

// MARK: - 缩略图栏（PDFKit 现成 PDFThumbnailView）
//
// 与 PDFView 同 document 实例联动：thumbnailView.pdfView 赋值即共享文档、
// 点击跳页、随当前页同步高亮；pdfView 为 nil（加载中/指纹失效）时缩略图
// 自然为空。纯 PDFKit 本地组件，零网络。

struct PDFThumbnailRepresentable: NSViewRepresentable {
    /// 阅读器桥（详情栏持有，与 PDFDetailView 同一实例）。
    let readerState: PDFReaderState

    func makeNSView(context: Context) -> PDFThumbnailView {
        let view = PDFThumbnailView()
        // PDFThumbnailView 无 layoutMode API（横向排布属 PDFView.displayMode
        // 体系）；120 宽栏内缩略图自动顺排，栏宽即版式约束。
        view.thumbnailSize = CGSize(width: 120, height: 120)
        view.pdfView = readerState.pdfView
        return view
    }

    func updateNSView(_ view: PDFThumbnailView, context: Context) {
        if view.pdfView !== readerState.pdfView {
            view.pdfView = readerState.pdfView
        }
    }
}
