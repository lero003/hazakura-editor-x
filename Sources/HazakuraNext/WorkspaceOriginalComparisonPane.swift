import HazakuraNextCore
import SwiftUI

struct WorkspaceOriginalComparisonPane: View {
    let report: WorkspaceSession.ComparisonReport
    let session: WorkspaceSession
    @Environment(\.hazakuraTheme) private var theme
    @State private var mode: Mode = .lines

    private enum Mode: Hashable { case lines, summary }

    var body: some View {
        let language = report.language
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(language.originalComparisonHeading)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(theme.text)
                        .accessibilityAddTraits(.isHeader)
                    Text(language.title("比較時点の読み取り専用表示", "Read-only comparison snapshot",
                                        "くらべたときのよみとりせんようひょうじ"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(theme.faintText)
                }
                Spacer(minLength: 4)
                HazakuraIconButton(systemImage: "xmark", label: language.title("比較を閉じる", "Close Comparison",
                                                                                "くらべるがめんをとじる"),
                                   help: language.title("比較を閉じてMarkdownプレビューに戻る",
                                                        "Close the comparison and return to Markdown preview.",
                                                        "くらべるがめんをとじて、Markdown のぷれびゅーにもどります。"),
                                   isDisabled: !session.canOfferTabBarActions) {
                    session.dismissPaneComparison(report.id)
                }
            }
            if report.comparison.diskStatus == .differentIdentity {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.warning)
                        .accessibilityHidden(true)
                    Text(language.title("選んだファイルは原本と識別情報が異なります。",
                                        "The selected file has a different identity from the original.",
                                        "えらんだふぁいるは、もとのふぁいるとしきべつじょうほうがちがいます。"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Picker(language.title("比較の表示方法", "Comparison View", "くらべかた"), selection: $mode) {
                Text(language.title("行の差分", "Line Diff", "ぎょうのちがい")).tag(Mode.lines)
                Text(language.title("バイト比較", "Bytes", "ばいとのちがい")).tag(Mode.summary)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Rectangle().fill(theme.border).frame(height: 1)
            switch mode {
            case .lines:
                ComparisonLineDiffPane(comparison: report.comparison, compact: true,
                                       initialPair: report.initialPaneDiffPair, language: language)
            case .summary:
                ScrollView { OriginalComparisonSummary(comparison: report.comparison, language: language) }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
