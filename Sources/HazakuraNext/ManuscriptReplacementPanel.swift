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
        let fields = NSStackView(views: regex ? [pattern, replacement, useRegex, scope] : [pattern, replacement])
        fields.orientation = .vertical
        fields.alignment = .leading
        fields.frame.size = NSSize(width: 380, height: regex ? 115 : 64)
        pattern.widthAnchor.constraint(equalToConstant: 380).isActive = true
        replacement.widthAnchor.constraint(equalTo: pattern.widthAnchor).isActive = true
        alert.accessoryView = fields
        alert.window.initialFirstResponder = regex ? pattern : replacement
        alert.addButton(withTitle: language.title("変更を確認", "Preview Changes", "へんこうをかくにん"))
        alert.addButton(withTitle: language.title("キャンセル", "Cancel", "きゃんせる"))
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let range = scope.state == .on ? target.range : NSRange(location: 0, length: target.source.utf16.count)
        let preview = NSAlert()
        do {
            let plan = try ManuscriptReplacement.plan(source: target.source, scope: range, query: pattern.stringValue,
                                                      replacement: replacement.stringValue, regex: useRegex.state == .on)
            preview.messageText = language.title("\(plan.count)件を置換しますか？", "Replace \(plan.count) matches?", "\(plan.count)けんをおきかえしますか？")
            let text = NSTextView()
            text.isEditable = false
            text.string = plan.examples.joined(separator: "\n")
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: 180))
            scroll.hasVerticalScroller = true
            scroll.documentView = text
            text.frame.size = scroll.contentSize
            text.isVerticallyResizable = true
            preview.accessoryView = scroll
            preview.addButton(withTitle: language.title("置換", "Replace", "おきかえ"))
            preview.addButton(withTitle: language.title("キャンセル", "Cancel", "きゃんせる"))
            return preview.runModal() == .alertFirstButtonReturn ? plan.edit : nil
        } catch {
            switch error {
            case ManuscriptReplacement.Failure.noMatches:
                preview.messageText = language.title("一致する文字列がありません。", "No matches.", "いっちするもじれつがありません。")
            case ManuscriptReplacement.Failure.invalid:
                preview.messageText = language.title("検索パターンまたは置換文字列を確認してください。", "Check the search pattern and replacement.", "けんさくぱたーんをかくにんしてください。")
            default:
                preview.messageText = language.title("処理の上限に達しました。範囲かパターンを絞ってください。", "Limit reached. Narrow the scope or pattern.", "はんいかぱたーんをしぼってください。")
            }
            preview.runModal()
            return nil
        }
    }
}
