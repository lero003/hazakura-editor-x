import AppKit
import HazakuraNextCore
import HazakuraNextEditor

@MainActor
enum ManuscriptReplacementPanel {
    static func review(target: ExplicitEditTarget, regex: Bool, language: WorkspaceMenuLanguage) -> MarkdownWritingAssist.Edit? {
        let selected = (target.source as NSString).substring(with: target.range)
        let alert = NSAlert()
        alert.messageText = regex ? language.title("正規表現で置換", "Replace with Regular Expression", "せいきひょうげんでおきかえ") :
            language.title("選択した文字列を一括置換", "Replace Selected Text Everywhere", "えらんだもじれつをいっかつおきかえ")
        let pattern = NSTextField(string: regex ? "" : selected)
        pattern.placeholderString = language.title("検索パターン", "Search pattern", "けんさくぱたーん")
        let replacement = NSTextField(string: "")
        replacement.placeholderString = language.title("置換後の文字列", "Replacement text", "おきかえごのもじれつ")
        let scope = NSButton(checkboxWithTitle: language.title("選択範囲内のみ", "Selection only", "せんたくはんいだけ"), target: nil, action: nil)
        scope.state = regex && target.range.length > 0 ? .on : .off
        scope.isEnabled = regex && target.range.length > 0
        pattern.isEditable = regex
        let useRegex = NSButton(checkboxWithTitle: language.title("正規表現を使う", "Use regular expression", "せいきひょうげんをつかう"), target: nil, action: nil)
        useRegex.state = regex ? .on : .off
        let inputs = [NSTextField(labelWithString: pattern.placeholderString ?? ""), pattern,
                      NSTextField(labelWithString: replacement.placeholderString ?? ""), replacement]
        let fields = NSStackView(views: inputs + (regex ? [useRegex, scope] : []))
        fields.orientation = .vertical
        fields.alignment = .leading
        pattern.widthAnchor.constraint(equalToConstant: 380).isActive = true
        replacement.widthAnchor.constraint(equalTo: pattern.widthAnchor).isActive = true
        fields.frame.size = fields.fittingSize
        alert.accessoryView = fields
        // Modal alerts own the field editor. Route its Undo directly even while the main menu is unavailable.
        let inputWindow = alert.window
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard NSApp.modalWindow === inputWindow, event.window === inputWindow,
                  event.charactersIgnoringModifiers?.lowercased() == "z",
                  let editor = inputWindow.firstResponder as? NSTextView, editor.isFieldEditor,
                  !editor.hasMarkedText(), let undo = editor.undoManager else { return event }
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if flags == .command && undo.canUndo { undo.undo(); return nil }
            if flags == [.command, .shift] && undo.canRedo { undo.redo(); return nil }
            return event
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        alert.window.initialFirstResponder = regex ? pattern : replacement
        alert.addButton(withTitle: language.title("変更を確認", "Preview Changes", "へんこうをかくにん"))
        alert.addButton(withTitle: language.title("キャンセル", "Cancel", "きゃんせる"))
        while alert.runModal() == .alertFirstButtonReturn {
            let range = scope.state == .on ? target.range : NSRange(location: 0, length: target.source.utf16.count)
            do {
                let preview = NSAlert()
                let plan = try ManuscriptReplacement.plan(source: target.source, scope: range, query: pattern.stringValue,
                                                          replacement: replacement.stringValue, regex: useRegex.state == .on, selection: target.range)
                if let span = Range(plan.edit.range, in: target.source),
                   target.source[span].utf8.elementsEqual(plan.edit.replacement.utf8) {
                    alert.informativeText = language.title("置換しても本文は変わりません。", "The replacement leaves the text unchanged.",
                                                           "おきかえてもほんぶんはかわりません。")
                    continue
                }
                preview.messageText = language.title("\(plan.count)件を置換しますか？", "Replace \(plan.count) matches?", "\(plan.count)けんをおきかえしますか？")
                if plan.count > plan.examples.count {
                    preview.informativeText = language.title("先頭40件を表示しています。", "Showing the first 40 matches.", "さいしょの40けんです。")
                }
                let text = NSTextView()
                text.isEditable = false
                let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: 180))
                scroll.hasVerticalScroller = true
                scroll.documentView = text
                text.frame.size = scroll.contentSize
                text.isVerticallyResizable = true
                text.isHorizontallyResizable = false
                text.autoresizingMask = [.width]
                text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
                text.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
                text.textContainer?.widthTracksTextView = true
                text.string = plan.examples.joined(separator: "\n")
                preview.accessoryView = scroll
                preview.addButton(withTitle: language.title("置換", "Replace", "おきかえ"))
                preview.addButton(withTitle: language.title("入力に戻る", "Back to Input", "にゅうりょくにもどる"))
                preview.addButton(withTitle: language.title("キャンセル", "Cancel", "きゃんせる"))
                switch preview.runModal() {
                case .alertFirstButtonReturn: return plan.edit
                case .alertSecondButtonReturn: continue
                default: return nil
                }
            } catch {
                switch error {
                case ManuscriptReplacement.Failure.noMatches:
                    alert.informativeText = language.title("一致する文字列がありません。", "No matches.", "いっちするもじれつがありません。")
                case ManuscriptReplacement.Failure.incomplete:
                    alert.informativeText = language.title("検索が途中で停止しました。置換は行っていません。範囲かパターンを絞ってください。",
                        "Search stopped early. Nothing was replaced. Narrow the scope or pattern.",
                        "けんさくがとまりました。おきかえていません。はんいかぱたーんをしぼってください。")
                case ManuscriptReplacement.Failure.invalid:
                    alert.informativeText = language.title("検索パターンまたは置換文字列を確認してください。", "Check the search pattern and replacement.", "けんさくぱたーんをかくにんしてください。")
                default:
                    alert.informativeText = language.title("処理の上限に達しました。範囲かパターンを絞ってください。", "Limit reached. Narrow the scope or pattern.", "はんいかぱたーんをしぼってください。")
                }
            }
        }
        return nil
    }
}
