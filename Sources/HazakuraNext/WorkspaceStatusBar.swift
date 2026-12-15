import AppKit
import HazakuraNextCore
import HazakuraNextEditor
import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceStatusBar: View {
    let session: WorkspaceSession
    @Environment(\.hazakuraTheme) private var theme
    @State private var statusCountResult: (id: StatusCountID, summary: StatusSourceSummary)?
    private var selectedTab: ScratchTabs.Tab? { session.tabs.selectedTab }

    private struct StatusCountID: Equatable {
        let tabID: UUID
        let revision: UInt64

        init(_ tab: ScratchTabs.Tab) {
            tabID = tab.id
            revision = tab.document.revision
        }
    }

    struct StatusSourceSummary: Sendable {
        let bytes: Int
        let characters: Int
        let lines: Int
        let lineEndings: SelectedTextFile.LineEndings
    }

    // The SwiftUI body can be evaluated many times per revision (selection,
    // resize, recovery updates). Memoize only counts, never the manuscript.
    @State private var shortCounts = ShortCounts()

    private final class ShortCounts {
        private var entry: (StatusCountID, StatusSourceSummary)?

        func summary(for tab: ScratchTabs.Tab) -> StatusSourceSummary? {
            let id = StatusCountID(tab)
            if entry?.0 == id { return entry?.1 }
            let source = tab.document.source
            guard source.isContiguousUTF8 ? source.utf8.count <= 8_192 : source.utf16.count <= 8_192 else { return nil }
            let summary = try? WorkspaceStatusBar.countSource(source)
            if let summary { entry = (id, summary) }
            return summary
        }
    }

    var body: some View {
        let tab = selectedTab
        let short = tab.flatMap { shortCounts.summary(for: $0) }
        let countID = short == nil ? tab.map(StatusCountID.init) : nil
        let summary = short ?? statusCountResult.flatMap { $0.id == countID ? $0.summary : nil }
        return HStack(spacing: 10) {
            Circle()
                .fill(statusStateColor)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(statusStateText)
                .layoutPriority(2)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(theme.statusText)
                .lineLimit(1)
            if let recoveryStatus = session.selectedRecoveryStatus {
                statusSeparator
                Image(systemName: recoveryStatus == .checkpointed ? "checkmark.circle" : "clock")
                    .font(.system(size: 10))
                    .foregroundStyle(recoveryStatus == .checkpointed ? theme.statusText : theme.warning)
                Text(recoveryStatus == .checkpointed ? session.savedMenuLanguage.interfaceText("この版は復旧用に退避済み") : session.savedMenuLanguage.interfaceText("復旧用の退避は未確認"))
                    .font(.system(size: 10))
                    .foregroundStyle(theme.statusText)
                    .lineLimit(1)
                    .layoutPriority(2)
                    .help(session.savedMenuLanguage.interfaceText("原稿ファイルへの保存とは別に、復旧用の退避があることを示します。"))
            }
            if let copyStatus = session.selectedCopySaveStatus {
                statusSeparator
                let current = copyStatus == .currentRevision
                let description = session.savedMenuLanguage.interfaceText(current
                    ? "この版のコピーを作成済み" : "以前の版のコピーを作成済み")
                ViewThatFits(in: .horizontal) {
                    Text(description).font(.system(size: 10))
                    Image(systemName: current ? "doc.on.doc.fill" : "doc.on.doc").accessibilityLabel(description)
                }
                .layoutPriority(1)
                .help(description + " " + session.savedMenuLanguage.interfaceText("コピーを作成した時点の記録です。保存先のファイルが現在も同じ状態かは確認しません。"))
            }
            Spacer(minLength: 4)
            if let tab {
                ViewThatFits(in: .horizontal) {
                    details(tab, summary: summary, full: true)
                    details(tab, summary: summary, full: false)
                    characterCount(summary)
                }
            } else {
                Text(session.savedMenuLanguage.interfaceText("タブがありません"))
                    .font(.system(size: 11))
                    .foregroundStyle(theme.statusText)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 26)
        .background(.thinMaterial)
        .overlay(alignment: .top) {
            Rectangle().fill(theme.border.opacity(0.6)).frame(height: 1)
                .allowsHitTesting(false)
        }
        .help(statusStateText)
        .task(id: countID, priority: .utility) {
            if let countID { await updateStatusCounts(for: countID) }
        }
    }

    @ViewBuilder private func characterCount(_ summary: StatusSourceSummary?) -> some View {
        if let selection = session.previewSelectionCount, selection.revision == session.markdownPreviewRevision,
           session.paneComparisonReport == nil {
            let count = selection.count.formatted()
            let language = session.savedMenuLanguage
            Text(selection.limitedToSection
                 ? language.title("連続段落のみ \(count) 文字", "This section only: \(count) selected", "つづくぶんだけ \(count) もじ")
                 : language.title("プレビュー選択 \(count) 文字", "Preview: \(count) selected", "ぷれびゅーで \(count) もじせんたく"))
                .foregroundStyle(theme.accent)
                .font(.system(size: 11))
                .monospacedDigit()
                .lineLimit(1)
        } else if let summary {
            StatusCharacterCount(session: session, total: summary.characters)
        } else {
            Text(session.savedMenuLanguage.title("文字・行を集計中", "Counting text…", "もじとぎょうをかぞえています"))
                .font(.system(size: 11))
                .lineLimit(1)
        }
    }

    private func details(_ tab: ScratchTabs.Tab, summary: StatusSourceSummary?, full: Bool) -> some View {
        HStack(spacing: 10) {
            if full {
                Text(documentTypeLabel(for: tab))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(theme.mutedText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(theme.accentSoft.opacity(0.65), in: .rect(cornerRadius: 4))
                if let summary {
                    statusSeparator
                    Text(shortByteCount(summary.bytes))
                }
                statusSeparator
            }
            characterCount(summary)
            if let summary {
                statusSeparator
                Text(session.savedMenuLanguage.title("\(summary.lines) 行", "\(summary.lines) lines", "\(summary.lines) ぎょう"))
                if full, summary.characters >= 100 {
                    let minutes = max(1, Int(ceil(Double(summary.characters) / 500.0)))
                    statusSeparator
                    Text(session.savedMenuLanguage.title("約 \(minutes)分", "~\(minutes) min", "やく \(minutes)ふん"))
                        .help(session.savedMenuLanguage.title("約500文字／分で換算した読了時間の目安です。",
                                                              "Estimated reading time at roughly 500 characters per minute.",
                                                              "やく500もじ／ふんでけいさんしたよみおわるめやすです。"))
                }
            }
            statusSeparator
            Text(selectedFormatDescription(for: tab, detectedEndings: summary?.lineEndings))
                .font(.system(size: 10.5))
                .lineLimit(1)
        }
        .font(.system(size: 11))
        .monospacedDigit()
        .foregroundStyle(theme.statusText)
    }

    private func documentTypeLabel(for tab: ScratchTabs.Tab) -> String {
        guard let name = tab.workspaceFilename else { return "Markdown" }
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "", "md", "markdown", "mdx": return "Markdown"
        case "js", "mjs", "cjs", "jsx": return "JavaScript"
        case "ts", "mts", "cts", "tsx": return "TypeScript"
        case "json", "jsonc": return "JSON"
        case "html", "htm": return "HTML"
        case "css", "scss", "less": return "CSS"
        case "yml", "yaml": return "YAML"
        case "toml": return "TOML"
        case "xml", "svg": return "XML"
        case "swift": return "Swift"
        case "rs": return "Rust"
        case "py": return "Python"
        case "rb": return "Ruby"
        case "go": return "Go"
        case "sh", "zsh", "bash": return "Shell"
        case "sql": return "SQL"
        case "c", "h", "cpp", "cc", "hpp": return "C/C++"
        case "java": return "Java"
        case "kt", "kts": return "Kotlin"
        default: return "Text"
        }
    }

    private func updateStatusCounts(for id: StatusCountID) async {
        guard statusCountResult?.id != id else { return }
        do {
            try await Task.sleep(for: .milliseconds(80))
            guard let tab = selectedTab, StatusCountID(tab) == id else { return }
            let summary = try await Self.collectStatusCounts(tab.document.source)
            guard !Task.isCancelled, selectedTab.map(StatusCountID.init) == id else { return }
            statusCountResult = (id, summary)
        } catch {
            // Sleep and collection only throw on cancellation.
        }
    }

    @concurrent private nonisolated static func collectStatusCounts(_ source: String) async throws -> StatusSourceSummary {
        try countSource(source)
    }

    nonisolated static func countSource(_ source: String) throws -> StatusSourceSummary {
        try Task.checkCancellation()
        var characters = 0
        var crlf = 0
        var lf = 0
        var cr = 0
        for character in source {
            characters += 1
            // Like SourceLineLookup: CRLF (one Character), bare CR and bare LF are the only breaks.
            switch character {
            case "\r\n": crlf += 1
            case "\n": lf += 1
            case "\r": cr += 1
            default: break
            }
            if characters.isMultiple(of: 4_096) { try Task.checkCancellation() }
        }
        try Task.checkCancellation()
        let bytes = source.utf8.count
        try Task.checkCancellation()
        return StatusSourceSummary(bytes: bytes, characters: characters, lines: 1 + crlf + lf + cr,
                                   lineEndings: classifiedLineEndings(crlf: crlf, lf: lf, cr: cr))
    }

    private var statusSeparator: some View {
        Rectangle()
            .fill(theme.borderStrong.opacity(0.7))
            .frame(width: 1, height: 10)
    }

    private var statusStateText: String {
        if session.isDiscarding { return session.savedMenuLanguage.interfaceText("復旧記録を確認しています…") }
        if session.isSavingOriginal { return session.savedMenuLanguage.interfaceText("原本に保存しています…") }
        if let request = session.firstSaveRequest { return request.progressMessage(writing: session.isWritingFirstSave) }
        if session.saveCopyRequest != nil { return session.savedMenuLanguage.interfaceText("コピーを保存しています…") }
        guard let tab = selectedTab else { return session.savedMenuLanguage.interfaceText("タブがありません") }
        if tab.isReadOnly {
            return tab.isComparisonSnapshot ? session.savedMenuLanguage.interfaceText("読み取り専用 — 比較時のディスク版") : session.savedMenuLanguage.interfaceText("読み取り専用 — 開いた時点の原文")
        }
        if session.tabs.selectedTabIsDirty {
            if tab.originalSaveBaseline != nil {
                return session.savedMenuLanguage.title("原本は未保存", "Original has unsaved changes", "げんぽんはみほぞん")
            }
            return session.savedMenuLanguage.interfaceText("未保存の変更があります")
        }
        if session.unboundOriginalCode(for: tab.id) != nil { return session.savedMenuLanguage.interfaceText("変更なし") }
        if tab.originalSaveBaseline != nil { return session.savedMenuLanguage.interfaceText("原本に保存済み") }
        return session.savedMenuLanguage.interfaceText("新しい原稿")
    }

    private var statusStateColor: Color {
        guard let tab = selectedTab else { return theme.faintText }
        if tab.isReadOnly { return theme.faintText }
        if session.tabs.selectedTabIsDirty { return theme.warning }
        if session.isSavingOriginal || session.firstSaveRequest != nil || session.saveCopyRequest != nil {
            return theme.accent
        }
        return theme.statusText
    }

    private func shortByteCount(_ bytes: Int) -> String {
        if bytes < 1_024 { return "\(bytes) B" }
        let kib = Double(bytes) / 1_024
        if kib < 1_024 { return String(format: "%.1f KB", kib) }
        return String(format: "%.1f MB", kib / 1_024)
    }

    private func selectedFormatDescription(
        for tab: ScratchTabs.Tab, detectedEndings: @autoclosure () -> SelectedTextFile.LineEndings?
    ) -> String {
        let file = tab.selectedFile ?? tab.originalSaveBaseline
        let encoding = file?.format.encoding ?? tab.copyOrigin?.format.encoding
        let encodingName = encoding.map(shortEncodingName) ?? "UTF-8"
        guard let lineEndings = Self.statusLineEndings(for: tab, detectedEndings: detectedEndings()) else { return encodingName }
        let endingName: String = switch lineEndings {
        case .lf: "LF"
        case .crlf: "CRLF"
        case .cr: "CR"
        case .mixed: "改行混在"
        case .none: "改行なし"
        }
        return "\(endingName) · \(encodingName)"
    }

    static func statusLineEndings(
        for tab: ScratchTabs.Tab, detectedEndings: @autoclosure () -> SelectedTextFile.LineEndings?
    ) -> SelectedTextFile.LineEndings? {
        // The on-disk format is still the save baseline, not the draft's current line endings.
        if let snapshot = tab.selectedFile { return snapshot.format.lineEndings }
        if !tab.isDirty, let baseline = tab.originalSaveBaseline { return baseline.format.lineEndings }
        return detectedEndings()
    }

    private func shortEncodingName(_ encoding: SelectedTextFile.Encoding) -> String {
        switch encoding {
        case .utf8: "UTF-8"
        case .utf8BOM: "UTF-8 BOM"
        case .utf16LE: "UTF-16 LE"
        case .utf16BE: "UTF-16 BE"
        case .legacyJapanese(.shiftJIS): "Shift-JIS"
        case .legacyJapanese(.eucJP): "EUC-JP"
        }
    }

    private nonisolated static func classifiedLineEndings(crlf: Int, lf: Int, cr: Int) -> SelectedTextFile.LineEndings {
        switch (crlf > 0, lf > 0, cr > 0) {
        case (true, false, false): return .crlf
        case (false, true, false): return .lf
        case (false, false, true): return .cr
        case (false, false, false): return .none
        default: return .mixed
        }
    }
}

extension WorkspaceSession.FirstSaveRequest {
    func progressMessage(writing: Bool) -> String {
        if !writing {
            return language.title("保存先を選択中…", "Choosing a save location…", "ほぞんさきをえらんでいます…")
        }
        if attempt.priorOriginal != nil {
            return language.title("別名で保存しています…", "Saving as a new file…", "べつめいでほぞんしています…")
        }
        return language.title("原稿を保存しています…", "Saving the draft…", "げんこうをほぞんしています…")
    }
}

extension ScratchTabs.Tab {
    var workspaceFilename: String? {
        originalSaveBaseline?.name ?? selectedFile?.name ?? copyOrigin?.name
    }
}

/// Keep native selection updates local to this label. Never enumerate the full
/// document on a mouse drag or count the field editor of a search box.
private struct StatusCharacterCount: View {
    let session: WorkspaceSession
    let total: Int
    @Environment(\.hazakuraTheme) private var theme
    @State private var range: NSRange?
    @State private var result: (key: Key, count: Int)?

    private struct Key: Equatable {
        let documentID: UUID?
        let revision: UInt64?
        let visible: Bool
        let selection: NSRange?
    }

    var body: some View {
        let tab = session.tabs.selectedTab
        let visible = !session.isPreviewOnly && !session.tabs.isComposing &&
            session.comparisonReport == nil && session.tabComparisonReport == nil
        let key = Key(documentID: tab?.id, revision: tab?.document.revision, visible: visible, selection: range)
        let selected = result.flatMap { $0.key == key ? $0.count : nil }
        let language = session.savedMenuLanguage
        let count = language.title("\(total.formatted()) 文字", "\(total.formatted()) characters", "\(total.formatted()) もじ")
        HStack(spacing: 4) {
            if let selected {
                Text(language.title("選択 \(selected.formatted())", "\(selected.formatted()) selected",
                                    "せんたく \(selected.formatted())"))
                    .foregroundStyle(theme.accent)
                Text(verbatim: "/")
            }
            Text(verbatim: count)
        }
        .lineLimit(1)
        .font(.system(size: 11))
        .monospacedDigit()
        .foregroundStyle(theme.statusText)
        .layoutPriority(1)
        .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { note in
            guard let window = session.window, (note.object as? NSTextView)?.window === window,
                  visible, let tab else { return }
            let next = TextKitEditor.statusSelection(in: window, documentID: tab.id)
            if next != range { range = next }
        }
        .task(id: key, priority: .utility) {
            guard visible, let window = session.window, let tab else { return }
            let current = TextKitEditor.statusSelection(in: window, documentID: tab.id)
            if range != current { range = current; return }
            guard let current else { return }
            do {
                try await Task.sleep(for: .milliseconds(45))
                let count = try await WorkspaceStatusBar.selectionCount(current, in: tab.document.source)
                guard !Task.isCancelled, let count else { return }
                result = (key, count)
            } catch { return }
        }
    }
}

extension WorkspaceStatusBar {
    @concurrent nonisolated static func selectionCount(_ selection: NSRange, in source: String) async throws -> Int? {
        try Task.checkCancellation()
        guard selection.length > 0, let span = TextKitEditor.characterRange(selection, in: source) else { return nil }
        var count = 0
        for _ in source[span] {
            count += 1
            if count.isMultiple(of: 4096) { try Task.checkCancellation() }
        }
        return count
    }
}
