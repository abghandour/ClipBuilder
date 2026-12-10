import CoreGraphics

/// Keyboard moves and resizes of a 9:16 framing box, in fractions of the
/// source frame. The box always stays inside the frame.
nonisolated enum FrameBoxNudge {
    case left, right, up, down, larger, smaller

    static let step = 0.005
    static let largeStep = 0.025
    static let minimumHeight = 0.12

    /// `widthPerHeight` is the normalized width per unit of height that
    /// keeps the crop 9:16 in pixels.
    func applied(to rect: CGRect, large: Bool, widthPerHeight: Double) -> CGRect {
        let step = large ? Self.largeStep : Self.step
        switch self {
        case .left: return Self.clamped(rect.offsetBy(dx: -step, dy: 0))
        case .right: return Self.clamped(rect.offsetBy(dx: step, dy: 0))
        case .up: return Self.clamped(rect.offsetBy(dx: 0, dy: -step))
        case .down: return Self.clamped(rect.offsetBy(dx: 0, dy: step))
        case .larger, .smaller:
            // Around the box's centre; height drives width, as in a drag.
            let maximum = min(1, 1 / max(0.0001, widthPerHeight))
            let height = min(max(Self.minimumHeight, rect.height + (self == .larger ? step : -step)), maximum)
            let width = height * widthPerHeight
            return Self.clamped(CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2,
                                       width: width, height: height))
        }
    }

    private static func clamped(_ rect: CGRect) -> CGRect {
        CGRect(x: max(0, min(rect.minX, 1 - rect.width)), y: max(0, min(rect.minY, 1 - rect.height)),
               width: rect.width, height: rect.height)
    }
}
