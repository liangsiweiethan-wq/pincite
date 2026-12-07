import SwiftUI
import LiteratureCore
import LiteratureSearchUI

/// Library & import page: library bar, OCR pair import, AI configuration and
struct LibrarySettingsView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.colorScheme) var scheme
    @AppStorage("dsTheme") var dsTheme = DS.Theme.system.rawValue
    @AppStorage("readingSerif") var readingSerif = true
    // 方案一：自动上传/清理开关（UserDefaults 持久化，默认关）。
    @AppStorage(WebDAVUploadOptions.autoUploadDefaultsKey) var webdavAutoUpload = false
    @AppStorage(WebDAVUploadOptions.cleanupDefaultsKey) var webdavCleanup = false

    private enum SettingsGroup: String, CaseIterable, Identifiable {
        case appearance, library, citationOCR, aiSync, about
        var id: String { rawValue }
        var title: String {
            switch self {
            case .appearance: return L10n.settingsGroupAppearance
            case .library: return L10n.settingsGroupLibrary
            case .citationOCR: return L10n.settingsGroupCitationOCR
            case .aiSync: return L10n.settingsGroupAISync
            case .about: return L10n.settingsGroupAbout
            }
        }
    }

    @State private var group = SettingsGroup.appearance

    // 自动归类（规则列表/增删/开关/上下移/立即归类）。
    @State var classificationRules: [ClassificationRule] = []
    @State var newRuleName = ""
    @State var newRuleMatch = ""
    @State var newRuleAlgorithm: ClassificationAlgorithm = .any
    @State var newRuleCategory = ""

    // 渲染参数＋习惯学习开关（默认全＝现行为；硬封顶＝档位制，
    // 无自由数值输入。UserDefaults 键与读取基准唯一原书在
    // ThumbnailRenderParams / SearchMemoryStore——此处只写键）。
    @AppStorage(ThumbnailRenderParams.cacheCountLimitKey) var thumbCacheCountLimit = 0
    @AppStorage(ThumbnailRenderParams.cacheCostLimitMBKey) var thumbCacheCostLimitMB = 0
    @AppStorage(ThumbnailRenderParams.prefetchRadiusKey) var thumbPrefetchRadius = 0
    @AppStorage(ThumbnailRenderParams.pixelTierKey) var thumbPixelTier = 0
    @AppStorage(SearchMemoryStore.habitLearningDefaultsKey) var habitLearningEnabled = true

    /// 键名单一事实源：AnnotationCrypto.userDefaultsKey（与 store 写/读/
    /// 迁移钩共用同一 UserDefaults 键，翻转下一笔写入即生效）。
    @AppStorage(AnnotationCrypto.userDefaultsKey) var annotationEncryptionEnabled = false

    @AppStorage("includeToolBooks") var includeToolBooks = false

    /// 面板 Store 惰性创建（持 AppState.dbURL 活库真实路径；创建不失败，
    /// onAppear 补建即可，首帧空一拍）。
    @State var librarySnapshotStore: LibrarySnapshotStore?

    init() {}

    var theme: DS.Theme { .storage(dsTheme) }

    var body: some View {
        Form {
            Picker(L10n.settingsGroupLabel, selection: $group) {
                ForEach(SettingsGroup.allCases) { g in
                    Text(g.title).tag(g)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch group {
            case .appearance:
                appearanceSection
                keybindingsSection
            case .library:
                librarySection
                storageSection
                librarySnapshotSection
                indexRefreshSection
                booksSection
                classificationSection
                contentCategorySection
                annotationEncryptionSection
                searchRenderSection
            case .citationOCR:
                citationSection
                metadataSection
                ocrSection
            case .aiSync:
                aiSection
                webdavSection
                syncSection
                localAPISection
            case .about:
                aboutSection
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(DS.Color.desk(theme, scheme))
    }

    private var appearanceSection: some View {
        Section(L10n.appearanceSection) {
            Picker(L10n.appearanceSection, selection: $dsTheme) {
                Text(L10n.themeSystem).tag(DS.Theme.system.rawValue)
                Text(L10n.themeGraphite).tag(DS.Theme.graphite.rawValue)
                Text(L10n.themeObsidian).tag(DS.Theme.obsidian.rawValue)
            }
            .pickerStyle(.segmented)
            Toggle(L10n.readingSerifLabel, isOn: $readingSerif)
                .controlSize(.small)
            Text(L10n.readingSerifNote)
                .font(.caption2)
                .foregroundStyle(DS.Color.inkTertiary(theme, scheme))
        }
    }

    //MARK: 键位诊断（只读；兼作键盘审计工具底座）

    /// 冲突 (context, key, modifiers) 集合——红标显示，不问题启动。
    private var keybindingConflictKeys: Set<String> {
        Set(state.keybindings.conflicts().flatMap { conflict in
            conflict.actions.map { "\(conflict.context)|\($0)" }
        })
    }

    private var keybindingsSection: some View {
        Section {
            ForEach(state.keybindings.specs, id: \.self) { spec in
                HStack(spacing: DS.Spacing.sm) {
                    Text(keybindingContextLabel(spec.context))
                        .font(.caption2)
                        .foregroundStyle(DS.Color.inkTertiary(theme, scheme))
                        .frame(width: 44, alignment: .leading)
                    Text(spec.action)
                        .font(.caption)
                        .frame(minWidth: 120, alignment: .leading)
                    Text(KeybindingBridge.displayString(spec))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(spec.enabled
                                         ? DS.Color.ink(theme, scheme)
                                         : DS.Color.inkTertiary(theme, scheme))
                    Text(sourceLabel(spec.source))
                        .font(.caption2)
                        .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
                    if !spec.enabled {
                        Text(L10n.keybindingsDisabledBadge)
                            .font(.caption2)
                            .foregroundStyle(DS.Color.inkTertiary(theme, scheme))
                    }
                    if keybindingConflictKeys.contains("\(spec.context)|\(spec.action)") {
                        Text(L10n.keybindingsConflictBadge)
                            .font(.caption2)
                            .foregroundStyle(DS.Color.error(theme, scheme))
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(spec.action), \(KeybindingBridge.displayString(spec)), \(sourceLabel(spec.source))")
            }
            ForEach(state.keybindings.warnings, id: \.self) { warning in
                StatusRow(systemImage: "exclamationmark.triangle.fill",
                          text: warning, color: DS.Color.warning(theme, scheme))
            }
            HStack(spacing: DS.Spacing.sm) {
                Button(L10n.keybindingsOpenFile) {
                    openKeybindingsFile()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel(L10n.keybindingsOpenFile)
            }
            Text(L10n.keybindingsRestartNote)
                .font(.caption2)
                .foregroundStyle(DS.Color.inkTertiary(theme, scheme))
        } header: {
            HStack(spacing: DS.Spacing.xs) {
                SealBadge()
                Text(L10n.keybindingsSection)
                    .font(DS.Font.displaySection)
            }
        }
    }

    private func keybindingContextLabel(_ context: String) -> String {
        context == "reader" ? L10n.keybindingsContextReader : L10n.keybindingsContextApp
    }

    private func sourceLabel(_ source: KeybindingSpec.Source) -> String {
        source == .user ? L10n.keybindingsSourceUser : L10n.keybindingsSourceBuiltin
    }

    /// 打开（或定位）用户覆盖文件；文件不存在时 reveal 所在目录便于创建。
    private func openKeybindingsFile() {
        let url = KeybindingRegistry.defaultUserURL()
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([url.deletingLastPathComponent()])
        }
    }

    var ocrSection: some View {
        Section {
            ocrPanel
        } header: {
            HStack(spacing: DS.Spacing.xs) {
                SealBadge()
                Text(L10n.ocrSection)
                    .font(DS.Font.displaySection)
            }
        }
    }

    // MARK: OCR pair import (verbatim; retained in LibrarySettingsView.swift for amberWhitelist)

    private var ocrPanel: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            HStack(spacing: DS.Spacing.sm) {
                Button(L10n.chooseOCRManifest) { state.pickOCRManifest() }
                    .buttonStyle(.bordered)
                Button(L10n.chooseOriginalRoot) { state.chooseOriginalRoot() }
                    .buttonStyle(.bordered)
                Button(L10n.chooseOCRRoot) { state.chooseOCRRoot() }
                    .buttonStyle(.bordered)
            }
            HStack(spacing: DS.Spacing.md) {
                Text(L10n.ocrManifestStatus(state.ocrManifestName ?? L10n.ocrNotSelected,
                                            pairs: state.ocrManifestEntryCount))
                Text(L10n.ocrOriginalRootStatus(state.ocrOriginalRootName))
                Text(L10n.ocrOCRRootStatus(state.ocrOCRRootName))
            }
            .font(.caption)
            .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
            HStack(spacing: DS.Spacing.sm) {
                if state.ocrImporting {
                    Button(L10n.cancelOCRImport) { state.cancelOCRImport() }
                        .buttonStyle(.bordered)
                    Text(L10n.ocrImportingStatus).font(.caption).foregroundStyle(DS.Color.inkSecondary(theme, scheme))
                } else {
                    Button(L10n.importOCRPairs) { state.startOCRImport() }
                        .buttonStyle(.bordered)
                        .disabled(state.ocrManifestEntryCount == nil ||
                                  state.ocrOriginalRootName == nil || state.ocrOCRRootName == nil)
                    Button(L10n.verifyOCRPairs) { state.verifyOCRPairs() }
                        .buttonStyle(.bordered)
                }
            }
            if let e = state.ocrManifestError {
                StatusRow(systemImage: "exclamationmark.circle.fill",
                          text: L10n.ocrManifestParseFailed(e), color: DS.Color.error(theme, scheme))
            }
            if let m = state.ocrImportMessage {
                Text(m).font(.caption).foregroundStyle(DS.Color.inkSecondary(theme, scheme))
            }
            if let s = state.ocrImportSummary {
                ForEach(Array(s.outcomes.filter { $0.status != "imported" && $0.status != "verified" && $0.status != "skipped-unchanged" }.enumerated()), id: \.offset) { _, o in
                    StatusRow(systemImage: "exclamationmark.triangle.fill",
                              text: "· \(o.status): \(o.originalPath) ↔ \(o.ocrPath) — \(o.detail)",
                              color: DS.Color.ocr(theme, scheme))
                }
            }
            if let v = state.ocrVerifyMessage {
                Text(v).font(.caption).foregroundStyle(DS.Color.inkSecondary(theme, scheme))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 关于（品牌印记：方印 + 宋体大标题 + 版本与一句话定位）

    private var aboutSection: some View {
        Section {
            VStack(spacing: DS.Spacing.xs) {
                SealBadge(filled: true)
                    .scaleEffect(1.4)
                Text(L10n.appTitle)
                    .font(DS.Font.displayPage)
                Text(appVersion)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(DS.Color.inkTertiary(theme, scheme))
                Text(L10n.aboutTagline)
                    .font(.caption)
                    .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
            }
            .frame(maxWidth: .infinity)
            .padding(.top, DS.Spacing.xxl)
        }
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }
}
