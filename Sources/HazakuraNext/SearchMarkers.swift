import SwiftUI

/// Character positions give a stable overview without laying out a long file.
struct SearchMarkers: Sendable {
    var offsets: [UInt32] = []
    var length = 0
    var active = 0

    func row(for offset: Int, height: Int) -> Int {
        min(height - 1, offset * height / max(1, length))
    }

    /// Skip directly to the next occupied row even for millions of matches.
    func rows(height: Int) -> [Int] {
        guard height > 0, length > 0 else { return [] }
        var result: [Int] = []
        var i = 0
        while i < offsets.count {
            let y = row(for: Int(offsets[i]), height: height)
            result.append(y)
            let next = ((y + 1) * length + height - 1) / height
            i += 1
            if i == offsets.count || offsets[i] >= next { continue }
            var end = offsets.count
            while i < end {
                let mid = (i + end) / 2
                if offsets[mid] < next { i = mid + 1 } else { end = mid }
            }
        }
        return result
    }
}

struct SearchMarkerStrip: View {
    let markers: SearchMarkers
    @Environment(\.hazakuraTheme) private var theme

    var body: some View {
        Canvas { context, size in
            let height = Int(size.height) - 3
            guard height > 0, !markers.offsets.isEmpty else { return }
            var ticks = Path()
            for y in markers.rows(height: height) {
                ticks.addRect(CGRect(x: 2, y: CGFloat(y), width: 5, height: 2))
            }
            context.fill(ticks, with: .color(.orange.opacity(0.65)))
            guard markers.active >= 0 else { return }
            let y = markers.row(for: markers.active, height: height)
            context.fill(Path(CGRect(x: 0, y: CGFloat(y), width: 9, height: 3)), with: .color(theme.accent))
        }
        .frame(width: 9)
        .padding(.trailing, 3)
        .padding(.vertical, 5)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
