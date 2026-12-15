import AppKit
import HazakuraNextCore
import HazakuraNextEditor
import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceToolbar: View {
    let session: WorkspaceSession
    let workspaceWidth: CGFloat?
    @Binding var editorTextSize: Double
    @Binding var previewPoints: Double?
    @Binding var workspacePoints: Double
    let previewTextSize: Double
    @Environment(\.hazakuraTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var viewModeNamespace
    @State private var showsWritingToolGuide = false
    private var selectedTab: ScratchTabs.Tab? { session.tabs.selectedTab }

    var body: some View {
        VStack(spacing: 0) {
            primaryChrome
            if showsWritingToolGuide, let tool = session.writingExtension?.tool {
                tool.guide($showsWritingToolGuide) { title, action in
                    AnyView(Button(title, action: action).workspaceControlDisabled(!session.canRequestAppearanceSettings))
                }
            }
        }
    }

    private var primaryChrome: some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    paneToggle(.documents)
                    workspaceIdentity
                }
                Spacer(minLength: 0)
                viewModeSwitch
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    if let tool = session.writingExtension?.tool {
                        writingToolButton(tool)
                    }
                    primaryActions
                }
            }
        }
        .padding(.leading, 78)
        .padding(.trailing, 12)
        .frame(height: 42)
        .workspaceControlDisabled(!session.canOfferTabBarActions)
    }

    private var workspaceIdentity: some View {
        let language = session.savedMenuLanguage
        let folderName = session.sidebarFolderCatalog?.catalog.folderName
        let title = folderName ?? "Hazakura Editor X"
        let isDirty = session.tabs.selectedTabIsDirty
        return HStack(spacing: 5) {
            Text(verbatim: title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(folderName != nil ? theme.text : theme.mutedText)
                .lineLimit(1)
                .truncationMode(.middle)
            if isDirty {
                Circle()
                    .fill(theme.accent)
                    .frame(width: 5, height: 5)
                    .accessibilityLabel(language.interfaceText("未保存の変更があります"))
            }
            if let tab = selectedTab, tab.isReadOnly {
                Image(systemName: "lock.fill")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(theme.faintText)
                    .accessibilityLabel(language.interfaceText("読み取り専用"))
            }
        }
        .frame(maxWidth: 190, alignment: .leading)
        .contextMenu {
            if let tab = selectedTab {
                CopyFilePathAction(path: session.fullPath(for: tab.id), language: language)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var viewModeSwitch: some View {
        let layout = workspaceWidth.map { session.workspacePaneLayout(width: $0) }
        let isPreviewOnly = session.isPreviewOnly
        let previewVisible = !isPreviewOnly && layout?.previewWidth != nil
        let isEditorOnly = !isPreviewOnly && !previewVisible
        let opensReader = layout?.canShowPreview == false
        let language = session.savedMenuLanguage
        let showsLabels = (workspaceWidth ?? 1200) >= 960
        let readerTitle = language.title("リーダー", "Reader", "りーだー")
        let readerHelp = language.title("リーダーで原稿を読む", "Read the manuscript in Reader", "りーだーでげんこうをよむ")
        return HStack(spacing: 2) {
            modeSegment(
                title: language.title("本文", "Editor", "ほんぶん"),
                systemImage: "pencil",
                showsLabel: showsLabels,
                isOn: isEditorOnly,
                help: language.interfaceText("プレビューを閉じて編集面を広げる")
            ) {
                session.setWorkspaceDisplayMode(.editorOnly)
            }
            modeSegment(
                title: opensReader ? readerTitle : language.title("併記", "Split", "ならべる"),
                systemImage: opensReader ? "book" : "rectangle.split.2x1",
                showsLabel: showsLabels,
                isOn: previewVisible,
                help: opensReader ? readerHelp : language.interfaceText("右ペインにプレビューを表示する")
            ) {
                if opensReader {
                    session.requestMarkdownPreview()
                } else {
                    session.setWorkspaceDisplayMode(.split)
                }
            }
            .workspaceControlDisabled(layout == nil || (opensReader && !session.canPreviewMarkdown))
            modeSegment(
                title: language.title("プレビュー", "Preview", "ぷれびゅー"),
                systemImage: "doc.richtext",
                showsLabel: showsLabels,
                isOn: isPreviewOnly,
                help: language.title("本文を隠してプレビューを広く表示する", "Hide the editor and show a full-width preview", "ほんぶんをかくしてぷれびゅーをひろくひょうじする")
            ) {
                session.setWorkspaceDisplayMode(.previewOnly)
            }
            .workspaceControlDisabled(layout == nil)
        }
        .padding(2)
        .workspaceToolSurface()
        .fixedSize()
        .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.14), value: session.workspaceDisplayMode)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(language.interfaceText("編集とプレビューの表示"))
    }

    private func modeSegment(
        title: String,
        systemImage: String,
        showsLabel: Bool,
        isOn: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Group {
                if showsLabel {
                    Label(title, systemImage: systemImage)
                        .font(.system(size: 12, weight: isOn ? .medium : .regular))
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                } else {
                    Label(title, systemImage: systemImage)
                        .labelStyle(.iconOnly)
                        .font(.system(size: 13, weight: isOn ? .medium : .regular))
                        .frame(width: 34, height: 26)
                }
            }
            .foregroundStyle(isOn ? theme.text : theme.mutedText)
            .background {
                if isOn {
                    Capsule()
                        .fill(theme.accentSoft)
                        .matchedGeometryEffect(id: "activeViewMode", in: viewModeNamespace)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
        .help(help)
    }

    private func writingToolButton(_ tool: WorkspaceExtensionTool) -> some View {
        Button {
            if let visible = tool.activate() { showsWritingToolGuide = visible }
        } label: {
            Label(tool.title, systemImage: "sparkles")
        }
        .buttonStyle(.glass)
        .controlSize(.small)
        .accessibilityLabel(tool.accessibilityLabel)
        .help(tool.help)
    }

    private var primaryActions: some View {
        HStack(spacing: 4) {
            openMenu
            HazakuraToolbarButton(
                title: session.isSavingOriginal ? session.savedMenuLanguage.interfaceText("保存中…") : session.savedMenuLanguage.interfaceText("保存"),
                systemImage: "square.and.arrow.down", iconOnly: true,
                emphasized: session.tabs.selectedTabIsDirty,
                isDisabled: !session.canSaveDocument || !session.canOfferTabBarActions
            ) {
                session.requestDocumentSave()
            }
            .help(session.savedMenuLanguage.interfaceText("この原稿を保存（⌘S）"))

            exportMenu

            Rectangle()
                .fill(theme.border)
                .frame(width: 1, height: 14)
                .padding(.horizontal, 2)

            HazakuraIconButton(systemImage: "mic", label: session.savedMenuLanguage.title(
                "音声入力を開始", "Start Dictation", "おんせいにゅうりょくをかいし"), isDisabled: !session.canOfferDictation) {
                session.startManuscriptDictation()
            }
            textSizeMenu
            overflowMenu
        }
        .padding(.horizontal, 4)
        .workspaceToolSurface()
    }

    private var openMenu: some View {
        let language = session.savedMenuLanguage
        return Menu {
            Button(session.supportsEditableOriginals
                   ? language.title("ファイルを開く…", "Open File…", "ふぁいるをひらく…")
                   : language.title("読み取り専用で開く…", "Open Read-Only…", "よみとりせんようでひらく…")) {
                if session.supportsEditableOriginals {
                    session.requestOpenForEditing()
                } else {
                    session.requestOpen()
                }
            }
            .disabled(session.supportsEditableOriginals ? !session.canOpenForEditing : !session.canAddTab)
            Button(language.title("ワークスペースフォルダを開く…", "Open Workspace Folder…",
                                 "わーくすぺーすふぉるだをひらく…")) {
                session.requestFolderCatalog(in: .sidebar)
            }
            .disabled(!session.canRequestFolderCatalog)
            Button(language.quickOpenTitle, action: session.requestQuickOpen)
                .disabled(!session.canRequestQuickOpen)
            if let recent = session.recentWorkspace {
                Button(language.recentWorkspaceTitle(name: recent.name), action: session.requestRecentWorkspace)
                    .disabled(!session.canRequestRecentWorkspace)
            }
        } label: {
            ToolbarMenuIconLabel(systemImage: "folder", size: 14, width: 34, height: 30,
                                 label: language.title("開く", "Open", "ひらく"), tint: theme.text)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .workspaceControlDisabled(!session.canOfferTabBarActions)
        .help(language.title("原稿ファイルまたはワークスペースフォルダを開く",
                             "Open a manuscript file or a workspace folder.",
                             "げんこうふぁいる、またはわーくすぺーすふぉるだをひらく"))
    }

    private var exportMenu: some View {
        Menu {
            Button("HTML…") { session.requestExport(.html) }
            Button("PDF…") { session.requestExport(.pdf) }
            Button("EPUB…") { session.requestExport(.epub) }
        } label: {
            ToolbarMenuIconLabel(systemImage: "square.and.arrow.up", size: 14, width: 34, height: 30,
                                 label: session.savedMenuLanguage.title("書き出す", "Export", "かきだす"), tint: theme.text)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .workspaceControlDisabled(!session.canExport || !session.canOfferTabBarActions)
        .help(session.savedMenuLanguage.interfaceText("EPUB / PDF / HTML を書き出す"))
    }

    private func paneToggle(_ pane: WorkspaceSession.SidePane) -> some View {
        let language = session.savedMenuLanguage
        let layout = workspaceWidth.map { session.workspacePaneLayout(width: $0) }
        let visible = layout?.width(for: pane) != nil
        let title: String = switch (pane, visible) {
        case (.documents, true): language.title("左ペインを閉じる", "Hide Left Pane", "ひだりぺいんをとじる")
        case (.documents, false): language.title("左ペインを開く", "Show Left Pane", "ひだりぺいんをひらく")
        case (.preview, true): language.title("右ペインを閉じる", "Hide Right Pane", "みぎぺいんをとじる")
        case (.preview, false): language.title("右ペインを開く", "Show Right Pane", "みぎぺいんをひらく")
        }
        return HazakuraIconButton(systemImage: pane == .documents ? "sidebar.left" : "sidebar.right",
                                  label: title, isOn: visible, isDisabled: !session.canToggleSidePane) {
            if pane == .preview, !visible, layout?.canShowPreview == false, layout?.sidebarWidth != nil {
                session.toggleSidePane(.documents)
            }
            if visible || !session.showsSidePane(pane) { session.toggleSidePane(pane) }
        }
    }

    private var textSizeMenu: some View {
        WorkspaceTextSizeControl(editor: $editorTextSize,
                                 preview: Binding(get: { previewTextSize }, set: { previewPoints = $0 }),
                                 workspace: $workspacePoints, language: session.savedMenuLanguage)
    }

    private var overflowMenu: some View {
        Menu {
            if selectedTab?.copyOrigin != nil || selectedTab?.originalSaveBaseline != nil {
                Button(session.savedMenuLanguage.compareOriginal) {
                    session.requestOriginalComparison()
                }
            }
            if session.tabs.tabs.count >= 2, let fromID = session.tabs.selectedID {
                tabComparisonMenu(fromID: fromID)
            }
            Button(session.savedMenuLanguage.title("読書表示で開く", "Open in Reader", "どくしょひょうじでひらく")) {
                session.requestMarkdownPreview()
            }
            .workspaceControlDisabled(!session.canPreviewMarkdown)
            if selectedTab != nil || session.canSaveCopy {
                Divider()
                if let tab = selectedTab {
                    CopyFilePathAction(path: session.fullPath(for: tab.id), language: session.savedMenuLanguage)
                }
                if session.canSaveCopy {
                    Button(session.savedMenuLanguage.title("コピーを保存…", "Save a Copy…", "こぴーをほぞん…")) {
                        session.requestSaveCopy()
                    }
                }
            }
            if session.canRequestAppearanceSettings {
                Divider()
                Button(session.savedMenuLanguage.interfaceText("設定…"), systemImage: "gearshape") {
                    session.requestAppearanceSettings()
                }
            }
        } label: {
            ToolbarMenuIconLabel(systemImage: "ellipsis", size: 12.5, width: 26, height: 24,
                                 label: session.savedMenuLanguage.interfaceText("その他の操作"),
                                 tint: theme.mutedText, weight: .semibold)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(session.savedMenuLanguage.interfaceText("その他の操作"))
        .accessibilityLabel(session.savedMenuLanguage.interfaceText("その他の操作"))
    }

    private func tabComparisonMenu(fromID: UUID) -> some View {
        let language = session.savedMenuLanguage
        let otherTabs = session.tabs.tabs.filter { $0.id != fromID }
        return Menu(language.compareWithTab) {
            ForEach(otherTabs) { tab in
                Button(session.tabDisplayTitle(for: tab, in: language)) {
                    guard session.canCompareTabs, session.tabs.selectedID == fromID else { return }
                    session.requestTabComparison(with: tab.id)
                }
            }
        }
        .workspaceControlDisabled(!session.canCompareTabs)
    }
}

struct ToolbarMenuIconLabel: View {
    let systemImage: String
    let size: CGFloat
    let width: CGFloat
    let height: CGFloat
    let label: String
    let tint: Color
    var weight: Font.Weight = .regular
    @Environment(\.hazakuraTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        Label(label, systemImage: systemImage)
            .labelStyle(.iconOnly)
            .font(.system(size: size, weight: weight))
            .foregroundStyle(tint)
            .frame(width: width, height: height)
            .background(hovering ? theme.hover : .clear, in: .capsule)
            .contentShape(.rect)
            .onHover { hovering = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
    }
}
