import SwiftUI
import AppKit
import PDFKit
import LiteratureCore
import LiteratureSearchUI

// MARK: - 选区右键引用、Marks 与 Follow 模式（QuotePDFView 及其 NSMenu 目标）
//
// 用户工作流：在原文里选中一段文字，右键即得各体例引用（直接引文/出处），
// 点击即进剪贴板。选中文本原样保留、绝不截断改写；页号取选区所在页的
// 物理页（document index + 1，与检索基准一致）。

final class QuotePDFView: PDFView {
    /// 标注菜单删除上抛（AppState.requestAnnotationDelete(id:)——
    /// 软删 + toast 撤销 + 版本号， nil 时调用方回退本地软删）。
    var onUserHighlightDeleted: ((Int64) -> Void)?
    /// Book identity for citation formatting (title may be nil — unknown stays unknown).
    var citationContext: () -> (fileName: String, title: String?) = { ("", nil) }
    /// reader stores (nil until the representable wires them in make/updateNSView).
    var highlightStore: HighlightStore?
    var onUserHighlightAdded: (() -> Void)?
    var favoritesStore: FavoritesStore?
    /// Book identity for highlight/favorite writes (nil = store-only actions disabled).
    var bookIDProvider: () -> String? = { nil }
    /// 引注页码接线：物理页→印刷页换算（经 AppState.printedPage，数据=用户导入的 page_map 声明制；nil=回退物理页）
    var printedPageProvider: ((Int) -> Int?)? = nil
    /// 当前文档磁盘路径（页标签声明查询用；nil = 不采信页标签）。
    var documentURLProvider: () -> URL? = { nil }
    /// Set only once the document passed its open guard. nil while a book loads.
    var verifiedSource: HitRouter.OpenSpec?
    private var copyGeneration = 0
    /// Only read the change counter after an explicit copy action.
    var verifiedPasteboard: NSPasteboard = .general
    private var documentURL: URL? { documentURLProvider() }
    /// 当前是否原件视图（representable 经 Coordinator 注入）——
    /// 右键菜单「添加高亮」据此写 viewSource（'original'/'ocr'）。
    var isOriginalViewProvider: () -> Bool = { false }
    /// 划词翻译：AI 配置态（false = 菜单项禁用+提示）；翻译请求闭包
    /// （文本, 是否译成英文）由代表层注入，走既有 AI 确认门。
    var aiConfiguredProvider: () -> Bool = { false }
    var onTranslateRequest: ((String, Bool) -> Void)?

    /// Smart Jump：页索引 → 引文命中区（页坐标 bounds + match），Coordinator
    /// 扫描落地后写入；mouseMoved/mouseDown 据此命中测试。
    var citationRects: [Int: [(CGRect, CitationMatch)]] = [:]
    /// Smart Jump：外链引文点击回调（nil = 不响应外链跳转）。
    var onCitationTarget: ((CitationTargetKind) -> Void)?
    /// 历史回跳：书内引文直跳前的入栈回调（representable 经阅读器桥接线）。
    var onSameBookJump: (() -> Void)?
    //MARK: marks 与 f 键候选角标
    //
    // 本类 keyDown 是全仓唯一新增键盘事件入口（其余键位一律走
    // KeybindingRegistry；ReadingChrome ESC monitor 为系统语义豁免在案）。
    // 注册表默认表同批新增 marksSet('m)/marksJump(')/followCitations(f)
    // 三条 reader 域裸键，供设置页诊断/冲突检测/未来重绑；键面判定在本类
    // 直配同名裸键（PDFView 无文本输入，非模式键一律放行 super——space/
    // 方向键等系统键行为零变化）。

    /// marks 自有表（nil = 键入时如实提示不可用，不静默）。
    var marksStore: MarksStore?
    /// doc_sha 来源＝打开时已算好的 spec.expectedFingerprint
    /// （HitRouter.OpenSpec 既有字段；零新增哈希）。
    var specFingerprintProvider: () -> String? = { nil }
    /// 大写 marks 跨书跳转（bookID, 物理页；走 openBookPage 管线）。
    var onOpenBookPage: ((String, Int) -> Void)?
    var onReaderHint: ((String?) -> Void)?
    private var armedState = FollowState()
    /// follow 候选（页坐标 bounds + match + 页对象，来自既有
    /// citationRects 缓存）。
    private var followCandidates: [(bounds: CGRect, page: PDFPage, match: CitationMatch)] = []
    /// 角标视图（模式退出即全部移除——不泄漏 subview，照
    /// 「只认自己的标记」分层纪律）。
    private var followBadgeViews: [NSView] = []
    /// 当前轮换项的原标注（加深/还原用，色取 citationColor 既有对）。
    private var followRotatedAnnotation: PDFAnnotation?
    /// Smart Jump：hover 命中的引文标注（下划线加深态；离开时还原）。
    private var hoveredCitation: PDFAnnotation?
    private var citationTrackingArea: NSTrackingArea?

    /// 程序化 setCurrentSelection（命中跳转/文档检索回选）置位此标记，
    /// currentSelection KVO 回调据此不弹浮动操作条。runloop 末清除，覆盖
    /// 延迟投递的 KVO 通知。
    private(set) var isProgrammaticSelection = false

    override func setCurrentSelection(_ selection: PDFSelection?, animate: Bool) {
        isProgrammaticSelection = true
        super.setCurrentSelection(selection, animate: animate)
        DispatchQueue.main.async { [weak self] in self?.isProgrammaticSelection = false }
    }

    /// 统一的用户高亮标注构建——style "underline" → .underline 标注，
    /// 其余 → .highlight（颜色同色）；携带 kind/highlightID/color 键，支撑
    /// 点击既有高亮的操作菜单与按标记者清退。纯内存标注，原书文件只读。
    static func makeUserAnnotation(id: Int64, color: HighlightColor,
                                   style: String, bounds: CGRect) -> PDFAnnotation {
        let subtype: PDFAnnotationSubtype = style == "underline" ? .underline : .highlight
        let annotation = PDFAnnotation(bounds: bounds, forType: subtype, withProperties: nil)
        annotation.color = NSColor(litHex: color.colorHex)
        annotation.setValue(AnnotationKindMarker.user, forAnnotationKey: AnnotationKindMarker.key)
        annotation.setValue(NSNumber(value: id), forAnnotationKey: AnnotationKindMarker.highlightIDKey)
        annotation.setValue(color.rawValue, forAnnotationKey: AnnotationKindMarker.colorKey)
        return annotation
    }

    /// PDFView doesn't reliably route right-clicks through menu(for:), so the
    /// quote menu is presented directly; no selection falls back to the system menu.
    override func rightMouseDown(with event: NSEvent) {
        guard let menu = quoteMenuIfSelected() else {
            super.rightMouseDown(with: event)
            return
        }
        menu.popUp(positioning: nil, at: convert(event.locationInWindow, from: nil), in: self)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        quoteMenuIfSelected() ?? super.menu(for: event)
    }

    // MARK: - Smart Jump 引文交互（hover 加深 + pointingHand；点击跳转）

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = citationTrackingArea { removeTrackingArea(old) }
        let options: NSTrackingArea.Options = [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow]
        let area = NSTrackingArea(rect: bounds, options: options, owner: self)
        addTrackingArea(area)
        citationTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        if let hit = citationMatch(at: event) {
            if hoveredCitation !== hit.annotation {
                restoreHoveredCitation()
                hoveredCitation = hit.annotation
                hit.annotation.color = PDFDetailRepresentable.Coordinator.citationColor(hovered: true)
            }
            NSCursor.pointingHand.set()
        } else {
            restoreHoveredCitation()
            NSCursor.arrow.set()
        }
        super.mouseMoved(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        restoreHoveredCitation()
        NSCursor.arrow.set()
        super.mouseExited(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if armedState.armedMode == .follow {
            let point = convert(event.locationInWindow, from: nil)
            if let idx = followBadgeViews.firstIndex(where: { $0.frame.contains(point) }),
               followCandidates.indices.contains(idx) {
                selectFollowCandidate(at: idx)
            } else {
                exitFollowMode()
            }
            return
        }
        // armed 设标/跳回中点击 = 取消（防 stuck armed；vim 同语义）。
        if armedState.isArmed {
            armedState.cancel()
            onReaderHint?(nil)
        }
        if let hit = citationMatch(at: event) {
            // 书内直跳：当前文档内 go(to:)；越界/缺页 fail-closed 不动。
            // 落页后 PDFViewPageChanged 通知会照常持久阅读位置。
            // 历史回跳：引文直跳入栈。
            dispatchCitationTarget(hit.match)
            return
        }
        // 点击既有用户高亮 → 操作菜单（换色/切样式/删除）。
        if presentUserHighlightMenuIfNeeded(at: event) { return }
        super.mouseDown(with: event)
    }

    /// 引文命中统一跳转分派——mouseDown 与 follow 模式（字母选定/
    /// 轮换回车）共用同一分支（sameBookPage 直跳＋历史栈／externalCitation
    /// 上抛）。
    private func dispatchCitationTarget(_ match: CitationMatch) {
        switch match.target {
        case .sameBookPage(let page):
            guard let document, page >= 1, page <= document.pageCount,
                  let targetPage = document.page(at: page - 1) else { return }
            onSameBookJump?()
            go(to: targetPage)
        case .externalCitation:
            onCitationTarget?(match.target)
        }
    }

    //MARK: 键盘入口（全仓唯一新增 keyDown 覆盖）

    override func keyDown(with event: NSEvent) {
        if consumeReaderKey(event) { return }
        super.keyDown(with: event)
    }

    /// 键盘事件判定。返回 true = 已消费；false = 放行 super（PDFView 无文本
    /// 输入场景，space/方向键等系统键在非 armed 时零受影响——判定即：非
    /// 模式键且非 armed 一律 false）。
    private func consumeReaderKey(_ event: NSEvent) -> Bool {
        if event.keyCode == 53 { // ESC
            guard armedState.isArmed else { return false }
            exitFollowMode()
            return true
        }
        switch armedState.armedMode {
        case .markSet, .markJump:
            guard let char = event.charactersIgnoringModifiers?.first,
                  char.isASCII, char.isLetter else {
                // 其他键取消 armed 并放行原事件。
                armedState.cancel()
                onReaderHint?(nil)
                return false
            }
            let mode = armedState.consume()
            onReaderHint?(nil)
            if mode == .markSet {
                setMark(symbol: char)
            } else {
                jumpToMark(symbol: char)
            }
            return true
        case .follow:
            return consumeFollowKey(event)
        case .none:
            switch event.charactersIgnoringModifiers {
            case "m":
                armedState.arm(.markSet)
                onReaderHint?(L10n.marksArmSet)
                return true
            case "'":
                armedState.arm(.markJump)
                onReaderHint?(L10n.marksArmJump)
                return true
            case "f":
                return armFollowMode()
            default:
                return false
            }
        }
    }

    // MARK: marks（设标/跳回）

    /// 设标：小写＝文档行（doc_sha=本文件指纹），大写＝全局行（doc_sha=''
    /// 哨兵＋target_doc_sha=本文件指纹）。offset_y＝页内可见比例纯函数
    private func setMark(symbol: Character) {
        guard let store = marksStore,
              let docSHA = specFingerprintProvider(), !docSHA.isEmpty,
              let pageNumber = currentPageNumber(),
              let document, let pageObject = document.page(at: pageNumber - 1) else {
            onReaderHint?(L10n.marksStoreUnavailable)
            return
        }
        let pageBoundsInView = convert(pageObject.bounds(for: .cropBox), from: pageObject)
        let offset = MarkOffset.visibleRatio(pageBounds: pageBoundsInView,
                                             visibleRect: visibleRect)
        let isGlobal = symbol.isUppercase
        let now = Date().timeIntervalSince1970
        let mark = BookMark(
            docSHA: isGlobal ? "" : docSHA,
            symbol: String(symbol),
            targetDocSHA: isGlobal ? docSHA : nil,
            page: pageNumber,
            offsetY: offset,
            zoom: Double(scaleFactor),
            createdAt: now, modifiedAt: now)
        do {
            try store.set(mark, at: now)
            onReaderHint?(L10n.markSetDone(String(symbol)))
        } catch {
            onReaderHint?(L10n.marksStoreUnavailable)
        }
    }

    /// 跳回：小写查本文档行；大写查全局行——target 即本文档则页内跳，否则
    /// 指纹反查 bookID 经 onOpenBookPage 跨书（既有 openBookPage 管线）。
    /// 未命中如实提示「无此标记」，不静默不猜。
    private func jumpToMark(symbol: Character) {
        guard let store = marksStore,
              let docSHA = specFingerprintProvider(), !docSHA.isEmpty else {
            onReaderHint?(L10n.marksStoreUnavailable)
            return
        }
        guard let mark = try? store.mark(docSHA: docSHA, symbol: String(symbol)) else {
            onReaderHint?(L10n.markNotFound)
            return
        }
        if mark.targetDocSHA == nil || mark.targetDocSHA == docSHA {
            jumpWithinDocument(to: mark.page)
        } else {
            let bookID = try? store.bookID(fingerprint: mark.targetDocSHA ?? "")
            guard let bookID else {
                onReaderHint?(L10n.markTargetMissing)
                return
            }
            onOpenBookPage?(bookID, mark.page)
        }
    }

    private func jumpWithinDocument(to page: Int) {
        guard let document, page >= 1, page <= document.pageCount,
              let target = document.page(at: page - 1) else {
            onReaderHint?(L10n.markNotFound)
            return
        }
        onSameBookJump?()
        go(to: target)
    }

    /// 当前物理页（1 起；nil = 未落地/越界）。
    private func currentPageNumber() -> Int? {
        guard let document, let current = currentPage else { return nil }
        let index = document.index(for: current) + 1
        return index >= 1 && index <= document.pageCount ? index : nil
    }

    // MARK: follow 模式（f 键候选角标＋轮换降级处理）

    /// 进入 follow：取当前页 citationRects 既有缓存铺角标；空页/无候选短
    /// 提示不进模式（仍消费 f——不向 PDFView 透传无效键）。
    private func armFollowMode() -> Bool {
        guard let document, let current = currentPage else { return false }
        let pageIndex = document.index(for: current)
        let rects = citationRects[pageIndex] ?? []
        guard let page = document.page(at: pageIndex), !rects.isEmpty else {
            onReaderHint?(L10n.followNoCandidates)
            return true
        }
        followCandidates = rects.map { (bounds: $0.0, page: page, match: $0.1) }
        armedState.arm(.follow)
        installFollowBadges()
        updateRotationVisual()
        onReaderHint?(followStatus())
        return true
    }

    private func installFollowBadges() {
        removeAllFollowBadges()
        let labels = FollowBadgeLabels.labels(count: followCandidates.count)
        for (idx, candidate) in followCandidates.enumerated()
        where idx < labels.count {
            let viewBounds = convert(candidate.bounds, from: candidate.page)
            let badge = FollowBadgeView(letter: labels[idx])
            badge.frame = CGRect(x: viewBounds.midX - 9, y: viewBounds.midY - 9,
                                 width: 18, height: 18)
            addSubview(badge)
            followBadgeViews.append(badge)
        }
    }

    private func removeAllFollowBadges() {
        followBadgeViews.forEach { $0.removeFromSuperview() }
        followBadgeViews.removeAll()
    }

    /// 模式退出唯一出口：移除全部角标、还原轮换加深色、清候选、状态机
    /// 归零、收提示（不泄漏 subview）。
    private func exitFollowMode() {
        removeAllFollowBadges()
        if let annotation = followRotatedAnnotation {
            annotation.color = PDFDetailRepresentable.Coordinator.citationColor(hovered: false)
            followRotatedAnnotation = nil
        }
        followCandidates = []
        armedState.cancel()
        onReaderHint?(nil)
        needsDisplay = true
    }

    private func consumeFollowKey(_ event: NSEvent) -> Bool {
        let count = followCandidates.count
        switch event.keyCode {
        case 123: // ◀
            _ = armedState.retreatRotation(candidateCount: count)
            updateRotationVisual()
            onReaderHint?(followStatus())
            return true
        case 124, 49: // ▶ / 空格轮换（Sioyek preview N/M 对应物）
            _ = armedState.advanceRotation(candidateCount: count)
            updateRotationVisual()
            onReaderHint?(followStatus())
            return true
        case 36, 76, 108: // 回车（主/小键盘）选定当前轮换项
            selectFollowCandidate(at: armedState.rotationIndex)
            return true
        default:
            break
        }
        if let char = event.charactersIgnoringModifiers?.first,
           char.isASCII, char.isLetter {
            let labels = FollowBadgeLabels.labels(count: count)
            if let idx = labels.firstIndex(of: char.lowercased()) {
                selectFollowCandidate(at: idx)
                return true
            }
        }
        // 其他键：退出模式并放行原事件。
        exitFollowMode()
        return false
    }

    private func followStatus() -> String {
        L10n.followBanner(total: followCandidates.count,
                          current: armedState.rotationIndex + 1)
    }

    /// 选定候选：统一走 dispatchCitationTarget（mouseDown 同一分支），
    /// 完成即退模式。
    private func selectFollowCandidate(at index: Int) {
        defer { exitFollowMode() }
        guard followCandidates.indices.contains(index) else { return }
        dispatchCitationTarget(followCandidates[index].match)
    }

    /// 轮换视觉：当前项引文下划线加深（citationColor(hovered:) 既有色对），
    /// 旧项还原。
    private func updateRotationVisual() {
        if let annotation = followRotatedAnnotation {
            annotation.color = PDFDetailRepresentable.Coordinator.citationColor(hovered: false)
            followRotatedAnnotation = nil
        }
        guard case .armed(.follow) = armedState.phase,
              followCandidates.indices.contains(armedState.rotationIndex) else { return }
        let candidate = followCandidates[armedState.rotationIndex]
        let isCitation: (PDFAnnotation) -> Bool = { annotation in
            annotation.type == PDFAnnotationSubtype.underline.rawValue &&
            annotation.bounds == candidate.bounds &&
            (annotation.value(forAnnotationKey: AnnotationKindMarker.key) as? String) == AnnotationKindMarker.citation
        }
        if let annotation = candidate.page.annotations.first(where: isCitation) {
            annotation.color = PDFDetailRepresentable.Coordinator.citationColor(hovered: true)
            followRotatedAnnotation = annotation
        }
        needsDisplay = true
    }

    /// 命中的若是带 user 标记者内存标注，弹出操作菜单并返回 true；
    /// 标注上携带的 highlightID/color 键驱动换色/切样式/删除（落库后经
    /// onUserHighlightAdded 版本号重贴）。未命中返回 false 走默认行为。
    private func presentUserHighlightMenuIfNeeded(at event: NSEvent) -> Bool {
        let point = convert(event.locationInWindow, from: nil)
        guard let page = page(for: point, nearest: false),
              let annotation = page.annotation(at: convert(point, to: page)),
              (annotation.value(forAnnotationKey: AnnotationKindMarker.key) as? String) == AnnotationKindMarker.user,
              let store = highlightStore,
              let id = (annotation.value(forAnnotationKey: AnnotationKindMarker.highlightIDKey) as? NSNumber)?.int64Value
        else { return false }
        let colorRaw = (annotation.value(forAnnotationKey: AnnotationKindMarker.colorKey) as? String)
            ?? HighlightColor.yellow.rawValue
        let currentColor = HighlightColor(rawValue: colorRaw) ?? .yellow
        let currentStyle = annotation.type == PDFAnnotationSubtype.underline.rawValue ? "underline" : "highlight"
        let target = UserHighlightMenuTarget(
            id: id, currentColor: currentColor, currentStyle: currentStyle, store: store,
            onChanged: { [weak self] in self?.onUserHighlightAdded?() },
            onDelete: { [weak self] in self?.onUserHighlightDeleted?($0) })
        let menu = NSMenu()
        let colors: [(String, HighlightColor, Selector)] = [
            (L10n.menuHighlightYellow, .yellow, #selector(UserHighlightMenuTarget.recolorYellow)),
            (L10n.menuHighlightGreen, .green, #selector(UserHighlightMenuTarget.recolorGreen)),
            (L10n.menuHighlightBlue, .blue, #selector(UserHighlightMenuTarget.recolorBlue)),
            (L10n.menuHighlightRed, .red, #selector(UserHighlightMenuTarget.recolorRed)),
        ]
        for (title, _, selector) in colors {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
            item.target = target
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let toggle = NSMenuItem(
            title: currentStyle == "underline" ? L10n.changeToHighlight : L10n.changeToUnderline,
            action: #selector(UserHighlightMenuTarget.toggleStyle), keyEquivalent: "")
        toggle.target = target
        menu.addItem(toggle)
        let deleteItem = NSMenuItem(title: L10n.actionDelete,
                                    action: #selector(UserHighlightMenuTarget.deleteHighlight), keyEquivalent: "")
        deleteItem.target = target
        menu.addItem(deleteItem)
        // NSMenuItem.target is weak — keep the target alive with the menu.
        objc_setAssociatedObject(menu, "user-highlight-target", target, .OBJC_ASSOCIATION_RETAIN)
        menu.popUp(positioning: nil, at: point, in: self)
        return true
    }

    /// 事件点 → 引文命中（match + 覆盖该区间的 citation 标注 + 页索引）。
    private func citationMatch(at event: NSEvent)
        -> (match: CitationMatch, annotation: PDFAnnotation, pageIndex: Int)? {
        citationMatch(atViewPoint: convert(event.locationInWindow, from: nil))
    }

    private func citationMatch(atViewPoint point: NSPoint)
        -> (match: CitationMatch, annotation: PDFAnnotation, pageIndex: Int)? {
        guard let document, let page = page(for: point, nearest: false) else { return nil }
        let pageIndex = document.index(for: page)
        let pagePoint = convert(point, to: page)
        guard let entries = citationRects[pageIndex] else { return nil }
        for (bounds, match) in entries {
            // 命中区纵向放宽 2pt：细虚线本身只有零点几磅高。
            guard bounds.insetBy(dx: 0, dy: -2).contains(pagePoint) else { continue }
            let annotation = page.annotations.first {
                $0.type == PDFAnnotationSubtype.underline.rawValue &&
                $0.bounds == bounds &&
                ($0.value(forAnnotationKey: AnnotationKindMarker.key) as? String) == AnnotationKindMarker.citation
            }
            if let annotation { return (match, annotation, pageIndex) }
        }
        return nil
    }

    private func restoreHoveredCitation() {
        hoveredCitation?.color = PDFDetailRepresentable.Coordinator.citationColor(hovered: false)
        hoveredCitation = nil
    }

    /// Selection → utf16 range on its FIRST page: `PDFSelection.range(at:on:)`
    /// (selection-pages index 0 + that page) is the primary API
    /// (NSNotFound = unavailable); fallback is an anchored `range(of:)` of the
    /// selected text in the page string, measured in NSString/utf16 offsets.
    /// Final guard lives at the call site: 0 <= start < end <= page utf16 count.
    static func selectionUTF16Range(_ selection: PDFSelection, page: PDFPage) -> Range<Int>? {
        let ns = selection.range(at: 0, on: page)
        if ns.location != NSNotFound, ns.location >= 0, ns.length > 0, ns.length <= Int.max - ns.location {
            return ns.location..<(ns.location + ns.length)
        }
        guard let selected = selection.string, let pageText = page.string else { return nil }
        let trimmed = selected.trimmingCharacters(in: .whitespacesAndNewlines)
        let needle = trimmed.isEmpty ? selected : trimmed
        let found = (pageText as NSString).range(of: needle)
        guard found.location != NSNotFound, found.length > 0 else { return nil }
        return found.location..<(found.location + found.length)
    }

    @objc func copyVerifiedQuote() {
        Task { [weak self] in
            guard let self else { return }
            await self.writeVerifiedQuote(to: self.verifiedPasteboard)
        }
    }

    /// The explicit pasteboard argument lets the acceptance check use a
    /// private, named pasteboard instead of touching the user's clipboard.
    func writeVerifiedQuote(to board: NSPasteboard) async {
        copyGeneration &+= 1
        let generation = copyGeneration
        guard let source = verifiedSource, let document, let bookID = bookIDProvider(),
              document.documentURL?.standardizedFileURL == source.fileURL.standardizedFileURL
        else { onReaderHint?(L10n.quoteSourceChanged); return }
        guard !source.showsOCRText else { onReaderHint?(L10n.quoteOriginalOnly); return }
        guard let selection = currentSelection,
              let target = try? VerifiedQuote.capture(selection, in: document, bookID: bookID,
                                                       fingerprint: source.expectedFingerprint)
        else { onReaderHint?(L10n.quoteSingleSelection); return }
        let changeCount = board.changeCount
        onReaderHint?(L10n.verifyingQuote)
        let result = await Task.detached(priority: .userInitiated) {
            Result {
                guard source.companionMatches() else { throw VerifiedQuote.Failure.changedSource }
                return try VerifiedQuote.read(target, original: source.fileURL,
                                              fingerprint: source.expectedFingerprint)
            }
        }.value
        guard generation == copyGeneration, self.document === document,
              verifiedSource == source, bookIDProvider() == bookID else { return }
        switch result {
        case .failure(VerifiedQuote.Failure.changedSource):
            onReaderHint?(L10n.quoteSourceChanged)
        case .failure:
            onReaderHint?(L10n.quoteTextChanged)
        case .success(let quote):
            guard let current = currentSelection,
                  (try? VerifiedQuote.capture(current, in: document, bookID: bookID,
                                              fingerprint: source.expectedFingerprint)) == target
            else { onReaderHint?(L10n.quoteTextChanged); return }
            let context = citationContext()
            let text = L10n.verifiedQuote(exact: quote.exact, prefix: quote.prefix, suffix: quote.suffix,
                                          title: context.title, fileName: context.fileName, physical: target.page,
                                          label: quote.pageLabel, printed: printedPageProvider?(target.page),
                                          link: quote.url)
            guard board.changeCount == changeCount else { onReaderHint?(L10n.quoteClipboardChanged); return }
            board.clearContents()
            let written = board.setString(text, forType: .string)
            onReaderHint?(written ? L10n.quoteCopied : L10n.quotePasteFailed)
        }
    }

    static func physicalPage(of page: PDFPage, in document: PDFDocument?) -> Int? {
        guard let document, page.document === document else { return nil }
        let index = document.index(for: page)
        guard index >= 0, index < document.pageCount else { return nil }
        return index + 1
    }

    private func quoteMenuIfSelected() -> NSMenu? {
        guard let selection = currentSelection,
              let selectedText = selection.string else { return nil }
        let raw = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        let ctx = citationContext()
        guard !ctx.fileName.isEmpty else { return nil }
        // Physical page of the FIRST page carrying the selection.
        let firstPage = selection.pages.first
        let page = firstPage.flatMap { Self.physicalPage(of: $0, in: document) }
        let utf16Range = firstPage.flatMap { Self.selectionUTF16Range(selection, page: $0) }
            .flatMap { range -> Range<Int>? in
                guard let count = firstPage?.string?.utf16.count,
                      range.lowerBound >= 0, range.upperBound <= count,
                      range.lowerBound < range.upperBound else { return nil }
                return range
            }
        // 拿得到页面全文 + utf16 区间时，引文文本改走纯函数规整
        // （补全被切断的整词、合并换行）；拿不到就退回 raw（行为不变）。
        // 高亮/收藏仍用 utf16Range 原值，不用规整后的文本。
        let quote: String = {
            guard let text = firstPage?.string, let range = utf16Range,
                  let normalized = QuoteTextNormalizer.normalize(pageText: text, utf16Range: range),
                  !normalized.isEmpty else { return raw }
            return normalized
        }()
        let bookID = bookIDProvider()
        let printed = page.flatMap { printedPageProvider?($0) } ?? nil
        // 页码优先序 page_map 印刷页 → 声明的 /PageLabels 标签
        // （阿拉伯/罗马数字）→ 物理页。只采信文档结构声明过的标签
        // （PDFKit 对未声明文档会伪造 "1","2"…）；声明结果按文档缓存。
        let label: String? = {
            guard printed == nil, let docURL = documentURL, let pageObject = firstPage,
                  PageLabelDeclaration.cachedDeclaration(
                    documentKey: PageLabelDeclaration.documentKey(fileURL: docURL),
                    fileURL: docURL) else { return nil }
            return pageObject.label
        }()
        let target = QuoteMenuTarget(quote: quote, selectedText: selectedText, fileName: ctx.fileName,
                                     title: ctx.title, page: page,
                                     pageObject: firstPage, utf16Range: utf16Range,
                                     highlightStore: highlightStore, favoritesStore: favoritesStore,
                                     bookID: bookID, isOriginalView: isOriginalViewProvider(),
                                     onUserHighlightAdded: onUserHighlightAdded,
                                     onTranslate: onTranslateRequest,
                                     printedPage: printed, pageLabel: label)
        let menu = NSMenu()
        let verify = NSMenuItem(title: L10n.copyVerifiedQuote,
                                action: #selector(QuotePDFView.copyVerifiedQuote), keyEquivalent: "")
        verify.target = self
        menu.addItem(verify)
        menu.addItem(.separator())
        let items = [
            NSMenuItem(title: L10n.menuQuotationFaxue,
                       action: #selector(QuoteMenuTarget.copyQuotationFaxue), keyEquivalent: ""),
            NSMenuItem(title: L10n.menuQuotationZGF,
                       action: #selector(QuoteMenuTarget.copyQuotationZGF), keyEquivalent: ""),
            NSMenuItem(title: L10n.menuSourceCitation,
                       action: #selector(QuoteMenuTarget.copySourceCitation), keyEquivalent: ""),
            // （PDF 菜单部分）：纯引注项——只有出处、绝不含原文片段，
            // 与上方「复制直接引文（含原文）」两项在标签上明确区分。
            NSMenuItem(title: L10n.copyCitationFaxue,
                       action: #selector(QuoteMenuTarget.copyCitationFaxue), keyEquivalent: ""),
            NSMenuItem(title: L10n.copyCitationZGF,
                       action: #selector(QuoteMenuTarget.copyCitationZGF), keyEquivalent: ""),
            NSMenuItem(title: L10n.menuCopySelectedText,
                       action: #selector(QuoteMenuTarget.copySelectedText), keyEquivalent: ""),
        ]
        for item in items {
            item.target = target
            menu.addItem(item)
        }
        // 追加项：既有四项保持原序原样。「添加高亮」为四色子菜单；
        // 「添加到收藏」把当前页写入收藏（坐标 = 选区 utf16 区间，可空）。
        if target.canHighlight {
            let submenu = NSMenu()
            let colors: [(String, HighlightColor)] = [
                (L10n.menuHighlightYellow, .yellow), (L10n.menuHighlightGreen, .green),
                (L10n.menuHighlightBlue, .blue), (L10n.menuHighlightRed, .red),
            ]
            let selectors: [Selector] = [#selector(QuoteMenuTarget.addHighlightYellow),
                                         #selector(QuoteMenuTarget.addHighlightGreen),
                                         #selector(QuoteMenuTarget.addHighlightBlue),
                                         #selector(QuoteMenuTarget.addHighlightRed)]
            for (index, entry) in colors.enumerated() {
                let item = NSMenuItem(title: entry.0, action: selectors[index], keyEquivalent: "")
                item.target = target
                submenu.addItem(item)
            }
            let parent = NSMenuItem(title: L10n.menuAddHighlight, action: nil, keyEquivalent: "")
            parent.submenu = submenu
            menu.addItem(parent)
        }
        if target.canFavorite {
            let item = NSMenuItem(title: L10n.menuAddPageFavorite,
                                  action: #selector(QuoteMenuTarget.favoritePage), keyEquivalent: "")
            item.target = target
            menu.addItem(item)
        }
        // 划词翻译：预填 prompt 进既有 AI 确认门（预览→逐次确认，零请求
        // 保证不变）。AI 未配置时两项禁用并附提示行。
        menu.addItem(.separator())
        let aiOn = aiConfiguredProvider()
        let zhItem = NSMenuItem(title: L10n.quickTranslateZH,
                                action: #selector(QuoteMenuTarget.translateToZH), keyEquivalent: "")
        zhItem.target = target
        zhItem.isEnabled = aiOn
        menu.addItem(zhItem)
        let enItem = NSMenuItem(title: L10n.quickTranslateEN,
                                action: #selector(QuoteMenuTarget.translateToEN), keyEquivalent: "")
        enItem.target = target
        enItem.isEnabled = aiOn
        menu.addItem(enItem)
        if !aiOn {
            let hint = NSMenuItem(title: L10n.aiUnconfigured, action: nil, keyEquivalent: "")
            hint.isEnabled = false
            menu.addItem(hint)
        }
        // NSMenuItem.target is weak — keep the target alive with the menu.
        objc_setAssociatedObject(menu, "quote-target", target, .OBJC_ASSOCIATION_RETAIN)
        return menu
    }
}

extension QuotePDFView {
    /// Physical page (1-based) of the current selection's first page.
    var currentSelectionPageNumber: Int {
        currentSelection?.pages.first.flatMap { Self.physicalPage(of: $0, in: document) } ?? 0
    }
}

final class QuoteMenuTarget: NSObject {
    let quote: String
    let selectedText: String
    let fileName: String
    let title: String?
    let page: Int?
    /// reader state: first selection page + its utf16 range (nil when the
    /// range could not be located), stores + book identity (nil = disabled).
    let pageObject: PDFPage?
    let utf16Range: Range<Int>?
    let highlightStore: HighlightStore?
    let favoritesStore: FavoritesStore?
    let bookID: String?
    /// 引注页码接线：印刷页（经 PageNumberService 声明制换算；nil=未知回退物理页）
    let printedPage: Int?
    /// PDF /PageLabels 声明的页标签（仅声明过且为阿拉伯/罗马数字时
    /// 非 nil；quotation 的页码优先序 印刷页 → 页标签 → 物理页）。
    let pageLabel: String?
    /// 写入视图来源判定（构造时由 QuotePDFView.isOriginalViewProvider
    /// 取当前视图态——'original' = 原件视图，否则 'ocr'）。
    let isOriginalView: Bool
    /// 选区菜单「添加高亮」成功后回调（代表层据此 +1 版本号触发重贴）。
    let onUserHighlightAdded: (() -> Void)?
    /// 划词翻译请求（文本, 是否译成英文）；nil = 菜单项禁用。
    let onTranslate: ((String, Bool) -> Void)?

    init(quote: String, selectedText: String, fileName: String, title: String?, page: Int?,
         pageObject: PDFPage? = nil, utf16Range: Range<Int>? = nil,
         highlightStore: HighlightStore? = nil, favoritesStore: FavoritesStore? = nil,
         bookID: String? = nil, isOriginalView: Bool = false,
         onUserHighlightAdded: (() -> Void)? = nil,
         onTranslate: ((String, Bool) -> Void)? = nil,
         printedPage: Int? = nil, pageLabel: String? = nil) {
        self.quote = quote
        self.selectedText = selectedText
        self.fileName = fileName
        self.title = title
        self.page = page
        self.pageObject = pageObject
        self.utf16Range = utf16Range
        self.highlightStore = highlightStore
        self.favoritesStore = favoritesStore
        self.bookID = bookID
        self.printedPage = printedPage
        self.pageLabel = pageLabel
        self.isOriginalView = isOriginalView
        self.onUserHighlightAdded = onUserHighlightAdded
        self.onTranslate = onTranslate
    }

    var canHighlight: Bool {
        highlightStore != nil && bookID != nil && page != nil && pageObject != nil && utf16Range != nil
    }

    var canFavorite: Bool {
        favoritesStore != nil && bookID != nil && page != nil
    }

    private func paste(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc func copyQuotationFaxue() {
        paste(CitationFormatter.quotation(quote: quote, fileName: fileName, title: title,
                                          physicalPage: page, style: .faxueYinzhuShouce,
                                          printedPage: printedPage, pageLabel: pageLabel))
    }

    @objc func copyQuotationZGF() {
        paste(CitationFormatter.quotation(quote: quote, fileName: fileName, title: title,
                                          physicalPage: page, style: .zhongguoFaxue,
                                          printedPage: printedPage, pageLabel: pageLabel))
    }

    @objc func copySourceCitation() {
        paste(CitationFormatter.citation(fileName: fileName, title: title,
                                         physicalPage: page, style: .faxueYinzhuShouce,
                                         printedPage: printedPage, pageLabel: pageLabel))
    }

    /// （PDF 菜单部分）：纯引注（无原文片段），两种体例各一项。
    @objc func copyCitationFaxue() {
        paste(CitationFormatter.citation(fileName: fileName, title: title,
                                         physicalPage: page, style: .faxueYinzhuShouce,
                                         printedPage: printedPage, pageLabel: pageLabel))
    }

    @objc func copyCitationZGF() {
        paste(CitationFormatter.citation(fileName: fileName, title: title,
                                         physicalPage: page, style: .zhongguoFaxue,
                                         printedPage: printedPage, pageLabel: pageLabel))
    }

    @objc func copySelectedText() {
        paste(selectedText)
    }

    // MARK: 高亮 / 收藏（内存标注 + 索引库写入；原件永远只读）

    @objc func addHighlightYellow() { addHighlight(.yellow) }
    @objc func addHighlightGreen() { addHighlight(.green) }
    @objc func addHighlightBlue() { addHighlight(.blue) }
    @objc func addHighlightRed() { addHighlight(.red) }

    /// 写入 HighlightStore 并立即在内存页面上叠加同区间高亮标注
    /// （user 标记——检索命中清退不会带走它；颜色取 HighlightColor.colorHex；
    /// 记录选中文本作为抗漂移锚点）。写入带当前视图来源
    /// （默认 'ocr' / 原件 'original'），页码即产生选区的文件的物理页。
    private func addHighlight(_ color: HighlightColor) {
        guard let highlightStore, let bookID, let utf16Range, let pageObject, let page else { return }
        guard utf16Range.upperBound <= (pageObject.string?.utf16.count ?? 0) else { return }
        let anchor = String(quote.prefix(200))
        let viewSource = isOriginalView ? HighlightStore.viewSourceOriginal
                                        : HighlightStore.viewSourceOCR
        guard let newID = try? highlightStore.add(bookID: bookID, pageNumber: page,
                                                  utf16Start: utf16Range.lowerBound, utf16End: utf16Range.upperBound,
                                                  color: color, note: "", anchorText: anchor,
                                                  viewSource: viewSource)
        else { return }
        let ns = NSRange(location: utf16Range.lowerBound, length: utf16Range.upperBound - utf16Range.lowerBound)
        guard let selection = pageObject.selection(for: ns),
              let bounds = selection.bounds(for: pageObject) as CGRect? else { return }
        let annotation = QuotePDFView.makeUserAnnotation(id: newID, color: color,
                                                         style: "highlight", bounds: bounds)
        pageObject.addAnnotation(annotation)
        onUserHighlightAdded?()
    }

    @objc func favoritePage() {
        guard let favoritesStore, let bookID, let page else { return }
        _ = try? favoritesStore.add(.page(bookID: bookID, fileName: fileName, pageNumber: page,
                                          snippet: quote,
                                          utf16Start: utf16Range?.lowerBound,
                                          utf16End: utf16Range?.upperBound))
    }

    // MARK: 划词翻译（闭包由详情栏注入：预填 prompt → 既有 AI 确认门）

    @objc func translateToZH() { onTranslate?(quote, false) }
    @objc func translateToEN() { onTranslate?(quote, true) }
}

/// 点击既有用户高亮弹出的操作菜单目标（换色/切样式/删除）。
/// 全部走 HighlightStore 写接口 + onChanged 版本号重贴；内存标注、原件只读。
final class UserHighlightMenuTarget: NSObject {
    let id: Int64
    let currentColor: HighlightColor
    let currentStyle: String
    let store: HighlightStore
    let onChanged: () -> Void
    /// 删除上抛（AppState 软删 + toast 撤销通道；nil = 回退本地
    /// 软删——语义同为墓碑，只是无全局 toast）。
    let onDelete: ((Int64) -> Void)?

    init(id: Int64, currentColor: HighlightColor, currentStyle: String,
         store: HighlightStore, onChanged: @escaping () -> Void,
         onDelete: ((Int64) -> Void)? = nil) {
        self.id = id
        self.currentColor = currentColor
        self.currentStyle = currentStyle
        self.store = store
        self.onChanged = onChanged
        self.onDelete = onDelete
    }

    @objc func recolorYellow() { recolor(.yellow) }
    @objc func recolorGreen() { recolor(.green) }
    @objc func recolorBlue() { recolor(.blue) }
    @objc func recolorRed() { recolor(.red) }

    private func recolor(_ color: HighlightColor) {
        try? store.updateAppearance(id: id, color: color, style: currentStyle)
        onChanged()
    }

    @objc func toggleStyle() {
        let next = currentStyle == "underline" ? "highlight" : "underline"
        try? store.updateAppearance(id: id, color: currentColor, style: next)
        onChanged()
    }

    @objc func deleteHighlight() {
        // 软删（deleted_at 墓碑），硬删 API 保留不再由 UI 调用。
        if let onDelete {
            onDelete(id)
        } else {
            try? store.softDelete(id: id)
            onChanged()
        }
    }
}
