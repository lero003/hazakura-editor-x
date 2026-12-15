import AppKit
import HazakuraNextCore
import SwiftUI

/// One selection per rendered snapshot. Lazy rows supply geometry, never the
/// clipboard contents, so scrolling a selected paragraph away cannot omit it.
@MainActor
final class PreviewTextSelection {
    struct Position: Equatable {
        let block: Int
        let offset: Int
    }

    private let blocks: [MarkdownPreview.Block]
    fileprivate let rows = NSHashTable<PreviewProseView>.weakObjects()
    private var anchor: Position?
    private var end: Position?
    private var firstBlock = 0
    private var lastBlock = 0

    init(_ result: MarkdownPreview.Result) {
        if case .rendered(let blocks) = result { self.blocks = blocks }
        else { blocks = [] }
    }

    func begin(at position: Position?, extending: Bool = false) {
        if extending, anchor != nil, let position {
            extend(to: position)
            return
        }
        if let position, !blocks.indices.contains(position.block) { return }
        anchor = position
        end = position
        // Don't skip over an independently selectable table, image or code card.
        if let position {
            firstBlock = position.block
            lastBlock = position.block
            while firstBlock > 0, blocks[firstBlock - 1].isSelectableProse { firstBlock -= 1 }
            while lastBlock + 1 < blocks.count, blocks[lastBlock + 1].isSelectableProse { lastBlock += 1 }
        }
        refresh()
    }

    private var startPosition: Position { Position(block: firstBlock, offset: 0) }
    private var endPosition: Position {
        Position(block: lastBlock, offset: blocks[lastBlock].runs.reduce(0) { $0 + $1.text.utf16.count })
    }

    func extend(to position: Position) {
        guard anchor != nil else { return }
        let target: Position
        if position.block < firstBlock { target = startPosition }
        else if position.block > lastBlock { target = endPosition }
        else { target = position }
        guard target != end else { return }
        end = target
        refresh()
    }

    private func refresh() {
        for row in rows.allObjects { row.updateSelection() }
    }

    func range(in block: Int, length: Int) -> NSRange {
        guard let anchor, let end else { return NSRange() }
        let (first, last) = (anchor.block, anchor.offset) <= (end.block, end.offset) ? (anchor, end) : (end, anchor)
        guard (first.block...last.block).contains(block) else { return NSRange() }
        let start = block == first.block ? min(first.offset, length) : 0
        let stop = block == last.block ? min(last.offset, length) : length
        return NSRange(location: start, length: stop - start)
    }

    var hasSelection: Bool {
        guard let anchor, let end else { return false }
        if anchor.block == end.block { return anchor.offset != end.offset }
        let (first, last) = anchor.block < end.block ? (anchor, end) : (end, anchor)
        return last.offset > 0 || last.block > first.block + 1 ||
            first.offset < blocks[first.block].runs.reduce(0) { $0 + $1.text.utf16.count }
    }

    var selectAllIsLimited: Bool {
        guard anchor != nil else { return false }
        return blocks[..<firstBlock].contains { !$0.isHiddenInWorkspacePane }
            || blocks[(lastBlock + 1)...].contains { !$0.isHiddenInWorkspacePane }
    }

    func selectAll() {
        guard anchor != nil else { return }
        anchor = startPosition
        end = endPosition
        refresh()
    }

    func selectedText() -> String {
        guard let anchor, let end else { return "" }
        let indices = min(anchor.block, end.block)...max(anchor.block, end.block)
        return indices.compactMap { index -> String? in
            let block = blocks[index]
            let text = block.runs.map(\.text).joined()
            guard let span = Range(range(in: index, length: text.utf16.count), in: text), !span.isEmpty else { return nil }
            return String(text[span])
        }.joined(separator: "\n\n")
    }

    var searchSeed: PreviewFind.Seed? {
        guard let anchor, let end, anchor.block == end.block,
              abs(anchor.offset - end.offset) <= SourceSearch.inputByteLimit else { return nil }
        let query = selectedText()
        guard SourceSearch.canSearch(query), !query.contains(where: \.isNewline) else { return nil }
        return PreviewFind.Seed(query: query, block: anchor.block, offset: min(anchor.offset, end.offset))
    }

    func write(to pasteboard: NSPasteboard) {
        let text = selectedText()
        guard !text.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    func extend(at point: NSPoint, in window: NSWindow) {
        // Treat a gap as the end of the preceding paragraph, even if the
        // pointer strays horizontally past the edge of the text column.
        let visible = rows.allObjects.filter { $0.window === window && $0.visibleRect.intersects($0.bounds) }
        let rowsAbove = visible.filter { $0.convert(point, from: nil).y >= 0 }
        guard let row = rowsAbove.max(by: { $0.index < $1.index }) ?? visible.min(by: { $0.index < $1.index }) else { return }
        extend(to: row.position(at: point))
    }
}

extension MarkdownPreview.Block {
    var isSelectableProse: Bool {
        guard !isHiddenInWorkspacePane, paneHTML == nil, runs.first?.imageDestination == nil,
              runs.first?.siblingImage == nil else { return false }
        switch kind {
        case .heading, .paragraph: return true
        default: return false
        }
    }
}

extension EnvironmentValues {
    @Entry var previewTextSelection: PreviewTextSelection?
}

struct PreviewProse: NSViewRepresentable {
    let text: AttributedString
    let ink: Color
    let spacing: CGFloat
    let selection: PreviewTextSelection
    let index: Int
    let openLink: ((URL) -> Void)?

    func makeNSView(context: Context) -> PreviewProseView {
        let view = PreviewProseView(frame: .zero)
        view.isEditable = false
        view.drawsBackground = false
        view.isVerticallyResizable = false
        view.textContainer?.lineFragmentPadding = 0
        view.linkTextAttributes = [:]
        return view
    }

    func updateNSView(_ view: PreviewProseView, context: Context) {
        let changed = view.selection !== selection || view.index != index
        if view.selection !== selection {
            view.selection?.rows.remove(view)
            view.selection = selection
            selection.rows.add(view)
        }
        view.index = index
        view.openLink = openLink
        let style = NSMutableParagraphStyle()
        style.lineSpacing = spacing
        let result = NSMutableAttributedString()
        for run in text.runs {
            var attributes: [NSAttributedString.Key: Any] = [
                .paragraphStyle: style, .foregroundColor: NSColor(run.swiftUI.foregroundColor ?? ink)
            ]
            if let font = run.swiftUI.font {
                attributes[.font] = font.resolve(in: context.environment.fontResolutionContext).ctFont as NSFont
            }
            if let background = run.swiftUI.backgroundColor { attributes[.backgroundColor] = NSColor(background) }
            if run.swiftUI.strikethroughStyle != nil { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link {
                attributes[.link] = link
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            result.append(NSAttributedString(string: String(text.characters[run.range]), attributes: attributes))
        }
        if let storage = view.textStorage, !storage.isEqual(to: result) {
            view.clearHighlight()
            storage.setAttributedString(result)
            view.updateSelection()
        } else if changed {
            view.updateSelection()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PreviewProseView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0,
              let container = nsView.textContainer, let layout = nsView.layoutManager else { return nil }
        container.containerSize = CGSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        // TextKit includes leading on both sides of the glyphs. Subtracting a
        // full line spacing here clips emoji and descenders on the last line.
        let height = layout.usedRect(for: container).height - spacing / 2
        return CGSize(width: width, height: max(1, ceil(height)))
    }
}

final class PreviewProseView: NSTextView {
    var index = 0
    var selection: PreviewTextSelection?
    var openLink: ((URL) -> Void)?
    private var highlight = NSRange()

    func position(at point: NSPoint) -> PreviewTextSelection.Position {
        let local = convert(point, from: nil)
        let length = textStorage?.length ?? 0
        let offset = local.y < 0 ? 0 : local.y >= bounds.height ? length : characterIndexForInsertion(at: local)
        return .init(block: index, offset: min(offset, length))
    }

    func updateSelection() {
        guard let selection else { return }
        let range = selection.range(in: index, length: textStorage?.length ?? 0)
        guard range != highlight else { return }
        // A drag usually changes just one edge. Invalidating the entire
        // selected paragraph at every mouse move is costly on long lines.
        if range.location == highlight.location {
            updateEdge(from: NSMaxRange(highlight), to: NSMaxRange(range), growsRight: true)
        } else if NSMaxRange(range) == NSMaxRange(highlight) {
            updateEdge(from: highlight.location, to: range.location, growsRight: false)
        } else {
            clearHighlight()
            if range.length > 0 { addHighlight(range) }
        }
        highlight = range
    }

    private func updateEdge(from old: Int, to new: Int, growsRight: Bool) {
        let delta = NSRange(location: min(old, new), length: abs(old - new))
        if (new > old) == growsRight { addHighlight(delta) }
        else { layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: delta) }
    }

    private func addHighlight(_ range: NSRange) {
        layoutManager?.addTemporaryAttribute(.backgroundColor, value: NSColor.selectedTextBackgroundColor, forCharacterRange: range)
    }

    func clearHighlight() {
        if highlight.length > 0 {
            layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: highlight)
        }
        highlight = NSRange()
    }

    func activateLink(at location: NSPoint) {
        guard let layout = layoutManager, let container = textContainer else { return }
        let point = convert(location, from: nil)
        let glyph = layout.glyphIndex(for: point, in: container)
        guard glyph < layout.numberOfGlyphs,
              layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(point),
              let url = textStorage?.attribute(.link, at: layout.characterIndexForGlyph(at: glyph), effectiveRange: nil) as? URL
        else { return }
        openLink?(url)
    }

    override func clicked(onLink link: Any, at charIndex: Int) {
        if let url = link as? URL { openLink?(url) }
    }
}

/// A lazy row can leave the view hierarchy mid-drag. Keep mouse tracking
/// and the Copy responder on the document for the entire gesture.
struct PreviewSelectionSurface: NSViewRepresentable {
    let selection: PreviewTextSelection
    let session: WorkspaceSession
    let revision: WorkspaceSession.MarkdownPreviewRevision
    let language: WorkspaceMenuLanguage
    let edit: (Int) -> Void

    func makeNSView(context: Context) -> PreviewSelectionView { PreviewSelectionView() }

    func updateNSView(_ view: PreviewSelectionView, context: Context) {
        if view.surface?.selection !== selection { view.pressedRow = nil }
        view.surface = self
    }
}

final class PreviewSelectionView: NSView, NSMenuItemValidation {
    fileprivate var surface: PreviewSelectionSurface?
    private var selection: PreviewTextSelection? { surface?.selection }
    private var isCurrent: Bool {
        guard let surface, let window, surface.session.window === window,
              surface.session.paneComparisonReport == nil else { return false }
        return surface.session.markdownPreviewRevision == surface.revision
    }

    func searchSeed(in session: WorkspaceSession) -> PreviewFind.Seed? {
        guard isCurrent, surface?.session === session else { return nil }
        return selection?.searchSeed
    }

    // Count the same graphemes and paragraph separators as Copy, once on
    // release rather than joining the whole selection on every mouse move.
    private func publishCount(limitedToSection: Bool = false) {
        guard isCurrent, let surface else { return }
        let count = surface.selection.selectedText().count
        surface.session.previewSelectionCount = count > 0 ? (surface.revision, count, limitedToSection) : nil
    }

    fileprivate weak var pressedRow: PreviewProseView?

    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private func row(at location: NSPoint) -> PreviewProseView? {
        selection?.rows.allObjects.first {
            $0.window === window && $0.bounds.contains($0.convert(location, from: nil))
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Leave scrolling, link cursors and non-prose controls to their native views.
        guard let event = NSApp.currentEvent, event.type == .leftMouseDown || event.type == .rightMouseDown,
              let superview, row(at: superview.convert(point, to: nil)) != nil else { return nil }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        guard isCurrent, let surface, let row = row(at: event.locationInWindow),
              window?.makeFirstResponder(self) == true else { return }
        surface.session.previewWasLastActive = true
        surface.session.previewSelectionCount = nil
        let extending = event.modifierFlags.contains(.shift)
        pressedRow = extending ? nil : row
        selection?.begin(at: row.position(at: event.locationInWindow), extending: extending)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window else { return }
        pressedRow = nil
        autoscroll(with: event)
        selection?.extend(at: event.locationInWindow, in: window)
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressedRow = nil }
        guard isCurrent else { return }
        if let pressedRow, pressedRow.selection === selection {
            if event.clickCount == 2 { surface?.edit(pressedRow.index) }
            else if event.clickCount == 1 { pressedRow.activateLink(at: event.locationInWindow) }
        } else if let window {
            selection?.extend(at: event.locationInWindow, in: window)
            publishCount()
        }
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        selection?.begin(at: nil)
        if isCurrent { surface?.session.previewSelectionCount = nil }
        return true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard isCurrent, let surface, surface.selection.hasSelection else { return nil }
        let menu = NSMenu()
        let language = surface.language
        menu.addItem(withTitle: language.title("コピー", "Copy", "こぴー"),
                     action: #selector(copy(_:)), keyEquivalent: "c").target = self
        let draft = menu.addItem(withTitle: language.title("選択範囲から新規原稿を作成", "New Draft from Selection", "えらんだぶんからげんこうをつくる"),
                     action: #selector(newDraft(_:)), keyEquivalent: "")
        draft.target = self
        draft.representedObject = surface.selection
        if let row = row(at: event.locationInWindow) {
            let item = menu.addItem(withTitle: language.title("この段落の原文へ", "Go to Source Paragraph", "このだんらくのげんぶんへ"),
                                    action: #selector(reveal(_:)), keyEquivalent: "")
            item.target = self
            item.tag = row.index
            item.representedObject = surface.selection
        }
        return menu
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard isCurrent, let surface else { return false }
        switch menuItem.action {
        case #selector(newDraft(_:)):
            return menuItem.representedObject as? PreviewTextSelection === selection &&
                surface.selection.hasSelection && surface.session.canCreatePreviewDraft(for: surface.revision)
        case #selector(reveal(_:)):
            return menuItem.representedObject as? PreviewTextSelection === selection &&
                surface.session.canOfferMarkdownPaneAction(for: surface.revision)
        case #selector(copy(_:)): return surface.selection.hasSelection
        default: return true
        }
    }

    var selectAllIsLimited: Bool { isCurrent && selection?.selectAllIsLimited == true }

    override func selectAll(_ sender: Any?) {
        guard isCurrent else { return }
        selection?.selectAll()
        publishCount(limitedToSection: selectAllIsLimited)
    }

    @objc func copy(_ sender: Any?) {
        guard isCurrent else { return }
        selection?.write(to: .general)
    }

    @objc private func newDraft(_ sender: NSMenuItem) {
        guard validateMenuItem(sender), let surface else { return }
        surface.session.createPreviewDraft(surface.selection.selectedText(), for: surface.revision)
    }

    @objc private func reveal(_ sender: NSMenuItem) {
        guard validateMenuItem(sender) else { return }
        surface?.edit(sender.tag)
    }
}
