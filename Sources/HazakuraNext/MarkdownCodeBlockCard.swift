import CoreGraphics
import HazakuraNextCore
import HazakuraNextEditor
import SwiftUI

struct MarkdownCodeBlockCard: View {
    let text: String
    let font: Font
    let accessibilityText: String
    let copyLabel: String
    let copiedLabel: String
    var highlightedText: AttributedString?
    @Environment(\.hazakuraTheme) private var theme
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        Text(highlightedText ?? AttributedString(text))
            .font(font)
            .foregroundStyle(theme.codeText)
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.codeBackground, in: .rect(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(theme.borderStrong.opacity(0.35), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .topTrailing) {
                if hovering || copied {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        copied = true
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(copied ? theme.accentStrong : theme.codeText.opacity(0.82))
                            .frame(width: 24, height: 24)
                            .background(theme.codeBackground.opacity(0.9), in: .rect(cornerRadius: 5))
                            .overlay {
                                RoundedRectangle(cornerRadius: 5)
                                    .strokeBorder(theme.borderStrong.opacity(0.4), lineWidth: 1)
                                    .allowsHitTesting(false)
                            }
                    }
                    .buttonStyle(.plain)
                    .padding(7)
                    .help(copied ? copiedLabel : copyLabel)
                    .accessibilityLabel(copied ? copiedLabel : copyLabel)
                    .task(id: copied) {
                        guard copied else { return }
                        do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
                        copied = false
                    }
                }
            }
            .onHover { hovering = $0 }
            .accessibilityLabel(Text(verbatim: accessibilityText))
    }
}
