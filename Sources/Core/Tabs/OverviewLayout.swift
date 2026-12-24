import CoreGraphics

// MARK: - OverviewLayout

/// Places group boxes side by side, filling columns from the top (y grows
/// downward). Pure geometry, so the arrangement can be tested without a screen.
public struct OverviewLayout: Equatable {

    public struct Metrics: Equatable {
        public var columnWidth: CGFloat = 272
        public var gap: CGFloat = 16
        public var headerHeight: CGFloat = 38
        public var rowHeight: CGFloat = 42
        public var bottomPadding: CGFloat = 8
        /// A group longer than this continues in a second column of its own box.
        public var rowsPerColumn = 9

        public init() {}
    }

    public struct Box: Equatable {
        public let frame: CGRect
        /// Row frames, relative to the box, in the order of the group's tabs.
        public let rows: [CGRect]
    }

    public let boxes: [Box]
    public let size: CGSize

    public init(tabCounts: [Int], width: CGFloat, metrics m: Metrics = Metrics()) {
        let fitting = max(1, Int((width + m.gap) / (m.columnWidth + m.gap)))
        // Groups are placed in order; each takes the leftmost of the highest
        // free spots wide enough for it.
        func spans(limit: Int) -> [Int] {
            tabCounts.map { min(limit, max(1, Int((Double($0) / Double(m.rowsPerColumn)).rounded(.up)))) }
        }
        let columns = min(fitting, max(1, spans(limit: fitting).reduce(0, +)))
        var bottoms = [CGFloat](repeating: 0, count: columns)
        var boxes: [Box] = []

        for (count, span) in zip(tabCounts, spans(limit: columns)) {
            let starts = 0...(columns - span)
            let top = { (start: Int) in bottoms[start..<(start + span)].max() ?? 0 }
            let start = starts.min { (top($0), $0) < (top($1), $1) } ?? 0
            let y = top(start)
            let boxWidth = CGFloat(span) * m.columnWidth + CGFloat(span - 1) * m.gap
            let perColumn = Int((Double(count) / Double(span)).rounded(.up))
            let rowWidth = boxWidth / CGFloat(span)
            let rows = (0..<count).map { i in
                CGRect(
                    x: CGFloat(i / max(1, perColumn)) * rowWidth,
                    y: m.headerHeight + CGFloat(i % max(1, perColumn)) * m.rowHeight,
                    width: rowWidth, height: m.rowHeight
                )
            }
            let height = m.headerHeight + CGFloat(perColumn) * m.rowHeight + m.bottomPadding
            boxes.append(Box(
                frame: CGRect(x: CGFloat(start) * (m.columnWidth + m.gap), y: y, width: boxWidth, height: height),
                rows: rows
            ))
            for column in start..<(start + span) { bottoms[column] = y + height + m.gap }
        }

        self.boxes = boxes
        size = CGSize(
            width: CGFloat(columns) * (m.columnWidth + m.gap) - m.gap,
            height: max(0, (bottoms.max() ?? 0) - m.gap)
        )
    }

    // MARK: Keyboard movement

    public enum Direction { case up, down, left, right }

    /// The row to move to from `current`, by position on screen: the nearest
    /// one in that direction, preferring to stay on the same line.
    public static func neighbor(of current: Int, direction: Direction, in frames: [CGRect]) -> Int? {
        guard frames.indices.contains(current) else { return frames.isEmpty ? nil : 0 }
        let from = frames[current]
        let candidates = frames.indices.compactMap { i -> (index: Int, distance: CGFloat)? in
            guard i != current else { return nil }
            let dx = frames[i].midX - from.midX, dy = frames[i].midY - from.midY
            let along: CGFloat, across: CGFloat
            switch direction {
            case .up: (along, across) = (-dy, abs(dx))
            case .down: (along, across) = (dy, abs(dx))
            case .left: (along, across) = (-dx, abs(dy))
            case .right: (along, across) = (dx, abs(dy))
            }
            guard along > 1 else { return nil }
            let isVertical = direction == .up || direction == .down
            // Up and down stay in their column while it has rows left.
            return (i, isVertical ? along + (across > 1 ? 10_000 + across : 0) : along * 2 + across)
        }
        return candidates.min { $0.distance < $1.distance }?.index
    }
}
