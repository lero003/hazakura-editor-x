import AppKit
import HazakuraNextEditor

/// Uses the app's editor factory, but never orders a window on screen or starts the app.
@MainActor
enum TextKitViewportTrial {
    private static let wide = NSSize(width: 900, height: 560)
    private static let narrow = NSSize(width: 550, height: 560)

    static func measure(source: String) -> LayoutProbeCommand.Sample? {
        _ = NSApplication.shared
        return autoreleasepool { measureInWindow(source: source) }
    }

    private static func measureInWindow(source: String) -> LayoutProbeCommand.Sample? {
        let end = NSRange(location: source.utf16.count, length: 0)
        guard end.location > 0 else { return nil }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: wide), styleMask: [.titled],
                              backing: .buffered, defer: true)
        defer { window.contentView = nil }

        let initialStart = ContinuousClock.now
        let scroll = TextKitEditor.makeScrollView(initialText: source, coordinator: nil)
        scroll.scrollerStyle = .overlay
        scroll.frame = NSRect(origin: .zero, size: wide)
        window.contentView = scroll
        scroll.layoutSubtreeIfNeeded()
        guard let textView = scroll.documentView as? NSTextView,
              let layout = textView.textLayoutManager,
              let container = textView.textContainer else { return nil }
        let viewport = layout.textViewportLayoutController
        viewport.layoutViewport()
        let initial = microseconds(since: initialStart)
        guard abs(scroll.contentView.bounds.width - wide.width) < 1,
              let initialRange = viewport.viewportRange, !initialRange.isEmpty,
              initialRange.location.compare(layout.documentRange.location) == .orderedSame else { return nil }
        let wideTextWidth = container.size.width

        let narrowStart = ContinuousClock.now
        window.setContentSize(narrow)
        scroll.layoutSubtreeIfNeeded()
        viewport.layoutViewport()
        let reflow = microseconds(since: narrowStart)
        guard abs(scroll.contentView.bounds.width - narrow.width) < 1,
              container.size.width < wideTextWidth,
              let narrowRange = viewport.viewportRange, !narrowRange.isEmpty,
              narrowRange.location.compare(layout.documentRange.location) == .orderedSame,
              narrowRange.endLocation.compare(initialRange.endLocation) == .orderedAscending else { return nil }

        let oldScrollPosition = scroll.contentView.bounds.minY
        let endStart = ContinuousClock.now
        let terminal = layout.documentRange.endLocation
        guard let last = layout.textContentManager?.location(terminal, offsetBy: -1),
              let terminalRange = NSTextRange(location: last, end: terminal) else { return nil }
        layout.ensureLayout(for: terminalRange)
        guard let fragment = layout.textLayoutFragment(for: last) else { return nil }
        textView.setSelectedRange(end)
        // Use the final fragment's actual geometry instead of relying on an
        // offscreen NSTextView to update the viewport for a zero-width end caret.
        let origin = textView.textContainerOrigin
        let target = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
        textView.scrollToVisible(target)
        let endLayout = microseconds(since: endStart)
        guard textView.selectedRange() == end, scroll.contentView.bounds.minY > oldScrollPosition,
              !fragment.textLineFragments.isEmpty, textView.visibleRect.intersects(target),
              fragment.rangeInElement.endLocation.compare(terminal) == .orderedSame,
              textView.textLayoutManager === layout, window.isVisible == false else { return nil }

        return LayoutProbeCommand.Sample(initialViewportMicroseconds: initial,
                                         narrowViewportMicroseconds: reflow,
                                         endViewportMicroseconds: endLayout)
    }

    static func measureEditing(source: String, repeatedResize: Bool) -> EditingProbeCommand.Sample? {
        _ = NSApplication.shared
        return autoreleasepool { measureEditingInWindow(source: source, repeatedResize: repeatedResize) }
    }

    private static func measureEditingInWindow(source: String, repeatedResize: Bool) -> EditingProbeCommand.Sample? {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: wide), styleMask: [.titled],
                              backing: .buffered, defer: true)
        defer { window.contentView = nil }

        let initialStart = ContinuousClock.now
        let scroll = TextKitEditor.makeScrollView(initialText: source, coordinator: nil)
        scroll.scrollerStyle = .overlay
        scroll.frame = NSRect(origin: .zero, size: wide)
        window.contentView = scroll
        scroll.layoutSubtreeIfNeeded()
        guard let textView = scroll.documentView as? NSTextView,
              let layout = textView.textLayoutManager,
              let container = textView.textContainer else { return nil }
        guard layOutFirstFragment(layout) else { return nil }
        let initial = microseconds(since: initialStart)
        let initialContainerWidth = container.size.width
        guard abs(scroll.contentView.bounds.width - wide.width) < 1 else { return nil }

        // Measure native committed input at the start, including layout after the edit.
        let start = NSRange(location: 0, length: 0)
        textView.setSelectedRange(start)
        let editStart = ContinuousClock.now
        textView.insertText("!", replacementRange: start)
        guard layOutFirstFragment(layout) else { return nil }
        let edit = microseconds(since: editStart)

        // Keep the first resize separate from the 15 round trips on the same window.
        var steps: [EditingProbeCommand.ResizeStep] = []
        for index in 0...(repeatedResize ? 30 : 0) {
            let shrinking = index.isMultiple(of: 2)
            let target = shrinking ? narrow : wide
            let resizeStart = ContinuousClock.now
            window.setContentSize(target)
            let frame = microseconds(since: resizeStart)
            scroll.layoutSubtreeIfNeeded()
            let subtree = microseconds(since: resizeStart)
            guard layOutFirstFragment(layout) else { return nil }
            let elapsed = microseconds(since: resizeStart)
            guard abs(scroll.contentView.bounds.width - target.width) < 1,
                  shrinking ? container.size.width < initialContainerWidth : abs(container.size.width - initialContainerWidth) < 1,
                  textView.textLayoutManager === layout, !window.isVisible,
                  textView.selectedRange() == NSRange(location: 1, length: 0) else { return nil }
            steps.append(.init(width: Int(target.width), setContentSizeMicroseconds: frame,
                               layoutSubtreeMicroseconds: subtree - frame, viewportMicroseconds: elapsed - subtree))
        }
        let edited = textView.string.utf8
        guard edited.first == 0x21, edited.dropFirst().elementsEqual(source.utf8) else { return nil }

        return .init(initialLayoutMicroseconds: initial, editAndLayoutMicroseconds: edit,
                     resizeAndLayoutMicroseconds: steps[0].total, resizeSteps: repeatedResize ? steps : nil)
    }

    /// Time successive committed characters including native publication and
    /// layout at the actual edit, without timing the initial jump or verification.
    static func measureTyping(source: String, at position: EditingProbeCommand.Position) -> [Int64]? {
        _ = NSApplication.shared
        let offset = switch position {
        case .start: 0
        case .middle: source.utf16.count / 2
        case .end: source.utf16.count
        }
        let start = NSRange(location: offset, length: 0)
        guard let insertion = Range(start, in: source) else { return nil }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: wide), styleMask: [.titled],
                              backing: .buffered, defer: true)
        defer { window.contentView = nil }
        var published = ""
        var commits = 0
        let coordinator = TextKitEditor(initialText: source) {
            published = $0
            commits += 1
        }.makeCoordinator()
        defer { withExtendedLifetime(coordinator) {} }
        let scroll = TextKitEditor.makeScrollView(initialText: source, coordinator: coordinator)
        scroll.scrollerStyle = .overlay
        scroll.frame = NSRect(origin: .zero, size: wide)
        window.contentView = scroll
        scroll.layoutSubtreeIfNeeded()
        guard let view = scroll.documentView as? NSTextView, let layout = view.textLayoutManager,
              let manager = layout.textContentManager else { return nil }
        view.setSelectedRange(start)
        view.scrollRangeToVisible(start)
        layout.textViewportLayoutController.layoutViewport()
        let input = "今日も川辺を歩いた。"
        var samples: [Int64] = []
        var cursor = offset
        for character in input {
            let value = String(character)
            let caret = NSRange(location: cursor, length: 0)
            let elapsed: Int64? = autoreleasepool {
                let begin = ContinuousClock.now
                view.insertText(value, replacementRange: caret)
                layout.textViewportLayoutController.layoutViewport()
                guard let location = manager.location(layout.documentRange.location, offsetBy: cursor),
                      let end = manager.location(location, offsetBy: value.utf16.count),
                      let range = NSTextRange(location: location, end: end) else { return nil }
                layout.ensureLayout(for: range)
                let duration = microseconds(since: begin)
                guard layout.textLayoutFragment(for: location)?.textLineFragments.isEmpty == false else { return nil }
                return duration
            }
            guard let elapsed else { return nil }
            cursor += value.utf16.count
            samples.append(elapsed)
            guard view.selectedRange() == NSRange(location: cursor, length: 0), commits == samples.count else { return nil }
        }
        var expected = source
        expected.replaceSubrange(insertion, with: input)
        guard !window.isVisible, view.textLayoutManager === layout,
              published.utf8.elementsEqual(expected.utf8), view.string.utf8.elementsEqual(expected.utf8) else { return nil }
        return samples
    }

    private static func layOutFirstFragment(_ layout: NSTextLayoutManager) -> Bool {
        layout.textViewportLayoutController.layoutViewport()
        let start = layout.documentRange.location
        // A very large paragraph need not fit any offscreen viewport range.
        // Require a real layout fragment at the document start instead.
        guard let firstUnitEnd = layout.textContentManager?.location(start, offsetBy: 1),
              let firstUnit = NSTextRange(location: start, end: firstUnitEnd) else { return false }
        layout.ensureLayout(for: firstUnit)
        guard let fragment = layout.textLayoutFragment(for: start) else { return false }
        return !fragment.textLineFragments.isEmpty
            && fragment.rangeInElement.location.compare(start) == .orderedSame
    }

    private static func microseconds(since start: ContinuousClock.Instant) -> Int64 {
        let elapsed = start.duration(to: .now).components
        return elapsed.seconds * 1_000_000 + elapsed.attoseconds / 1_000_000_000_000
    }
}
