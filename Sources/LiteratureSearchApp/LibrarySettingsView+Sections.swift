import SwiftUI
import LiteratureCore
import LiteratureSearchUI

// MARK: - LibrarySettingsView 分组 Section 与规则管理

extension LibrarySettingsView {

    var librarySection: some View {
        Section {
            libraryBar
        } header: {
            HStack(spacing: DS.Spacing.xs) {
                SealBadge()
                Text(L10n.librarySection)
                    .font(DS.Font.displaySection)
            }
        }
    }

    var booksSection: some View {
        Section {
            booksPanel
            // 印刷页码 sidecar 手动导入入口（声明制；存储基准恒为
            // 物理页，未声明页如实显示未知——原书 docs/PAGE-BASIS.md）。
            HStack(spacing: DS.Spacing.sm) {
                Button(L10n.pageMapImportButton) {
                    state.importPageMapSidecar()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel(L10n.pageMapImportButton)
            }
            Text(L10n.pageMapImportNote)
                .font(.caption2)
                .foregroundStyle(DS.Color.inkTertiary(theme, scheme))
            if let message = state.pageMapImportMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
                    .accessibilityLabel(message)
            }
        } header: {
            HStack(spacing: DS.Spacing.xs) {
                SealBadge()
                Text(L10n.booksSection)
                    .font(DS.Font.displaySection)
            }
        }
    }

    // MARK: 自动归类（规则即数据；两处显式时机——入库批末/本按钮）

    var classificationSection: some View {
        Section {
            Text(L10n.classificationHint)
                .font(.caption2)
                .foregroundStyle(DS.Color.inkTertiary(theme, scheme))
            if classificationRules.isEmpty {
                Text(L10n.classificationEmpty)
                    .font(.caption)
                    .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
            }
            ForEach(classificationRules) { rule in
                classificationRow(rule)
            }
            classificationAddRow
            HStack(spacing: DS.Spacing.sm) {
                Button(L10n.classificationRunNow) {
                    state.runClassificationNow()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(state.classificationStore == nil)
                if !state.classificationMessage.isEmpty {
                    Text(state.classificationMessage)
                        .font(.caption)
                        .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
                }
            }
            if let counts = classificationCounts {
                Text(counts)
                    .font(.caption2)
                    .foregroundStyle(DS.Color.inkTertiary(theme, scheme))
            }
        } header: {
            HStack(spacing: DS.Spacing.xs) {
                SealBadge()
                Text(L10n.classificationSection)
                    .font(DS.Font.displaySection)
            }
        }
        .onAppear { reloadClassification() }
    }

    // MARK: 批注加密（开关＋说明；默认关）

    var annotationEncryptionSection: some View {
        Section {
            Toggle(L10n.annotationEncryptionToggle, isOn: $annotationEncryptionEnabled)
            Text(L10n.annotationEncryptionNote)
                .font(.caption2)
                .foregroundStyle(DS.Color.inkTertiary(theme, scheme))
        } header: {
            HStack(spacing: DS.Spacing.xs) {
                SealBadge()
                Text(L10n.annotationEncryptionSection)
                    .font(DS.Font.displaySection)
            }
        }
    }

    // MARK: /内容类别（工具书开关＋扫描工具书目录）

    var contentCategorySection: some View {
        Section {
            Toggle(L10n.includeToolBooksToggle, isOn: $includeToolBooks)
                .onChange(of: includeToolBooks) { _ in
                    // 切档即生效：query 非空时自动重搜当前检索（filterDomain 同款语义）。
                    if !state.query.trimmingCharacters(in: .whitespaces).isEmpty {
                        state.search()
                    }
                }
            Text(L10n.includeToolBooksNote)
                .font(.caption2)
                .foregroundStyle(DS.Color.inkTertiary(theme, scheme))
            // 对书域根全量重扫（skip-unchanged 自动补回清退的工具书）。
            HStack(spacing: DS.Spacing.sm) {
                Button(L10n.scanToolbookButton) {
                    state.scanToolbookDirectory()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(state.isScanningToolbooks)
                .accessibilityLabel(L10n.scanToolbookButton)
            }
            Text(L10n.scanToolbookNote)
                .font(.caption2)
                .foregroundStyle(DS.Color.inkTertiary(theme, scheme))
            if !state.toolbookScanMessage.isEmpty {
                Text(state.toolbookScanMessage)
                    .font(.caption)
                    .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
                    .accessibilityLabel(state.toolbookScanMessage)
            }
        } header: {
            HStack(spacing: DS.Spacing.xs) {
                SealBadge()
                Text(L10n.contentCategorySection)
                    .font(DS.Font.displaySection)
            }
        }
    }

    // MARK: 检索与渲染（调试）：渲染参数＋习惯学习开关

    var searchRenderSection: some View {
        Section {
            Picker(L10n.renderCacheCountLimit, selection: $thumbCacheCountLimit) {
                Text(L10n.renderDefaultUnlimited).tag(0)
                Text("60").tag(60)
                Text("120").tag(120)
                Text("240").tag(240)
            }
            Picker(L10n.renderCacheCostLimit, selection: $thumbCacheCostLimitMB) {
                Text(L10n.renderDefaultUnlimited).tag(0)
                Text("64 MB").tag(64)
                Text("128 MB").tag(128)
                Text("256 MB").tag(256)
            }
            Picker(L10n.renderPrefetchRadius, selection: $thumbPrefetchRadius) {
                Text(L10n.renderPrefetchOff).tag(0)
                Text(L10n.renderPrefetch1).tag(1)
                Text(L10n.renderPrefetch2).tag(2)
                Text(L10n.renderPrefetch3).tag(3)
            }
            Picker(L10n.renderPixelTier, selection: $thumbPixelTier) {
                Text(L10n.renderPixelStandard).tag(0)
                Text(L10n.renderPixelHigh).tag(1)
            }
            Toggle(L10n.habitLearningToggle, isOn: $habitLearningEnabled)
            Text(L10n.renderParamsNote)
                .font(.caption2)
                .foregroundStyle(DS.Color.inkTertiary(theme, scheme))
            Text(L10n.habitLearningNote)
                .font(.caption2)
                .foregroundStyle(DS.Color.inkTertiary(theme, scheme))
        } header: {
            HStack(spacing: DS.Spacing.xs) {
                SealBadge()
                Text(L10n.searchRenderSection)
                    .font(DS.Font.displaySection)
            }
        }
    }

    /// 规则行：名称/算法档/目标分类＋开关/上下移/删除（最小面）。
    /// 写失败显式报进状态行（应修：try? 静默吞错改 do-catch 上屏）。
    private func classificationRow(_ rule: ClassificationRule) -> some View {
        HStack(spacing: DS.Spacing.sm) {
            Toggle("", isOn: Binding(
                get: { rule.enabled },
                set: { on in
                    classificationWrite { try state.classificationStore?.setEnabled(id: rule.id, enabled: on) }
                }))
                .labelsHidden()
                .controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text(rule.name)
                    .font(.callout)
                    .foregroundStyle(DS.Color.ink(theme, scheme))
                Text("\(rule.algorithm.displayName) · \(rule.matchText) → \(rule.targetCategory)")
                    .font(.caption2)
                    .foregroundStyle(DS.Color.inkTertiary(theme, scheme))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button(L10n.classificationMoveUp) {
                classificationWrite { try state.classificationStore?.moveRule(id: rule.id, offset: -1) }
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            Button(L10n.classificationMoveDown) {
                classificationWrite { try state.classificationStore?.moveRule(id: rule.id, offset: 1) }
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            Button(L10n.actionDelete) {
                classificationWrite { try state.classificationStore?.deleteRule(ids: [rule.id]) }
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(rule.name)
    }

    /// 设置页归类写操作统一通道：失败写状态行不静默（应修）。
    private func classificationWrite(_ body: () throws -> Void) {
        do {
            try body()
            state.classificationMessage = ""
        } catch {
            state.classificationMessage = L10n.classificationFailed
        }
        reloadClassification()
    }

    private var classificationAddRow: some View {
        HStack(spacing: DS.Spacing.xs) {
            TextField(L10n.classificationNamePlaceholder, text: $newRuleName)
                .textFieldStyle(.dsTextField)
                .frame(maxWidth: 140)
            Picker("", selection: $newRuleAlgorithm) {
                ForEach(ClassificationAlgorithm.allCases, id: \.self) { algo in
                    Text(algo.displayName).tag(algo)
                }
            }
            .pickerStyle(.menu)
            .frame(maxWidth: 120)
            TextField(L10n.classificationMatchPlaceholder, text: $newRuleMatch)
                .textFieldStyle(.dsTextField)
                .frame(maxWidth: 240)
            TextField(L10n.classificationCategoryPlaceholder, text: $newRuleCategory)
                .textFieldStyle(.dsTextField)
                .frame(maxWidth: 120)
            Button(L10n.classificationAddRule) { addClassificationRule() }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(newRuleName.trimmingCharacters(in: .whitespaces).isEmpty
                          || newRuleMatch.trimmingCharacters(in: .whitespaces).isEmpty
                          || newRuleCategory.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private var classificationCounts: String? {
        guard let store = state.classificationStore else { return nil }
        do {
            let classified = try store.classifications().count
            let unclassified = try store.unclassifiedCount()
            return L10n.classificationStatus(classificationRules.count, classified, unclassified)
        } catch {
            return nil
        }
    }

    private func reloadClassification() {
        do {
            classificationRules = try state.classificationStore?.rules() ?? []
        } catch {
            classificationRules = []
            state.classificationMessage = L10n.classificationFailed
        }
    }

    private func addClassificationRule() {
        guard let store = state.classificationStore else { return }
        do {
            _ = try store.addRule(name: newRuleName.trimmingCharacters(in: .whitespaces),
                                  matchText: newRuleMatch.trimmingCharacters(in: .whitespaces),
                                  algorithm: newRuleAlgorithm,
                                  targetCategory: newRuleCategory.trimmingCharacters(in: .whitespaces))
            state.classificationMessage = ""
        } catch {
            state.classificationMessage = L10n.classificationFailed
        }
        newRuleName = ""; newRuleMatch = ""; newRuleCategory = ""
        reloadClassification()
    }

    // MARK: 存储位置（索引库只读展示 + 导出目录可更改）

    var storageSection: some View {
        Section {
            storagePanel
        } header: {
            HStack(spacing: DS.Spacing.xs) {
                SealBadge()
                Text(L10n.storageSection)
                    .font(DS.Font.displaySection)
            }
        }
    }

    var librarySnapshotSection: some View {
        Section {
            if let store = librarySnapshotStore {
                LibrarySnapshotPanel(store: store, isIndexing: state.indexing)
            }
        } header: {
            HStack(spacing: DS.Spacing.xs) {
                SealBadge()
                Text(L10n.librarySnapshotSection)
                    .font(DS.Font.displaySection)
            }
        }
        .onAppear {
            if librarySnapshotStore == nil {
                librarySnapshotStore = LibrarySnapshotStore(indexDBURL: state.dbURL)
            }
        }
    }

    var citationSection: some View {
        Section {
            citationSettingsPanel
        } header: {
            HStack(spacing: DS.Spacing.xs) {
                SealBadge()
                Text(L10n.citationSettingsSection)
                    .font(DS.Font.displaySection)
            }
        }
    }

    // MARK: 索引刷新（RefreshConsoleStore 挂 AppState）

    var indexRefreshSection: some View {
        Section {
            IndexRefreshPanel(store: state.refreshConsole)
        } header: {
            HStack(spacing: DS.Spacing.xs) {
                SealBadge()
                Text(L10n.indexRefreshSection)
                    .font(DS.Font.displaySection)
            }
        }
    }

    // MARK: 元数据在线补全（总开关默认关 + 逐源五开关；手动唯一）

    var metadataSection: some View {
        Section {
            Toggle(L10n.metadataFetchToggle, isOn: Binding(
                get: { state.metadataFetchEnabled },
                set: { state.setMetadataFetchEnabled($0) }))
                .accessibilityLabel(L10n.metadataFetchToggle)
            Text(L10n.metadataFetchToggleNote)
                .font(.caption2)
                .foregroundStyle(DS.Color.inkTertiary(theme, scheme))
            // 开关由 allCases 驱动（增 openLibrary 自动出现）。
            ForEach(MetadataSource.allCases, id: \.self) { source in
                Toggle(metadataSourceLabel(source), isOn: Binding(
                    get: { state.metadataFetchSourceEnabled(source) },
                    set: { state.setMetadataFetchSource(source, enabled: $0) }))
                    .disabled(!state.metadataFetchEnabled)
                    .accessibilityLabel(metadataSourceLabel(source))
            }
        } header: {
            HStack(spacing: DS.Spacing.xs) {
                SealBadge()
                Text(L10n.metadataSection)
                    .font(DS.Font.displaySection)
            }
        }
    }

    private func metadataSourceLabel(_ source: MetadataSource) -> String {
        switch source {
        case .crossref: return L10n.metadataSourceCrossref
        case .arxiv: return L10n.metadataSourceArxiv
        case .dblp: return L10n.metadataSourceDBLP
        case .semanticScholar: return L10n.metadataSourceSS
        case .openLibrary: return L10n.metadataSourceOpenLibrary
        }
    }

    var aiSection: some View {
        Section {
            aiConfigPanel
        } header: {
            HStack(spacing: DS.Spacing.xs) {
                SealBadge()
                Text(L10n.aiSection)
                    .font(DS.Font.displaySection)
            }
        }
    }

    var syncSection: some View {
        Section {
            syncPanel
        } header: {
            HStack(spacing: DS.Spacing.xs) {
                SealBadge()
                Text(L10n.syncSection)
                    .font(DS.Font.displaySection)
            }
        }
    }

    // MARK: 本机只读 API（开关/端口/令牌/审计环形；服务随开关启停）

    var localAPISection: some View {
        Section {
            LocalAPIPanel(server: state.localAPIServer,
                          enabled: $state.localAPIEnabled,
                          onCopy: { state.copyString(state.localAPIServer.token) })
        } header: {
            HStack(spacing: DS.Spacing.xs) {
                SealBadge()
                Text(L10n.localAPISection)
                    .font(DS.Font.displaySection)
            }
        }
    }

    // MARK: WebDAV 同步（服务器/凭据 + 三按钮；网络在 AppState 后台跑）

    var webdavSection: some View {
        Section {
            webdavPanel
        } header: {
            HStack(spacing: DS.Spacing.xs) {
                SealBadge()
                Text(L10n.webdavSection)
                    .font(DS.Font.displaySection)
            }
        }
    }
}
