import Foundation

/// How wide the overview's reading column and its "On this page" rail are
/// for a given pane width, so the page uses the room it has: hiding the
/// app's sidebars widens both instead of leaving wide empty margins.
public struct OverviewPageLayout: Equatable, Sendable {
    /// The reading column's width.
    public let measure: Double
    /// The rail's width, or nil when there isn't room for it beside the column.
    public let railWidth: Double?
    /// Space before the column (column and rail are centred together).
    public let leading: Double

    public static let baseMeasure = 680.0
    /// Past about 90 characters a line the eye loses its place, so the column stops here.
    public static let maxMeasure = 780.0
    public static let minRail = 200.0
    public static let maxRail = 340.0
    public static let gap = 48.0
    static let margins = 64.0

    public var gap: Double { Self.gap }

    public init(width: Double) {
        let needForRail = Self.baseMeasure + Self.gap + Self.minRail + Self.margins
        guard width >= needForRail else {
            measure = min(Self.baseMeasure, max(0, width - 48))
            railWidth = nil
            leading = max(24, (width - measure) / 2)
            return
        }
        // Spare room goes half to the column and half to the rail, each up to its limit;
        // whatever is left over becomes even margins.
        let extra = width - needForRail
        let column = min(Self.maxMeasure - Self.baseMeasure, extra / 2)
        let rail = min(Self.maxRail - Self.minRail, extra - column)
        measure = Self.baseMeasure + column
        railWidth = Self.minRail + rail
        leading = max(32, (width - measure - Self.gap - Self.minRail - rail) / 2)
    }
}
