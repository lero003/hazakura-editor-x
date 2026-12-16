import AppKit
import Foundation
import HazakuraNextCore
import HazakuraNextEditor

extension WorkspaceSession {
    func manuscriptNotice(_ text: String) { currentFileNotice = .manuscript(text) }

    var hasManuscriptNotice: Bool {
        if case .manuscript = currentFileNotice { return true }
        return false
    }

    struct ManuscriptReview {
        let id: UUID
        weak var editor: NSTextView?
        let documentID: UUID
        let revision: UInt64
        var markers: SearchMarkers
        var index: Int?
    }

    var canStepReview: Bool {
        guard let review = manuscriptReview, !review.markers.offsets.isEmpty,
              let window, window.isKeyWindow, window.isVisible, window.attachedSheet == nil,
              review.editor?.window === window, hasManuscriptNotice,
              tabs.selectedID == review.documentID, tabs.selectedTab?.document.revision == review.revision,
              !tabs.isComposing, !hasNativeMarkedText, !hasUnconfirmedReviewedEdit else { return false }
        return canEditSource && !isBusy && !isPreviewOnly && previewFindID == nil
    }

    func stepReview(backward: Bool) {
        guard canStepReview, var review = manuscriptReview, let editor = review.editor, let window else { return }
        let count = review.markers.offsets.count
        let index = backward ? ((review.index ?? 0) + count - 1) % count : ((review.index ?? -1) + 1) % count
        guard let word = TextKitEditor.revealReviewMark(index, in: editor, window: window, documentID: review.documentID),
              manuscriptReview?.id == review.id else { return }
        review.index = index
        review.markers.active = Int(review.markers.offsets[index])
        manuscriptReview = review
        let reason: String
        if let (a, b) = ManuscriptChecks.spellingPair(for: word) {
            reason = savedMenuLanguage.title("表記ゆれ「\(a)」「\(b)」", "Mixed spellings “\(a)” / “\(b)”", "ひょうきゆれ「\(a)」「\(b)」")
        } else {
            reason = savedMenuLanguage.title("文末「\(word)」が3回以上連続", "“\(word)” ends at least 3 sentences in a row", "ぶんまつ「\(word)」が3かいいじょうれんぞく")
        }
        manuscriptNotice("\(index + 1) / \(count)　\(reason)")
    }

    func installManuscriptReview(_ ranges: [NSRange], target: ExplicitEditTarget, tab: ScratchTabs.Tab,
                                 window: NSWindow, navigable: Bool) -> Bool {
        dismissManuscriptNotice()
        let id = UUID()
        guard TextKitEditor.showReviewMarks(ranges, target: target, window: window, documentID: tab.id,
                                            onDismiss: { [weak self] in
            guard let self, self.manuscriptReview?.id == id else { return }
            self.manuscriptReview = nil
            self.dismissManuscriptNotice()
        }) else { return false }
        let offsets = navigable ? ranges.map { UInt32($0.location) } : []
        let markers = SearchMarkers(offsets: offsets, length: target.editor.textStorage?.length ?? 0, active: -1)
        manuscriptReview = ManuscriptReview(id: id, editor: target.editor, documentID: tab.id,
                                             revision: tab.document.revision, markers: markers)
        return true
    }

    func clearManuscriptMarks() {
        if let review = manuscriptReview {
            manuscriptReview = nil
            if let editor = review.editor { TextKitEditor.dismissReview(in: editor) }
        }
    }

    func dismissManuscriptNotice() {
        clearManuscriptMarks()
        if hasManuscriptNotice { currentFileNotice = nil }
    }

    func cancelManuscriptCheck() {
        manuscriptCheck?.task.cancel()
        manuscriptCheck = nil
    }

    private func startManuscriptCheck(_ command: ManuscriptCommand, target: ExplicitEditTarget,
                                      tab: ScratchTabs.Tab, window: NSWindow, root: SelectedOpenAccess? = nil,
                                      failure: String, compute: @escaping @MainActor () async -> [NSRange]?) {
        let id = UUID()
        let language = savedMenuLanguage
        target.beginReview(id) { [weak self] in
            if self?.manuscriptCheck?.id == id { self?.cancelManuscriptCheck() }
        }
        let task = Task { @MainActor [weak self] in
            defer {
                target.endReview(id)
                if self?.manuscriptCheck?.id == id { self?.manuscriptCheck = nil }
            }
            guard !Task.isCancelled else { return }
            let result = await compute()
            guard let self, !Task.isCancelled, manuscriptCheck?.id == id,
                  self.window === window, window.firstResponder === target.editor,
                  target.editor.selectedRange() == target.range,
                  root == nil || sidebarRootAccess === root,
                  tabs.selectedID == tab.id, tabs.selectedTab?.document.revision == tab.document.revision,
                  canRunManuscriptCommand(command) else { return }
            guard let ranges = result else { manuscriptNotice(failure); return }
            guard installManuscriptReview(ranges, target: target, tab: tab, window: window,
                                          navigable: command == .checkJapanese) else { return }
            if command == .checkJapanese {
                manuscriptNotice(language.title("強調した箇所：\(ranges.count)件", "Highlighted ranges: \(ranges.count)", "きょうちょう：\(ranges.count)けん"))
            } else {
                manuscriptNotice(language.title("一覧で確認できないリンク先：\(ranges.count)件（最大256件）", "Unlisted local destinations: \(ranges.count) (up to 256)", "りんくさきのこうほ：\(ranges.count)けん"))
            }
        }
        manuscriptCheck = (id, task)
    }

    func checkJapaneseManuscript(target: ExplicitEditTarget, tab: ScratchTabs.Tab, window: NSWindow) {
        let failure = savedMenuLanguage.title("点検できる原稿は2 MiBまでです。", "Check drafts up to 2 MiB.", "2 MiBまでてんけんできます。")
        startManuscriptCheck(.checkJapanese, target: target, tab: tab, window: window, failure: failure) {
            await Self.japaneseRanges(in: target.source)
        }
    }

    @concurrent private nonisolated static func japaneseRanges(in source: String) async -> [NSRange]? {
        guard !Task.isCancelled, let outline = ManuscriptOutline(source) else { return nil }
        return ManuscriptChecks.japanese(in: outline)
    }

    func checkManuscriptLinks(target: ExplicitEditTarget, tab: ScratchTabs.Tab, window: NSWindow) {
        let language = savedMenuLanguage
        guard let root = sidebarRootAccess, let catalog = sidebarFolderTrail.first?.catalog,
              let url = mediaBase(for: tab.id), target.source.utf8.prefix(ManuscriptOutline.byteLimit + 1).count <= ManuscriptOutline.byteLimit else {
            manuscriptNotice(language.title("原稿を含むワークスペースを開いてください（原稿は2 MiBまで）。", "Open the enclosing workspace (draft limit 2 MiB).", "げんこうのわーくすぺーすをひらいてください。"))
            return
        }
        let sensitive = (try? root.url.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) ?? true
        let base = root.url.pathComponents
        let parent = url.deletingLastPathComponent().pathComponents
        guard parent.count >= base.count, zip(parent, base).allSatisfy({ ManuscriptChecks.pathKey($0, caseSensitive: sensitive) == ManuscriptChecks.pathKey($1, caseSensitive: sensitive) }) else {
            manuscriptNotice(language.title("原稿を含むワークスペースを選んでください。", "Choose the workspace containing this draft.", "げんこうがあるわーくすぺーすをえらんでください。"))
            return
        }
        let failure = language.title("フォルダ全体を確認できません。対象を絞ってください。", "The folder scan was incomplete. Choose a smaller workspace.", "ふぉるだぜんたいをかくにんできません。")
        startManuscriptCheck(.checkLinks, target: target, tab: tab, window: window, root: root, failure: failure) {
            guard let snapshot = try? await WorkspaceQuickOpen.scan(root: catalog, at: root.url), !snapshot.isPartial else { return nil }
            return await Self.unlistedLinks(in: target.source, snapshot: snapshot,
                                            parent: Array(parent.dropFirst(base.count)), sensitive: sensitive)
        }
    }

    @concurrent private nonisolated static func unlistedLinks(in source: String, snapshot: WorkspaceQuickOpen,
                                                              parent: [String], sensitive: Bool) async -> [NSRange]? {
        guard !Task.isCancelled, let outline = ManuscriptOutline(source) else { return nil }
        let paths = Set(snapshot.bookHits.map {
            ManuscriptChecks.pathKey($0.parentPath.isEmpty ? $0.name : $0.parentPath + "/" + $0.name, caseSensitive: sensitive)
        })
        return ManuscriptChecks.unlistedLinks(in: outline, relativeParent: parent, files: paths, caseSensitive: sensitive)
    }

    static func editorAdmissionNotice(_ rejection: EditorSourceAdmission.Rejection, language: WorkspaceMenuLanguage) -> String {
        switch rejection {
        case .recoveryCapacityExceeded, .unsupportedControl:
            editorReplacementLimitNotice(rejection, language: language)
        case .paragraphTooLong:
            language.title("UTF-8換算で1 MiBを超える段落があるため、原稿タブに開けません。元の内容は変更していません。",
                           "This cannot open in a document tab because a paragraph exceeds 1 MiB in UTF-8. The source is unchanged.",
                           "UTF-8で1 MiBをこえるだんらくがあるため、げんこうたぶにひらけません。もとのないようはかえていません。")
        case .tooManyLines:
            language.title("25万行を超えるため、原稿タブに開けません。元の内容は変更していません。",
                           "This cannot open in a document tab because it exceeds 250,000 lines. The source is unchanged.",
                           "25まんぎょうをこえるため、げんこうたぶにひらけません。もとのないようはかえていません。")
        }
    }

    static func editorReplacementLimitNotice(_ rejection: EditorSourceAdmission.Rejection, language: WorkspaceMenuLanguage) -> String {
        switch rejection {
        case .unsupportedControl:
            language.title("保存できない制御文字が含まれているため、変更していません。",
                           "The edit contains a control character that cannot be saved. Nothing changed.",
                           "ほぞんできないせいぎょもじがあるため、かえていません。")
        case .recoveryCapacityExceeded:
            language.title("復旧用の退避上限（UTF-8で16 MiB）を超えるため、変更していません。原稿を分けてください。",
                           "The edit exceeds the 16 MiB UTF-8 recovery limit. Split the draft into smaller files. Nothing changed.",
                           "ふっきゅうようにのこせるおおきさ（UTF-8で16 MiB）をこえるため、かえていません。げんこうをわけてください。")
        case .paragraphTooLong:
            language.title("変更後の段落がUTF-8換算で1 MiBを超えるため、反映していません。変更を小さくするか、段落を分けてください。",
                           "The edit was not applied because a paragraph would exceed 1 MiB in UTF-8. Try a smaller change or split the paragraph.",
                           "へんこうごのだんらくがUTF-8で1 MiBをこえるため、はんえいしていません。へんこうをちいさくするか、だんらくをわけてください。")
        case .tooManyLines:
            language.title("変更後に25万行を超えるため、反映していません。変更を小さくするか、原稿を分けてください。",
                           "The edit was not applied because it would exceed 250,000 lines. Try a smaller change or split the document.",
                           "へんこうごに25まんぎょうをこえるため、はんえいしていません。へんこうをちいさくするか、げんこうをわけてください。")
        }
    }

    func admitSourceToEditor(_ source: String, language: WorkspaceMenuLanguage) -> Bool {
        guard let rejection = EditorSourceAdmission.rejection(for: source) else { return true }
        fileNotice = Self.editorAdmissionNotice(rejection, language: language) + language.title(
            "必要なら、別のエディタで原本を残したまま分割したコピーを作ってください。",
            " If needed, use another editor to split a copy while keeping the original.",
            "ひつようなら、べつのえでぃたでもとをのこしたまま、わけたこぴーをつくってください。"
        )
        return false
    }

    func reportNativeEditLimit(_ rejection: EditorSourceAdmission.Rejection, for id: UUID) {
        guard let tab = tabs.selectedTab, tab.id == id else { return }
        currentFileNotice = .nativeEditLimit(documentID: id, revision: tab.document.revision,
                                        message: Self.editorReplacementLimitNotice(rejection, language: savedMenuLanguage))
    }

    func applyCommittedSource(_ source: String, to id: UUID) {
        if let draft = commitTabSource(source, to: id) {
            if !isDiscarding { exitNotice = nil }
            recovery?.enqueue(draft)
        }
        // Undo can restore bytes already present in the model, without creating a revision.
        resolveReviewedEditCommitIfMatching(source: source, documentID: id)
    }

    var canDecorateSelectedMarkdown: Bool {
        guard canChangeTab, canEditSource, !hasUnconfirmedReviewedEdit,
              let window, window.isVisible, window.isKeyWindow,
              let tab = tabs.selectedTab, !tab.isReadOnly else { return false }
        return TextKitEditor.hasReviewedSelection(in: window, documentID: tab.id)
    }

    /// An explicit source edit in the current native buffer. Never saves or requires a file grant.
    func decorateSelectedMarkdown(_ decoration: MarkdownSelectionDecoration) {
        guard canDecorateSelectedMarkdown, let window, let tab = tabs.selectedTab,
              let target = TextKitEditor.captureExplicitEdit(in: window, documentID: tab.id),
              SourceEquality.matches(target.source, tab.document.source),
              let range = Range(target.range, in: target.source), !range.isEmpty else { return }
        guard let edit = decoration.make(replacing: target.source[range],
                                         precededBy: target.source[..<range.lowerBound].last,
                                         followedBy: target.source[range.upperBound...].first) else {
            fileNotice = savedMenuLanguage.title(
                "この選択には装飾を追加できません。1行の本文を、端の空白や隣接する装飾記号を避けて選んでください。",
                "Cannot format this selection. Select text on one line, avoiding edge whitespace and adjacent formatting markers.",
                "このせんたくにはそうしょくをつけられません。1ぎょうのほんぶんを、はしのくうはくやとなりのきごうをさけてえらんでください。"
            )
            return
        }
        fileNotice = nil
        _ = TextKitEditor.applyExplicitEdit(target, in: window, documentID: tab.id, replacement: edit.replacement,
                                           selectionInReplacement: edit.selectionInReplacement,
                                           onLimitExceeded: { self.reportNativeEditLimit($0, for: tab.id) },
                                           stillCurrent: {
            // Do not recapture here: TextKit calls this while its edit transaction is active.
            self.window === window && window.isVisible && window.isKeyWindow && self.canChangeTab && self.canEditSource
                && !self.hasUnconfirmedReviewedEdit && self.tabs.selectedID == tab.id
                && self.tabs.selectedTab?.document.revision == tab.document.revision
                && self.tabs.selectedTab?.isReadOnly == false
        })
    }

    var canContinueMarkdownList: Bool {
        guard canChangeTab, canEditSource, !hasUnconfirmedReviewedEdit,
              let window, window.isVisible, window.isKeyWindow,
              let tab = tabs.selectedTab, !tab.isReadOnly else { return false }
        return TextKitEditor.hasExplicitEditCaret(in: window, documentID: tab.id)
    }

    func continueMarkdownList() {
        guard canContinueMarkdownList, let window, let tab = tabs.selectedTab,
              let target = TextKitEditor.captureExplicitEdit(in: window, documentID: tab.id),
              SourceEquality.matches(target.source, tab.document.source),
              let range = Range(target.range, in: target.source), range.isEmpty else { return }
        guard let insertion = MarkdownListContinuation.insertion(in: target.source, at: range.lowerBound) else {
            fileNotice = savedMenuLanguage.title(
                "続けたいリスト項目の本文の末尾にカーソルを置いてください。",
                "Place the cursor at the end of a supported list item with text.",
                "つづけたいリストこうもくのほんぶんのおわりにカーソルをおいてください。"
            )
            return
        }
        fileNotice = nil
        _ = TextKitEditor.applyExplicitEdit(target, in: window, documentID: tab.id, replacement: insertion,
                                            selectionInReplacement: NSRange(location: insertion.utf16.count, length: 0),
                                            onLimitExceeded: { self.reportNativeEditLimit($0, for: tab.id) },
                                            stillCurrent: {
            self.window === window && window.isVisible && window.isKeyWindow && self.canChangeTab && self.canEditSource
                && !self.hasUnconfirmedReviewedEdit && self.tabs.selectedID == tab.id
                && self.tabs.selectedTab?.document.revision == tab.document.revision
                && self.tabs.selectedTab?.isReadOnly == false
        })
    }

    func adjustMarkdownListIndentation(_ direction: MarkdownListIndentation) {
        guard canContinueMarkdownList, let window, let tab = tabs.selectedTab,
              let target = TextKitEditor.captureExplicitEdit(in: window, documentID: tab.id),
              SourceEquality.matches(target.source, tab.document.source),
              let range = Range(target.range, in: target.source), range.isEmpty else { return }
        guard let edit = direction.plan(in: target.source, at: range.lowerBound) else {
            fileNotice = savedMenuLanguage.title(
                "本文のあるリスト行で、行頭の半角スペースが2つずつ揃っている場合にだけ字下げを変えられます。",
                "Indentation can be changed only on a supported list line with text and indentation in pairs of spaces.",
                "ほんぶんのあるりすとで、ぎょうのはじめのはんかくすぺーすが2つずつそろっているばあいだけ、じさげをかえられます。"
            )
            return
        }
        fileNotice = nil
        _ = TextKitEditor.applyExplicitEdit(target, in: window, documentID: tab.id, replacement: edit.replacement,
                                            replacementRange: edit.range, selectionInReplacement: edit.selectionInReplacement,
                                            onLimitExceeded: { self.reportNativeEditLimit($0, for: tab.id) },
                                            stillCurrent: {
            self.window === window && window.isVisible && window.isKeyWindow && self.canChangeTab && self.canEditSource
                && !self.hasUnconfirmedReviewedEdit && self.tabs.selectedID == tab.id
                && self.tabs.selectedTab?.document.revision == tab.document.revision
                && self.tabs.selectedTab?.isReadOnly == false
        })
    }
}
