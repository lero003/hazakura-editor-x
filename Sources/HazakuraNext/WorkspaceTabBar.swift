import AppKit
import HazakuraNextCore
import HazakuraNextEditor
import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceTabBar: View {
    let session: WorkspaceSession
    @Environment(\.hazakuraTheme) private var theme

    private struct ScrollingTabStrip<TabButton: View, NewTabButton: View>: View {
        let session: WorkspaceSession
        let accent: Color
        let tabButton: (ScratchTabs.Tab) -> TabButton
        let newTabButton: NewTabButton

        @Namespace private var viewportSpace
        @State private var viewport: CGSize = .zero
        @State private var tabFrames: [UUID: CGRect] = [:]
        @GestureState private var drag: TabDrag?

        private struct TabDrag {
            let id: UUID
            let location: CGPoint
        }

        private struct Reveal: Equatable {
            let selectedID: UUID?
            let orderedIDs: [UUID]
        }

        var body: some View {
            let tabs = session.tabs.tabs
            let reveal = Reveal(selectedID: session.tabs.selectedID, orderedIDs: tabs.map(\.id))
            let canReorder = session.canReorderTabs
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 2) {
                        ForEach(tabs) { tab in
                            tabButton(tab)
                                .highPriorityGesture(reorderGesture(for: tab.id), isEnabled: canReorder)
                                .onGeometryChange(for: CGRect.self) { [viewportSpace] in
                                    $0.frame(in: .named(viewportSpace))
                                } action: {
                                    tabFrames[tab.id] = $0
                                }
                                .id(tab.id)
                        }
                        newTabButton
                    }
                    .padding(.trailing, 6)
                }
                .scrollIndicators(.hidden)
                .coordinateSpace(.named(viewportSpace))
                .onGeometryChange(for: CGSize.self) { $0.size } action: { viewport = $0 }
                .overlay {
                    if canReorder, let drag, let target = dropTarget(for: drag) {
                        Capsule()
                            .fill(accent)
                            .frame(width: 2, height: target.frame.height - 6)
                            .position(x: min(max(target.after ? target.frame.maxX : target.frame.minX, 1), viewport.width - 1),
                                      y: target.frame.midY)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .onChange(of: reveal, initial: true) { _, current in
                    tabFrames = tabFrames.filter { current.orderedIDs.contains($0.key) }
                    // Reveal only as far as necessary without moving editor focus or scroll.
                    if let id = current.selectedID { proxy.scrollTo(id) }
                }
            }
        }

        private func reorderGesture(for id: UUID) -> some Gesture {
            DragGesture(minimumDistance: 8, coordinateSpace: .named(viewportSpace))
                .updating($drag) { value, drag, _ in
                    drag = TabDrag(id: id, location: value.location)
                }
                .onEnded { value in
                    guard session.canReorderTabs, session.window?.isKeyWindow == true,
                          let target = dropTarget(for: TabDrag(id: id, location: value.location)) else { return }
                    session.moveTab(id, relativeTo: target.id, after: target.after)
                }
        }

        private func dropTarget(for drag: TabDrag) -> (id: UUID, frame: CGRect, after: Bool)? {
            // Frames may extend outside a horizontally scrolled viewport.
            guard CGRect(origin: .zero, size: viewport).contains(drag.location) else { return nil }
            for tab in session.tabs.tabs where tab.id != drag.id {
                if let frame = tabFrames[tab.id], frame.contains(drag.location) {
                    return (tab.id, frame, drag.location.x >= frame.midX)
                }
            }
            return nil
        }
    }

    private var scrollingTabStrip: some View {
        ScrollingTabStrip(session: session, accent: theme.accent, tabButton: tabButton(for:), newTabButton: newTabButton)
    }

    var body: some View {
        HStack(spacing: 6) {
            scrollingTabStrip

            if session.tabs.selectedTab?.isReadOnly == true {
                HazakuraIconButton(systemImage: "doc.on.doc", label: session.savedMenuLanguage.interfaceText("編集用コピーを開く"),
                                   isDisabled: !session.tabs.canCreateTab) {
                    session.makeEditableCopy()
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .workspaceControlDisabled(!session.canOfferTabBarActions)
    }

    private var newTabButton: some View {
        let language = session.savedMenuLanguage
        let title = language.title("新規原稿", "New Draft", "あたらしいげんこう")
        return WorkspaceNewTabButton(title: title, isDisabled: !session.canAddTab) {
            session.newTab()
        }
        .help(language.title("新しい原稿をタブで開く（⌘N / ⌘T）", "Open a new draft in a tab (⌘N / ⌘T)",
                             "あたらしいげんこうをたぶでひらく（⌘N / ⌘T）"))
    }

    @Environment(\.colorSchemeContrast) private var tabContrast

    private func tabButton(for tab: ScratchTabs.Tab) -> some View {
        let isSelected = session.tabs.selectedID == tab.id
        let language = session.savedMenuLanguage
        let title = session.tabDisplayTitle(for: tab, in: language)
        let closeTitle = language.title("「\(title)」を閉じる", "Close \(title)", "「\(title)」をとじる")
        return WorkspaceTabButton(
            title: title,
            accessibilityLabel: WorkspaceSession.tabAccessibilityLabel(for: tab, title: title, in: language),
            closeTitle: closeTitle,
            isSelected: isSelected,
            isReadOnly: tab.isReadOnly,
            isDirty: tab.isDirty,
            increasedContrast: tabContrast == .increased,
            canClose: session.canRequestTabClose,
            onSelect: { session.selectTab(tab.id) },
            onClose: { session.requestTabClose(tab.id) }
        )
        .contextMenu {
            CopyFilePathAction(path: session.fullPath(for: tab.id), language: language)
        }
    }
}

private struct WorkspaceNewTabButton: View {
    let title: String
    let isDisabled: Bool
    let action: () -> Void
    @Environment(\.hazakuraTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: "plus")
                .labelStyle(.iconOnly)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 28, height: 26)
                .foregroundStyle(hovering ? theme.text : theme.mutedText)
                .background(hovering ? theme.hover : .clear, in: .rect(cornerRadius: 6))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
        .workspaceControlDisabled(isDisabled)
    }
}

private struct WorkspaceTabButton: View {
    let title: String
    let accessibilityLabel: String
    let closeTitle: String
    let isSelected: Bool
    let isReadOnly: Bool
    let isDirty: Bool
    let increasedContrast: Bool
    let canClose: Bool
    let onSelect: () -> Void
    let onClose: () -> Void
    @Environment(\.hazakuraTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onSelect) {
                HStack(spacing: 6) {
                    Image(systemName: isReadOnly ? "lock" : "doc.text")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(isSelected ? theme.accent : theme.faintText)
                        .accessibilityHidden(true)
                    Text(verbatim: title)
                        .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                        .foregroundStyle(isSelected ? theme.text : theme.mutedText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if isDirty {
                        Circle()
                            .fill(theme.accent)
                            .frame(width: 4.5, height: 4.5)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.leading, 9)
                .padding(.trailing, 5)
                .frame(maxWidth: 220, minHeight: 26)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            .accessibilityLabel(Text(verbatim: accessibilityLabel))
            .help(title)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(theme.mutedText)
                    .opacity(isSelected || hovering ? 0.92 : 0.45)
                    .frame(width: 22, height: 26)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(closeTitle)
            .help(closeTitle)
            .workspaceControlDisabled(!canClose)
        }
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 7)
                    .fill(theme.paper)
                    .overlay {
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(increasedContrast ? theme.borderStrong : theme.border, lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                    .overlay(alignment: .bottom) {
                        Capsule()
                            .fill(theme.accent.opacity(0.45))
                            .frame(height: 1.5)
                            .padding(.horizontal, 14)
                            .padding(.bottom, 1)
                            .allowsHitTesting(false)
                    }
                    .shadow(color: Color.black.opacity(theme.colorScheme == .dark ? 0.2 : 0.05), radius: 2, y: 1)
            } else if hovering {
                RoundedRectangle(cornerRadius: 7)
                    .fill(theme.hover)
            }
        }
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
    }
}
