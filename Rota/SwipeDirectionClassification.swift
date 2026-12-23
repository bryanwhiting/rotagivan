import Foundation

extension SwipeDirection {
    /// Classifies a displacement into eight equal 45-degree sectors.
    ///
    /// A narrow dead zone around each sector boundary prevents a nearly even
    /// gesture from choosing one of two shortcuts arbitrarily.
    ///
    /// `settings` resolves that dead zone when only one of the two neighbours
    /// has an action: there is nothing to confuse it with. An unassigned
    /// direction outside the dead zone is still returned as itself.
    static func classify(dx: Double, dy: Double,
                         assigned settings: DoubleTapSwipeSettings? = nil) -> SwipeDirection? {
        guard dx.isFinite, dy.isFinite, dx != 0 || dy != 0 else { return nil }

        let sectorWidth = Double.pi / 4
        let boundaryDeadZone = 3 * Double.pi / 180
        var angle = atan2(dy, dx)
        if angle < 0 { angle += 2 * Double.pi }

        let position = angle / sectorWidth
        let nearest = Int(position.rounded())
        let offset = (position - Double(nearest)) * sectorWidth
        guard abs(offset) > sectorWidth / 2 - boundaryDeadZone else { return direction(sector: nearest) }
        guard let settings else { return nil }
        let candidates = [direction(sector: nearest), direction(sector: nearest + (offset < 0 ? -1 : 1))]
            .filter { settings.action(for: $0) != .none }
        return candidates.count == 1 ? candidates[0] : nil
    }

    /// The nearest of the four cardinal directions.
    static func dominantAxis(dx: Double, dy: Double) -> SwipeDirection {
        abs(dx) > abs(dy) ? (dx < 0 ? .left : .right) : (dy < 0 ? .up : .down)
    }

    private static func direction(sector: Int) -> SwipeDirection {
        switch (sector + 8) % 8 {
        case 0: return .right
        case 1: return .bottomRight
        case 2: return .down
        case 3: return .bottomLeft
        case 4: return .left
        case 5: return .topLeft
        case 6: return .up
        default: return .topRight
        }
    }
}
