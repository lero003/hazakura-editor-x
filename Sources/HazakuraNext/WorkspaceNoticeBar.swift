import AppKit
import HazakuraNextCore
import HazakuraNextEditor
import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceNoticeBar: View {
    let session: WorkspaceSession
    let panels: WorkspaceFilePanels
    @Environment(\.hazakuraTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    private var openLanguage: WorkspaceMenuLanguage { session.openOperationLanguage ?? .japanese }

    @ViewBuilder
    var body: some View {
        let message = session.operationNotice
        let imagePreviewNotice = session.imagePreviewNotice
        let hasDetails = imagePreviewNotice != nil
            || session.selectedOriginalSaveWarning != nil
            || session.selectedOriginalSaveConflict != nil
            || session.writingExtension?.notice != nil
            || session.hasUnconfirmedReviewedEdit
            || session.recoveryUnavailable
            || session.recovery?.failure != nil
            || session.selectedAutomaticBackupNotice != nil
        if !message.isEmpty || hasDetails {
            VStack(alignment: .leading, spacing: 5) {
                if !message.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: noticeSymbol(for: message))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(noticeTint(for: message))
                            .accessibilityHidden(true)
                        Text(message)
                            .font(.system(size: 12))
                            .foregroundStyle(theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        bannerActions
                        if session.hasManuscriptNotice && session.fileNotice == message {
                            if let review = session.manuscriptReview, !review.markers.offsets.isEmpty {
                                let language = session.savedMenuLanguage
                                Group {
                                    Button(language.title("前へ", "Previous", "まえへ")) { session.stepReview(backward: true) }
                                        .help(language.title("前の指摘へ ⇧⌘G", "Previous issue ⇧⌘G", "まえのしてきへ ⇧⌘G"))
                                    Button(language.title("次へ", "Next", "つぎへ")) { session.stepReview(backward: false) }
                                        .help(language.title("次の指摘へ ⌘G", "Next issue ⌘G", "つぎのしてきへ ⌘G"))
                                }
                                .controlSize(.small)
                                .disabled(!session.canStepReview)
                            }
                            Button { session.dismissManuscriptNotice() } label: { Image(systemName: "xmark") }
                                .buttonStyle(.plain)
                                .accessibilityLabel(session.savedMenuLanguage.title("閉じる", "Dismiss", "とじる"))
                        }
                    }
                }
                if let imagePreviewNotice {
                    noticeRow(imagePreviewNotice, symbol: "exclamationmark.triangle", tint: theme.warning)
                }
                if let warning = session.selectedOriginalSaveWarning {
                    VStack(alignment: .leading, spacing: 4) {
                        noticeRow(warning.message, symbol: "exclamationmark.triangle", tint: theme.warning)
                        HazakuraInlineAction(title: warning.language.title("コピーを保存…", "Save a Copy…", "こぴーをほぞん…"),
                                             isDisabled: !session.canRequestUnverifiedOriginalSaveCopy) {
                            session.requestUnverifiedOriginalSaveCopy(warning.id)
                        }
                    }
                } else if let conflict = session.selectedOriginalSaveConflict {
                    VStack(alignment: .leading, spacing: 4) {
                        noticeRow(conflict.language.title(
                            "保存前の照合で一致を確認できず、原本は置き換えていません。手元の原稿はそのまま編集できます。",
                            "The pre-save check did not match. The original was not replaced. You can keep editing your draft.",
                            "ほぞんまえのかくにんでいっちしなかったため、もとのふぁいるはおきかえていません。てもとのげんこうはそのままへんしゅうできます。"
                        ), symbol: "exclamationmark.triangle", tint: theme.warning)
                        HStack(spacing: 4) {
                            HazakuraInlineAction(title: conflict.language.compareOriginal) {
                                performOriginalSaveConflictAction(.compare, conflictID: conflict.id)
                            }
                            HazakuraInlineAction(title: conflict.language.saveAsTitle) {
                                performOriginalSaveConflictAction(.saveAs, conflictID: conflict.id)
                            }
                            .disabled(!session.canSaveAs)
                            HazakuraInlineAction(title: conflict.language.title("最新版を別タブで編集", "Edit Latest in New Tab", "さいしんばんをべつのたぶでへんしゅう")) {
                                performOriginalSaveConflictAction(.openLatest, conflictID: conflict.id)
                            }
                        }
                        .disabled(!session.canOfferTabBarActions)
                    }
                }
                if let assistNotice = session.writingExtension?.notice {
                    HStack {
                        noticeRow(assistNotice, symbol: "text.badge.checkmark", tint: theme.accent)
                        let close = session.savedMenuLanguage.title("推敲メッセージを閉じる", "Dismiss proofreading message", "おしらせをとじる")
                        HazakuraIconButton(systemImage: "xmark", label: close, help: close) {
                            session.writingExtension?.notice = nil
                        }
                    }
                }
                if session.hasUnconfirmedReviewedEdit {
                    editRescueActions
                }
                if let backup = session.selectedAutomaticBackupNotice {
                    noticeRow(backup, symbol: "clock.badge.exclamationmark", tint: theme.warning)
                }
                if session.recoveryUnavailable {
                    noticeRow("復旧用の保存先を利用できません。この起動中の原稿は退避されません。",
                              symbol: "exclamationmark.triangle", tint: theme.warning)
                } else if let failure = session.recovery?.failure {
                    HStack(spacing: 4) {
                        noticeRow(failure, symbol: "exclamationmark.triangle", tint: theme.warning)
                        HazakuraInlineAction(title: "復旧用の退避を再試行",
                                             isDisabled: !session.canOfferRecoveryCheckpointRetry) {
                            session.retryRecoveryCheckpoints()
                        }
                        .help("確定済みの原稿の退避だけをやり直します。原稿ファイルには保存しません。")
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(theme.accentSoft.opacity(colorScheme == .dark ? 0.55 : 0.42))
            .overlay(alignment: .bottom) {
                Rectangle().fill(theme.border).frame(height: 1)
            }
        }
    }

    @ViewBuilder
    private var bannerActions: some View {
        if let request = session.imagePreviewRequest, session.imagePreviewReadingID == request.id {
            HazakuraInlineAction(title: request.language.title("読込みを中止", "Cancel Reading", "よみこみをちゅうし")) {
                guard session.imagePreviewReadingID == request.id, let window = session.window,
                      window.isVisible, window.isKeyWindow, window.attachedSheet == nil else { return }
                session.dismissImagePreview(request.id)
            }
        } else if let saveAttemptID = session.cancellableOriginalSaveID {
            let language = session.savedMenuLanguage
            HazakuraInlineAction(title: language.title("保存準備を中止", "Cancel Save Preparation", "ほぞんのじゅんびをちゅうし")) {
                guard let window = session.window, window.isVisible, window.isKeyWindow,
                      window.attachedSheet == nil else { return }
                session.cancelOriginalSave(saveAttemptID)
            }
        } else if let quickOpenID = session.readyQuickOpenSelectionID, let language = session.quickOpenSelectionLanguage {
            HazakuraInlineAction(title: language.title("読込みを中止", "Cancel Reading", "よみこみをちゅうし")) {
                session.cancelQuickOpenSelection(quickOpenID)
            }
        } else if let id = session.systemDocumentRequestID, let language = session.systemDocumentLanguage {
            HazakuraInlineAction(title: language.title("読込みを中止", "Cancel Reading", "よみこみをちゅうし")) {
                session.cancelSystemDocumentOpen(id)
            }
        } else if let readID = session.cancellableOpenReadID {
            HazakuraInlineAction(title: openLanguage.title("読込みを中止", "Cancel Reading", "よみこみをちゅうし")) {
                guard let window = session.window, window.isVisible, window.isKeyWindow,
                      window.attachedSheet == nil else { return }
                session.cancelOpenRead(readID)
            }
        } else if let folderID = session.folderCatalogRequest, !session.isCreatingSidebarMarkdown,
                  !session.hasSidebarRenameRequest, !session.hasSidebarTrashRequest {
            let language = session.folderCatalogLanguage(for: folderID) ?? .japanese
            HazakuraInlineAction(title: language.title("中止", "Cancel", "ちゅうし")) {
                guard session.folderCatalogRequest == folderID else { return }
                session.cancelFolderCatalog(folderID)
                panels.cancelOpenPanel()
            }
        } else if let folderOpening = session.folderEntryOpening {
            let language = folderOpening.language
            if !folderOpening.hasStarted {
                HazakuraInlineAction(title: language.title("同じフォルダを選び直す…", "Choose the Same Folder Again…",
                                                           "おなじふぉるだをえらびなおす…"),
                                     isDisabled: !session.canStartPreparedFolderEntry(folderOpening.id)) {
                    guard let window = session.window, window.isVisible, window.isKeyWindow,
                          window.attachedSheet == nil else { return }
                    session.startOpeningFolderEntry(folderOpening.id)
                }
            }
            HazakuraInlineAction(title: language.title("中止", "Cancel", "ちゅうし")) {
                guard session.folderEntryOpening?.id == folderOpening.id else { return }
                session.cancelFolderEntry(folderOpening.id)
                panels.cancelOpenPanel()
            }
        } else if let request = session.exportRequest, request.waitsForBookMetadata || request.waitsForDestination {
            pendingExportActions(request)
        } else if let renderID = session.cancellableExportRenderID, let request = session.exportRequest {
            HazakuraInlineAction(title: request.language.title("書き出しを中止", "Cancel Export", "かきだしをちゅうし")) {
                guard let window = session.window, window.isVisible, window.isKeyWindow,
                      window.attachedSheet == nil else { return }
                session.cancelExportRendering(renderID)
            }
        } else if let compareID = session.comparisonRequestID,
                  let language = session.originalComparisonLanguage(for: compareID) {
            let title = session.isCheckingOriginalDisk
                ? language.title("原本の確認を中止", "Cancel Original Check", "げんぽんのかくにんをちゅうし")
                : language.title("比較を中止", "Cancel Comparison", "ひかくをちゅうし")
            HazakuraInlineAction(title: title) {
                guard let window = session.window, window.isVisible, window.isKeyWindow,
                      window.attachedSheet == nil else { return }
                session.cancelOriginalComparison(compareID)
            }
        } else if let tabComparisonID = session.tabComparisonRequestID {
            let language = session.savedMenuLanguage
            HazakuraInlineAction(title: language.title("比較を中止", "Cancel Comparison", "ひかくをちゅうし")) {
                guard session.tabComparisonRequestID == tabComparisonID else { return }
                session.dismissTabComparison(tabComparisonID)
            }
        } else if session.exitNotice == nil, let target = session.recoveryCopyTarget {
            HazakuraInlineAction(title: session.savedMenuLanguage.title("コピーを保存…", "Save a Copy…", "こぴーをほぞん…"),
                                 isDisabled: !session.canSaveCopy) {
                session.requestRecoveryCopy(target)
            }
        } else if session.exitNotice == nil, let notice = session.originalSaveAsNotice {
            HazakuraInlineAction(title: notice.language.saveAsTitle, isDisabled: !session.canSaveAs) {
                session.requestOriginalSaveAs(notice.id)
            }
        } else if session.exitNotice == nil, let notice = session.originalSaveCopyNotice {
            HazakuraInlineAction(title: notice.language.title("フォルダを許可して保存…", "Allow Folder and Save…", "ふぉるだをきょかしてほぞん…"),
                                 isDisabled: !session.canSaveOriginal) {
                Task { await panels.grantOriginalSaveFolder(notice) }
            }
            HazakuraInlineAction(title: notice.language.title("コピーを保存…", "Save a Copy…", "こぴーをほぞん…"),
                                 isDisabled: !session.canRequestOriginalSaveCopy) {
                session.requestOriginalSaveCopy(notice.id)
            }
        } else if session.exitNotice == nil, let notice = session.originalSaveFinderNotice {
            HazakuraInlineAction(title: notice.language.title("原本の場所をFinderで表示", "Show Original Location in Finder",
                                                               "もとのばしょをFinderでひょうじ"),
                                 isDisabled: !session.canRevealOriginalSaveInFinder) {
                session.revealOriginalSaveInFinder(notice.id)
            }
        } else if session.exitNotice == nil, let export = session.completedExport {
            HazakuraInlineAction(title: export.language.title("Finderで表示", "Show in Finder", "Finderでひょうじ"),
                                 isDisabled: !session.canRevealExport) {
                guard let window = session.window, window.isVisible, window.isKeyWindow else { return }
                session.revealExport(export.id)
            }
        } else if session.exitNotice == nil, let change = session.reopenedDiskChange {
            HazakuraInlineAction(title: change.language.title("確認したディスク版と比較…", "Compare with Checked Disk Version…",
                                                              "かくにんしたでぃすくばんとくらべる…"),
                                 isDisabled: !session.canOfferOriginalComparison) {
                guard let window = session.window, window.isVisible, window.isKeyWindow else { return }
                session.requestReopenedDiskComparison(change.id)
            }
        }
    }

    private func noticeRow(_ text: String, symbol: String, tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(theme.mutedText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func noticeSymbol(for message: String) -> String {
        message.contains("できません") || message.contains("失敗") || message.contains("変わりました")
            ? "exclamationmark.triangle" : "info.circle"
    }

    private func noticeTint(for message: String) -> Color {
        noticeSymbol(for: message) == "exclamationmark.triangle" ? theme.warning : theme.accent
    }

    private func performOriginalSaveConflictAction(_ action: WorkspaceSession.OriginalSaveConflictAction, conflictID: UUID) {
        guard let window = session.window, window.isVisible, window.isKeyWindow, window.attachedSheet == nil else { return }
        session.performOriginalSaveConflictAction(action, conflictID: conflictID)
    }

    private var editRescueActions: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("編集後の本文をまだ確認できていません。元に戻すか、救出用のコピーを保存してください。",
                  systemImage: "exclamationmark.triangle")
            HStack {
                Button("本文の救出コピーを保存…") {
                    guard let window = session.window, window.isVisible, window.isKeyWindow else { return }
                    session.requestEditRescueCopy()
                }
                if session.hasEditRescueReceipt {
                    Button("救出内容を確認して閉じる…") {
                        panels.requestRescueClose()
                    }
                }
            }
            .disabled(!session.canOfferEditRescue || panels.rescueClosePromptID != nil)
        }
    }

    private func pendingExportActions(_ request: WorkspaceSession.ExportRequest) -> some View {
        let language = request.language
        let actionTitle = request.waitsForBookMetadata
            ? language.title("書誌情報を入力…", "Enter Book Details…", "ほんのじょうほうをいれる…")
            : language.title("書き出し先を選ぶ…", "Choose Export Location…", "かきだしさきをえらぶ…")
        return HStack {
            Button(actionTitle) {
                guard let window = session.window, window.isVisible, window.isKeyWindow,
                      window.attachedSheet == nil else { return }
                if request.waitsForBookMetadata {
                    session.startBookExportMetadata(request.id)
                } else {
                    session.startPickingExportDestination(request.id)
                }
            }
            .disabled(session.tabs.isComposing)
            Button(language.title("中止", "Cancel", "ちゅうし")) { session.cancelExport(request.id) }
        }
    }
}

extension WorkspaceSession {
    var operationNotice: String {
        let exportRequest = exportRequest
        let comparisonLanguage = comparisonOperationLanguage
        let folderID = folderCatalogRequest
        let folderLanguage = folderID.flatMap { folderCatalogLanguage(for: $0) }
        let opening = folderEntryOpening
        if isFinishingCancelledOpen {
            return (openOperationLanguage ?? .japanese).title(
                "読込みを中止しました。処理の終了を待っています…",
                "Reading canceled. Waiting for the operation to finish…",
                "よみこみをちゅうししました。しょりがおわるのをまっています…"
            )
        }
        if isFinishingCancelledExport, let request = exportRequest {
            return request.language.title(
                "書き出しを中止しました。生成処理の終了を待っています…",
                "Export canceled. Waiting for generation to finish…",
                "かきだしをちゅうししました。つくるしょりがおわるのをまっています…"
            )
        }
        if isFinishingCancelledComparison, let language = comparisonLanguage {
            return isCheckingOriginalDisk
                ? language.title("原本の確認を中止しました。処理の終了を待っています…",
                                 "Original check canceled. Waiting for the read to finish…",
                                 "げんぽんのかくにんをちゅうししました。よみとりがおわるのをまっています…")
                : language.title("比較を中止しました。処理の終了を待っています…",
                                 "Comparison canceled. Waiting for the operation to finish…",
                                 "ひかくをちゅうししました。しょりがおわるのをまっています…")
        }
        if isCheckingOriginalDisk, let language = comparisonLanguage {
            return language.title("原本の変更を確認しています…", "Checking the original for changes…", "げんぽんのへんこうをかくにんしています…")
        }
        if let request = imagePreviewRequest, imagePreviewReadingID == request.id {
            return request.language.title("画像を読み込んでいます…", "Reading image…", "がぞうをよみこんでいます…")
        }
        if let notice = fileCompositionNotice { return notice }
        if let language = systemDocumentLanguage {
            return systemDocumentRequestID != nil
                ? language.title("原稿を開いています…", "Opening manuscripts…", "げんこうをひらいています…")
                : language.title("読込みを中止しました。処理の終了を待っています…", "Reading canceled. Waiting for the operation to finish…", "よみこみをちゅうししました。しょりがおわるのをまっています…")
        }
        if openRequest != nil || readyQuickOpenSelectionID != nil {
            return (quickOpenSelectionLanguage ?? (openOperationLanguage ?? .japanese))
                .title("ファイルを開いています…", "Opening file…", "ふぁいるをひらいています…")
        }
        if hasSidebarMarkdownCreationRequest, let language = folderLanguage {
            return isCreatingSidebarMarkdown
                ? language.title("空の原稿を作成しています…", "Creating an empty manuscript…", "からのげんこうをつくっています…")
                : language.title("フォルダを選び直して作成先を確認してください。",
                                 "Choose the folder again to confirm where to create the manuscript.",
                                 "ふぉるだをえらびなおして、つくるばしょをかくにんしてください。")
        }
        if hasSidebarRenameRequest, let language = folderLanguage {
            return language.title("名前を変更しています…", "Renaming file…", "なまえをかえています…")
        }
        if hasSidebarTrashRequest, let language = folderLanguage {
            return language.title("ゴミ箱への移動手続き中…", "Move to Trash in Progress…", "ごみばこへうつすてつづきちゅう…")
        }
        if folderID != nil {
            return (folderLanguage ?? .japanese).title(
                "フォルダの直下を確認しています…",
                "Checking the folder’s immediate contents…",
                "ふぉるだのすぐしたをかくにんしています…"
            )
        }
        if let opening {
            let language = opening.language
            if opening.hasStarted {
                return language.title("選んだ原稿を確認しています…", "Checking the selected manuscript…",
                                      "えらんだげんこうをかくにんしています…")
            }
            let name = opening.entry.name
            return language.title(
                "「\(name)」を開くには、一覧を取得したフォルダを選び直してください。",
                "To open “\(name)”, select the same folder you chose for the list.",
                "「\(name)」をひらくには、いちらんをとったふぉるだをえらびなおしてください。"
            )
        }
        if isSavingOriginal {
            return savedMenuLanguage.title(savedMenuLanguage.interfaceText("原本に保存しています…"), "Saving to the original file…",
                                                   "もとのふぁいるにほぞんしています…")
        }
        if let request = firstSaveRequest { return request.progressMessage(writing: isWritingFirstSave) }
        if let request = saveCopyRequest {
            return request.language.title("新しいファイルにコピーを保存しています…", "Saving a copy as a new file…",
                                          "あたらしいふぁいるにこぴーをほぞんしています…")
        }
        if let request = exportRequest {
            let language = request.language
            if request.waitsForBookMetadata, let count = request.bookCount {
                return language.title(
                    "選んだ\(count)件の原稿を1冊のEPUBにまとめます。",
                    "The \(count) selected drafts will be combined into one EPUB.",
                    "えらんだ \(count) けんのげんこうを、1さつの EPUB にまとめます。"
                )
            }
            if epubMetadataRequestID == request.id {
                return language.title("EPUBの書誌情報を確認してください。", "Review the EPUB book details.",
                                      "EPUB のほんのじょうほうをかくにんしてください。")
            }
            if request.waitsForDestination {
                return language.title("\(request.format.name)の書き出し先を選んでください。", "Choose where to save the \(request.format.name).",
                                      "\(request.format.name) のかきだしさきをえらんでください。")
            }
            let formatName = request.format.name
            if request.isChoosingDestination {
                return language.title("\(formatName)の書き出し先を選択中です…", "Choosing an export location for \(formatName)…",
                                      "\(formatName) のかきだしさきをえらんでいます…")
            }
            if cancellableExportRenderID == request.id {
                return language.title("書き出し用の\(formatName)を生成しています…", "Generating \(formatName) for export…",
                                      "かきだしようの \(formatName) をつくっています…")
            }
            return language.title("新しいファイルに\(formatName)を書き出しています…", "Exporting \(formatName) to a new file…",
                                  "あたらしいふぁいるに \(formatName) をかきだしています…")
        }
        if let language = comparisonLanguage {
            return language.title("原本を比較しています…", "Comparing with the original…", "げんぽんとくらべています…")
        }
        if tabComparisonRequestID != nil {
            return savedMenuLanguage.title("タブの差分を計算しています…", "Comparing tabs…", "たぶのちがいをしらべています…")
        }
        if let notice = exitNotice {
            if let nativeEditLimit = nativeEditLimitNotice { return notice + "\n" + nativeEditLimit }
            return notice
        }
        if isDiscarding { return savedMenuLanguage.interfaceText("復旧記録を確認しています…") }
        if let notice = fileNotice { return notice }
        // Quiet states live in the status bar and document chrome. Only transient or
        // actionable conditions use the notice band above the workspace.
        return ""
    }
}
