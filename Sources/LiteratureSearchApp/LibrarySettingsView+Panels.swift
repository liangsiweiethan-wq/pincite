import SwiftUI
import LiteratureCore
import LiteratureSearchUI

// MARK: - LibrarySettingsView 面板内容与子视图组件

extension LibrarySettingsView {

    var storagePanel: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            LabeledContent {
                Text(state.dbURL.path)
                    .font(.caption2)
                    .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            } label: {
                Text(L10n.storageIndexDBLabel).font(.callout)
            }
            Text(L10n.storageIndexDBNote)
                .font(.caption2)
                .foregroundStyle(DS.Color.inkTertiary(theme, scheme))
            LabeledContent {
                Text(state.exportDirectoryPath)
                    .font(.caption2)
                    .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            } label: {
                Text(L10n.storageExportDirLabel).font(.callout)
            }
            HStack(spacing: DS.Spacing.sm) {
                Button(L10n.storageChooseExportDir) { state.chooseExportDirectory() }
                    .buttonStyle(.bordered)
                    .accessibilityLabel(L10n.storageChooseExportDir)
            }
            if let warning = state.storageWarning {
                StatusRow(systemImage: "exclamationmark.triangle.fill",
                          text: warning, color: DS.Color.error(theme, scheme))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var webdavPanel: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            Text(L10n.webdavPanelNote)
                .font(.caption2)
                .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
            HStack(spacing: DS.Spacing.sm) {
                TextField(L10n.webdavServerURL, text: $state.webdavServerBase)
                    .textFieldStyle(.dsTextField)
                TextField(L10n.webdavUsername, text: $state.webdavUsername)
                    .textFieldStyle(.dsTextField)
                    .frame(maxWidth: 220)
            }
            HStack(spacing: DS.Spacing.sm) {
                SecureField(L10n.webdavPassword, text: $state.webdavPassword)
                    .textFieldStyle(.dsTextField)
                    .frame(maxWidth: 260)
                TextField(L10n.webdavRemoteDir, text: $state.webdavRemoteDir)
                    .textFieldStyle(.dsTextField)
                    .frame(maxWidth: 220)
            }
            HStack(spacing: DS.Spacing.sm) {
                Button(L10n.webdavTestConnection) { state.testWebDAVConnection() }
                    .buttonStyle(.bordered)
                    .disabled(state.webdavBusy)
                Button(L10n.webdavPreviewSync) { state.previewWebDAVSync() }
                    .buttonStyle(.bordered)
                    .disabled(state.webdavBusy)
                Button(L10n.webdavSyncNow) { state.syncWebDAVNow() }
                    .buttonStyle(.bordered)
                    .disabled(state.webdavBusy)
            }
            if state.webdavBusy {
                Text(L10n.webdavWorking)
                    .font(.caption)
                    .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
            }
            if !state.webdavStatus.isEmpty {
                Text(state.webdavStatus)
                    .font(.caption2)
                    .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(L10n.webdavLocalTarget(state.webdavLocalRootName))
                .font(.caption2)
                .foregroundStyle(DS.Color.inkTertiary(theme, scheme))

            // 方案一：索引上传（VACUUM INTO 快照 → 白名单 PUT → manifest 提交点）
            Text(L10n.webdavUploadGroupTitle)
                .font(.callout)
            Button(L10n.webdavUploadIndex) { state.uploadIndexToWebDAV() }
                .buttonStyle(.bordered)
                .disabled(state.webdavBusy || state.webdavUploadBusy)
                .accessibilityLabel(L10n.webdavUploadIndex)
            Toggle(L10n.webdavAutoUploadToggle, isOn: $webdavAutoUpload)
                .controlSize(.small)
            Toggle(L10n.webdavCleanupToggle, isOn: $webdavCleanup)
                .controlSize(.small)
            Text(L10n.webdavUploadPrivacyNote)
                .font(.caption2)
                .foregroundStyle(DS.Color.inkTertiary(theme, scheme))
                .fixedSize(horizontal: false, vertical: true)
            if state.webdavUploadBusy {
                Text(L10n.webdavUploadInProgress)
                    .font(.caption)
                    .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
            }

            // 手机分享收取（PROPFIND inbox 前缀 → 白名单 → 幂等落盘；
            // 手动按钮，禁轮询）。
            Text(L10n.iosInboxGroupTitle)
                .font(.callout)
            Button(L10n.iosInboxPullNow) { state.pullShareInbox() }
                .buttonStyle(.bordered)
                .disabled(state.webdavInboxBusy)
                .accessibilityLabel(L10n.iosInboxPullNow)
            if state.webdavInboxBusy {
                Text(L10n.iosInboxPulling)
                    .font(.caption)
                    .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
            }
            if !state.webdavInboxStatus.isEmpty {
                Text(state.webdavInboxStatus)
                    .font(.caption2)
                    .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !state.webdavUploadStatus.isEmpty {
                Text(state.webdavUploadStatus)
                    .font(.caption2)
                    .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            // 用户可见审计：最近 5 条（上传会话/逐删记录）。
            Text(L10n.webdavUploadAuditTitle)
                .font(.caption)
            if state.webdavUploadAudit.isEmpty {
                Text(L10n.webdavUploadAuditEmpty)
                    .font(.caption2)
                    .foregroundStyle(DS.Color.inkTertiary(theme, scheme))
            } else {
                VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                    ForEach(state.webdavUploadAudit) { entry in
                        Text(Self.auditLine(entry, theme: theme, scheme: scheme))
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
                            .lineLimit(2)
                            .truncationMode(.tail)
                    }
                }
            }
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { state.reloadWebDAVUploadAudit() }
    }

    /// 审计行格式化（明细只含文件名/计数/字节/耗时/结果码——存储本身
    /// 不承载更多字段，见 WebDAVUploadAuditStore）。
    private static func auditLine(_ entry: WebDAVUploadAuditEntry,
                                  theme: DS.Theme, scheme: ColorScheme) -> String {
        let time = WebDAVIndexManifest.iso8601UTC.date(from: entry.at)
            .map { DateFormatter.localizedString(from: $0, dateStyle: .short, timeStyle: .short) } ?? entry.at
        let detail: String
        switch entry.kind {
        case "upload":
            detail = L10n.webdavUploadAuditUpload(
                entry.volumes ?? 0,
                ByteCountFormatter.string(fromByteCount: entry.bytes ?? 0, countStyle: .file),
                L10n.webdavUploadDurationSeconds((entry.durationMs ?? 0) / 1000),
                entry.result)
        case "cleanup":
            detail = L10n.webdavUploadAuditCleanup(entry.fileName ?? "—", entry.result)
        default:
            detail = L10n.webdavUploadAuditFailed(entry.detail ?? entry.result)
        }
        return L10n.webdavUploadAuditLine(time, detail)
    }

    // MARK: 书目列表（版本分组：一版一组；筛选为纯客户端过滤，不读任何书）

    /// Version groups over the filtered library rows: one row per work,
    /// 异版/年版 duplicates collapse behind a badge + expandable pick list.
    private var libraryGroups: [(key: String, primary: IndexStore.BookRow, others: [IndexStore.BookRow])] {
        groupByVersionKey(state.filteredLibraryBooks,
                          fileName: { $0.fileName },
                          id: { $0.id },
                          primaryScore: { $0.pageCount })
    }

    var booksPanel: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            HStack(spacing: DS.Spacing.sm) {
                TextField(L10n.searchBooksPlaceholder, text: $state.libraryBookFilter)
                    .textFieldStyle(.dsTextField)
                    .frame(minWidth: 200)
                Button(L10n.copyAllBookCitations) {
                    state.copyBookCitations(state.filteredLibraryBooks.map {
                        ($0.fileName, $0.title, $0.author, $0.language)
                    })
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(state.filteredLibraryBooks.isEmpty)
                Button(L10n.copyAllBibtex) {
                    state.copyBooksBibtex(state.filteredLibraryBooks.map {
                        ($0.fileName, $0.title, $0.author, $0.language)
                    })
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(state.filteredLibraryBooks.isEmpty)
            }
            Text("\(libraryGroups.count) \(L10n.booksUnit)")
                .font(.caption)
                .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
            LazyVStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                ForEach(libraryGroups, id: \.key) { group in
                    LibraryBookGroupRow(group: group)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 引用与检索设置（体例 + 单书命中加载上限；均持久化）

    var citationSettingsPanel: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            LabeledContent {
                Menu {
                    ForEach(citationStyleSections(), id: \.id) { section in
                        Section(header: Text(section.name)) {
                            ForEach(section.styles, id: \.self) { style in
                                Button {
                                    state.citationStyle = style
                                } label: {
                                    HStack {
                                        Text(style.displayName)
                                        if style == state.citationStyle {
                                            Image(systemName: "checkmark")
                                                .accessibilityHidden(true) // 装饰：选中态由文字述
                                        }
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    Text(state.citationStyle.displayName)
                }
                .menuStyle(.borderedButton)
                .fixedSize()
            } label: {
                Text(L10n.citationStyleLabel).font(.callout)
            }
            HStack(spacing: DS.Spacing.sm) {
                Text(L10n.bookHitsLimitLabel).font(.callout)
                Picker(L10n.bookHitsLimitLabel, selection: $state.bookHitsLimit) {
                    Text("500 \(L10n.pageUnit)").tag(500)
                    Text("1000 \(L10n.pageUnit)").tag(1000)
                    Text("2000 \(L10n.pageUnit)").tag(2000)
                    Text("4000 \(L10n.pageUnit)").tag(4000)
                    Text(L10n.bookHitsLimitUnlimited).tag(0)
                }
                .pickerStyle(.menu)
                .frame(width: 240)
                Text(L10n.bookHitsLimitNote)
                    .font(.caption2)
                    .foregroundStyle(DS.Color.inkTertiary(theme, scheme))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 体例分组（中文/英文国际/其他），由 CitationFormatRegistry 驱动。
    private func citationStyleSections() -> [(id: String, name: String, styles: [CitationStyle])] {
        let names: [CitationFormatGroup: String] = [
            .chinese: L10n.styleGroupChinese,
            .englishIntl: L10n.styleGroupEnglish,
            .other: L10n.styleGroupOther,
        ]
        return CitationFormatGroup.allCases.compactMap { group in
            let styles = CitationFormatRegistry.styles(in: group)
            guard !styles.isEmpty, let name = names[group] else { return nil }
            return (id: name, name: name, styles: styles)
        }
    }

    // MARK: Library + indexing (verbatim)

    var libraryBar: some View {
        HStack(spacing: DS.Spacing.sm) {
            Button(L10n.chooseFolder) { state.chooseFolder() }
                .buttonStyle(.bordered)
            Text(state.rootName ?? L10n.noRootSelected)
                .font(.caption)
                .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
                .lineLimit(1)
            Spacer()
            if state.indexing {
                Button(L10n.cancelIndexing) { state.cancelIndexing() }
                    .buttonStyle(.bordered)
                if let p = state.progress {
                    Text("\(L10n.indexingStatus) \(p.filesDone)/\(p.filesTotal)\(p.currentFile.map { " · \($0)" } ?? "")")
                        .font(.caption)
                        .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
                        .lineLimit(1)
                }
            } else {
                Button(L10n.startIndexing) { state.startIndexing() }
                    .buttonStyle(.bordered)
                    .disabled(state.rootName == nil)
            }
        }
    }

    // MARK: AI configuration (verbatim; preview/compare moved to detail pane)

    var aiConfigPanel: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            if !state.aiConfigured {
                Text(L10n.aiUnconfigured).font(.caption).foregroundStyle(DS.Color.inkSecondary(theme, scheme))
            } else {
                Text(state.aiMessage).font(.caption).foregroundStyle(DS.Color.inkSecondary(theme, scheme))
            }
            HStack(spacing: DS.Spacing.sm) {
                TextField(L10n.aiServiceURL, text: $state.aiServiceURLString)
                    .textFieldStyle(.dsTextField)
                TextField(L10n.aiModel, text: $state.aiModel)
                    .textFieldStyle(.dsTextField)
                SecureField(L10n.aiAPIKey, text: $state.aiAPIKey)
                    .textFieldStyle(.dsTextField)
                Button(L10n.aiConfigure) { state.configureAI() }
                    .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Cross-device snapshot (verbatim)

    var syncPanel: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            Text(L10n.syncSnapshotNote)
                .font(.caption2)
                .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
            HStack(spacing: DS.Spacing.sm) {
                Button(L10n.syncExport) { state.exportSnapshot() }
                    .buttonStyle(.bordered)
                Button(L10n.syncImport) { state.importSnapshot() }
                    .buttonStyle(.bordered)
            }
            if !state.syncMessage.isEmpty {
                Text(state.syncMessage).font(.caption2).foregroundStyle(DS.Color.inkSecondary(theme, scheme))
            }
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 版本分组行（书目列表：一版一组）

/// One library work per row: primary book as before; when the group holds
/// 异版/年版 duplicates a badge expands the inline version pick list (each
/// version row opens THAT version's 书目详情).
struct LibraryBookGroupRow: View {
    @EnvironmentObject var state: AppState
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("dsTheme") private var dsTheme = DS.Theme.system.rawValue
    let group: (key: String, primary: IndexStore.BookRow, others: [IndexStore.BookRow])
    @State private var versionsShown = false

    var body: some View {
        let theme = DS.Theme.storage(dsTheme)
        let book = group.primary
        VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
            Button {
                state.openBookDetail(bookID: book.id)
            } label: {
                HStack(spacing: DS.Spacing.xs) {
                    Circle()
                        .fill(book.status == "ok" ? DS.Color.success(theme, scheme)
                                                  : DS.Color.warning(theme, scheme))
                        .frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(book.title ?? book.fileName)
                            .font(.callout)
                            .lineLimit(1)
                        Text(book.author ?? book.fileName)
                            .font(.caption2)
                            .foregroundStyle(DS.Color.inkTertiary(theme, scheme))
                            .lineLimit(1)
                    }
                    Spacer(minLength: DS.Spacing.xs)
                    if !group.others.isEmpty {
                        Button {
                            // 动效门：Reduce Motion 下直接切换（无动画）。
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: DS.Motion.hoverDuration)) {
                                versionsShown.toggle()
                            }
                        } label: {
                            CapsuleBadge(text: L10n.otherVersions(group.others.count),
                                         color: DS.Color.inkTertiary(theme, scheme))
                        }
                        .buttonStyle(.plain)
                        .help(L10n.chooseVersionTitle)
                    }
                    Text("\(book.pageCount) \(L10n.pageUnit)")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
                }
                .contentShape(Rectangle())
                .padding(.horizontal, DS.Spacing.sm)
                .padding(.vertical, DS.Spacing.xxs)
                .paperCard(radius: DS.Radius.small)
            }
            .buttonStyle(.plain)
            if versionsShown && !group.others.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Text(L10n.chooseVersionTitle)
                        .font(.caption2)
                        .foregroundStyle(DS.Color.inkTertiary(theme, scheme))
                        .padding(.leading, DS.Spacing.lg)
                    let all = [group.primary] + group.others
                    ForEach(all, id: \.id) { version in
                        Button {
                            state.openBookDetail(bookID: version.id)
                        } label: {
                            HStack(spacing: DS.Spacing.xs) {
                                if version.id == group.primary.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(DS.Color.ink(theme, scheme))
                                        // 主版徽章有语义。
                                        .accessibilityLabel(L10n.versionPrimaryBadge)
                                }
                                Text(CitationFormatter.cleanFileName(version.fileName))
                                    .font(.callout)
                                    .lineLimit(1)
                                Spacer(minLength: DS.Spacing.xs)
                                Text("\(version.pageCount) \(L10n.pageUnit)")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
                            }
                            .padding(.horizontal, DS.Spacing.lg)
                            .padding(.vertical, DS.Spacing.xxs)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

// MARK: - 库快照面板（SnapshotManager 备份/恢复入口）

/// 交互与文案沿用设置页既有面板风格：说明行＋主按钮＋快照清单（行尾恢复钮）
/// ＋状态行。恢复钮在索引进行中禁用（活库替换与索引写并发不安全，宁可少做）。
struct LibrarySnapshotPanel: View {
    @ObservedObject var store: LibrarySnapshotStore
    let isIndexing: Bool
    @Environment(\.colorScheme) private var scheme
    @AppStorage("dsTheme") private var dsTheme = DS.Theme.system.rawValue

    private var theme: DS.Theme { .storage(dsTheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            Text(L10n.librarySnapshotNote)
                .font(.caption2)
                .foregroundStyle(DS.Color.inkTertiary(theme, scheme))
            HStack(spacing: DS.Spacing.sm) {
                Button(L10n.librarySnapshotBackup) { store.backup() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.busy)
                    .accessibilityLabel(L10n.librarySnapshotBackup)
            }
            snapshotList
            if !store.message.isEmpty {
                Text(store.message)
                    .font(.caption)
                    .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(store.message)
            }
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 快照清单（listSnapshots 已按名倒序；pre-restore 安全网目录被滤除）。
    @ViewBuilder
    private var snapshotList: some View {
        if store.snapshots.isEmpty {
            Text(L10n.librarySnapshotEmpty)
                .font(.caption2)
                .foregroundStyle(DS.Color.inkTertiary(theme, scheme))
        } else {
            ForEach(store.snapshots, id: \.self) { snap in
                HStack(spacing: DS.Spacing.sm) {
                    Text(snap.lastPathComponent)
                        .font(.caption2.monospacedDigit())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
                    Spacer(minLength: 0)
                    Button(L10n.librarySnapshotRestore) { store.restore(snap) }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(store.busy || isIndexing)
                        .accessibilityLabel("\(L10n.librarySnapshotRestore) \(snap.lastPathComponent)")
                }
            }
        }
    }
}

// MARK: - 本机只读 API 面板（设置页「本机 API」区块内容）

/// 开关/状态行/监听地址/令牌一键复制/审计环形（5 条）/说明行。server 可
/// 观察状态直接来自 LocalAPIServer（running/lastError/audit 主线程发布）；
/// 启停只经 enabled 绑定进 AppState（生命周期唯一入口）。
struct LocalAPIPanel: View {
    @ObservedObject var server: LocalAPIServer
    @Binding var enabled: Bool
    let onCopy: () -> Void
    @Environment(\.colorScheme) private var scheme
    @AppStorage("dsTheme") private var dsTheme = DS.Theme.system.rawValue
    @State private var tokenCopied = false

    private var theme: DS.Theme { .storage(dsTheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            Toggle(L10n.localAPIEnable, isOn: $enabled)
            // 状态行：运行中 / 已停止 / fail-closed 显式报错（不静默）。
            HStack(spacing: DS.Spacing.xs) {
                Image(systemName: statusSymbol)
                    .font(.caption)
                    .foregroundStyle(statusColor)
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(statusColor)
            }
            // 监听地址与令牌行不设 running 门（按需启用，不设常开守卫）
            //
            // （端口冲突）或停止态下脚本同样需要取令牌，藏起来即不可用。
            HStack(spacing: DS.Spacing.xs) {
                Text(L10n.localAPIPortLabel)
                    .font(.callout)
                    .foregroundStyle(DS.Color.ink(theme, scheme))
                Text("127.0.0.1:\(LocalAPIServer.defaultPort)")
                    .font(.callout.monospaced())
                    .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
            }
            HStack(spacing: DS.Spacing.sm) {
                Text(L10n.localAPITokenLabel)
                    .font(.callout)
                    .foregroundStyle(DS.Color.ink(theme, scheme))
                Text(server.token)
                    .font(.caption2.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
                    .help(server.token)
                Button(tokenCopied ? L10n.localAPICopied : L10n.localAPICopy) {
                    onCopy()
                    tokenCopied = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            auditList
            Text(L10n.localAPIExplain)
                .font(.caption2)
                .foregroundStyle(DS.Color.inkTertiary(theme, scheme))
        }
        .padding(.vertical, DS.Spacing.xxs)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var statusSymbol: String {
        if server.lastError != nil { return "exclamationmark.octagon.fill" }
        return server.running ? "dot.radiowaves.left.and.right" : "stop.circle"
    }

    private var statusColor: Color {
        if server.lastError != nil { return DS.Color.error(theme, scheme) }
        return server.running ? DS.Color.success(theme, scheme) : DS.Color.inkTertiary(theme, scheme)
    }

    private var statusText: String {
        if let error = server.lastError { return error }
        return server.running ? L10n.localAPIRunning : L10n.localAPIStopped
    }

    /// 审计环形：端点/状态码/耗时/字节数（不含查询正文不含令牌——方案 A
    /// 日志纪律）；空环形显式空态。
    @ViewBuilder
    private var auditList: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
            Text(L10n.localAPIAudit)
                .font(.caption)
                .foregroundStyle(DS.Color.ink(theme, scheme))
            if server.audit.isEmpty {
                Text(L10n.localAPIAuditEmpty)
                    .font(.caption2)
                    .foregroundStyle(DS.Color.inkTertiary(theme, scheme))
            } else {
                ForEach(server.audit) { entry in
                    Text(L10n.localAPIAuditLine(entry.endpoint, status: entry.status,
                                                milliseconds: entry.milliseconds,
                                                bytes: entry.bytes))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(DS.Color.inkSecondary(theme, scheme))
                }
            }
        }
    }
}
