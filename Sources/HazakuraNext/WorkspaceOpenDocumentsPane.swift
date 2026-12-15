import HazakuraNextCore
import SwiftUI

struct WorkspaceOpenDocumentsPane: View {
    let session: WorkspaceSession
    let points: CGFloat
    @Environment(\.hazakuraTheme) private var theme
    @State private var filterText = ""
    @FocusState private var filterFocused: Bool

    var body: some View {
        let language = session.savedMenuLanguage
        let workspaceTitle = language.title("ワークスペース", "Workspace", "わーくすぺーす")
        VStack(alignment: .leading, spacing: 0) {
            workspaceHeader(title: workspaceTitle, language: language)

            if let catalog = session.sidebarFolderCatalog?.catalog,
               catalog.entries.count + catalog.subfolders.count > 512 {
                // Native list reuse keeps the last row reachable after dragging the scroll thumb
                // across thousands of files, including rows with inline rename controls.
                List {
                    documentRows(language: language)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 1.5, leading: 8, bottom: 1.5, trailing: 8))
                        .listRowBackground(Color.clear)
                }
                .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 64) }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, 0)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        documentRows(language: language)
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
                    .padding(.bottom, 76)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .font(.system(size: points))
        .background(theme.navigation.opacity(0.07))
        .background(alignment: .bottom) {
            WorkspaceThemeIllustration(choice: session.paletteChoice,
                                       animate: session.writingOptions.themeAnimation && session.markdownPreview == nil)
                .frame(height: 168)
        }
        .clipped()
        .onChange(of: session.sidebarFolderCatalog?.id) { _, _ in
            filterText = ""
        }
        .workspaceControlDisabled(!session.canOfferTabBarActions)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(workspaceTitle))
        .task(id: [session.sidebarFolderCatalog?.id, session.workspaceDocumentsPresentationID]) {
            guard let id = session.sidebarFolderCatalog?.id, let presentation = session.workspaceDocumentsPresentationID,
                  session.canReuseSidebarFolderAccess else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                await session.refreshVisibleSidebarIfChanged(reportID: id, presentationID: presentation)
            }
        }
    }

    @ViewBuilder
    private func workspaceHeader(title: String, language: WorkspaceMenuLanguage) -> some View {
        if session.sidebarFolderCatalog == nil {
            VStack(alignment: .leading, spacing: 8) {
                HazakuraSectionLabel(title: title, points: points - 1)
                Button {
                    session.requestFolderCatalog(in: .sidebar)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder")
                            .font(.system(size: points - 2))
                            .foregroundStyle(theme.mutedText)
                            .accessibilityHidden(true)
                        Text(language.title("フォルダを選ぶ…", "Choose Folder…", "ふぉるだをえらぶ…"))
                            .font(.system(size: points - 1))
                            .lineLimit(1)
                        Spacer(minLength: 3)
                    }
                    .foregroundStyle(theme.text)
                    .padding(.horizontal, 9)
                    .frame(minHeight: max(28, points + 14))
                    .workspaceToolSurface(radius: 10)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(language.title(
                    "選んだフォルダの直下の項目名を表示する。ファイルの内容は開くときに確認します。",
                    "List items directly in the selected folder. File contents are checked when you open a file.",
                    "えらんだふぉるだのすぐしたにあるなまえをひょうじします。ふぁいるのないようは、ひらくときにたしかめます。"
                ))
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)
        } else {
            HStack(spacing: 6) {
                HazakuraSectionLabel(title: title, points: points - 1)
                Spacer(minLength: 4)
                HazakuraIconButton(
                    systemImage: "magnifyingglass",
                    label: language.quickOpenTitle,
                    help: language.title("原稿を名前で素早く開く (⌘P)", "Quick Open manuscript (⌘P)", "げんこうをなまえでひらく (⌘P)"),
                    isDisabled: !session.canRequestQuickOpen
                ) {
                    session.requestQuickOpen()
                }
                HazakuraIconButton(
                    systemImage: "folder",
                    label: language.title("フォルダを変更…", "Switch Folder…", "ふぉるだをかえる…"),
                    help: language.title("別のワークスペースフォルダを選ぶ…", "Choose another workspace folder…", "べつのわーくすぺーすふぉるだをえらぶ…")
                ) {
                    session.requestFolderCatalog(in: .sidebar)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 6)
        }
    }

    @ViewBuilder private func documentRows(language: WorkspaceMenuLanguage) -> some View {
        DisclosureGroup(isExpanded: Binding(get: { session.openDocumentsExpanded },
                                            set: { session.setOpenDocumentsExpanded($0) })) {
            if session.tabs.tabs.isEmpty {
                Text(language.title("原稿がありません", "No Open Manuscripts", "げんこうがありません"))
                    .font(.system(size: points - 1))
                    .foregroundStyle(theme.faintText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
            }
            ForEach(session.tabs.tabs) { tab in
                documentButton(for: tab, language: language)
            }
        } label: {
            HStack(spacing: 6) {
                HazakuraSectionLabel(title: language.title("開いている原稿", "Open Manuscripts", "ひらいているげんこう"), points: points - 1)
                Text("\(session.tabs.tabs.count)")
                    .font(.system(size: max(10, points - 2.5), weight: .medium).monospacedDigit())
                    .foregroundStyle(theme.mutedText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(theme.accentSoft.opacity(0.6), in: .capsule)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .padding(.horizontal, 5)
        .padding(.top, 6)

        if let report = session.sidebarFolderCatalog {
            let trimmedQuery = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
            let filteredSubfolders = trimmedQuery.isEmpty
                ? report.catalog.subfolders
                : report.catalog.subfolders.filter { $0.name.localizedCaseInsensitiveContains(trimmedQuery) }
            let filteredEntries = trimmedQuery.isEmpty
                ? report.catalog.entries
                : report.catalog.entries.filter { $0.name.localizedCaseInsensitiveContains(trimmedQuery) }

            folderHeader(report, language: language)
                .padding(.top, 12)
            if report.catalog.entries.count + report.catalog.subfolders.count >= 6 || !filterText.isEmpty {
                sidebarFilterBar(language: language)
            }
            if !session.canReuseSidebarFolderAccess {
                Button(language.title("一覧を更新…", "Refresh List…", "いちらんをこうしん…")) {
                    session.requestSidebarRefresh(reportID: report.id)
                }
                .buttonStyle(.borderless)
                .help(folderRefreshHint(language: language))
            }
            if session.sidebarFolderDepthLimitReached && !report.catalog.subfolders.isEmpty {
                Text(language.title(
                    "ここより深い階層を見るには、フォルダを選び直してください。",
                    "To go deeper, choose a folder again.",
                    "これよりふかいばしょをみるには、ふぉるだをえらびなおしてください。"
                ))
                .font(.system(size: points - 2))
                .foregroundStyle(theme.faintText)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(filteredSubfolders) { child in
                subfolderButton(child, reportID: report.id, language: language)
            }
            if report.catalog.entries.isEmpty && report.catalog.subfolders.isEmpty {
                Text(language.title(
                    "直下に原稿や子フォルダの候補がありません。",
                    "No eligible manuscripts or subfolders directly in this folder.",
                    "このふぉるだのすぐしたに、げんこうやこふぉるだのこうほがありません。"
                ))
                .font(.system(size: points - 2))
                .foregroundStyle(theme.faintText)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .fixedSize(horizontal: false, vertical: true)
            } else if !trimmedQuery.isEmpty && filteredEntries.isEmpty && filteredSubfolders.isEmpty {
                Text(language.title("一致する項目がありません", "No matching items", "みつかりませんでした"))
                    .font(.system(size: points - 2))
                    .foregroundStyle(theme.faintText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 6)
            }
            if let presentationID = session.workspaceDocumentsPresentationID {
                ForEach(filteredEntries) { entry in
                    let row = folderEntryButton(entry, reportID: report.id, presentationID: presentationID, language: language)
                        .contextMenu {
                            CopyFilePathAction(path: session.sidebarPath(named: entry.name, reportID: report.id), language: language)
                            if session.canOfferSidebarTrash(reportID: report.id, presentationID: presentationID, entry: entry) {
                                Button(language.title("ゴミ箱に移動…", "Move to Trash…", "ごみばこにいどう…"), role: .destructive) {
                                    guard let window = session.window, window.isVisible, window.isKeyWindow,
                                          window.attachedSheet == nil else { return }
                                    session.requestSidebarTrash(reportID: report.id, presentationID: presentationID,
                                                                entryID: entry.id)
                                }
                            }
                        }
                    if (session.canReuseSidebarRootAccess || session.canReturnToSidebarParent), entry.supportsRename {
                        SidebarRenameRow(session: session, entry: entry, reportID: report.id,
                                         presentationID: presentationID, language: language, row: row)
                            .id(SidebarRenameRowIdentity(reportID: report.id, presentationID: presentationID,
                                                         entryID: entry.id))
                    } else {
                        row
                    }
                }
            }
        }
    }

    private func sidebarFilterBar(language: WorkspaceMenuLanguage) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: max(10, points - 3)))
                .foregroundStyle(filterFocused ? theme.accent : theme.faintText)
                .accessibilityHidden(true)
            TextField(
                language.title("絞り込み…", "Filter…", "しぼりこみ…"),
                text: $filterText
            )
            .textFieldStyle(.plain)
            .focused($filterFocused)
            .font(.system(size: max(11, points - 1.5)))
            if !filterText.isEmpty {
                Button {
                    filterText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: max(11, points - 2)))
                        .foregroundStyle(theme.faintText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(language.title("絞り込みをクリア", "Clear filter", "しぼりこみをけす"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(theme.surface.opacity(filterFocused ? 0.85 : 0.6), in: .rect(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(filterFocused ? theme.accent.opacity(0.75) : theme.border, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
    }

    private func folderHeader(_ report: WorkspaceSession.FolderCatalogReport, language: WorkspaceMenuLanguage) -> some View {
        let folderLabel = language.folderLabel(for: report.catalog.folderName)
        return HStack(alignment: .firstTextBaseline) {
            if session.canReturnToSidebarParent {
                let back = language.title("親フォルダに戻る", "Back to Parent Folder", "おやのふぉるだにもどる")
                HazakuraIconButton(systemImage: "chevron.backward", label: back, help: back) {
                    session.returnToSidebarParent(from: report.id)
                }
            }
            FolderHeading(session: session, reportID: report.id, presentationID: session.workspaceDocumentsPresentationID,
                          title: folderLabel, points: points)
                .id([report.id, session.workspaceDocumentsPresentationID])
            Spacer(minLength: 4)
            if session.canReuseSidebarFolderAccess {
                HazakuraIconButton(systemImage: "arrow.clockwise",
                                   label: language.title("一覧を再読み込み", "Reload List", "いちらんをよみなおす"),
                                   help: language.title("このフォルダの一覧は自動更新されます。クリックして今すぐ再読み込みします。",
                                                        "This folder updates automatically. Click to reload now.",
                                                        "いちらんはじどうでかわります。くりっくするといまよみなおします。")) {
                    session.requestSidebarRefresh(reportID: report.id)
                }
            }
            Button {
                session.dismissSidebarFolderCatalog(report.id)
            } label: {
                Label(language.title("フォルダの一覧を閉じる", "Close Folder List", "ふぉるだのいちらんをとじる"),
                      systemImage: "xmark").labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help(language.title(
                "フォルダの一覧を閉じる（原稿は閉じません）",
                "Close the folder list without closing any manuscripts.",
                "ふぉるだのいちらんをとじます。げんこうはとじません。"
            ))
        }
    }

    private func subfolderButton(_ child: SelectedFolderCatalog.Subfolder, reportID: UUID,
                                 language: WorkspaceMenuLanguage) -> some View {
        SidebarHoverContainer(isSelected: false, hoverColor: theme.hover, selectedColor: .clear) {
            Button {
                session.requestSidebarSubfolder(reportID: reportID, childID: child.id)
            } label: {
                Label {
                    Text(verbatim: child.name).lineLimit(1).truncationMode(.middle)
                } icon: {
                    Image(systemName: "folder").foregroundStyle(theme.mutedText).accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: max(26, points + 10))
                .padding(.horizontal, 7)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .contextMenu { CopyFilePathAction(path: session.sidebarPath(named: child.name, reportID: reportID), language: language) }
        .help(child.name)
        .accessibilityHint(Text(session.canReuseSidebarFolderAccess
            ? language.title("このフォルダ内の一覧を表示します。",
                             "Lists the contents of this folder.",
                             "このふぉるだのないようのいちらんをひょうじします。")
            : language.title("一覧を表示するには、続けて親フォルダを選び直します。",
                             "Choose the parent folder again to list this subfolder’s contents.",
                             "いちらんをみるには、つづけておやのふぉるだをえらびなおします。")))
        .disabled(session.sidebarFolderDepthLimitReached)
    }

    private func folderRefreshHint(language: WorkspaceMenuLanguage) -> String {
        if session.canReuseSidebarFolderAccess {
            return language.title("選択中のフォルダの直下だけを更新します。本文は読み込みません。",
                                  "Refresh only the items directly in the selected folder. No file contents will be read.",
                                  "えらんでいるふぉるだのすぐしただけをこうしんします。ほんぶんはよみこみません。")
        }
        if session.canReturnToSidebarParent {
            return language.title("親フォルダを選び直し、表示中の一覧だけを更新します。",
                                  "Choose the parent folder again to refresh only this list.",
                                  "おやのふぉるだをえらびなおし、ひょうじちゅうのいちらんだけをこうしんします。")
        }
        return language.title("同じフォルダを選び直し、直下の一覧だけを更新します。",
                              "Choose the same folder again to refresh only the items directly in it.",
                              "おなじふぉるだをえらびなおし、すぐしたのいちらんだけをこうしんします。")
    }

    private func folderEntryButton(_ entry: SelectedFolderCatalog.Entry, reportID: UUID, presentationID: UUID,
                                   language: WorkspaceMenuLanguage) -> some View {
        let isImage = LocalImagePreview.supportsDocument(named: entry.name)
        let entryPath = session.sidebarPath(named: entry.name, reportID: reportID)
        let isAlreadyOpen = entryPath != nil && session.tabs.tabs.contains { session.fullPath(for: $0.id) == entryPath }
        return SidebarHoverContainer(isSelected: false, hoverColor: theme.hover, selectedColor: .clear) {
            Button {
                session.prepareSidebarFolderEntry(reportID: reportID, presentationID: presentationID, entryID: entry.id)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: Self.sidebarIconName(for: entry.name, isImage: isImage))
                        .font(.system(size: points * 0.84, weight: .regular))
                        .foregroundStyle(isAlreadyOpen ? theme.accent : theme.faintText)
                        .accessibilityHidden(true)
                    Text(verbatim: entry.name)
                        .font(.system(size: points, weight: isAlreadyOpen ? .medium : .regular))
                        .foregroundStyle(theme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    if isAlreadyOpen {
                        Circle()
                            .fill(theme.accent.opacity(0.75))
                            .frame(width: 4.5, height: 4.5)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: max(26, points + 10))
                .padding(.horizontal, 7)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .help(entry.name)
        .accessibilityHint(Text(folderEntryHint(isImage: isImage, language: language)))
        .workspaceControlDisabled(!session.canOfferSidebarFolderEntry(entry))
    }

    private static func sidebarIconName(for filename: String, isImage: Bool) -> String {
        if isImage { return "photo" }
        let ext = (filename as NSString).pathExtension.lowercased()
        switch ext {
        case "md", "markdown", "mdx": return "doc.richtext"
        case "html", "htm", "css", "scss", "less", "js", "mjs", "cjs", "jsx",
             "ts", "mts", "cts", "tsx", "swift", "rs", "py", "rb", "go",
             "sh", "zsh", "bash", "sql", "c", "h", "cpp", "cc", "hpp", "java", "kt", "kts":
            return "chevron.left.forwardslash.chevron.right"
        case "json", "jsonc", "yaml", "yml", "toml", "xml":
            return "curlybraces"
        default:
            return "doc.text"
        }
    }

    private func folderEntryHint(isImage: Bool, language: WorkspaceMenuLanguage) -> String {
        let open: String
        if isImage {
            open = language.title("画像をプレビューします。", "Previews the image.", "がぞうをぷれびゅーします。")
        } else if session.supportsEditableOriginals {
            open = language.title("対応するテキストを編集用に開きます。", "Opens supported text for editing.",
                             "よめるてきすとをへんしゅうようにひらきます。")
        } else {
            open = language.title("対応するテキストを読み取り専用で開きます。", "Opens supported text read-only.",
                             "よめるてきすとをよみとりせんようでひらきます。")
        }
        guard !session.canReuseSidebarFolderAccess else { return open }
        return language.title("同じフォルダを選び直してください。", "Choose the same folder again. ",
                              "おなじふぉるだをえらびなおしてください。") + open
    }

    private func documentButton(for tab: ScratchTabs.Tab, language: WorkspaceMenuLanguage) -> some View {
        let selected = session.tabs.selectedID == tab.id
        let title = session.tabDisplayTitle(for: tab, in: language)
        return SidebarHoverContainer(isSelected: selected, hoverColor: theme.hover, selectedColor: theme.accentSoft) {
            Button {
                session.selectTab(tab.id)
            } label: {
                HStack(spacing: 6) {
                    if tab.isReadOnly {
                        Image(systemName: "lock")
                            .foregroundStyle(theme.mutedText)
                            .accessibilityHidden(true)
                    }
                    Text(verbatim: title)
                        .font(.system(size: points, weight: selected ? .medium : .regular))
                        .foregroundStyle(theme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    if tab.isDirty {
                        Circle()
                            .fill(theme.accent)
                            .frame(width: 4.5, height: 4.5)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .frame(minHeight: max(28, points + 11))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .overlay(alignment: .leading) {
            if selected {
                Capsule()
                    .fill(theme.accent)
                    .frame(width: 2.5)
                    .padding(.vertical, 5)
                    .padding(.leading, 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .contextMenu { CopyFilePathAction(path: session.fullPath(for: tab.id), language: language) }
        .help(title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityLabel(Text(verbatim: WorkspaceSession.tabAccessibilityLabel(for: tab, title: title, in: language)))
    }
}

private struct SidebarHoverContainer<Content: View>: View {
    let isSelected: Bool
    let hoverColor: Color
    let selectedColor: Color
    @ViewBuilder let content: () -> Content
    @State private var isHovered = false

    var body: some View {
        content()
            .background(
                isSelected ? selectedColor : (isHovered ? hoverColor : .clear),
                in: .rect(cornerRadius: 7)
            )
            .onHover { isHovered = $0 }
    }
}

// Reset rename input when the list changes without giving sibling rows the same identity.
private struct SidebarRenameRowIdentity: Hashable {
    let reportID: UUID
    let presentationID: UUID
    let entryID: Data
}

private struct SidebarRenameRow<Row: View>: View {
    let session: WorkspaceSession
    let entry: SelectedFolderCatalog.Entry
    let reportID: UUID
    let presentationID: UUID
    let language: WorkspaceMenuLanguage
    let row: Row
    @State private var rowIsHovered = false
    @FocusState private var renameIsFocused: Bool
    @State private var newName: String?
    @FocusState private var nameIsFocused: Bool

    var body: some View {
        let available = session.canOfferSidebarRename(reportID: reportID, presentationID: presentationID, entry: entry)
        let title = language.title("名前を変更…", "Rename…", "なまえをかえる…")
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                row
                Button {
                    guard session.canRequestFolderCatalog, available else { return }
                    newName = entry.name
                } label: {
                    Image(systemName: "pencil")
                        .opacity(rowIsHovered || renameIsFocused || newName != nil ? 1 : 0)
                        .frame(width: 22, height: 24)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .focused($renameIsFocused)
                .accessibilityLabel(Text(language.title("「\(entry.name)」の名前を変更", "Rename “\(entry.name)”",
                                                        "「\(entry.name)」のなまえをかえる")))
                .help(title)
                .workspaceControlDisabled(!available || newName != nil)
            }
            .contentShape(.rect)
            .onHover { rowIsHovered = $0 }
            if let name = newName {
                TextField(language.title("新しい名前", "New Name", "あたらしいなまえ"), text: Binding(
                    get: { newName ?? "" }, set: { if newName != nil { newName = $0 } }
                ))
                .focused($nameIsFocused)
                .onAppear { nameIsFocused = true }
                .onExitCommand {
                    guard nameIsFocused, session.folderInputIsCommitted else { return }
                    closeNameField()
                }
                Button(language.title("変更する", "Rename", "なまえをかえる")) {
                    guard let currentName = newName,
                          session.requestSidebarRename(reportID: reportID, presentationID: presentationID,
                                                       entryID: entry.id, name: currentName) else { return }
                    closeNameField()
                }
                .disabled(!available || !entry.acceptsRename(to: name) || entry.id.elementsEqual(name.utf8))
                Button(language.title("キャンセル", "Cancel", "とりけす"), action: closeNameField)
            }
        }
    }

    private func closeNameField() {
        nameIsFocused = false
        newName = nil
    }
}

private struct FolderHeading: View {
    let session: WorkspaceSession
    let reportID: UUID
    let presentationID: UUID?
    let title: String
    let points: CGFloat
    @Environment(\.hazakuraTheme) private var theme
    @State private var isNaming = false
    @State private var name = ""

    var body: some View {
        let language = session.savedMenuLanguage
        let create = language.title("このフォルダに新規原稿…", "New Manuscript in Folder…", "このふぉるだにしんきげんこう…")
        Text(verbatim: title)
            .font(.system(size: points, weight: .medium))
            .foregroundStyle(theme.mutedText)
            .lineLimit(1)
            .truncationMode(.middle)
            .accessibilityAddTraits(.isHeader)
            .help(title)
            .contextMenu {
                Menu("OKF v0.2") {
                    ForEach(OKFAction.allCases, id: \.self) { action in
                        Button(action.title(language)) { session.requestOKF(action) }
                    }
                }.disabled(!session.canRequestOKF)
                Button(create) {
                    name = ""
                    isNaming = true
                }
                .disabled(presentationID == nil || !session.canRequestFolderCatalog)
            }
            .alert(create, isPresented: $isNaming) {
                TextField(language.title("ファイル名（例：原稿.md）", "Filename (e.g. draft.md)", "ふぁいるめい（れい：げんこう.md）"), text: $name)
                Button(language.title("キャンセル", "Cancel", "とりけす"), role: .cancel) {}
                Button(language.title("作成先を確認…", "Confirm Folder…", "つくるばしょをかくにん…")) {
                    if let presentationID {
                        _ = session.requestSidebarMarkdownCreation(reportID: reportID, presentationID: presentationID, name: name)
                    }
                }
                .disabled(!SelectedFolderCatalog.isValidNewMarkdownName(name))
            }
    }
}
