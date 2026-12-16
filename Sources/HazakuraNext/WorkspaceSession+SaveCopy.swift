import AppKit
import Foundation
import HazakuraNextCore
import HazakuraNextEditor

extension WorkspaceSession {
    struct SaveCopyRequest: Identifiable {
        let id = UUID()
        fileprivate enum Basis {
            case document(revision: UInt64)
            case editRescue(commitID: UUID)
        }

        let documentID: UUID
        fileprivate let basis: Basis
        let source: String
        let encoding: SelectedTextFile.Encoding
        let language: WorkspaceMenuLanguage

        var isEditRescue: Bool {
            if case .editRescue = basis { return true }
            return false
        }

        var mayExceedOpenLimit: Bool {
            get async { await encoding.exceedsOpenLimit(for: source) }
        }
    }
    var canOutputSelectedSource: Bool {
        guard let id = tabs.selectedID else { return false }
        return reviewedEditCommit?.documentID != id
    }
    var canSaveCopy: Bool {
        canOutputSelectedSource && !isBusy && !tabs.isComposing && !hasNativeMarkedText &&
            window?.attachedSheet == nil && tabs.selectedTab?.isReadOnly == false
    }

    enum CopySaveStatus {
        case currentRevision, earlierRevision
    }

    var selectedCopySaveStatus: CopySaveStatus? {
        guard canOutputSelectedSource, saveCopyRequest == nil, !tabs.isComposing, !hasNativeMarkedText, !isDiscarding,
              let tab = tabs.selectedTab, let written = copyWrittenRevisions[tab.id] else { return nil }
        return tab.document.revision == written ? .currentRevision : .earlierRevision
    }

    func requestSaveCopy(encoding: SelectedTextFile.Encoding? = nil) {
        guard canSaveCopy, let selected = tabs.selectedTab else { return }
        exitNotice = nil
        fileNotice = nil
        saveCopyRequest = SaveCopyRequest(documentID: selected.id, basis: .document(revision: selected.document.revision),
                                          source: selected.document.source,
                                          encoding: encoding ?? selected.defaultNewFileEncoding,
                                          language: savedMenuLanguage)
    }

    private func canReadEditRescueSource(_ commit: ReviewedEditCommit) -> Bool {
        !commit.isApplying && tabs.tabs.contains(where: { $0.id == commit.documentID }) &&
            !tabs.isComposing && !hasNativeMarkedText && !commit.editor.hasMarkedText()
    }

    /// A successful copy is evidence of publication, not permission to close or proof of the current file contents.
    func currentEditRescueReceiptID() -> UUID? {
        guard !isBusy, window?.attachedSheet == nil, let commit = reviewedEditCommit,
              let receipt = commit.rescueReceipt, canReadEditRescueSource(commit),
              SourceEquality.matches(commit.editor.string, receipt.source) else { return nil }
        return receipt.id
    }

    @discardableResult
    func completeEditRescueCloseConfirmation(_ receiptID: UUID, approved: Bool) -> Bool {
        approved && closeAfterEditRescue(receiptID)
    }

    /// Call only after the user confirms closing the tab for this particular rescue copy.
    /// This closes the divergent editing surface, rather than unlocking it for normal editing.
    @discardableResult
    func closeAfterEditRescue(_ receiptID: UUID) -> Bool {
        guard currentEditRescueReceiptID() == receiptID, let commit = reviewedEditCommit,
              let receipt = commit.rescueReceipt else {
            exitNotice = "救出後に原稿の状態が変わったため、タブは閉じていません。"
            return false
        }
        if let draft = tabs.recoveryDraft(for: commit.documentID),
           !SourceEquality.matches(draft.source, receipt.source),
           recoveryUnavailable || recovery?.hasCheckpointed(draft) != true {
            exitNotice = "救出した本文と別の確定版をまだ退避できていないため、原稿は閉じていません。"
            return false
        }
        // On the main actor with no suspension: keep the checkpoint and consume the lock only on close.
        guard closeRescuedTab(commit.documentID) else { return false }
        reviewedEditCommit = nil
        exitNotice = nil
        return true
    }

    /// A deliberate rescue saves the retained editor, not an unverified model revision.
    func requestEditRescueCopy() {
        guard !isBusy, window?.attachedSheet == nil,
              let commit = reviewedEditCommit, canReadEditRescueSource(commit) else { return }
        exitNotice = nil
        fileNotice = nil
        // A separate BOM preserves a leading U+FEFF as part of the rescued body.
        saveCopyRequest = SaveCopyRequest(documentID: commit.documentID, basis: .editRescue(commitID: commit.id),
                                          source: commit.editor.string, encoding: .utf8BOM, language: .japanese)
    }

    func prepareSaveCopyDestination(_ requestID: UUID) -> Bool {
        guard let request = saveCopyRequest, request.id == requestID, !isWritingCopy, !Task.isCancelled else { return false }
        return validateSaveCopySource(request)
    }

    func cancelSaveCopy(_ requestID: UUID) {
        guard saveCopyRequest?.id == requestID, !isWritingCopy else { return }
        saveCopyRequest = nil
    }

    func writeRequestedCopy(
        _ requestID: UUID, to destination: URL,
        using writer: (@Sendable (String, SelectedTextFile.Encoding, URL) async throws -> Void)? = nil
    ) async {
        guard let request = saveCopyRequest, request.id == requestID, !isWritingCopy else { return }
        defer { isWritingCopy = false; saveCopyRequest = nil }
        guard !Task.isCancelled, validateSaveCopySource(request) else { return }
        guard validateNewFileDestination(destination, language: request.language) else { return }
        isWritingCopy = true
        do {
            let verifiedBytes: Int?
            if let writer {
                try await writer(request.source, request.encoding, destination)
                verifiedBytes = nil
            } else {
                let publication = try await SelectedTextCopyWriter.writeVerifiedCopy(
                    source: request.source, encoding: request.encoding, to: destination
                )
                guard case .verified(let count) = publication else {
                    fileNotice = request.language.title(
                        "コピーを作成しましたが、内容を確認できません。タブを閉じずに保存先を確認してください。",
                        "The copy was created but couldn't be verified. Keep this tab open and check the destination.",
                        "こぴーをつくりましたが、なかみをかくにんできません。たぶをとじずにほぞんさきをかくにんしてください。")
                    return
                }
                verifiedBytes = count
            }
            // A successful return means the new file was published. Rescue does not certify a model revision.
            switch request.basis {
            case .document(let revision):
                if tabs.tabs.contains(where: { $0.id == request.documentID }) {
                    copyWrittenRevisions[request.documentID] = revision
                    if let verifiedBytes {
                        verifiedCopyRevisions[request.documentID] = revision
                        if verifiedBytes > SelectedTextFile.byteLimit {
                            fileNotice = request.language.title(
                                "コピーの保存と内容の確認が完了しました。10 MiBを超えるため、このアプリで開くには分割が必要です。",
                                "Copy saved and verified. Split it before reopening here because it exceeds 10 MiB.",
                                "こぴーのほぞんとかくにんがおわりました。10 MiBをこえるため、ここでひらくにはわけてください。")
                        }
                    }
                }
            case .editRescue(let commitID):
                // Writing suspends; do not attach proof of this copy to a different adoption.
                if reviewedEditCommit?.id == commitID {
                    reviewedEditCommit?.rescueReceipt = EditRescueReceipt(id: request.id, source: request.source)
                }
                fileNotice = "救出用のコピーを保存しました。元の原稿と復旧記録は変更していません。"
            }
        } catch is CancellationError {
            // The writer only reports cancellation before publishing the new file.
        } catch {
            let language = request.language
            if reportUnsupportedControl(error, source: request.source, documentID: request.documentID,
                                        encoding: request.encoding, language: language) { return }
            if error as? SelectedTextCopyWriter.WriteError == .tooLarge {
                fileNotice = request.language.title(
                    "コピーの上限を超えました。UTF-8で保存するか、原稿を分けてください。編集内容は残っています。",
                    "The copy is too large. Choose UTF-8 or split the draft. Your edits are still open.",
                    "こぴーがおおきすぎます。UTF-8でほぞんするか、げんこうをわけてください。へんしゅうはのこっています。")
            } else if case .legacyJapanese = request.encoding, error as? SelectedTextCopyWriter.WriteError == .invalidText {
                let encoding = request.encoding.displayName(in: language)
                fileNotice = language.title(
                    "\(encoding)で表せない文字、またはテキストとして扱えない文字が含まれています。原稿は変更していません。",
                    "The draft contains characters that cannot be represented in \(encoding) or are not supported as text. The draft is unchanged.",
                    "\(encoding)であらわせないもじか、てきすととしてあつかえないもじがあります。げんこうはそのままです。"
                )
            } else {
                let prefix = language.title("コピーを保存できませんでした。", "Could not save a copy. ", "こぴーをほぞんできませんでした。")
                fileNotice = prefix + Self.copyWriteFailure(error, language: language)
            }
        }
    }

    private func validateSaveCopySource(_ request: SaveCopyRequest) -> Bool {
        switch request.basis {
        case .editRescue(let commitID):
            guard let commit = reviewedEditCommit, commit.id == commitID, canReadEditRescueSource(commit),
                  SourceEquality.matches(commit.editor.string, request.source) else {
                fileNotice = "救出する本文の状態が変わったため、保存していません。もう一度お試しください。"
                return false
            }
            return true
        case .document(let revision):
            return validateDocumentCopy(request, revision: revision)
        }
    }

    private func validateDocumentCopy(_ request: SaveCopyRequest, revision: UInt64) -> Bool {
        guard reviewedEditCommit?.documentID != request.documentID else {
            fileNotice = request.language.title(
                "編集後の本文をまだ確認できないため、コピーを保存していません。",
                "No copy was saved because the edited text could not yet be verified.",
                "へんしゅうごのほんぶんをまだかくにんできないため、こぴーはほぞんしていません。"
            )
            return false
        }
        guard !tabs.isComposing, !hasNativeMarkedText else {
            fileNotice = request.language.title(
                "変換を確定またはキャンセルしてから、もう一度コピーを保存してください。",
                "Confirm or cancel text composition, then try saving a copy again.",
                "へんかんをかくていするか、とりけしてから、もういちどこぴーをほぞんしてください。"
            )
            return false
        }
        guard let selected = tabs.selectedTab, selected.id == request.documentID,
              selected.document.revision == revision else {
            fileNotice = request.language.title(
                "原稿が変わったため、コピーを保存していません。もう一度お試しください。",
                "The draft changed, so no copy was saved. Please try again.",
                "げんこうがかわったため、こぴーはほぞんしていません。もういちどおためしください。"
            )
            return false
        }
        return true
    }

    static func copyWriteFailure(_ error: Error, language: WorkspaceMenuLanguage = .japanese) -> String {
        switch error as? SelectedTextCopyWriter.WriteError {
        case .alreadyExists:
            language.title("同じ名前の項目が既にあります。別の名前を選んでください。",
                           "An item with that name already exists. Choose a different name.",
                           "おなじなまえのものがすでにあります。べつのなまえをえらんでください。")
        case .tooLarge:
            language.title("保存時の文字コードで、BOMを含めて10 MiB以下の原稿だけ保存できます。",
                           "The draft must be 10 MiB or less in the selected encoding, including the BOM.",
                           "ほぞんするもじこーどで、BOMもふくめて10 MiBまでのげんこうをほぞんできます。")
        case .invalidText:
            language.title("テキストとして扱えない文字が含まれています。",
                           "The draft contains characters that are not supported as text.",
                           "てきすととしてあつかえないもじがあります。")
        case .unsupportedFileFormat:
            language.title("保存するとPDFの先頭行と区別できないため、テキストとして保存できません。編集内容は残っています。",
                           "The resulting bytes would start with a PDF header and could not be reopened as plain text. Your edits are still open.",
                           "ほぞんするとPDFのさいしょのぎょうとみわけられないため、てきすととしてほぞんできません。へんしゅうしたないようはのこっています。")
        case .ambiguousLeadingBOM:
            language.title("先頭の不可視文字（U+FEFF）がBOMと区別できないため、BOMなしのUTF-8では保存できません。原稿は変更していません。",
                           "The leading invisible character (U+FEFF) would be read as a BOM, so the draft cannot be saved as UTF-8 without a BOM. The draft is unchanged.",
                           "さいしょのめにみえないもじ（U+FEFF）がBOMとみわけられないため、BOMなしのUTF-8ではほぞんできません。げんこうはそのままです。")
        case .invalidLocation:
            language.title("ローカルの保存先を選んでください。", "Choose a location on this Mac.", "このMacにあるほぞんさきをえらんでください。")
        default:
            language.title("リンクを含まず、自分だけが書き込めるローカルフォルダを選んでください。",
                           "Choose a local folder with no links in its path, where only you can write.",
                           "ほぞんさきまでにりんくがなく、じぶんだけがかきこめる、このMacのふぉるだをえらんでください。")
        }
    }
}
