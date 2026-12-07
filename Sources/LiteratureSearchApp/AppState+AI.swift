import AppKit
import Foundation
import LiteratureCore
import LiteratureSearchUI

extension AppState {
    /// 按用途取路由配置。store 无档案 → nil（调用方走 legacy 单渠道）；
    /// 有档案但解析失败 → 抛错（调用方中止发送，不静默回退）。
    func aiRoutingConfiguration(for purpose: AIPurpose) throws -> AIConfiguration? {
        guard !aiProfiles.profiles.isEmpty else { return nil }
        switch aiProfiles.resolveConfiguration(for: purpose) {
        case .success(let cfg): return cfg
        case .failure(let e): throw e
        }
    }

    /// 发送/预览前按用途切换底层服务（路由接线）。store 有档案但解析
    /// 失败时抛错；空档案库不动现有配置。
    ///
    /// 分型扩展：经 OnDeviceRouter 分型——云端档案照旧（不探针，
    /// MarginNote 规则 2「不支持机型保留云端通路」：绝不把云端用户自动推
    /// 向端上）；端上档案先体检，不可用抛 AIProfileError.onDeviceUnavailable
    /// （类型化原因＋恢复指引，三处既有调用点的 catch 原样接住显示——
    /// 预览阶段就拦截，不构造确认、零发送）。界限写死：体检失败＝可降级
    /// 项（显式提示原因）；配置解析失败＝不可降级项（既有 fail-closed 语义
    /// 零变化）。
    func routeAIForPurpose(_ purpose: AIPurpose) throws {
        guard !aiProfiles.profiles.isEmpty else { return }
        let kind = aiProfiles.profile(for: purpose)?.kind
        let outcome: OnDeviceRouteOutcome
        switch aiProfiles.resolveConfiguration(for: purpose) {
        case .failure(let e):
            throw e   // 不可降级项（fail-closed 不变）
        case .success(let cfg):
            outcome = OnDeviceRouter.route(profileKind: kind, resolved: cfg,
                                           probe: onDeviceProbe)
        }
        switch outcome {
        case .cloud(let cfg):
            try ai.configure(cfg)
            aiRouteIsOnDevice = false
        case .onDevice(let cfg):
            try ai.configure(cfg)
            aiRouteIsOnDevice = true
        case .onDeviceUnavailable(let status):
            throw AIProfileError.onDeviceUnavailable(status)
        }
    }

    /// 「翻译 / 解释 / 语法拆解」：按模式预填 prompt 后走既有 AI 确认门
    /// （openGuard → 零 I/O 预览 → 逐次确认发送，未确认前零请求）。
    func makeQuoteAIPreview(_ quote: Quote, mode: QuoteAIMode = .translate) async {
        guard aiConfigured else { return }
        guard let hit = hit(for: quote) else {
            aiMessage = L10n.quoteBookMissing
            return
        }
        quoteHit = hit
        aiQuestion = mode.prompt
        await makeAIPreview(for: hit)
    }

    // MARK: AI (HTTPS-only, confirmation-gated, policy re-checked)

    func configureAI() {
        guard let url = URL(string: aiServiceURLString.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            aiMessage = "服务地址无效"
            return
        }
        let config = AIConfiguration(serviceURL: url,
                                     model: aiModel.trimmingCharacters(in: .whitespacesAndNewlines),
                                     apiKey: aiAPIKey.isEmpty ? nil : aiAPIKey)
        do {
            try ai.configure(config) // core enforces HTTPS + explicit model
            aiConfigured = true
            aiMessage = "已配置：\(url.absoluteString) / \(config.model)。发送前仍需逐次确认。"
        } catch {
            aiConfigured = false
            aiMessage = "配置被拒绝: \(error)"
        }
    }

    func makeAIPreview(for hit: SearchHit) async {
        if let reason = await openGuard(for: hit) { // policy + both fingerprints before ANY preview/send
            aiMessage = reason
            return
        }
        do { try routeAIForPurpose(aiActivePurpose) } catch {
            aiMessage = "AI 路由解析失败：\(error)"
            return
        }
        do {
            aiPreview = try ai.makePreview(question: aiQuestion.isEmpty ? "解释选中片段" : aiQuestion,
                                           selection: HitRouter.previewSelection(for: hit))
            aiPreviewKind = .plain
            aiAnswer = nil
            aiDecisions = []
        } catch {
            aiMessage = String(describing: error)
            aiPreview = nil
        }
    }

    func cancelAIPreview() {
        aiPreview = nil
    }

    // MARK: — AI 发送可取消
    //
    // 所有 AI 发送经 startAISend 统一入口：保存 Task 句柄与取消令牌、
    // 管理 aiSending。「停止」（cancelAISend）经令牌回调取消底层
    // URLSessionTask 真中断；取消后状态干净——aiSending 复位、不追加
    // 半截答案，preview 保留（重新点「确认发送」即可重试）。

    /// 「停止」按钮动作：取消进行中的 AI 请求并复位到可重新发送。
    func cancelAISend() {
        aiCancellationToken?.cancel()
        aiSendTask?.cancel()
        aiSendTask = nil
        aiCancellationToken = nil
        aiSending = false
        aiMessage = L10n.aiSendCancelled
    }

    /// 发送统一入口。`allowed` 由调用方按既有 send-time 复检规则备好；
    /// onSuccess 在主线程回调（Task 继承 AppState 的 @MainActor）。
    ///
    /// 按当前路由选档取 transport（cloudTransport/onDeviceTransport）；
    /// 断网降级（方向性写死）：仅「云端→端上」自动重发一次且必须
    /// 披露（OnDeviceDegrade.shouldRetryOnOnDevice 判定）；「端上→云端」自动
    /// 重试路径不存在——端上失败显式报错，上云必须用户显式改绑云端档案并
    /// 重新过预览确认。
    /// 段级降级处理归因：证据段集合非空（混合检索路径）→
    /// resolveWithParagraphs（para 必须落在请求证据段集合内）；nil/空＝
    /// 页级现状语义逐字节不变。
    private static func decideReferences(_ references: [AIReference], allowed: [AllowedSource],
                                         evidenceParagraphs: Set<SemanticAnchor>?) -> [ReferenceDecision] {
        guard let evidenceParagraphs, !evidenceParagraphs.isEmpty else {
            return ReferenceResolver.resolve(references, allowedSources: allowed)
        }
        return ReferenceResolver.resolveWithParagraphs(references, allowedSources: allowed,
                                                       evidenceParagraphs: evidenceParagraphs)
    }

    private func startAISend(preview: AIPreview, allowed: [AllowedSource],
                             evidenceParagraphs: Set<SemanticAnchor>? = nil,
                             onSuccess: @escaping (AIParsedResponse, [ReferenceDecision]) -> Void) {
        guard !aiSending else {
            aiMessage = L10n.aiAlreadySending
            return
        }
        guard let confirmation = AIConfirmation(explicit: true, previewID: preview.id) else {
            aiMessage = "确认无效"
            return
        }
        let routeIsOnDevice = aiRouteIsOnDevice
        let transport: AITransport = (routeIsOnDevice ? (onDeviceTransport ?? cloudTransport) : cloudTransport)
        let token = AICancellationToken()
        aiCancellationToken = token
        aiSending = true
        aiSendTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.aiSending = false
                if self.aiCancellationToken === token { self.aiCancellationToken = nil }
            }
            do {
                let response = try await self.ai.send(preview: preview, confirmation: confirmation,
                                                      transport: transport, cancellation: token)
                let decisions = Self.decideReferences(response.references, allowed: allowed,
                                                      evidenceParagraphs: evidenceParagraphs)
                onSuccess(response, decisions)
            } catch AIAssistantError.cancelled {
                self.aiMessage = L10n.aiSendCancelled
            } catch is CancellationError {
                self.aiMessage = L10n.aiSendCancelled
            } catch {
                // 云端原错误保留绑定，端上重发失败时并置呈现。
                let cloudError = error
                // 断网降级：云端路由＋连接类错误＋探针可用 → 端上重发一次＋披露。
                let probeStatus = self.onDeviceProbe?.status()
                if let onDeviceTransport = self.onDeviceTransport,
                   OnDeviceDegrade.shouldRetryOnOnDevice(currentRouteIsOnDevice: routeIsOnDevice,
                                                         error: error, probeStatus: probeStatus) {
                    do {
                        let retry = try await self.ai.send(preview: preview, confirmation: confirmation,
                                                           transport: onDeviceTransport, cancellation: token)
                        let decisions = Self.decideReferences(retry.references, allowed: allowed,
                                                              evidenceParagraphs: evidenceParagraphs)
                        // 低2：降级生效后同步选档标记（下次
                        // 发送仍会经 routeAIForPurpose 重置，此处消除残留）。
                        self.aiRouteIsOnDevice = true
                        self.aiMessage = L10n.aiDegradeNotice(String(describing: error))
                        onSuccess(retry, decisions)
                    } catch {
                        // 结构债 (e)：重发途中用户取消＝
                        // 已停止语义，按取消文案呈现，不与云端错误并置成「失败」。
                        if error is CancellationError || (error as? AIAssistantError) == .cancelled {
                            self.aiMessage = L10n.aiSendCancelled
                        } else {
                            // 重发失败时两错并置——
                            // 原云端错误（cloudError）不得被重发错误遮蔽丢弃。
                            self.aiMessage = "AI 请求失败: \(error)；云端原错误：\(cloudError)"
                        }
                    }
                } else {
                    self.aiMessage = "AI 请求失败: \(error)"
                }
            }
        }
    }

    func sendAIConfirmed() async {
        guard let preview = aiPreview else { return }
        do { try routeAIForPurpose(aiActivePurpose) } catch {
            aiMessage = "AI 路由解析失败：\(error)"
            return
        }
        if !preview.selections.isEmpty {
            // 按预览分型分派（RCS/速读/综述各自流程；综合照旧）。
            switch aiPreviewKind {
            case .rcs:
                await runRCSConfirmed()
                return
            case .speedRead:
                await sendSpeedReadConfirmed()
                return
            case .review:
                await sendReviewConfirmed()
                return
            case .plain, .synthesis:
                break
            }
            await sendSynthesisConfirmed()
            return
        }
        await sendPreview(preview) { [weak self] response, decisions in
            self?.aiAnswer = response.answerText
            self?.aiDecisions = decisions
            self?.aiPreview = nil
            self?.appendAIChatTurns(preview: preview, answer: response.answerText, decisions: decisions)
        }
    }

    // MARK: Multi-snippet compare (each snippet: its own preview + explicit confirmation)

    func buildComparePreviews() async {
        compareQueue = []
        compareResults = []
        for hit in hits where compareSelectionIDs.contains(Self.key(for: hit)) {
            if await openGuard(for: hit) != nil { continue } // policy + both fingerprints per snippet
            do {
                compareQueue.append(try ai.makePreview(question: aiQuestion.isEmpty ? "解释选中片段" : aiQuestion,
                                                       selection: HitRouter.previewSelection(for: hit)))
            } catch {
                aiMessage = String(describing: error)
                return
            }
        }
    }

    func sendComparePreview(_ preview: AIPreview) async {
        await sendPreview(preview) { [weak self] response, decisions in
            self?.compareResults.append(CompareResult(preview: preview, answer: response.answerText, decisions: decisions))
            self?.compareQueue.removeAll { $0.id == preview.id }
        }
    }

    // MARK: Multi-evidence synthesis (PaperQA2-style, per approved upgrade)
    //
    // One confirmed request over ALL selected passages; the answer must cite
    // (bookID, page) pairs from those passages only. Every passage passes the
    // open guard at preview time AND at send time; references resolve against
    // exactly the sent sources.

    func buildSynthesisPreview() async {
        guard aiConfigured else { return }
        let selected = hits.filter { compareSelectionIDs.contains(Self.key(for: $0)) }
        guard !selected.isEmpty else {
            aiMessage = "综合需要至少一条证据：请在结果上右键「加入综合证据」"
            return
        }
        var selections: [AIPreview.Selection] = []
        for hit in selected {
            if await openGuard(for: hit) != nil { continue } // policy + both fingerprints per passage
            selections.append(HitRouter.previewSelection(for: hit))
        }
        do {
            let question = aiQuestion.isEmpty ? "综合以上文献片段回答问题，并逐条标注引用来源" : aiQuestion
            aiPreview = try ai.makeSynthesisPreview(question: question, selections: selections)
            aiPreviewKind = .synthesis
            aiAnswer = nil
            aiDecisions = []
        } catch {
            aiMessage = String(describing: error)
        }
    }

    func sendSynthesisConfirmed() async {
        guard let preview = aiPreview, !preview.selections.isEmpty else { return }
        do { try routeAIForPurpose(aiActivePurpose) } catch {
            aiMessage = "AI 路由解析失败：\(error)"
            return
        }
        // Send-time re-check: EVERY passage must still pass policy + fingerprints.
        for sel in preview.selections {
            if let hit = hits.first(where: { $0.bookID == sel.bookID && $0.physicalPage == sel.physicalPage }),
               let reason = await openGuard(for: hit) {
                aiMessage = reason
                return
            }
        }
        let allowed: [AllowedSource] = preview.selections.map { sel in
            AllowedSource(bookID: sel.bookID,
                          pageCount: hits.first(where: { $0.bookID == sel.bookID })?.pageCount ?? 1,
                          fingerprint: sel.fingerprint)
        }
        //selections 携带段号（仅混合检索路径）→ 生成后段级
        // 降级处理归因；既有页级路径集合为空 → 页级判定语义逐字节不变。
        let evidenceParagraphs = Set(preview.selections.compactMap { sel in
            sel.para.map { SemanticAnchor(bookID: sel.bookID, page: sel.physicalPage, paraIndex: $0) }
        })
        // Task 句柄与取消令牌由 startAISend 统一保存。
        startAISend(preview: preview, allowed: allowed, evidenceParagraphs: evidenceParagraphs) { [weak self] response, decisions in
            self?.aiAnswer = response.answerText
            self?.aiDecisions = decisions
            self?.aiPreview = nil
            self?.appendAIChatTurns(preview: preview, answer: response.answerText, decisions: decisions)
        }
    }

    // MARK: — RCS 逐块评分摘要（先打分压缩、后入最终上下文）
    //
    // 入口复用综合证据的选择机制（compareSelectionIDs＋openGuard 逐块）；
    // 计划预览（makeRCSPlanPreview）披露「将发 N+1 次请求」，确认经既有
    // previewCard → sendAIConfirmed → runRCSConfirmed，确认门绑定 previewID
    // （RCSPipeline 入口再验一次，零确认/绑错＝零 transport 调用）。

    /// 页码标签换算（声明制）：printed 页码优先，未知显式 nil（绝不猜）。
    /// 速读卡锚点显示亦复用（AIPreviewPanel.speedReadAnchorText）。
    func rcsPageLabelText(bookID: String, physicalPage: Int) -> String? {
        guard let s = try? storeOrOpen() else { return nil }
        let printed = PageNumberService.forStore(s).printedPage(bookID: bookID, physical: physicalPage)
        guard let printed else { return nil }
        return "印刷页 \(printed)"
    }

    func buildRCSPreview() async {
        guard aiConfigured else { return }
        do { try routeAIForPurpose(aiActivePurpose) } catch {
            aiMessage = "AI 路由解析失败：\(error)"
            return
        }
        let selected = hits.filter { compareSelectionIDs.contains(Self.key(for: $0)) }
        guard !selected.isEmpty else {
            aiMessage = L10n.rcsNeedsSelection
            return
        }
        var selections: [AIPreview.Selection] = []
        for hit in selected {
            if await openGuard(for: hit) != nil { continue }
            selections.append(HitRouter.previewSelection(for: hit))
        }
        do {
            let question = aiQuestion.isEmpty ? "综合以上文献片段回答问题，并逐条标注引用来源" : aiQuestion
            let preview = try ai.makeRCSPlanPreview(question: question, selections: selections)
            // 页码标签主线程预计算（@Sendable 闭包内不触 MainActor 隔离面）；
            // 键 "bookID#page"，缺项＝未知，计划层显式「页码未知」。
            var labels: [String: String] = [:]
            for sel in preview.selections {
                if let label = rcsPageLabelText(bookID: sel.bookID, physicalPage: sel.physicalPage) {
                    labels["\(sel.bookID)#\(sel.physicalPage)"] = label
                }
            }
            // 计划块与预览同源同量；previewID 绑定整条流程（单确认绑整计划）。
            let snapshotLabels = labels
            let built = try RCSContextBuilder.makePlan(
                question: question, selections: preview.selections,
                pageLabel: { bookID, page in snapshotLabels["\(bookID)#\(page)"] })
            rcsPlan = RCSPlan(previewID: preview.id, question: built.question, blocks: built.blocks)
            aiPreview = preview
            aiPreviewKind = .rcs
            aiAnswer = nil
            aiDecisions = []
            rcsOutcome = nil
        } catch {
            aiMessage = String(describing: error)
        }
    }

    private func runRCSConfirmed() async {
        guard let preview = aiPreview, let plan = rcsPlan, plan.previewID == preview.id else { return }
        // Send-time re-check: EVERY passage must still pass policy + fingerprints.
        for sel in preview.selections {
            if let hit = hits.first(where: { $0.bookID == sel.bookID && $0.physicalPage == sel.physicalPage }),
               let reason = await openGuard(for: hit) {
                aiMessage = reason
                return
            }
        }
        guard let configuration = ai.configuration else {
            aiMessage = "AI 路由解析失败：无可用配置"
            return
        }
        guard let confirmation = AIConfirmation(explicit: true, previewID: preview.id) else {
            aiMessage = "确认无效"
            return
        }
        let allowed: [AllowedSource] = preview.selections.map { sel in
            AllowedSource(bookID: sel.bookID,
                          pageCount: hits.first(where: { $0.bookID == sel.bookID })?.pageCount ?? 1,
                          fingerprint: sel.fingerprint)
        }
        let transport: AITransport = (aiRouteIsOnDevice ? (onDeviceTransport ?? cloudTransport) : cloudTransport)
        let token = AICancellationToken()
        aiCancellationToken = token
        aiSending = true
        rcsLedger.reset()
        aiSendTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.aiSending = false
                if self.aiCancellationToken === token { self.aiCancellationToken = nil }
            }
            do {
                let outcome = try await RCSPipeline.run(plan: plan, configuration: configuration,
                                                        confirmation: confirmation, transport: transport,
                                                        cancellation: token, ledger: self.rcsLedger)
                self.rcsOutcome = outcome
                if let answer = outcome.answer {
                    let decisions = ReferenceResolver.resolve(answer.references, allowedSources: allowed)
                    self.aiAnswer = answer.answerText
                    self.aiDecisions = decisions
                    self.appendAIChatTurns(preview: preview, answer: answer.answerText, decisions: decisions)
                } else {
                    self.aiAnswer = nil
                    self.aiMessage = L10n.rcsAllFilteredNote
                }
                self.aiPreview = nil
            } catch AIAssistantError.cancelled {
                self.aiMessage = L10n.aiSendCancelled
            } catch is CancellationError {
                self.aiMessage = L10n.aiSendCancelled
            } catch {
                self.aiMessage = "AI 请求失败: \(error)"
            }
        }
    }

    // MARK: — 四段式速读（综合通道＋预设问题模板，零新门）
    //
    // 预览 question 即四问全文（用户看到的就是将发送的）；发送复用综合
    // 通道全链（openGuard 逐块＋send-time 复检＋startAISend 确认门）；结果
    // 解析成速读卡，解析失败整卡降级为普通 answer 显示（不崩不编造）。

    func buildSpeedReadPreview() async {
        guard aiConfigured else { return }
        do { try routeAIForPurpose(aiActivePurpose) } catch {
            aiMessage = "AI 路由解析失败：\(error)"
            return
        }
        let selected = hits.filter { compareSelectionIDs.contains(Self.key(for: $0)) }
        guard !selected.isEmpty else {
            aiMessage = L10n.speedReadNeedsSelection
            return
        }
        var selections: [AIPreview.Selection] = []
        for hit in selected {
            if await openGuard(for: hit) != nil { continue }
            selections.append(HitRouter.previewSelection(for: hit))
        }
        // 预算裁剪（纯函数，未确认零副作用）；丢弃计数如实显示。
        let budget = SpeedReadBudget.trim(selections: selections)
        speedReadDroppedChars = budget.droppedCharCount
        do {
            let question = SpeedReadQuestionBuilder.build(selections: budget.selections, question: aiQuestion)
            aiPreview = try ai.makeSynthesisPreview(question: question, selections: budget.selections)
            aiPreviewKind = .speedRead
            aiAnswer = nil
            aiDecisions = []
            speedReadCard = nil
        } catch {
            aiMessage = String(describing: error)
        }
    }

    private func sendSpeedReadConfirmed() async {
        guard let preview = aiPreview, !preview.selections.isEmpty else { return }
        for sel in preview.selections {
            if let hit = hits.first(where: { $0.bookID == sel.bookID && $0.physicalPage == sel.physicalPage }),
               let reason = await openGuard(for: hit) {
                aiMessage = reason
                return
            }
        }
        let allowed: [AllowedSource] = preview.selections.map { sel in
            AllowedSource(bookID: sel.bookID,
                          pageCount: hits.first(where: { $0.bookID == sel.bookID })?.pageCount ?? 1,
                          fingerprint: sel.fingerprint)
        }
        startAISend(preview: preview, allowed: allowed) { [weak self] response, decisions in
            guard let self else { return }
            self.aiAnswer = response.answerText
            self.aiDecisions = decisions
            // 解析失败=整卡降级为普通 answer（aiAnswer 已设，卡为 nil）。
            self.speedReadCard = SpeedReadCardParser.parse(answerText: response.answerText)
            self.aiPreview = nil
            self.appendAIChatTurns(preview: preview, answer: response.answerText, decisions: decisions)
        }
    }

    // MARK: — 综述自检反馈循环（单确认绑整计划）
    //
    // 草稿＝综合通道（综述指令：结构化长文＋每断言带 [n] 引用号＋只准引用
    // 所给 passages）；确认后同一 confirmation 绑定自检 runner（逐 leg 再验
    // previewID）。补块检索走 SearchService.searchDetailed 只读（零检索路径
    // 改动）；「采用」只写内存 transcript 与剪贴板，不自动写批注库。

    static let reviewInstruction = "请基于以下证据块写一篇结构化综述：背景、分论点与结论分段展开；每条断言句末带 [n] 引用号标注所依据的证据块编号；只准引用所给 passages；证据不含的内容不要写。"

    func buildReviewPreview() async {
        guard aiConfigured else { return }
        do { try routeAIForPurpose(aiActivePurpose) } catch {
            aiMessage = "AI 路由解析失败：\(error)"
            return
        }
        let selected = hits.filter { compareSelectionIDs.contains(Self.key(for: $0)) }
        guard !selected.isEmpty else {
            aiMessage = L10n.reviewNeedsSelection
            return
        }
        var selections: [AIPreview.Selection] = []
        for hit in selected {
            if await openGuard(for: hit) != nil { continue }
            selections.append(HitRouter.previewSelection(for: hit))
        }
        do {
            let question = aiQuestion.isEmpty ? Self.reviewInstruction : aiQuestion
            aiPreview = try ai.makeReviewPreview(question: question, selections: selections)
            aiPreviewKind = .review
            aiAnswer = nil
            aiDecisions = []
            reviewOutcome = nil
        } catch {
            aiMessage = String(describing: error)
        }
    }

    /// 本地检索闭包（自检补块用；只读公共 API，零检索路径改动）。
    private func retrieveForReview(_ query: String) -> [SearchHit] {
        guard let s = try? storeOrOpen() else { return [] }
        let service = SearchService(store: s, policy: policy)
        return (try? service.searchDetailed(query).hits) ?? []
    }

    /// 补块入证据集前的双指纹复检（=openGuard
    /// 查询/打开时复查政策＋原文件 sha256＋OCR 指纹；对原文件内容漂移、
    /// 排除策略命中、OCR 配对缺失一律 fail-closed 拒绝）。
    @MainActor
    func verifySupplementHit(_ hit: SearchHit) async -> Bool {
        await openGuard(for: hit) == nil
    }

    private func sendReviewConfirmed() async {
        guard let preview = aiPreview, !preview.selections.isEmpty else { return }
        for sel in preview.selections {
            if let hit = hits.first(where: { $0.bookID == sel.bookID && $0.physicalPage == sel.physicalPage }),
               let reason = await openGuard(for: hit) {
                aiMessage = reason
                return
            }
        }
        guard let configuration = ai.configuration else {
            aiMessage = "AI 路由解析失败：无可用配置"
            return
        }
        guard let confirmation = AIConfirmation(explicit: true, previewID: preview.id) else {
            aiMessage = "确认无效"
            return
        }
        let allowed: [AllowedSource] = preview.selections.map { sel in
            AllowedSource(bookID: sel.bookID,
                          pageCount: hits.first(where: { $0.bookID == sel.bookID })?.pageCount ?? 1,
                          fingerprint: sel.fingerprint)
        }
        let transport: AITransport = (aiRouteIsOnDevice ? (onDeviceTransport ?? cloudTransport) : cloudTransport)
        let evidence = preview.selections.map { AIRequestPayload.SelectionPayload($0) }
        let token = AICancellationToken()
        aiCancellationToken = token
        aiSending = true
        reviewLedger.reset()
        aiSendTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.aiSending = false
                if self.aiCancellationToken === token { self.aiCancellationToken = nil }
            }
            do {
                // leg 1：草稿（综合通道全链；确认绑定同一 previewID）。
                // 低3：草稿 leg 同样入账本（账本基准完整；
                // 字节按同形综合载荷计）。
                if !evidence.isEmpty {
                    // 载荷构造收在 Core（AIRequestPayload memberwise init
                    // internal），App 层只取字节基准。
                    self.reviewLedger.record(name: "草稿",
                                             requestBytes: AIRequestMetrics.synthesisPayloadBytes(
                                                model: configuration.model,
                                                question: preview.question,
                                                evidence: evidence,
                                                citationNote: AIAssistantService.synthesisCitationNote),
                                             ok: true)
                }
                let draft = try await self.ai.send(preview: preview, confirmation: confirmation,
                                                   transport: transport, cancellation: token)
                // legs 2+：自检循环（逐断言→补块/删句→改写→防坍缩门）。
                let outcome = try await ReviewSelfCheckRunner.run(
                    draft: draft.answerText, planPreviewID: preview.id,
                    configuration: configuration, confirmation: confirmation,
                    transport: transport, cancellation: token, ledger: self.reviewLedger,
                    evidence: evidence,
                    retrieve: { [weak self] query in
                        // SearchService 挂主线程隔离面：跨 actor await 取数。
                        guard let self else { return [] }
                        return await self.retrieveForReview(query)
                    },
                    // 生产 verify 显式接线——
                    // openGuard 真·双指纹复检（政策＋原文件 sha256＋OCR 指纹；
                    // 注意 SearchService.verifyCitation 只比索引存量指纹，
                    // 对补块恒过＝空转，不作生产实现）。openGuard 挂
                    // @MainActor，故闭包为 async 跨 actor 调用。
                    verify: { [weak self] hit in
                        guard let self else { return false }
                        return await self.verifySupplementHit(hit)
                    })
                self.reviewOutcome = outcome
                self.aiAnswer = outcome.finalDraft
                self.aiDecisions = ReferenceResolver.resolve(draft.references, allowedSources: allowed)
                self.aiPreview = nil
                self.appendAIChatTurns(preview: preview, answer: outcome.finalDraft,
                                       decisions: self.aiDecisions)
            } catch AIAssistantError.cancelled {
                self.aiMessage = L10n.aiSendCancelled
            } catch is CancellationError {
                self.aiMessage = L10n.aiSendCancelled
            } catch {
                self.aiMessage = "AI 请求失败: \(error)"
            }
        }
    }

    //「采用」：只写内存 transcript 与剪贴板，不自动写批注库；
    /// 存为批注留后续。
    func adoptReviewOutcome() {
        guard let outcome = reviewOutcome else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(outcome.finalDraft, forType: .string)
        aiMessage = L10n.reviewAdoptedNote
    }

    func discardReviewOutcome() {
        reviewOutcome = nil
        aiMessage = L10n.reviewDiscardedNote
    }

    /// transcript helper: appends the user turn (the confirmed question)
    /// and the assistant turn (the answer + derived citations). Called only on
    /// the success path after aiAnswer/aiDecisions are published; a total
    /// failure (throw before any answer text) appends nothing.
    private func appendAIChatTurns(preview: AIPreview, answer: String, decisions: [ReferenceDecision]) {
        let nextID = (aiTranscript.last?.id ?? 0) + 1
        aiTranscript.append(AIChatTurn(id: nextID, role: .user, text: preview.question, citations: []))
        aiTranscript.append(AIChatTurn(id: nextID + 1, role: .assistant, text: answer,
                                       citations: aiCitations(for: preview, decisions: decisions)))
    }

    /// citation derivation (transcript level only — the core service is
    /// untouched). Accepted decisions contribute (bookID, page) → fileName via
    /// the bookNames table (`@Published var bookNames`, filled from
    /// IndexStore.BookRow.id → fileName in applyCoverage). A selection whose
    /// book has NO accepted decision still cites what was actually sent: its
    /// own provenance (book fileName + physical page). Rejected decisions
    /// never produce a citation.
    /// 回答展示前对每条引用执行校验：bookID 仍在库且状态 ok + 页码 ≤ 页数 + 指纹未漂移。
    private func aiCitations(for preview: AIPreview, decisions: [ReferenceDecision]) -> [AICitation] {
        var out: [AICitation] = []
        var seen = Set<String>()
        let passages = preview.selections.isEmpty ? [preview.selection] : preview.selections
        let fingerprintByBook = Dictionary(passages.map { ($0.bookID, $0.fingerprint) }, uniquingKeysWith: { a, _ in a })

        for decision in decisions {
            if case .accepted(let bookID, let page) = decision {
                let fileName = bookNames[bookID] ?? bookID
                if seen.insert("\(fileName)#\(page)").inserted {
                    let fp = fingerprintByBook[bookID] ?? ""
                    let valid = isCitationValid(bookID: bookID, page: page, expectedFingerprint: fp)
                    out.append(AICitation(fileName: fileName, page: page, isValid: valid, bookID: bookID, expectedFingerprint: fp))
                }
            }
        }
        for sel in passages where !decisions.contains(where: { decision in
            if case .accepted(let bookID, let page) = decision {
                return bookID == sel.bookID && page == sel.physicalPage
            }
            return false
        }) {
            let fileName = bookNames[sel.bookID] ?? sel.bookID
            if seen.insert("\(fileName)#\(sel.physicalPage)").inserted {
                let valid = isCitationValid(bookID: sel.bookID, page: sel.physicalPage, expectedFingerprint: sel.fingerprint)
                out.append(AICitation(fileName: fileName, page: sel.physicalPage, isValid: valid, bookID: sel.bookID, expectedFingerprint: sel.fingerprint))
            }
        }
        return out
    }

    /// 校验出处页在当前索引中仍有效：bookID 仍在库且状态 ok + 页码 ≤ 页数 + 指纹未漂移
    func isCitationValid(bookID: String, page: Int, expectedFingerprint: String) -> Bool {
        guard let s = try? storeOrOpen() else { return false }
        let searchService = SearchService(store: s, policy: policy)
        return (try? searchService.verifyCitation(bookID: bookID, page: page, expectedFingerprint: expectedFingerprint)) ?? false
    }

    func isCitationValid(_ citation: AICitation) -> Bool {
        guard let bookID = citation.bookID, let fp = citation.expectedFingerprint else {
            return citation.isValid
        }
        return isCitationValid(bookID: bookID, page: citation.page, expectedFingerprint: fp)
    }

    public func clearAIChat() {
        aiTranscript.removeAll()
    }

    private func sendPreview(_ preview: AIPreview, completion: @escaping (AIParsedResponse, [ReferenceDecision]) -> Void) async {
        // Re-check policy + BOTH fingerprints at SEND time; drift refuses the send.
        // The lookup pool includes the quote-synthesized hit (每日一句) so the
        // send-time guard is not weakened for quote-sourced previews.
        if let hit = (hits + [quoteHit].compactMap { $0 })
            .first(where: { $0.bookID == preview.selection.bookID && $0.physicalPage == preview.selection.physicalPage }),
           let reason = await openGuard(for: hit) {
            aiMessage = reason
            return
        }
        let allowed: [AllowedSource] = [AllowedSource(
            bookID: preview.selection.bookID,
            pageCount: hits.first(where: { $0.bookID == preview.selection.bookID })?.pageCount ?? 1,
            fingerprint: preview.selection.fingerprint
        )]
        // Task 句柄与取消令牌由 startAISend 统一保存。
        startAISend(preview: preview, allowed: allowed) { [weak self] response, decisions in
            completion(response, decisions)
            self?.appendAIChatTurns(preview: preview, answer: response.answerText, decisions: decisions)
        }
    }

}
