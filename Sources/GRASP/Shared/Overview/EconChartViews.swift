import SwiftUI
import GRASPCore

/// An economics graph beside a lesson section, with what it shows written
/// out underneath. Every number drawn is computed by `OverviewCharts` from
/// the points the note gave; nothing here is the model's arithmetic.
struct EconChartCard: View {
    let chart: OverviewChart

    var body: some View {
        if let picture = OverviewCharts.market(chart) {
            card(facts: picture.facts) {
                MarketPlot(chart: chart, picture: picture)
                    .aspectRatio(1.5, contentMode: .fit)
                    .frame(maxWidth: 540)
            }
        } else if let facts = OverviewCharts.frontierFacts(chart), let frontiers = chart.frontiers {
            card(facts: facts) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { panels(frontiers) }.frame(maxWidth: 560)
                    VStack(spacing: 12) { panels(frontiers) }.frame(maxWidth: 300)
                }
            }
        }
    }

    @ViewBuilder private func panels(_ frontiers: [OverviewChart.Frontier]) -> some View {
        ForEach(Array(frontiers.enumerated()), id: \.offset) { _, item in
            FrontierLinePlot(frontier: item, xGood: chart.xGood ?? "", yGood: chart.yGood ?? "")
                .aspectRatio(1.1, contentMode: .fit)
        }
    }

    private func card<Plot: View>(facts: [String], @ViewBuilder plot: () -> Plot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Graph from your notes")
                .graspType(.eyebrow)
                .textCase(.uppercase)
                .foregroundStyle(GRASPColor.textTertiary)
            plot()
                .padding(10)
                .background(FigurePalette.ground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(GRASPColor.hairline, lineWidth: 1))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(facts.joined(separator: " "))
            if let caption = chart.caption {
                Text(overviewInline(caption))
                    .graspType(.body)
                    .foregroundStyle(GRASPColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(facts.enumerated()), id: \.offset) { _, fact in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle().fill(GRASPColor.textTertiary).frame(width: 4, height: 4).offset(y: -2)
                        Text(fact)
                            .graspType(.body)
                            .foregroundStyle(GRASPColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GRASPColor.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .textSelection(.enabled)
    }
}

// MARK: - A market

private struct MarketPlot: View {
    let chart: OverviewChart
    let picture: MarketPicture

    /// Every point the picture marks, for the plot's extent.
    private var extent: (q: Double, p: Double) {
        var qs: [Double] = [], ps: [Double] = []
        for line in [picture.demand, picture.supply, picture.demandBefore, picture.supplyBefore].compactMap({ $0 }) {
            qs += line.points.map(\.q); ps += line.points.map(\.p)
            if let p0 = line.price(at: 0), p0 > 0 { ps.append(p0) }
        }
        if let e = picture.equilibrium { qs.append(e.q); ps.append(e.p) }
        switch picture.control {
        case .ceiling(let price, _, let d, let s, let full)?: ps += [price, full ?? price]; qs += [d, s]
        case .floor(let price, _, let d, let s)?: ps.append(price); qs += [d, s]
        case .tax(_, let q, let b, let s)?: ps += [b, s]; qs.append(q)
        case nil: break
        }
        if let s = picture.seller { qs.append(s.efficientQuantity); ps += [s.price, s.marginalCost] }
        return ((qs.max() ?? 1) * 1.18, (ps.max() ?? 1) * 1.15)
    }

    var body: some View {
        Canvas { context, size in
            var context = context
            let (xMax, yMax) = extent
            // Room for "$4,000" beside the axis and the axis title beside that.
            let widest = OverviewCharts.money(yMax).count
            let plot = PlotArea(size: size, xMax: xMax, yMax: yMax, leftInset: CGFloat(28 + 7 * widest))
            plot.axes(in: &context, xTitle: Self.capitalized(chart.quantityLabel ?? "Quantity"),
                      yTitle: Self.capitalized(chart.priceLabel ?? "Price"))

            @MainActor func segment(_ line: ChartLine) -> (CGPoint, CGPoint)? {
                if line.isVertical {
                    let q = line.points[0].q
                    return (plot.point(q, 0), plot.point(q, yMax))
                }
                // From the price axis (or where the line enters the plot) to the right edge or the quantity axis.
                var ends: [(Double, Double)] = []
                for q in [0, xMax] { if let p = line.price(at: q), p >= 0, p <= yMax { ends.append((q, p)) } }
                for p in [0, yMax] { if let q = line.quantity(at: p), q >= 0, q <= xMax { ends.append((q, p)) } }
                let sorted = ends.sorted { $0.0 < $1.0 }
                guard let first = sorted.first, let last = sorted.last, first != last else { return nil }
                return (plot.point(first.0, first.1), plot.point(last.0, last.1))
            }
            @MainActor func stroke(_ line: ChartLine?, _ color: Color, dashed: Bool = false) {
                guard let line, let (a, b) = segment(line) else { return }
                var path = Path(); path.move(to: a); path.addLine(to: b)
                context.stroke(path, with: .color(color),
                               style: StrokeStyle(lineWidth: dashed ? 1.5 : 2.5, lineCap: .round, dash: dashed ? [5, 4] : []))
            }
            @MainActor func fill(_ points: [(Double, Double)], _ color: Color) {
                guard points.count >= 3 else { return }
                var path = Path()
                path.move(to: plot.point(points[0].0, points[0].1))
                for p in points.dropFirst() { path.addLine(to: plot.point(p.0, p.1)) }
                path.closeSubpath()
                context.fill(path, with: .color(color))
            }
            let money = OverviewCharts.money

            // Shaded areas first, so the lines sit on top.
            if let surplus = picture.surplus, let e = picture.equilibrium,
               let d0 = picture.demand.price(at: 0), let s0 = picture.supply?.price(at: 0) {
                _ = surplus
                fill([(0, d0), (e.q, e.p), (0, e.p)], FigurePalette.lineOne.opacity(0.18))
                fill([(0, e.p), (e.q, e.p), (0, s0)], FigurePalette.lineTwo.opacity(0.18))
            }
            if case .tax(let tax, let q, let buyers, let sellers)? = picture.control, let e = picture.equilibrium {
                fill([(0, buyers), (q, buyers), (q, sellers), (0, sellers)], GRASPColor.textTertiary.opacity(0.22))
                fill([(q, buyers), (e.q, e.p), (q, sellers)], FigurePalette.highlight.opacity(0.35))
                _ = tax
            }
            if let s = picture.seller, let d0 = picture.demand.price(at: 0) {
                fill([(0, s.price), (s.quantity, s.price), (s.quantity, s.marginalCost), (0, s.marginalCost)],
                     FigurePalette.lineTwo.opacity(0.2))
                fill([(0, d0), (s.quantity, s.price), (0, s.price)], FigurePalette.lineOne.opacity(0.18))
                fill([(s.quantity, s.price), (s.efficientQuantity, s.marginalCost), (s.quantity, s.marginalCost)],
                     FigurePalette.highlight.opacity(0.35))
                plot.label("Profit", at: plot.point(s.quantity / 2, (s.price + s.marginalCost) / 2), color: GRASPColor.textSecondary,
                           anchor: .center, in: &context)
                plot.label("Deadweight loss", at: plot.point(s.quantity, s.marginalCost).applying(.init(translationX: 6, y: 14)),
                           color: FigurePalette.highlight, anchor: .leading, in: &context)
            }

            stroke(picture.demandBefore, FigurePalette.lineOne.opacity(0.6), dashed: true)
            stroke(picture.supplyBefore, FigurePalette.lineTwo.opacity(0.6), dashed: true)
            stroke(picture.demand, FigurePalette.lineOne)
            stroke(picture.supply, FigurePalette.lineTwo)

            var xTicks: Set<Double> = [], yTicks: Set<Double> = []
            // A control's price is the point of the graph: never the label dropped.
            var mustShow: Set<Double> = []
            if let s = picture.seller, let d0 = picture.demand.price(at: 0), let slope = picture.demand.slope {
                // Marginal revenue: from the same price-axis point, falling twice as fast.
                let mrEnd = min(xMax, -d0 / (2 * slope))
                var mr = Path(); mr.move(to: plot.point(0, d0)); mr.addLine(to: plot.point(mrEnd, d0 + 2 * slope * mrEnd))
                context.stroke(mr, with: .color(FigurePalette.lineOne.opacity(0.75)), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                var mc = Path(); mc.move(to: plot.point(0, s.marginalCost)); mc.addLine(to: plot.point(xMax, s.marginalCost))
                context.stroke(mc, with: .color(FigurePalette.lineTwo), style: StrokeStyle(lineWidth: 2.5))
                plot.guides(to: s.quantity, s.price, in: &context)
                plot.dot(s.quantity, s.price, color: GRASPColor.textPrimary, in: &context)
                xTicks.formUnion([s.quantity, s.efficientQuantity]); yTicks.formUnion([s.price, s.marginalCost])
                plot.label("MR", at: plot.point(mrEnd, max(0, d0 + 2 * slope * mrEnd)).applying(.init(translationX: 4, y: -8)),
                           color: FigurePalette.lineOne, anchor: .leading, in: &context)
                plot.label("MC", at: plot.point(xMax, s.marginalCost).applying(.init(translationX: -4, y: -9)),
                           color: FigurePalette.lineTwo, anchor: .trailing, in: &context)
            }

            if let e = picture.before {
                plot.guides(to: e.q, e.p, in: &context)
                plot.dot(e.q, e.p, color: GRASPColor.textTertiary, in: &context)
                xTicks.insert(e.q); yTicks.insert(e.p)
            }
            if let e = picture.equilibrium {
                plot.guides(to: e.q, e.p, in: &context)
                plot.dot(e.q, e.p, color: GRASPColor.textPrimary, in: &context)
                xTicks.insert(e.q); yTicks.insert(e.p)
            }

            @MainActor func controlLine(_ price: Double, _ title: String) {
                var path = Path(); path.move(to: plot.point(0, price)); path.addLine(to: plot.point(xMax, price))
                context.stroke(path, with: .color(FigurePalette.highlight), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                // At the left end: the right end is where supply's name sits.
                plot.label(title, at: plot.point(0, price).applying(.init(translationX: 8, y: -9)),
                           color: FigurePalette.highlight, anchor: .leading, in: &context)
                yTicks.insert(price)
                mustShow.insert(price)
            }
            switch picture.control {
            case .ceiling(let price, let binds, let demanded, let supplied, let full)?:
                controlLine(price, binds ? "Ceiling" : "Ceiling (doesn't bind)")
                if binds {
                    for q in [demanded, supplied] {
                        plot.guides(to: q, price, in: &context, across: false)
                        plot.dot(q, price, color: GRASPColor.textPrimary, in: &context)
                        xTicks.insert(q)
                    }
                    // The shortage, a bracket along the ceiling.
                    var gap = Path(); gap.move(to: plot.point(supplied, price)); gap.addLine(to: plot.point(demanded, price))
                    context.stroke(gap, with: .color(FigurePalette.highlight), lineWidth: 4)
                    plot.label("Shortage", at: plot.point((supplied + demanded) / 2, price).applying(.init(translationX: 0, y: 12)),
                               color: FigurePalette.highlight, anchor: .center, in: &context)
                    if let full, full > price {
                        plot.guides(to: supplied, full, in: &context, down: false)
                        plot.dot(supplied, full, color: FigurePalette.highlight, in: &context)
                        yTicks.insert(full)
                        plot.label("Full price", at: plot.point(supplied, full).applying(.init(translationX: 8, y: -8)),
                                   color: FigurePalette.highlight, anchor: .leading, in: &context)
                    }
                }
            case .floor(let price, let binds, let demanded, let supplied)?:
                controlLine(price, binds ? "Floor" : "Floor (doesn't bind)")
                if binds {
                    for q in [demanded, supplied] {
                        plot.guides(to: q, price, in: &context, across: false)
                        plot.dot(q, price, color: GRASPColor.textPrimary, in: &context)
                        xTicks.insert(q)
                    }
                    var gap = Path(); gap.move(to: plot.point(demanded, price)); gap.addLine(to: plot.point(supplied, price))
                    context.stroke(gap, with: .color(FigurePalette.highlight), lineWidth: 4)
                    plot.label("Surplus", at: plot.point((supplied + demanded) / 2, price).applying(.init(translationX: 0, y: -12)),
                               color: FigurePalette.highlight, anchor: .center, in: &context)
                }
            case .tax(_, let q, let buyers, let sellers)?:
                for p in [buyers, sellers] {
                    plot.guides(to: q, p, in: &context)
                    plot.dot(q, p, color: GRASPColor.textPrimary, in: &context)
                    yTicks.insert(p)
                }
                xTicks.insert(q)
                plot.label("Tax revenue", at: plot.point(q / 2, (buyers + sellers) / 2), color: GRASPColor.textSecondary,
                           anchor: .center, in: &context)
                if let e = picture.equilibrium {
                    plot.label("Deadweight loss", at: plot.point((q + e.q) / 2, sellers).applying(.init(translationX: 0, y: 14)),
                               color: FigurePalette.highlight, anchor: .center, in: &context)
                }
            case nil: break
            }

            // Ticks, skipping any that would print on top of a neighbor.
            @MainActor func spaced(_ values: Set<Double>, span: Double, room: Double, gap: Double) -> [Double] {
                // Required values first, then the rest wherever they fit.
                var kept = values.filter { mustShow.contains($0) }.sorted()
                for v in values.sorted() where !kept.contains(v) {
                    if kept.allSatisfy({ abs(v - $0) / span * room > gap }) { kept.append(v) }
                }
                return kept
            }
            for q in spaced(xTicks, span: xMax, room: plot.rect.width, gap: 30) {
                plot.tickX(q, in: &context, label: OverviewCharts.number(q))
            }
            for p in spaced(yTicks, span: yMax, room: plot.rect.height, gap: 14) { plot.tickY(p, in: &context, label: money(p)) }

            // Line names at their ends.
            if let (start, _) = segment(picture.demand) {
                plot.label("Demand", at: start.applying(.init(translationX: 10, y: -12)), color: FigurePalette.lineOne,
                           anchor: .leading, in: &context)
            }
            if let supply = picture.supply, let (_, end) = segment(supply) {
                plot.label("Supply", at: end.applying(.init(translationX: -6, y: 10)), color: FigurePalette.lineTwo,
                           anchor: .trailing, in: &context)
            }
        }
    }
}

extension MarketPlot {
    static func capitalized(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }
}

// MARK: - A production frontier

private struct FrontierLinePlot: View {
    let frontier: OverviewChart.Frontier
    let xGood: String
    let yGood: String

    var body: some View {
        Canvas { context, size in
            var context = context
            let f = frontier
            let plot = PlotArea(size: size, xMax: f.maxX * 1.2, yMax: f.maxY * 1.2)
            plot.axes(in: &context, xTitle: xGood.capitalized, yTitle: yGood.capitalized)
            var line = Path()
            line.move(to: plot.point(0, f.maxY))
            line.addLine(to: plot.point(f.maxX, 0))
            context.stroke(line, with: .color(FigurePalette.lineOne), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            plot.tickX(f.maxX, in: &context)
            plot.tickY(f.maxY, in: &context)
            if !f.name.isEmpty {
                plot.label(f.name, at: CGPoint(x: plot.rect.maxX - 4, y: plot.rect.minY + 6), color: GRASPColor.textPrimary,
                           anchor: .topTrailing, in: &context)
            }
        }
    }
}
