import AppKit
import HazakuraNextCore
import HazakuraNextEditor
import SwiftUI
import UniformTypeIdentifiers

struct WorkspacePaneCard: ViewModifier {
    let theme: HazakuraTheme
    var showsTopHighlight = true

    func body(content: Content) -> some View {
        content
            .background(theme.paper)
            .clipShape(.rect(cornerRadius: 11))
            .overlay {
                RoundedRectangle(cornerRadius: 11)
                    .strokeBorder(theme.border, lineWidth: 1)
                    .overlay(alignment: .top) {
                        if showsTopHighlight {
                            RoundedRectangle(cornerRadius: 11)
                                .fill(theme.paperTopHighlight)
                                .frame(height: 1)
                                .padding(.horizontal, 10)
                        }
                    }
                    .allowsHitTesting(false)
            }
            .shadow(color: Color.black.opacity(theme.colorScheme == .dark ? 0.16 : 0.04), radius: 2, y: 1)
            .shadow(color: Color.black.opacity(theme.colorScheme == .dark ? 0.24 : 0.07), radius: 14, y: 5)
    }
}
