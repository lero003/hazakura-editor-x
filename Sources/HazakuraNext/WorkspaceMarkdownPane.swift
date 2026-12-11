import HazakuraNextCore
import SwiftUI

@MainActor
struct WorkspaceMarkdownPaneState {
    private var captured: (snapshot: WorkspaceSession.MarkdownPreviewSnapshot, revision: WorkspaceSession.MarkdownPreviewRevision)?
    private(set) var needsRefresh = false

    var snapshot: WorkspaceSession.MarkdownPreviewSnapshot? { captured?.snapshot }

    func currentSnapshot(in session: WorkspaceSession) -> WorkspaceSession.MarkdownPreviewSnapshot? {
        guard let captured, session.markdownPreviewRevision == captured.revision else { return nil }
        return captured.snapshot
    }

    mutating func refresh(for revision: WorkspaceSession.MarkdownPreviewRevision, in session: WorkspaceSession) {
        guard currentSnapshot(in: session) == nil,
              let snapshot = session.captureManualMarkdownPanePreview(for: revision) else { return }
        captured = (snapshot, revision)
        needsRefresh = false
    }

    func outdatedSnapshotID(in session: WorkspaceSession) -> UUID? {
        currentSnapshot(in: session) == nil ? snapshot?.id : nil
    }

    mutating func removeOutdatedSnapshot(in session: WorkspaceSession) {
        guard outdatedSnapshotID(in: session) != nil else { return }
        captured = nil
        needsRefresh = true
    }
}

struct WorkspaceMarkdownPane: View {
    let session: WorkspaceSession
    @Environment(\.hazakuraTheme) private var theme
    let previewTextSize: CGFloat
    @State private var state = WorkspaceMarkdownPaneState()
    private var followsEdits: Bool { session.writingOptions.livePreview }
    @State private var readerPosition: WorkspaceSession.MarkdownPaneReadingPosition?

    var body: some View {
        let report = session.paneComparisonReport
        let language = report?.language ?? session.savedMenuLanguage
        Group {
            if let report {
                WorkspaceOriginalComparisonPane(report: report, session: session)
                    .id(report.id)
            } else {
                preview(language: language)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(theme.paper)
        .simultaneousGesture(TapGesture().onEnded { session.previewWasLastActive = true })
        .onChange(of: session.paneJump?.id) { _, id in
            if id != nil { refreshInitialPreviewIfNeeded() }
        }
        .onChange(of: session.previewFindID) { _, id in
            if id != nil { refreshInitialPreviewIfNeeded() }
        }
        .onChange(of: followsEdits) {
            session.discardWorkspaceImage()
            refreshInitialPreviewIfNeeded()
        }
        .onChange(of: state.outdatedSnapshotID(in: session)) { state.removeOutdatedSnapshot(in: session) }
        .onChange(of: report?.id) { _, id in
            if id != nil { readerPosition = nil }
        }
        .onChange(of: session.tabs.selectedID) { _, selectedID in
            if readerPosition?.revision.documentID != selectedID { readerPosition = nil }
        }
        // Show the selected manuscript as soon as the pane can render it. Live following
        // remains an explicit choice; this only fills the first/selected-document view.
        .task(id: session.tabs.selectedID) {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            refreshInitialPreviewIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification)) { note in
            if note.object as? NSWindow === session.window { refreshInitialPreviewIfNeeded() }
        }
        .onChange(of: session.canOfferTabBarActions) { _, isAvailable in
            if isAvailable { refreshInitialPreviewIfNeeded() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(language.title("右ペイン", "Right Pane", "みぎのぺいん"))
    }

    private func preview(language: WorkspaceMenuLanguage) -> some View {
        let current = state.currentSnapshot(in: session)
        let revision = session.markdownPreviewRevision
        let canOfferAction = revision.map { session.canOfferMarkdownPaneAction(for: $0) } ?? false
        let documentTitle = session.tabs.selectedTab.map { WorkspaceSession.title(for: $0, language: language) }
        let isHTML = session.tabs.selectedTab.flatMap {
            let name = $0.originalSaveBaseline?.name ?? $0.selectedFile?.name ?? $0.copyOrigin?.name
            return name.map { ["html", "htm"].contains(($0 as NSString).pathExtension.lowercased()) }
        } == true
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 6) {
                Text(language.title("プレビュー", "Preview", "ぷれびゅー"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityValue(Text(verbatim: documentTitle ?? ""))
                    .help(Text(verbatim: documentTitle ?? ""))
                if isHTML {
                    Text("HTML")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(theme.accentStrong)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(theme.accentSoft.opacity(0.75), in: .capsule)
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 4)
                if !followsEdits {
                    HazakuraIconButton(systemImage: "arrow.clockwise", label: language.title("更新", "Refresh", "こうしん"),
                                       help: language.title("選択中の確定原稿を表示します", "Show the selected manuscript’s committed text.",
                                                            "えらんだげんこうのかくていしたほんぶんをひょうじします。"),
                                       isDisabled: current != nil || !canOfferAction) {
                        if let revision { state.refresh(for: revision, in: session) }
                    }
                }
                HazakuraIconButton(systemImage: "arrow.left.arrow.right",
                                   label: language.compareOriginal,
                                   help: language.title("原本と手元の本文の行差分を、このペインに表示します",
                                                        "Show line differences between the original and your draft here.",
                                                        "もとのげんこうとてもとのほんぶんのぎょうのちがいを、ここにひょうじします。"),
                                   isDisabled: revision.map { !session.canOfferPaneOriginalComparison(for: $0) } ?? true) {
                    if let revision { session.requestOriginalComparison(fromPane: revision) }
                }
                HazakuraToolbarButton(title: language.title("読書", "Reader", "どくしょ"), systemImage: "book",
                                   isDisabled: !canOfferAction) {
                    if let revision { session.requestMarkdownPreview(fromPane: revision, position: readerPosition) }
                }
                .help(language.openInReaderTitle)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)

            Divider().opacity(0.5)

            if followsEdits, let revision = session.markdownPreviewRevision {
                WorkspaceLiveMarkdownPane(revision: revision, session: session, language: language,
                                          textSize: previewTextSize,
                                          preservesSoftBreaks: session.writingOptions.previewSoftBreaks,
                                          readerPosition: $readerPosition)
                    .id(WorkspaceLiveMarkdownPreview.presentationID(for: revision))
            } else if followsEdits {
                previewPlaceholder(language: language, text: language.title(
                    "表示する原稿がありません。", "No manuscript to show.", "ひょうじするげんこうがありません。"
                ), canRefresh: false)
            } else if let snapshot = current, let revision {
                WorkspaceMarkdownPaneBody(snapshot: snapshot, revision: revision, session: session, language: language,
                                          textSize: previewTextSize,
                                          preservesSoftBreaks: session.writingOptions.previewSoftBreaks,
                                          readerPosition: $readerPosition)
                    .id(snapshot.id)
            } else {
                let emptyText = state.needsRefresh || state.snapshot != nil
                    ? language.title("原稿が変わりました。「更新」で確定原稿を表示します。",
                                     "The manuscript changed. Choose Refresh to preview the committed text.",
                                     "げんこうがかわりました。「こうしん」でかくていしたげんこうをひょうじします。")
                    : language.title("「更新」で選択中の確定原稿を表示します。",
                                     "Choose Refresh to preview the selected manuscript’s committed text.",
                                     "「こうしん」で、えらんだげんこうのかくていしたほんぶんをひょうじします。")
                previewPlaceholder(language: language, text: emptyText, canRefresh: canOfferAction)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(language.title("Markdownプレビュー", "Markdown Preview", "Markdownぷれびゅー"))
    }

    private func refreshInitialPreviewIfNeeded() {
        guard !followsEdits, session.paneComparisonReport == nil,
              let revision = session.markdownPreviewRevision,
              state.currentSnapshot(in: session) == nil,
              session.canOfferMarkdownPaneAction(for: revision) else { return }
        state.refresh(for: revision, in: session)
    }

    private func previewPlaceholder(language: WorkspaceMenuLanguage, text: String, canRefresh: Bool) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "doc.text")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(theme.faintText)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(theme.mutedText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
                .fixedSize(horizontal: false, vertical: true)
            if canRefresh, let revision = session.markdownPreviewRevision {
                HazakuraToolbarButton(title: language.title("更新", "Refresh", "こうしん"), systemImage: "arrow.clockwise") {
                    state.refresh(for: revision, in: session)
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.paper)
        .accessibilityElement(children: .contain)
    }
}
