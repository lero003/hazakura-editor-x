import AppKit
import HazakuraNextCore
import HazakuraNextEditor

enum ManuscriptCommand: Int, CaseIterable {
    case up, down, duplicate, delete, blankAbove, blankBelow, typewriter

    case tidy, pasteTidy, sectionUp, sectionDown

    func title(_ language: WorkspaceMenuLanguage) -> String {
        switch self {
        case .pasteTidy: language.title("Markdownを整形して貼り付け", "Paste Tidied Markdown", "Markdownをととのえてはりつけ")
        case .tidy: language.title("Markdownメモを整形", "Tidy Markdown Note", "Markdownめもをととのえる")
        case .sectionUp: language.title("セクションを上に移動", "Move Section Up", "せくしょんをうえにいどう")
        case .sectionDown: language.title("セクションを下に移動", "Move Section Down", "せくしょんをしたにいどう")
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
        case .pasteTidy:
            guard let value = NSPasteboard.general.string(forType: .string), !value.isEmpty,
                  let outline = ManuscriptOutline(value), let clean = outline.tidy(selection: NSRange(location: 0, length: 0)) else { return }
            applyManuscriptEdit(.init(range: target.range, replacement: clean.replacement,
                                     selectionInReplacement: NSRange(location: clean.replacement.utf16.count, length: 0)),
                                to: target, in: window, tab: tab)
            return
        case .tidy, .sectionUp, .sectionDown:
            guard let outline = ManuscriptOutline(target.source) else { return }
            let edit = command == .tidy ? outline.tidy(selection: target.range)
                : outline.moveSection(up: command == .sectionUp, selection: target.range)
            if let edit { applyManuscriptEdit(edit, to: target, in: window, tab: tab) }
            return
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
