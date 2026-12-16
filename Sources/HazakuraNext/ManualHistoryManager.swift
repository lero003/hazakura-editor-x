import HazakuraNextCore
import SwiftUI

/// An explicit, cross-document view. No file paths, file access or restoration
/// commands are needed here. Excerpts are opt-in on every presentation.
@MainActor
struct ManualHistoryManager: View {
    let store: SavedVersionHistoryStore
    let language: WorkspaceMenuLanguage
    @Environment(\.dismiss) private var dismiss
    @Environment(\.hazakuraTheme) private var theme

    private typealias Version = SavedVersionHistory.ManagedVersion
    private struct Operation {
        let id = UUID()
        var removal: Version?
    }

    @State private var operation: Operation? = Operation()
    @State private var versions: [Version]?
    @State private var showsExcerpts = false
    @State private var confirming: Version?
    @State private var notice: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(language.title("手動で記録した履歴", "Manual Versions", "しゅどうで きろくした りれき"))
                .font(.headline)
            Text(language.title(
                "このMacの記録を新しい順に表示します。原稿と記録の番号はこの一覧だけで使います。",
                "Newest first. Draft and version numbers apply only to this list on this Mac.",
                "このMacの きろくを あたらしい じゅんに ならべます。ばんごうは この いちらんだけで つかいます。"))
                .font(.callout).foregroundStyle(theme.mutedText)
            if let versions {
                HStack {
                    Text(usage(versions)).monospacedDigit()
                    Spacer()
                    Toggle(language.title("冒頭を表示", "Show excerpts", "ぼうとうを ひょうじ"), isOn: $showsExcerpts)
                }
                List(versions) { version in row(version) }
                    .overlay {
                        if versions.isEmpty {
                            Text(language.title("記録はありません。", "No manual versions.", "きろくは ありません。"))
                        }
                    }
                    .disabled(operation != nil)
            } else {
                Spacer()
            }
            if let notice { Text(notice).font(.callout).foregroundStyle(theme.mutedText) }
            HStack {
                Button(language.title("再読み込み", "Reload", "よみなおす")) { operation = Operation() }
                    .disabled(operation != nil)
                if operation != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button(language.title("閉じる", "Close", "とじる")) { dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(operation?.removal != nil)
            }
        }
        .padding(20)
        .frame(width: 560, height: 430)
        .foregroundStyle(theme.text)
        .background(theme.paper)
        .interactiveDismissDisabled(operation?.removal != nil)
        .alert(language.title("この記録を削除しますか？", "Delete This Version?", "この きろくを けしますか？"),
               isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
               presenting: confirming) { version in
            Button(language.title("キャンセル", "Cancel", "とりけし"), role: .cancel) {}
                .keyboardShortcut(.defaultAction)
            Button(language.title("削除", "Delete", "さくじょ"), role: .destructive) {
                operation = Operation(removal: version)
            }
        } message: { version in
            Text(label(version) + "\n" + language.title(
                "選んだ1件を履歴から削除します。取り消せません。原本、自動バックアップ、復旧用の下書きは残ります。",
                "Only this record will be deleted. This cannot be undone. Originals, automatic backups and recovery drafts are kept.",
                "この きろくだけ けします。とりけせません。げんぽん、じどうばっくあっぷ、ふっきゅうの したがきは のこります。"))
        }
        .task(id: operation?.id) { [operation] in
            if let operation { await run(operation) }
        }
    }

    private func usage(_ versions: [Version]) -> String {
        let bytes = versions.reduce(0) { $0 + $1.byteCount }
        return "\(versions.count) / \(SavedVersionHistory.maximumEntries)  ·  \(bytes.formatted()) / \(SavedVersionHistory.maximumTotalSourceBytes.formatted()) B"
    }

    private func label(_ version: Version) -> String {
        let date = version.recordedAt.formatted(date: .abbreviated, time: .standard)
        let title = language.title("原稿 \(version.group)・記録 \(version.number)",
                                   "Draft \(version.group) · Version \(version.number)",
                                   "げんこう \(version.group)・きろく \(version.number)")
        return "\(title)  ·  \(date)  ·  \(version.byteCount.formatted()) B"
    }

    private func row(_ version: Version) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(label(version)).monospacedDigit()
                if showsExcerpts {
                    Text(verbatim: version.excerpt).font(.callout).lineLimit(2).foregroundStyle(theme.mutedText)
                }
            }
            Spacer()
            Button(language.title("削除…", "Delete…", "さくじょ…"), role: .destructive) { confirming = version }
                .buttonStyle(.borderless)
                .accessibilityLabel(language.title("削除", "Delete", "さくじょ") + " " + label(version))
        }
        .padding(.vertical, 4)
    }

    private func run(_ requested: Operation) async {
        func current() -> Bool { !Task.isCancelled && operation?.id == requested.id }
        guard current() else { return }
        defer { if current() { operation = nil } }
        notice = nil
        do {
            if let removal = requested.removal {
                let removed = try await store.removeConfirmedManualVersion(removal)
                guard current() else { return }
                notice = removed
                    ? language.title("1件を削除しました。", "Deleted one version.", "1けん けしました。")
                    : language.title("履歴が変わったため削除せず、一覧を更新しました。", "History changed. Nothing was deleted.",
                                     "りれきが かわったので けさずに よみなおしました。")
            }
            let loaded = try await store.manualInventory()
            if current() { versions = loaded }
        } catch {
            guard current() else { return }
            versions = nil
            notice = language.title("履歴を確認できません。再読み込みしてください。", "Could not verify history. Reload to check the list.",
                                    "りれきを かくにんできません。よみなおしてください。")
        }
    }
}
