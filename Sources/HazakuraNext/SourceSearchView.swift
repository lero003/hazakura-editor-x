import HazakuraNextCore
import SwiftUI

/// Docked inline Find & Replace bar shown directly above the active editor pane.
struct SourceSearchView: View {
    let session: WorkspaceSession
    let request: WorkspaceSession.SourceNavigationRequest
    private var language: WorkspaceMenuLanguage { request.language }
    @Environment(\.hazakuraTheme) private var theme

    @State private var editedInput: String?
    private var input: String { editedInput ?? request.initialQuery }
    @State private var submission: Submission?
    @State private var report: WorkspaceSession.SourceSearchReport?
    @State private var failed = false
    @State private var activeMatchIndex = 0
    @State private var showsReplacement: Bool
    @State private var replacement = ""
    @State private var replacementFailure: String?
    @FocusState private var isSearchFieldFocused: Bool
    @FocusState private var isReplacementFieldFocused: Bool

    init(session: WorkspaceSession, request: WorkspaceSession.SourceNavigationRequest, showsReplacement: Bool = false) {
        self.session = session
        self.request = request
        _showsReplacement = State(initialValue: showsReplacement)
    }

    private struct Submission: Identifiable {
        let id = UUID()
        let query: String
        let immediate: Bool
    }

    private var count: Int { report?.results.highlights.count ?? 0 }

    private var activeMatch: NSRange? {
        guard let matches = report?.results.highlights, matches.indices.contains(activeMatchIndex) else { return nil }
        return matches[activeMatchIndex]
    }

    private var matchCounterText: String {
        if failed {
            return language.title("検索エラー", "Error", "えらー")
        }
        guard report != nil else { return submission != nil ? "…" : "" }
        if count == 0 { return language.title("0件", "0", "0けん") }
        return "\(activeMatchIndex + 1) / \(count)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            searchRow
            if showsReplacement && session.showsSourceReplacementControls {
                replacementRow
                if let replacementFailure {
                    Text(verbatim: replacementFailure)
                        .font(.caption)
                        .foregroundStyle(theme.danger)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(theme.chrome)
        .overlay(alignment: .bottom) {
            Rectangle().fill(theme.border).frame(height: 1)
        }
        .onExitCommand(perform: close)
        .task {
            // Wait until the newly inserted field has joined the native key view loop.
            await Task.yield()
            guard !Task.isCancelled, session.sourceSearchRequest?.id == request.id else { return }
            isSearchFieldFocused = true
            if SourceSearch.canSearch(input), !session.sourceSearchHasMarkedText {
                submission = Submission(query: input, immediate: true)
            }
        }
        .task(id: submission?.id) {
            guard let submitted = submission, submission?.id == submitted.id else { return }
            if !submitted.immediate {
                do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
            }
            while session.sourceSearchHasMarkedText {
                do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
            }
            guard !Task.isCancelled, submission?.id == submitted.id else { return }
            let result = await session.searchSource(request.id, query: submitted.query)
            guard !Task.isCancelled, submission?.id == submitted.id else { return }
            report = result
            failed = result == nil
            activeMatchIndex = 0
            if let highlights = result?.results.highlights, !highlights.isEmpty {
                activeMatchIndex = highlights.initialIndex(from: request.origin?.location ?? 0) ?? 0
                session.previewSourceSearchMatch(request.id, range: highlights[activeMatchIndex])
            }
        }
    }

    private var searchRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(isSearchFieldFocused ? theme.accent : theme.mutedText)
                    .accessibilityHidden(true)

                TextField(
                    language.title("原稿内を検索（最大\(SourceSearch.inputByteLimit)バイト）",
                                   "Find in manuscript (max \(SourceSearch.inputByteLimit) bytes)",
                                   "げんこうないをさがす"),
                    text: Binding(get: { input }, set: { updateQuery($0) })
                )
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($isSearchFieldFocused)
                .onSubmit {
                    if count > 0 {
                        stepMatch(by: 1)
                    } else {
                        triggerSearch(immediate: true)
                    }
                }

                if !input.isEmpty {
                    Button {
                        editedInput = ""
                        resetResults()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.faintText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(language.title("検索語をクリア", "Clear search", "けんさくごをけす"))
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(theme.paper, in: .rect(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(isSearchFieldFocused ? theme.accent.opacity(0.8) : theme.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }

            if !matchCounterText.isEmpty {
                Text(matchCounterText)
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(report?.results.matches.isEmpty == true || failed ? theme.danger : theme.mutedText)
                    .frame(minWidth: 44, alignment: .trailing)
            }

            HStack(spacing: 2) {
                HazakuraIconButton(
                    systemImage: "chevron.up",
                    label: language.title("前の一致", "Previous Match", "まえのいっち"),
                    isDisabled: count == 0 || session.sourceSearchHasMarkedText
                ) {
                    stepMatch(by: -1)
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])

                HazakuraIconButton(
                    systemImage: "chevron.down",
                    label: language.title("次の一致", "Next Match", "つぎのいっち"),
                    isDisabled: count == 0 || session.sourceSearchHasMarkedText
                ) {
                    stepMatch(by: 1)
                }
                .keyboardShortcut("g")
            }

            if let report, let match = activeMatch {
                Button(language.title("移動", "Jump", "いどう")) {
                    navigateToMatch(reportID: report.id, matchID: match.location)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(session.sourceSearchHasMarkedText)
            }

            if session.showsSourceReplacementControls {
                Toggle(isOn: $showsReplacement) {
                    Text(language.title("置換", "Replace", "おきかえ"))
                        .font(.system(size: 12))
                }
                .toggleStyle(.button)
                .controlSize(.small)
            }

            HazakuraIconButton(
                systemImage: "xmark",
                label: language.title("検索バーを閉じる", "Close Find Bar", "けんさくばーをとじる"),
                help: language.title("閉じる (Esc)", "Close (Esc)", "とじる (Esc)")
            ) {
                close()
            }
        }
    }

    private var replacementRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 11.5))
                    .foregroundStyle(isReplacementFieldFocused ? theme.accent : theme.mutedText)
                    .accessibilityHidden(true)

                TextField(
                    language.title("置換後の文字列（空欄で削除）",
                                   "Replace with (leave empty to delete)",
                                   "おきかえたあとのもじ（からでさくじょ）"),
                    text: Binding(get: { replacement }, set: { updateReplacement($0) })
                )
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($isReplacementFieldFocused)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(theme.paper, in: .rect(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(isReplacementFieldFocused ? theme.accent.opacity(0.8) : theme.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }

            if let report, let match = activeMatch {
                Button(replacement.isEmpty
                       ? language.title("1件削除", "Delete 1", "1けんさくじょ")
                       : language.title("1件置換", "Replace 1", "1けんおきかえ")) {
                    requestReplacement(reportID: report.id, matchID: match.location)
                }
                .controlSize(.small)
                .disabled(!SourceSearch.canUseReplacement(replacement) || !session.canReplaceSourceSearchMatch)

                if let total = report.results.allMatches?.count, total > 1 {
                    Button(replacement.isEmpty
                           ? language.title("全\(total)件削除", "Delete All \(total)", "ぜん\(total)けんさくじょ")
                           : language.title("全\(total)件置換", "Replace All \(total)", "ぜん\(total)けんおきかえ")) {
                        requestReplacement(reportID: report.id)
                    }
                    .controlSize(.small)
                    .disabled(!SourceSearch.canUseReplacement(replacement) || !session.canReplaceSourceSearchMatch)
                } else if report.results.allMatches == nil {
                    Text(language.title("一括上限\(SourceSearch.replacementLimit)件",
                                        "Max \(SourceSearch.replacementLimit)",
                                        "じょうげん\(SourceSearch.replacementLimit)けん"))
                        .font(.caption)
                        .foregroundStyle(theme.mutedText)
                }
            }
        }
    }

    private func stepMatch(by delta: Int) {
        guard count > 0, !session.sourceSearchHasMarkedText else { return }
        activeMatchIndex = (activeMatchIndex + delta + count) % count
        if let activeMatch { session.previewSourceSearchMatch(request.id, range: activeMatch) }
    }

    private func navigateToMatch(reportID: UUID, matchID: Int) {
        guard !session.sourceSearchHasMarkedText else { return }
        if !session.selectSourceSearchMatch(request.id, reportID: reportID, matchID: matchID) {
            resetResults()
            failed = true
        }
    }

    private func requestReplacement(reportID: UUID, matchID: Int? = nil) {
        guard !session.sourceSearchHasMarkedText else { return }
        var rejection: EditorSourceAdmission.Rejection?
        let reportLimit: (EditorSourceAdmission.Rejection) -> Void = { rejection = $0 }
        let accepted = if let matchID {
            session.requestSourceReplacement(request.id, reportID: reportID, matchID: matchID,
                                             text: replacement, onLimitExceeded: reportLimit)
        } else {
            session.requestAllSourceReplacements(request.id, reportID: reportID, text: replacement,
                                                 onLimitExceeded: reportLimit)
        }
        if accepted {
            replacementFailure = nil
        } else {
            replacementFailure = rejection.map {
                WorkspaceSession.editorReplacementLimitNotice($0, language: request.language)
            } ?? language.title("変更できませんでした。入力と検索結果を確認してください。",
                                 "Couldn’t apply the edit. Check your input and search results.",
                                 "へんこうできませんでした。にゅうりょくとけんさくけっかをかくにんしてください。")
        }
    }

    private func updateReplacement(_ text: String) {
        guard !text.utf8.elementsEqual(replacement.utf8) else { return }
        replacement = text
        replacementFailure = nil
    }

    private func updateQuery(_ text: String) {
        guard !input.utf8.elementsEqual(text.utf8) else { return }
        resetResults()
        editedInput = text
        if SourceSearch.canSearch(text) {
            submission = Submission(query: text, immediate: false)
        }
    }

    private func triggerSearch(immediate: Bool) {
        guard SourceSearch.canSearch(input), !session.sourceSearchHasMarkedText else { return }
        resetResults()
        submission = Submission(query: input, immediate: immediate)
    }

    private func resetResults() {
        session.resetSourceSearch(request.id)
        submission = nil
        report = nil
        failed = false
        activeMatchIndex = 0
        replacementFailure = nil
    }

    private func close() {
        session.cancelSourceSearch(request.id)
    }
}
