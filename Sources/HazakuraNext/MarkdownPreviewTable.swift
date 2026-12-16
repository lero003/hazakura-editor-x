import CoreGraphics
import HazakuraNextCore
import HazakuraNextEditor
import SwiftUI

extension MarkdownPreview.Table {
    var usesPageScroll: Bool { rows.count > 64 }
}

/// A stable, full-height column target even when its matching row is still lazy.
struct MarkdownTableColumnTarget: Hashable {
    let block: Int
    let cell: Int
}

struct MarkdownPreviewTableView<Cell: View>: View {
    let table: MarkdownPreview.Table
    let points: CGFloat
    let viewport: CGFloat?
    let language: WorkspaceMenuLanguage
    let label: String
    var readerMatch: MarkdownReaderSearch.Occurrence? = nil
    var findScrollID: UUID? = nil
    @ViewBuilder let cell: ([MarkdownPreview.Run], Bool, TextAlignment, Int) -> Cell
    @Environment(\.hazakuraTheme) private var theme

    var body: some View {
        if let viewport {
            let cols = table.rows.first?.count ?? 0
            let scrollHint = cols > 0
                ? language.title("\(cols)列 · 横スクロール", "\(cols) cols · Horizontal scroll", "\(cols)れつ · よこすくろーる")
                : language.title("横スクロール", "Horizontal scroll", "よこすくろーる")
            MarkdownPaneTable(table: table, points: points,
                              viewport: viewport,
                              label: label,
                              scrollHint: scrollHint, readerMatch: readerMatch, findScrollID: findScrollID) { runs, isHeader, columnAlignment, index in
                cell(runs, isHeader, columnAlignment.textAlignment, index)
            }
        } else if table.rows.count > 32 {
            MarkdownTableRows(table: table, widths: nil) { runs, isHeader, columnAlignment, index in
                cell(runs, isHeader, columnAlignment.textAlignment, index)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(label)
        } else {
            tableGrid(table)
        }
    }

    private func tableGrid(_ table: MarkdownPreview.Table) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 1, verticalSpacing: 1) {
            ForEach(table.rows.indices, id: \.self) { row in
                GridRow(alignment: .top) {
                    ForEach(table.rows[row].indices, id: \.self) { column in
                        let columnAlignment = table.alignment(at: column)
                        cell(table.rows[row][column], row == 0, columnAlignment.textAlignment, row * table.rows[row].count + column)
                            .frame(maxWidth: .infinity, alignment: columnAlignment.frameAlignment)
                    }
                }
                .background(
                    row == 0
                        ? theme.accentSoft.opacity(0.75)
                        : (row.isMultiple(of: 2) ? theme.navigation.opacity(0.45) : theme.paper)
                )
            }
        }
        .padding(1)
        .background(theme.border)
        .clipShape(.rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8).strokeBorder(theme.border, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

@MainActor
final class MarkdownTableColumnMeasurement {
    private var cached: (table: MarkdownPreview.Table, points: CGFloat, widths: [CGFloat])?

    static func measureWidths(for table: MarkdownPreview.Table, points size: CGFloat) -> [CGFloat] {
        let maximumWidth = size * 22 + 24
        let headerFont = NSFont.systemFont(ofSize: size, weight: .semibold)
        let bodyFont = NSFont.systemFont(ofSize: size)
        var widths = Array(repeating: size * 3 + 24, count: table.rows.first?.count ?? 0)
        for (rowIndex, row) in table.rows.enumerated() {
            let font = rowIndex == 0 ? headerFont : bodyFont
            for (column, runs) in row.enumerated() where widths[column] < maximumWidth {
                let text = String(runs.lazy.flatMap(\.text).prefix(64)) as NSString
                let measured = ceil(text.size(withAttributes: [.font: font]).width)
                widths[column] = max(widths[column], min(maximumWidth, measured + 24))
            }
        }
        return widths
    }

    // Measure each column independently. Cap long prose so a notes column wraps,
    // without forcing short dates and numeric columns to take the same width.
    func widths(for table: MarkdownPreview.Table, points size: CGFloat) -> [CGFloat] {
        if let cached, cached.points == size, cached.table == table { return cached.widths }
        let widths = Self.measureWidths(for: table, points: size)
        cached = (table, size, widths)
        return widths
    }
}

/// Resolves column widths so typical 2-4 column prose tables fit cleanly inside the
/// preview viewport without horizontal clipping, while wider tables switch to scrolling.
struct MarkdownTableColumnLayout: Equatable {
    let widths: [CGFloat]
    let totalWidth: CGFloat
    let overflowsViewport: Bool

    func columnBounds(forCell cell: Int) -> Range<CGFloat>? {
        guard cell >= 0, !widths.isEmpty else { return nil }
        let column = cell % widths.count
        // Include the leading border and the separators before this column.
        let start = widths.prefix(column).reduce(0, +) + CGFloat(column + 1)
        return start..<(start + widths[column])
    }

    static func resolve(preferredWidths: [CGFloat], points: CGFloat, viewport: CGFloat) -> Self {
        guard !preferredWidths.isEmpty else {
            return Self(widths: [], totalWidth: max(0, viewport), overflowsViewport: false)
        }
        let borders = CGFloat(preferredWidths.count + 1)
        let available = max(1, viewport - borders)
        let preferredTotal = preferredWidths.reduce(0, +)
        if preferredTotal <= available {
            let scale = available / max(1, preferredTotal)
            let widths = preferredWidths.map { $0 * scale }
            return Self(widths: widths, totalWidth: max(viewport, widths.reduce(0, +) + borders), overflowsViewport: false)
        }

        let minProseWidth = max(108, points * 8.0)
        let minimumWidths = preferredWidths.map { min($0, minProseWidth) }
        let minTotal = minimumWidths.reduce(0, +)
        if minTotal <= available {
            let extra = available - minTotal
            let flex = zip(preferredWidths, minimumWidths).map { max(0, $0 - $1) }
            let flexTotal = flex.reduce(0, +)
            let widths: [CGFloat] = if flexTotal > 0 {
                zip(minimumWidths, flex).map { $0 + extra * ($1 / flexTotal) }
            } else {
                minimumWidths.map { $0 + extra / CGFloat(minimumWidths.count) }
            }
            return Self(widths: widths, totalWidth: max(viewport, widths.reduce(0, +) + borders), overflowsViewport: false)
        }

        let scrollCap = max(144, points * 11.0)
        let cappedWidths = preferredWidths.map { min($0, scrollCap) }
        let cappedTotal = cappedWidths.reduce(0, +)
        if cappedTotal <= available {
            let extra = available - cappedTotal
            let widths = cappedWidths.map { $0 + extra / CGFloat(cappedWidths.count) }
            return Self(widths: widths, totalWidth: max(viewport, widths.reduce(0, +) + borders), overflowsViewport: false)
        }
        let totalWidth = cappedTotal + borders
        return Self(widths: cappedWidths, totalWidth: totalWidth, overflowsViewport: totalWidth > viewport + 0.5)
    }
}

private extension MarkdownPreview.Table {
    func alignment(at column: Int) -> ColumnAlignment {
        alignments.indices.contains(column) ? alignments[column] : .leading
    }
}

private extension MarkdownPreview.Table.ColumnAlignment {
    var frameAlignment: Alignment {
        switch self {
        case .leading: .topLeading
        case .center: .top
        case .trailing: .topTrailing
        }
    }

    var textAlignment: TextAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}

/// Rows share column widths, so the vertical preview can lay them out lazily.
private struct MarkdownPaneTable<Cell: View>: View {
    let table: MarkdownPreview.Table
    let points: CGFloat
    @State private var measurement = MarkdownTableColumnMeasurement()
    let viewport: CGFloat
    let label: String
    let scrollHint: String
    let readerMatch: MarkdownReaderSearch.Occurrence?
    let findScrollID: UUID?
    private struct ScrollRequest: Equatable {
        let match: MarkdownReaderSearch.Occurrence?
        let id: UUID?
    }
    @State private var horizontalPosition = ScrollPosition()
    @ViewBuilder let cell: ([MarkdownPreview.Run], Bool, MarkdownPreview.Table.ColumnAlignment, Int) -> Cell
    @Environment(\.hazakuraTheme) private var theme

    var body: some View {
        let preferredWidths = measurement.widths(for: table, points: points)
        let layout = MarkdownTableColumnLayout.resolve(preferredWidths: preferredWidths, points: points, viewport: viewport)
        Group {
            if layout.overflowsViewport && !table.usesPageScroll {
                VStack(alignment: .trailing, spacing: 4) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.left.and.right")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(scrollHint)
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(theme.mutedText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(theme.navigation, in: .capsule)
                    .overlay {
                        Capsule()
                            .strokeBorder(theme.border, lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                    .accessibilityHidden(true)

                    ScrollView(.horizontal, showsIndicators: true) {
                        MarkdownTableRows(table: table, widths: layout.widths, isClippedOuterFrame: true, cell: cell)
                            .frame(width: layout.totalWidth, alignment: .leading)
                    }
                    .scrollPosition($horizontalPosition)
                    .onChange(of: ScrollRequest(match: readerMatch, id: findScrollID), initial: true) {
                        guard let cell = readerMatch?.cell, let bounds = layout.columnBounds(forCell: cell) else { return }
                        let center = (bounds.lowerBound + bounds.upperBound) / 2
                        horizontalPosition.scrollTo(x: max(0, min(center - viewport / 2, layout.totalWidth - viewport)))
                    }
                    .frame(width: viewport, alignment: .leading)
                    .clipShape(.rect(cornerRadius: 8))
                    .overlay(alignment: .trailing) {
                        LinearGradient(
                            colors: [.clear, theme.paper.opacity(0.75)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: 18)
                        .padding(.vertical, 1)
                        .padding(.trailing, 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(theme.border, lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: viewport, alignment: .leading)
            } else {
                MarkdownTableRows(table: table, widths: layout.widths, isClippedOuterFrame: false, cell: cell)
                    .frame(width: layout.totalWidth, alignment: .leading)
                    .overlay(alignment: .leading) {
                        if table.usesPageScroll, let readerMatch, let cell = readerMatch.cell,
                           let bounds = layout.columnBounds(forCell: cell) {
                            // Keep the leading space outside the target. Padding the
                            // target would include that space in its scroll bounds.
                            HStack(spacing: 0) {
                                Color.clear.frame(width: bounds.lowerBound)
                                Color.clear
                                    .frame(width: bounds.upperBound - bounds.lowerBound)
                                    .id(MarkdownTableColumnTarget(block: readerMatch.block, cell: cell))
                            }
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                    }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: label))
    }
}

/// An explicit width preserves content-based columns in the workspace. In Reader,
/// equal flexible columns wrap to fit the page or spread without horizontal scrolling.
private struct MarkdownTableRows<Cell: View>: View {
    let table: MarkdownPreview.Table
    let widths: [CGFloat]?
    var isClippedOuterFrame: Bool = false
    @ViewBuilder let cell: ([MarkdownPreview.Run], Bool, MarkdownPreview.Table.ColumnAlignment, Int) -> Cell
    @Environment(\.hazakuraTheme) private var theme

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(table.rows.indices, id: \.self) { index in
                if index > 0 {
                    Rectangle()
                        .fill(index == 1 ? theme.borderStrong.opacity(0.7) : theme.border.opacity(0.85))
                        .frame(height: 1)
                        .accessibilityHidden(true)
                }
                HStack(alignment: .top, spacing: 0) {
                    ForEach(table.rows[index].indices, id: \.self) { column in
                        if column > 0 {
                            Rectangle().fill(theme.border.opacity(0.85)).frame(width: 1).accessibilityHidden(true)
                        }
                        let columnAlignment = table.alignment(at: column)
                        cell(table.rows[index][column], index == 0, columnAlignment, index * table.rows[index].count + column)
                            .frame(width: widths?[column], alignment: columnAlignment.frameAlignment)
                            .frame(maxWidth: widths == nil ? .infinity : nil, alignment: columnAlignment.frameAlignment)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .background(
                    index == 0
                        ? theme.accentSoft.opacity(0.75)
                        : (index.isMultiple(of: 2) ? theme.navigation.opacity(0.45) : theme.paper)
                )
            }
        }
        .padding(1)
        .background(theme.border)
        .clipShape(.rect(cornerRadius: isClippedOuterFrame ? 0 : 8))
        .overlay {
            if !isClippedOuterFrame {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(theme.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
    }
}
