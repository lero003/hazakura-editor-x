import HazakuraNextCore
import SwiftUI

/// Local to one rendered document. Inline styling is transparent to search,
/// but neither block boundaries nor table cell boundaries are searchable text.
struct PreviewFind: Sendable {
    struct Seed: Sendable {
        let query: String
        let block: Int
        let offset: Int
    }

    struct Target: Hashable, Sendable {
        let block: Int
        var cell: Int?
    }

    struct Group: Sendable {
        let start: Int
        let ranges: SourceSearch.Highlights
        let textLength: Int
    }

    private(set) var groups: [Target: Group] = [:]
    private var targets: [Target] = []
    private(set) var markers = SearchMarkers()
    private(set) var index = 0
    private(set) var scrollID: UUID?
    var count: Int { targets.count }
    var active: Target? { targets.isEmpty ? nil : targets[index] }

    func tableMatch(in block: Int) -> MarkdownReaderSearch.Occurrence? {
        guard let active, active.block == block, let cell = active.cell, let group = groups[active] else { return nil }
        return .init(block: block, cell: cell, range: group.ranges[index - group.start], length: group.textLength)
    }

    /// Align long paragraphs and tall tables near the active occurrence, including
    /// consecutive matches in the same block. The row stays visible for short blocks.
    var scrollAnchor: UnitPoint {
        guard let active, let group = groups[active] else { return .center }
        let range = group.ranges[index - group.start]
        let fraction = (CGFloat(range.location) + CGFloat(range.length) / 2) / CGFloat(group.textLength)
        return UnitPoint(x: 0.5, y: fraction)
    }

    mutating func step(_ delta: Int) {
        guard count > 0 else { return }
        index = (index + delta + count) % count
        markers.active = Int(markers.offsets[index])
        scrollID = UUID()
    }

    @concurrent
    static func search(_ query: String, in blocks: [MarkdownPreview.Block], seed: Seed? = nil) async throws -> Self {
        var result = Self()
        guard SourceSearch.canSearch(query) else { return result }
        func collect(_ runs: [MarkdownPreview.Run], at target: Target) throws {
            try Task.checkCancellation()
            let text = runs.map(\.text).joined()
            let start = result.markers.length
            result.markers.length += text.utf16.count + 1
            guard text.utf8.count >= query.utf8.count,
                  let ranges = SourceSearch.search(query, in: text, collectingHighlights: true)?.highlights,
                  !ranges.isEmpty else { return }
            result.groups[target] = Group(start: result.count, ranges: ranges, textLength: text.utf16.count)
            result.markers.offsets.append(contentsOf: ranges.lazy.map { UInt32(start + $0.location) })
            result.targets.append(contentsOf: repeatElement(target, count: ranges.count))
        }

        for (index, block) in blocks.enumerated() {
            try Task.checkCancellation()
            guard !block.isHiddenInWorkspacePane, block.paneHTML == nil,
                  block.runs.first?.imageDestination == nil else { continue }
            if let table = block.table {
                for (cell, runs) in table.rows.joined().enumerated() {
                    try collect(runs, at: Target(block: index, cell: cell))
                }
            } else {
                try collect(block.runs, at: Target(block: index))
            }
        }
        try Task.checkCancellation()
        if let seed, SourceEquality.matches(seed.query, query), let group = result.groups[Target(block: seed.block)] {
            // Literal matches don't overlap. A selection can start inside a
            // previous match, even past the last recorded start in this block.
            let next = group.ranges.lowerBound(seed.offset)
            if next > 0, NSLocationInRange(seed.offset, group.ranges[next - 1]) {
                result.index = group.start + next - 1
            } else if next < group.ranges.count {
                result.index = group.start + next
            }
        }
        result.step(0)
        return result
    }

    func highlighted(_ text: AttributedString, block: Int, cell: Int? = nil) -> AttributedString {
        guard let group = groups[Target(block: block, cell: cell)] else { return text }
        var result = text
        for (offset, range) in group.ranges.enumerated() {
            guard let span = Range(range, in: result) else { continue }
            result[span].swiftUI.backgroundColor = group.start + offset == index
                ? Color.orange.opacity(0.65) : Color.yellow.opacity(0.35)
        }
        return result
    }
}

struct PreviewFindBar: View {
    let session: WorkspaceSession
    let blocks: [MarkdownPreview.Block]
    let language: WorkspaceMenuLanguage
    @Binding var result: PreviewFind
    let html: HTMLPreviewFinder?
    @Environment(\.hazakuraTheme) private var theme
    @State private var query = ""
    @State private var pending = false
    @FocusState private var focused: Bool

    private var canStep: Bool { !pending && (html?.found == true || result.count > 0) }
    private var status: String {
        if pending { return "…" }
        if !SourceSearch.canSearch(query) { return language.title("検索エラー", "Error", "えらー") }
        if let html { return html.found == false ? "0" : "" }
        return result.count == 0 ? "0" : "\(result.index + 1) / \(result.count)"
    }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(theme.mutedText).accessibilityHidden(true)
                TextField(language.title("プレビュー内を検索", "Find in Preview", "ぷれびゅーないをさがす"),
                          text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused($focused)
                    .onSubmit { step(1) }
                if !query.isEmpty {
                    Button {
                        guard !session.sourceSearchHasMarkedText else { return }
                        query = ""
                        focused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.faintText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(language.title("検索語をクリア", "Clear search", "けんさくごをけす"))
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(theme.paper, in: .rect(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(focused ? theme.accent.opacity(0.8) : theme.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            if !query.isEmpty {
                Text(verbatim: status)
                    .monospacedDigit()
                    .foregroundStyle(theme.mutedText)
            }
            HazakuraIconButton(systemImage: "chevron.up", label: language.title("前の一致", "Previous Match", "まえのいっち"),
                               isDisabled: !canStep) { step(-1) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
            HazakuraIconButton(systemImage: "chevron.down", label: language.title("次の一致", "Next Match", "つぎのいっち"),
                               isDisabled: !canStep) { step(1) }
                .keyboardShortcut("g")
            HazakuraIconButton(systemImage: "xmark", label: language.title("検索を閉じる", "Close Find", "けんさくをとじる"),
                               help: "Esc", action: close)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(theme.chrome)
        .overlay(alignment: .bottom) { Rectangle().fill(theme.border).frame(height: 1) }
        .task(id: session.previewFindFocusID) {
            await Task.yield()
            guard !Task.isCancelled else { return }
            if let seed = session.previewFindSeed, html == nil { query = seed.query }
            focused = true
        }
        .onExitCommand(perform: close)
        .onDisappear { html?.find("") }
        .task(id: Array(query.utf8)) {
            result = PreviewFind()
            pending = !query.isEmpty
            guard pending else { html?.find(""); return }
            do {
                try await Task.sleep(for: .milliseconds(90))
                while session.sourceSearchHasMarkedText { try await Task.sleep(for: .milliseconds(90)) }
                if let html {
                    html.find(query)
                    pending = false
                    return
                }
                let matches = try await PreviewFind.search(query, in: blocks, seed: session.previewFindSeed)
                try Task.checkCancellation()
                result = matches
                pending = false
            } catch { return }
        }
    }

    private func step(_ delta: Int) {
        guard canStep, !session.sourceSearchHasMarkedText else { return }
        if let html { html.find(query, backwards: delta < 0) }
        else { result.step(delta) }
    }

    private func close() {
        guard !session.sourceSearchHasMarkedText else { return }
        result = PreviewFind()
        session.previewFindID = nil
    }
}
