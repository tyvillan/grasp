import Testing
@testable import GRASPCore

@Suite("Overview page widths")
struct OverviewPageLayoutTests {
    @Test("a narrow pane has no rail and a column no wider than it")
    func narrow() {
        let layout = OverviewPageLayout(width: 700)
        #expect(layout.railWidth == nil)
        #expect(layout.measure == 652)
    }

    @Test("just enough room shows the rail at its smallest beside the base column")
    func threshold() {
        let layout = OverviewPageLayout(width: 992)
        #expect(layout.measure == 680 && layout.railWidth == 200)
    }

    @Test("spare room widens column and rail together, up to their limits, then becomes margin")
    func wide() {
        let mid = OverviewPageLayout(width: 1192)
        #expect(mid.measure == 780 && mid.railWidth == 300)
        let full = OverviewPageLayout(width: 1800)
        #expect(full.measure == 780 && full.railWidth == 340)
        #expect(full.leading == (1800 - 780 - 48 - 340) / 2)
    }
}
