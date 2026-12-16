import AppKit
import HazakuraNextCore
import HazakuraNextEditor

enum ManuscriptCommand: Int, CaseIterable {
    case up, down, duplicate, delete, blankAbove, blankBelow, typewriter

    case tidy, pasteTidy, sectionUp, sectionDown
    case alignTable, expand, ruby, indent, promote, demote, regexReplace

    case checkLinks, sameText, replaceSame, checkJapanese, clearMarks, dictation

    func title(_ language: WorkspaceMenuLanguage) -> String {
        switch self {
        case .dictation: language.title("本文で音声入力", "Dictate in Draft", "ほんぶんでおんせいにゅうりょく")
        case .pasteTidy: language.title("Markdownを整形して貼り付け", "Paste Tidied Markdown", "Markdownをととのえてはりつけ")
        case .checkLinks: language.title("リンク・画像の相対パスを点検", "Check Local Links and Images", "りんくとがぞうのぱすをてんけん")
        case .checkJapanese: language.title("表記ゆれ・文末を点検", "Check Japanese Wording and Endings", "ひょうきゆれとぶんまつをてんけん")
        case .sameText: language.title("選択した文字列を強調", "Highlight Selected Text Occurrences", "えらんだもじれつをきょうちょう")
        case .replaceSame: language.title("選択した文字列を一括置換…", "Replace Selected Text Everywhere…", "えらんだもじれつをいっかつおきかえ…")
        case .clearMarks: language.title("点検の強調を消す", "Clear Review Highlights", "てんけんのきょうちょうをけす")
        case .alignTable: language.title("表の列を整形", "Align Table Columns", "ひょうのれつをととのえる")
        case .expand: language.title("選択範囲を拡大", "Expand Selection", "せんたくはんいをひろげる")
        case .ruby: language.title("青空形式のルビをHTMLに変換", "Convert Aozora Ruby to HTML", "るびをHTMLにかえる")
        case .indent: language.title("本文の行頭を一字下げ", "Indent Prose Lines", "ほんぶんのぎょうとうをいちじさげ")
        case .promote: language.title("見出しレベルを上げる", "Promote Headings", "みだしれべるをあげる")
        case .demote: language.title("見出しレベルを下げる", "Demote Headings", "みだしれべるをさげる")
        case .regexReplace: language.title("正規表現で置換…", "Replace with Regular Expression…", "せいきひょうげんでおきかえ…")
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
    var canOfferDictation: Bool {
        canOfferTabBarActions && canEditSource && !hasUnconfirmedReviewedEdit && !isPreviewOnly
            && tabs.selectedTab?.isReadOnly == false
    }

    func startManuscriptDictation(in menuBar: NSMenu? = NSApp.mainMenu) {
        guard canOfferDictation, canChangeTab, let window, window.isKeyWindow, window.isVisible,
              let id = tabs.selectedID, TextKitEditor.focusForDictation(in: window, documentID: id),
              tabs.selectedID == id, canOfferDictation, canChangeTab else { return }
        // AppKit installs the localized Dictation item in Edit. Dispatch the OS-provided item,
        // including its actual target, so the user's configured shortcut and OS language are immaterial.
        let editMenu = menuBar?.items.compactMap(\.submenu).first {
            $0.indexOfItem(withTarget: nil, andAction: #selector(NSText.paste(_:))) >= 0
        }
        editMenu?.update()
        let items = editMenu?.items ?? []
        let commands = ["stopDictation:", "startDictation:"].flatMap { name in
            items.filter { $0.identifier?.rawValue == name || $0.action == NSSelectorFromString(name) }
        }
        if let item = commands.first(where: { !$0.isHidden && $0.isEnabled }), let action = item.action,
           NSApp.sendAction(action, to: item.target, from: item) { return }
        if !commands.isEmpty {
            manuscriptNotice(savedMenuLanguage.title("音声入力中はEscで終了できます。", "During dictation, press Esc to finish.", "おんせいにゅうりょくちゅうはEscでおわります。"))
            return
        }
        manuscriptNotice(savedMenuLanguage.title(
            "macOSの音声入力を呼び出せません。「システム設定」→「キーボード」で音声入力を確認してください。",
            "Dictation is unavailable. Check Dictation in System Settings → Keyboard.",
            "おんせいにゅうりょくをよびだせません。Macのきーぼーどせっていをかくにんしてください。"))
    }

    func canRunManuscriptCommand(_ command: ManuscriptCommand) -> Bool {
        if command == .dictation { return canOfferDictation && canChangeTab }
        if command == .typewriter { return canStartPresentationAction && tabs.selectedID != nil }
        guard canChangeTab, canEditSource, !hasUnconfirmedReviewedEdit, let window, window.isKeyWindow, window.isVisible,
              let tab = tabs.selectedTab, !tab.isReadOnly else { return false }
        if command == .sameText || command == .replaceSame {
            return TextKitEditor.hasReviewedSelection(in: window, documentID: tab.id)
        }
        return TextKitEditor.hasExplicitEditCaret(in: window, documentID: tab.id)
            || TextKitEditor.hasReviewedSelection(in: window, documentID: tab.id)
    }

    func runManuscriptCommand(_ command: ManuscriptCommand) {
        guard canRunManuscriptCommand(command) else { return }
        if manuscriptReview != nil { dismissManuscriptNotice() }
        if command == .dictation { startManuscriptDictation(); return }
        cancelManuscriptCheck()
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
        case .checkLinks:
            checkManuscriptLinks(target: target, tab: tab, window: window)
            return
        case .checkJapanese:
            checkJapaneseManuscript(target: target, tab: tab, window: window)
            return
        case .sameText, .clearMarks:
            var ranges: [NSRange] = []
            if command == .sameText {
                let selection = (target.source as NSString).substring(with: target.range)
                guard let result = SourceSearch.search(selection, in: target.source, preferredMatch: target.range) else {
                    manuscriptNotice(savedMenuLanguage.title("短い1行の文字列を選んでください。", "Select a short single-line string.", "みじかいもじれつをえらんでください。"))
                    return
                }
                ranges = result.matches.map(\.range)
            }
            if command == .clearMarks {
                _ = TextKitEditor.showReviewMarks([], target: target, window: window, documentID: tab.id)
                dismissManuscriptNotice()
            } else if installManuscriptReview(ranges, target: target, tab: tab, window: window, navigable: false) {
                manuscriptNotice(savedMenuLanguage.title("強調した箇所：\(ranges.count)件", "Highlighted ranges: \(ranges.count)", "きょうちょう：\(ranges.count)けん"))
            }
            return
        case .regexReplace, .replaceSame:
            guard let edit = ManuscriptReplacementPanel.review(target: target, regex: command == .regexReplace,
                                                               language: savedMenuLanguage) else { return }
            guard self.window === window, window.isVisible, window.attachedSheet == nil,
                  tabs.selectedID == tab.id, tabs.selectedTab?.document.revision == tab.document.revision else {
                currentFileNotice = .sourceReplacementRejected(savedMenuLanguage)
                return
            }
            window.makeKeyAndOrderFront(nil)
            applyManuscriptEdit(edit, to: target, in: window, tab: tab, confirmedReplacement: true)
            return
        case .expand:
            let word = target.editor.selectionRange(forProposedRange: target.range, granularity: .selectByWord)
            if let next = ManuscriptSelection.expand(in: target.source, selection: target.range, word: word) {
                target.editor.setSelectedRange(next)
                target.editor.scrollRangeToVisible(next)
            }
            return
        case .alignTable:
            guard let edit = MarkdownTableEditing(source: target.source, selection: target.range)?.align() else {
                manuscriptNotice(savedMenuLanguage.title("ヘッダーと区切り行のあるパイプ表にカーソルを置いてください。", "Place the caret in a pipe table with a header and delimiter row.", "ぱいぷひょうにかーそるをおいてください。"))
                return
            }
            applyManuscriptEdit(edit, to: target, in: window, tab: tab)
            return
        case .ruby, .indent, .promote, .demote:
            let format: ManuscriptOutline.Format = switch command {
            case .ruby: .ruby
            case .indent: .indent
            case .promote: .promote
            default: .demote
            }
            guard let outline = admittedManuscript(target.source) else { return }
            if let edit = outline.format(format, selection: target.range) {
                applyFormat(edit, to: target, in: window, tab: tab)
            }
            return
        case .pasteTidy:
            guard let value = NSPasteboard.general.string(forType: .string), !value.isEmpty else {
                manuscriptNotice(savedMenuLanguage.title("貼り付けるテキストがありません。", "No text to paste.", "はりつけるもじがありません。"))
                return
            }
            guard let outline = admittedManuscript(value), let clean = outline.tidy(selection: NSRange(location: 0, length: 0)) else { return }
            applyManuscriptEdit(.init(range: target.range, replacement: clean.replacement,
                                     selectionInReplacement: NSRange(location: clean.replacement.utf16.count, length: 0)),
                                to: target, in: window, tab: tab)
            return
        case .tidy, .sectionUp, .sectionDown:
            guard let outline = admittedManuscript(target.source) else { return }
            let edit = command == .tidy ? outline.tidy(selection: target.range)
                : outline.moveSection(up: command == .sectionUp, selection: target.range)
            if let edit {
                if command == .tidy { applyFormat(edit, to: target, in: window, tab: tab) }
                else { applyManuscriptEdit(edit, to: target, in: window, tab: tab) }
            }
            else if command != .tidy {
                manuscriptNotice(savedMenuLanguage.title("移動先に同じレベルの見出しがありません。", "No sibling heading in that direction.", "いどうさきにおなじれべるのみだしがありません。"))
            }
            return
        case .dictation, .typewriter: return
        }
        guard let edit = operation.plan(target.source, selection: target.range) else { return }
        applyManuscriptEdit(edit, to: target, in: window, tab: tab)
    }

    private func applyFormat(_ edit: MarkdownWritingAssist.Edit, to target: ExplicitEditTarget, in window: NSWindow, tab: ScratchTabs.Tab) {
        guard let range = Range(edit.range, in: target.source) else { return }
        if target.source[range].utf8.elementsEqual(edit.replacement.utf8) {
            manuscriptNotice(savedMenuLanguage.title("整形する箇所はありません。", "No formatting changes.", "ととのえるところはありません。"))
            return
        }
        applyManuscriptEdit(edit, to: target, in: window, tab: tab)
    }

    private func admittedManuscript(_ source: String) -> ManuscriptOutline? {
        let outline = ManuscriptOutline(source)
        if outline == nil {
            manuscriptNotice(savedMenuLanguage.title("原稿の処理上限に達しました。2 MiBまでの短い原稿で試してください。",
                "Draft limit reached. Try a shorter draft (up to 2 MiB).", "げんこうがながすぎます。2 MiBまでのげんこうでためしてください。"))
        }
        return outline
    }

    func applyManuscriptEdit(_ edit: MarkdownWritingAssist.Edit, to target: ExplicitEditTarget, in window: NSWindow,
                             tab: ScratchTabs.Tab, confirmedReplacement: Bool = false) {
        var reported = false
        let applied = TextKitEditor.applyExplicitEdit(target, in: window, documentID: tab.id, replacement: edit.replacement,
            replacementRange: edit.range, selectionInReplacement: edit.selectionInReplacement,
            onLimitExceeded: {
                reported = true
                self.reportNativeEditLimit($0, for: tab.id)
            }, stillCurrent: {
                self.window === window && window.isVisible && window.isKeyWindow && self.canChangeTab && self.canEditSource
                    && !self.hasUnconfirmedReviewedEdit && self.tabs.selectedID == tab.id
                    && self.tabs.selectedTab?.document.revision == tab.document.revision
            })
        if confirmedReplacement && !applied && !reported {
            currentFileNotice = .sourceReplacementRejected(savedMenuLanguage)
        }
    }
}
