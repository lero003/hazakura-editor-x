import HazakuraNextCore
import SwiftUI

struct WorkspacePaneLayout {
    static let dividerWidth: CGFloat = 8
    private static let minimumEditorWidth: CGFloat = 360
    private static let twoPaneMinimumWidth: CGFloat = 640
    private static let threePaneMinimumWidth: CGFloat = 800
    private static let documentsBounds: ClosedRange<CGFloat> = 144...320
    private static let previewBounds: ClosedRange<CGFloat> = 220...1200

    let sidebarWidth: CGFloat?
    /// Whether the preview fits regardless of its visibility preference.
    let canShowPreview: Bool
    let previewWidth: CGFloat?
    let editorWidth: CGFloat
    private let documentsMaximum: CGFloat
    private let previewMaximum: CGFloat

    init(width: CGFloat, showsDocuments: Bool = true, showsPreview: Bool = true,
         isPreviewOnly: Bool = false, preferredWidths: [WorkspaceSession.SidePane: CGFloat] = [:]) {
        let width = width.isFinite ? max(0, width) : 0
        let showsDocuments = showsDocuments && width >= Self.twoPaneMinimumWidth
        if isPreviewOnly {
            let documents = showsDocuments
                ? Self.clamp(preferredWidths[.documents] ?? min(256, width * 0.20), to: Self.documentsBounds) : 0
            let dividerSpace = showsDocuments ? Self.dividerWidth : 0
            let extra = max(0, width - dividerSpace - (showsDocuments ? Self.documentsBounds.lowerBound : 0))
            let documentsCapacity = showsDocuments ? Self.documentsBounds.upperBound - Self.documentsBounds.lowerBound : 0
            documentsMaximum = (showsDocuments ? Self.documentsBounds.lowerBound : 0) + min(documentsCapacity, extra)
            previewMaximum = Self.previewBounds.upperBound
            let actualDocuments = min(documents, documentsMaximum)
            sidebarWidth = showsDocuments ? actualDocuments : nil
            canShowPreview = true
            editorWidth = 0
            previewWidth = max(0, width - dividerSpace - actualDocuments)
            return
        }
        // Give the document list priority when both panes are requested. If it
        // is closed, the preview can use the same space as a single side pane.
        let previewMinimum = showsDocuments ? Self.threePaneMinimumWidth : Self.twoPaneMinimumWidth
        canShowPreview = width >= previewMinimum
        let showsPreview = canShowPreview && showsPreview
        let documents = showsDocuments
            ? Self.clamp(preferredWidths[.documents] ?? min(256, width * 0.20), to: Self.documentsBounds) : 0
        let preview = showsPreview
            ? Self.clamp(preferredWidths[.preview] ?? min(480, width * 0.375), to: Self.previewBounds) : 0
        let documentsMin = showsDocuments ? Self.documentsBounds.lowerBound : 0
        let previewMin = showsPreview ? Self.previewBounds.lowerBound : 0
        let dividers = (showsDocuments ? Self.dividerWidth : 0) + (showsPreview ? Self.dividerWidth : 0)
        let extra = max(0, width - dividers - Self.minimumEditorWidth - documentsMin - previewMin)
        let documentsCapacity = showsDocuments ? Self.documentsBounds.upperBound - documentsMin : 0
        let previewCapacity = showsPreview ? Self.previewBounds.upperBound - previewMin : 0
        // Split the flexible space so dragging one divider cannot move the other
        // pane's width. Redistribute any share above the other pane's hard cap.
        documentsMaximum = documentsMin + min(documentsCapacity, max(extra / 2, extra - previewCapacity))
        previewMaximum = previewMin + min(previewCapacity, max(extra / 2, extra - documentsCapacity))
        let actualDocuments = min(documents, documentsMaximum)
        let actualPreview = min(preview, previewMaximum)
        sidebarWidth = showsDocuments ? actualDocuments : nil
        previewWidth = showsPreview ? actualPreview : nil
        editorWidth = width - dividers - actualDocuments - actualPreview
    }

    func width(for pane: WorkspaceSession.SidePane) -> CGFloat? {
        pane == .documents ? sidebarWidth : previewWidth
    }

    /// Adjust just one visible pane, using the room left by the current layout.
    func resizedWidth(for pane: WorkspaceSession.SidePane, proposed: CGFloat) -> CGFloat? {
        guard proposed.isFinite, width(for: pane) != nil else { return nil }
        let bounds = pane == .documents ? Self.documentsBounds : Self.previewBounds
        let maximum = pane == .documents ? documentsMaximum : previewMaximum
        return Self.clamp(proposed, to: bounds.lowerBound...maximum)
    }

    private static func clamp(_ width: CGFloat, to bounds: ClosedRange<CGFloat>) -> CGFloat {
        min(bounds.upperBound, max(bounds.lowerBound, width))
    }
}

struct WorkspacePaneDivider: View {
    let pane: WorkspaceSession.SidePane
    let width: CGFloat
    let workspaceWidth: CGFloat
    let session: WorkspaceSession
    @Environment(\.hazakuraTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isFocused: Bool
    @State private var isHovered = false
    @State private var pointerFocused = false
    @GestureState private var isDragging = false
    @State private var dragOrigin: DragOrigin?

    private enum DragOrigin {
        case active(width: CGFloat, workspaceWidth: CGFloat)
        case refused
    }

    private var direction: CGFloat { pane == .documents ? 1 : -1 }
    var body: some View {
        let language = session.savedMenuLanguage
        let label = pane == .documents
            ? language.title("原稿一覧の幅", "Manuscript List Width", "げんこういちらんのはば")
            : language.title("プレビューの幅", "Preview Width", "ぷれびゅーのはば")
        let help = pane == .documents
            ? language.title("ドラッグまたは左右キーで\(label)を調整",
                             "Drag or use the Left and Right Arrow keys to adjust the manuscript list width.",
                             "どらっぐするか、ひだり・みぎきーでげんこういちらんのはばをかえます。")
            : language.title("ドラッグまたは左右キーで\(label)を調整",
                             "Drag or use the Left and Right Arrow keys to adjust the preview width.",
                             "どらっぐするか、ひだり・みぎきーでぷれびゅーのはばをかえます。")
        let points = Int(width.rounded())
        Color.clear
            .frame(width: WorkspacePaneLayout.dividerWidth)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .pointerStyle(.columnResize)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .updating($isDragging) { _, active, _ in active = true }
                    .onChanged { value in
                        pointerFocused = true
                        if dragOrigin == nil { dragOrigin = .active(width: width, workspaceWidth: workspaceWidth) }
                        if abs(value.translation.width) >= 2 {
                            resizeByDragging(value.translation.width)
                        }
                    }
                    .onEnded { value in
                        if abs(value.translation.width) >= 2 { resizeByDragging(value.translation.width) }
                        dragOrigin = nil
                    }
            )
            .onChange(of: isDragging) { if !isDragging { dragOrigin = nil } }
            .onHover { isHovered = $0 }
            .focusable(interactions: .edit)
            .focused($isFocused)
            .focusEffectDisabled()
            .onChange(of: isFocused) { _, focused in
                if !focused { pointerFocused = false }
            }
            .overlay {
                if isDragging || isHovered {
                    Capsule()
                        .fill(isDragging ? theme.accent : theme.borderStrong)
                        .frame(width: 3, height: 36)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isDragging || isHovered)
                }
                if isFocused && !pointerFocused {
                    Circle().fill(theme.accentStrong).frame(width: 6, height: 6)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
                pointerFocused = false
                let movement: CGFloat = press.key == .leftArrow ? -16 : 16
                adjustWidth(by: direction * movement)
                return .handled
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityValue(language.title("\(points) ポイント", "\(points) points", "\(points) ぽいんと"))
            .accessibilityAdjustableAction { adjustment in
                switch adjustment {
                case .increment: adjustWidth(by: 16)
                case .decrement: adjustWidth(by: -16)
                @unknown default: break
                }
            }
            .help(help)
            .workspaceControlDisabled(!session.canOfferTabBarActions)
    }

    private func adjustWidth(by delta: CGFloat) {
        guard let current = session.workspacePaneLayout(width: workspaceWidth).width(for: pane) else { return }
        session.resizeSidePane(pane, to: current + delta, workspaceWidth: workspaceWidth)
    }

    private func resizeByDragging(_ offset: CGFloat) {
        guard case let .active(start, viewport) = dragOrigin else { return }
        guard viewport == workspaceWidth,
              session.resizeSidePane(pane, to: start + direction * offset, workspaceWidth: viewport) else {
            dragOrigin = .refused
            return
        }
    }
}
