/// When floating bars step aside for the pictures: past the top the title shrinks, and a scroll
/// down tucks the section bar away until the next scroll up. A few points either way change
/// nothing, so a resting finger does not make the bars flicker.
public struct ScrollTuck: Equatable, Sendable {
    public private(set) var pastTop = false
    public private(set) var tucked = false
    /// The furthest point of the current direction, which the next turn is measured from.
    private var turn: Double = 0
    private static let top = 40.0, down = 40.0, up = 60.0

    public init() {}

    /// The page was moved for the person, not by them: the bars show, and turns count from here.
    public mutating func settle(at offset: Double) { tucked = false; pastTop = offset > Self.top; turn = max(offset, 0) }

    public mutating func moved(to offset: Double) {
        pastTop = offset > Self.top
        guard pastTop else { tucked = false; turn = max(offset, 0); return }
        if tucked {
            turn = max(turn, offset)
            if offset < turn - Self.up { tucked = false; turn = offset }
        } else {
            turn = min(turn, offset)
            if offset > turn + Self.down { tucked = true; turn = offset }
        }
    }
}
