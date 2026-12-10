import AppKit
import HazakuraNextCore
import HazakuraNextEditor

enum ManuscriptCommand: Int, CaseIterable {
    case up, down, duplicate, delete, blankAbove, blankBelow, typewriter

    func title(_ language: WorkspaceMenuLanguage) -> String {
        switch self {
        case .up: language.title("行を上に移動", "Move Lines Up", "ぎょうをうえにいどう")
        case .down: language.title("行を下に移動", "Move Lines Down", "ぎょうをしたにいどう")
        case .duplicate: language.title("行を複製", "Duplicate Lines", "ぎょうをふくせい")
        case .delete: language.title("行を削除", "Delete Lines", "ぎょうをさくじょ")
        case .blankAbove: language.title("上に空行を挿入", "Insert Blank Line Above", "うえにくうぎょうをいれる")
        case .blankBelow: language.title("下に空行を挿入", "Insert Blank Line Below", "したにくうぎょうをいれる")
        case .typewriter: language.title("タイプライタースクロール", "Typewriter Scrolling", "たいぷらいたーすくろーる")
        }
    }
}

extension WorkspaceSession {
    func canRunManuscriptCommand(_ command: ManuscriptCommand) -> Bool {
        if command == .typewriter { return canStartPresentationAction }
        guard canChangeTab, canEditSource, !hasUnconfirmedAssistEdit, let window, window.isKeyWindow, window.isVisible,
              let tab = tabs.selectedTab, !tab.isReadOnly else { return false }
        return TextKitEditor.hasExplicitEditCaret(in: window, documentID: tab.id)
            || TextKitEditor.hasReviewedSelection(in: window, documentID: tab.id)
    }

    func runManuscriptCommand(_ command: ManuscriptCommand) {
        guard canRunManuscriptCommand(command) else { return }
        if command == .typewriter { typewriterScroll.toggle(); return }
        guard let window, let tab = tabs.selectedTab,
              let target = TextKitEditor.captureExplicitEdit(in: window, documentID: tab.id),
              SourceEquality.matches(target.source, tab.document.source) else { return }
        let operation: LineOperation
        switch command {
        case .up: operation = .up
        case .down: operation = .down
        case .duplicate: operation = .duplicate
        case .delete: operation = .delete
        case .blankAbove: operation = .blankAbove
        case .blankBelow: operation = .blankBelow
        case .typewriter: return
        }
        guard let edit = operation.plan(target.source, selection: target.range) else { return }
        applyManuscriptEdit(edit, to: target, in: window, tab: tab)
    }

    func applyManuscriptEdit(_ edit: MarkdownWritingAssist.Edit, to target: ExplicitEditTarget, in window: NSWindow, tab: ScratchTabs.Tab) {
        _ = TextKitEditor.applyExplicitEdit(target, in: window, documentID: tab.id, replacement: edit.replacement,
            replacementRange: edit.range, selectionInReplacement: edit.selectionInReplacement,
            onLimitExceeded: { self.reportNativeEditLimit($0, for: tab.id) }, stillCurrent: {
                self.window === window && window.isVisible && window.isKeyWindow && self.canChangeTab && self.canEditSource
                    && !self.hasUnconfirmedAssistEdit && self.tabs.selectedID == tab.id
                    && self.tabs.selectedTab?.document.revision == tab.document.revision
            })
    }
}
