import AppKit
import HazakuraNextCore
import HazakuraNextEditor
import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceEditors: View {
    let session: WorkspaceSession
    let editorTextSize: Double
    @Environment(\.hazakuraTheme) private var theme

    private enum ReadyNativeEdit {
        case sourceReplacement(UUID)
        case savedHistoryRestore(UUID)
    }

    private func nativeEditHandler(_ edit: ReadyNativeEdit?, documentID: UUID) -> (@MainActor (NSTextView) -> Void)? {
        guard let edit else { return nil }
        // TextKit invokes this only when the active editor is back in the key window without a sheet.
        return { editor in
            switch edit {
            case .sourceReplacement(let id):
                session.performSourceReplacement(id, documentID: documentID, in: editor)
            case .savedHistoryRestore(let id):
                session.performSavedHistoryRestore(id, documentID: documentID, in: editor)
            }
        }
    }

    var body: some View {
        // A resumed tab joins on first selection and then keeps the same ForEach identity.
        // Inactive mounted editors retain native selection, scroll geometry and undo.
        let replacementID = session.readySourceReplacementID
        let restoreID = session.readySavedHistoryRestoreID
        let nativeEdit = replacementID.map(ReadyNativeEdit.sourceReplacement) ?? restoreID.map(ReadyNativeEdit.savedHistoryRestore)
        let revealID = session.readySourceRevealID
        return ZStack {
            ForEach(session.editorTabs) { tab in
                let id = tab.id
                let isSelected = session.tabs.selectedID == id
                let isMarkdown = isMarkdownSyntaxTarget(for: tab)
                let onEditorReady = isSelected ? nativeEditHandler(nativeEdit, documentID: id) : nil
                TextKitEditor(
                    initialText: tab.document.source,
                    documentID: id,
                    isActive: isSelected && session.markdownPreview == nil && !session.isPreviewOnly && session.comparisonReport == nil && session.tabComparisonReport == nil,
                    isReadOnly: tab.isReadOnly,
                    textSize: CGFloat(WorkspaceTextSizeControl.clamped(editorTextSize)),
                    canEdit: { session.canEditSource },
                    onCompositionChange: { session.setEditorComposition($0, in: id) },
                    focusesSourceReveal: revealID.map { session.sourceRevealNeedsFocus($0, documentID: id) } ?? false,
                    revealSourceSelection: { editorSource in
                        guard let revealID else { return nil }
                        return session.takeSourceReveal(revealID, documentID: id, editorSource: editorSource)
                    },
                    onEditorReady: onEditorReady,
                    canAcceptFileDrop: { session.canAcceptDroppedFile(from: id) },
                    onFileDrop: { session.requestDroppedFile($0, from: id) }
                ) { source in
                    session.applyCommittedSource(source, to: id)
                }
                .sharingMarkdownParse(isSelected ? session.liveMarkdownParse : nil)
                .trackingCommittedChanges { changes, source in
                    session.prepareNavigationHistory(for: id, changes: changes, source: source)
                }
                .onEditorInteraction {
                    session.previewWasLastActive = false
                    if session.previewFindID != nil, !session.sourceSearchHasMarkedText { session.previewFindID = nil }
                }
                .restoringInitialPosition { [source = tab.document.source] in
                    session.takeInitialEditorPosition(for: id, source: source)
                }
                .displayPreferences(.init(
                    wraps: session.writingOptions.wraps,
                    invisibles: session.writingOptions.invisibleCharacters,
                    spelling: session.writingOptions.spelling,
                    tabWidth: session.writingOptions.tabWidth,
                    syntaxHighlighting: session.writingOptions.syntaxHighlighting && isMarkdown,
                    smartEditing: session.writingOptions.smartEditing,
                    markdown: isMarkdown,
                    automaticPairs: session.writingOptions.automaticPairs,
                    typewriterScroll: session.typewriterScroll,
                    ink: NSColor(theme.text),
                    accentInk: NSColor(theme.accent),
                    mutedInk: NSColor(theme.mutedText),
                    codeInk: NSColor(theme.editorCodeInk)
                ))
                .onNativeEditLimitExceeded { session.reportNativeEditLimit($0, for: id) }
                .overlay {
                    if isSelected, !tab.isReadOnly, tab.document.source.isEmpty,
                       session.canEditSource, !session.tabs.isComposing {
                        let language = session.savedMenuLanguage
                        VStack(spacing: 8) {
                            Image(systemName: "pencil.line")
                                .font(.system(size: 20, weight: .light))
                                .foregroundStyle(theme.accent.opacity(0.6))
                            Text(language.title("ここに本文を書き始めましょう", "Start writing here",
                                                "ここにほんぶんをかきはじめましょう"))
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(theme.mutedText)
                            Text(language.title("⌘O でファイルを開く · ⌘T で新しいタブ",
                                                "⌘O to open a file · ⌘T for a new tab",
                                                "⌘O でふぁいるをひらく · ⌘T であたらしいたぶ"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(theme.faintText)
                        }
                        .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .trailing) {
                    if isSelected, let markers = session.sourceMarkers ?? session.manuscriptReview?.markers {
                        SearchMarkerStrip(markers: markers)
                    }
                }
                .opacity(isSelected ? 1 : 0)
                .allowsHitTesting(isSelected)
                .accessibilityHidden(!isSelected)
                .zIndex(isSelected ? 1 : 0)
            }
            if session.tabs.tabs.isEmpty {
                let language = session.savedMenuLanguage
                EditorFileDropTarget(
                    canAcceptFileDrop: { session.canAcceptDroppedFile(from: nil) },
                    onFileDrop: { session.requestDroppedFile($0, from: nil) }
                )
                VStack(spacing: 10) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 32, weight: .ultraLight))
                        .foregroundStyle(theme.accent.opacity(0.7))
                        .accessibilityHidden(true)
                    Text(language.title("タブがありません", "No Open Tabs", "たぶがありません"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(theme.text)
                    Text(language.title("原稿ファイルを1つドロップするか、新規タブ（⌘T）を開いてください。",
                                        "Drop one file here or open a new tab (⌘T).",
                                        "げんこうふぁいるをひとつどろっぷするか、あたらしいたぶ（⌘T）をひらいてください。"))
                        .font(.system(size: 12))
                        .foregroundStyle(theme.mutedText)
                        .multilineTextAlignment(.center)
                }
                .padding(24)
                .allowsHitTesting(false)
            }
        }
    }

    private func isMarkdownSyntaxTarget(for tab: ScratchTabs.Tab) -> Bool {
        Self.isMarkdownSyntaxFilename(tab.workspaceFilename)
    }

    static func isMarkdownSyntaxFilename(_ filename: String?) -> Bool {
        guard let name = filename else { return true }
        let ext = (name as NSString).pathExtension.lowercased()
        return ext.isEmpty || ["md", "markdown", "mdx"].contains(ext)
    }
}
