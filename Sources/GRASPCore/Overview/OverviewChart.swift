import Foundation

/// An economics graph beside a lesson section: a market (demand and supply,
/// with a price control, a tax or a single seller's marginal cost) or
/// production frontiers side by side.
///
/// Like `OverviewFigure`, a model only *specifies* the graph: two points on
/// each line, copied from the note, and the control's number. Every
/// equilibrium, shortage, wedge and area a reader sees is computed here, so
/// a graph can only be as wrong as the numbers in the student's own notes.
///
/// Stored on `OverviewSection.chart`, apart from `figure`, so an older app
/// that has never heard of it skips the key and still reads the lesson; a
/// new kind of `figure` would have cost that app the whole lesson.
public struct OverviewChart: Codable, Sendable, Equatable {
    /// "market" or "frontiers". A string, not an enum, so a kind added later
    /// is skipped by this version rather than failing the lesson's decode.
    public var kind: String
    public var caption: String?

    // Market
    /// Axis titles, as the note names them: "Apartments", "Rent ($ a month)".
    public var quantityLabel: String?
    public var priceLabel: String?
    /// Two points on each line, as [quantity, price].
    public var demand: [[Double]]?
    public var supply: [[Double]]?
    /// The line before a shift, drawn dashed, when the note shifts one.
    public var demandBefore: [[Double]]?
    public var supplyBefore: [[Double]]?
    public var ceiling: Double?
    public var floor: Double?
    /// A per-unit tax, the wedge between what buyers pay and sellers keep.
    public var tax: Double?
    /// A single seller's constant cost of one more unit: the seller picks
    /// the output where marginal revenue meets it.
    public var marginalCost: Double?
    /// Ask for the buyers' and sellers' gains to be shaded on a plain market.
    public var showSurplus: Bool?

    // Frontiers
    public var xGood: String?
    public var yGood: String?
    public var frontiers: [Frontier]?

    public struct Frontier: Codable, Sendable, Equatable {
        /// Whose frontier: "Ana". Empty for a single economy's.
        public var name: String
        /// The most of each good when making only that good.
        public var maxX: Double
        public var maxY: Double

        public init(name: String, maxX: Double, maxY: Double) {
            self.name = name; self.maxX = maxX; self.maxY = maxY
        }
    }

    public init(kind: String, caption: String? = nil) {
        self.kind = kind
        self.caption = caption
    }

    public var isMarket: Bool { kind == "market" }
    public var isFrontiers: Bool { kind == "frontiers" }
}

// MARK: - Lines

/// A straight line through two points (quantity, price). Vertical (a fixed
/// stock) and horizontal (a flat supply) lines are both allowed.
public struct ChartLine: Equatable, Sendable {
    public let a: Double, b: Double, c: Double   // a·q + b·p = c
    public let points: [(q: Double, p: Double)]

    public static func == (x: ChartLine, y: ChartLine) -> Bool { x.a == y.a && x.b == y.b && x.c == y.c }

    public init?(_ raw: [[Double]]?) {
        guard let raw, raw.count == 2, raw.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isFinite) }) else { return nil }
        let (q1, p1, q2, p2) = (raw[0][0], raw[0][1], raw[1][0], raw[1][1])
        guard q1 != q2 || p1 != p2, [q1, p1, q2, p2].allSatisfy({ $0 >= 0 }) else { return nil }
        a = p2 - p1
        b = -(q2 - q1)
        c = a * q1 + b * p1
        points = [(q1, p1), (q2, p2)]
    }

    /// Price on the line at a quantity, nil for a vertical line.
    public func price(at q: Double) -> Double? { b == 0 ? nil : (c - a * q) / b }
    /// Quantity on the line at a price, nil for a horizontal line.
    public func quantity(at p: Double) -> Double? { a == 0 ? nil : (c - b * p) / a }

    /// Rise over run, nil when vertical.
    public var slope: Double? { b == 0 ? nil : -a / b }
    public var isVertical: Bool { b == 0 }

    public func crossing(_ other: ChartLine) -> (q: Double, p: Double)? {
        let det = a * other.b - other.a * b
        guard abs(det) > 1e-12 else { return nil }
        let q = (c * other.b - other.c * b) / det
        let p = (a * other.c - other.a * c) / det
        return (q, p)
    }
}

// MARK: - What a market chart shows

/// Everything drawn on a market chart, worked out from the spec.
public struct MarketPicture: Sendable {
    public let demand: ChartLine
    public let supply: ChartLine?
    public let demandBefore: ChartLine?
    public let supplyBefore: ChartLine?
    /// Where demand meets supply (the market without the control).
    public let equilibrium: (q: Double, p: Double)?
    public let before: (q: Double, p: Double)?
    public let control: Control?
    public let seller: SingleSeller?
    /// Surplus triangles on a plain market, when asked for.
    public let surplus: (consumer: Double, producer: Double)?
    /// One line each: what the reader should take from the picture.
    public let facts: [String]

    public enum Control: Sendable {
        case ceiling(price: Double, binds: Bool, demanded: Double, supplied: Double, fullPrice: Double?)
        case floor(price: Double, binds: Bool, demanded: Double, supplied: Double)
        case tax(amount: Double, quantity: Double, buyersPay: Double, sellersGet: Double)
    }

    public struct SingleSeller: Sendable {
        public let marginalCost: Double
        public let quantity: Double
        public let price: Double
        /// Output where price would equal marginal cost.
        public let efficientQuantity: Double
        public let profit: Double
        public let consumerSurplus: Double
        public let deadweightLoss: Double
    }
}

public enum OverviewCharts {
    /// The picture the spec draws, or nil when it can't be drawn honestly:
    /// a demand that slopes up, lines that never cross where quantity and
    /// price are positive, a control with no market to act on.
    public static func market(_ chart: OverviewChart) -> MarketPicture? {
        var chart = chart
        // A tax is drawn as a wedge between the untaxed lines. A spec that
        // also shifts a line by the tax would count it twice: keep the
        // line from before the shift.
        if chart.tax != nil {
            if let before = chart.supplyBefore { chart.supply = before; chart.supplyBefore = nil }
            if let before = chart.demandBefore { chart.demand = before; chart.demandBefore = nil }
        }
        guard chart.isMarket, let demand = ChartLine(chart.demand),
              let slope = demand.slope, slope < 0 else { return nil }
        let supply = ChartLine(chart.supply)
        if let supply, let s = supply.slope, s < 0 { return nil }
        let demandBefore = ChartLine(chart.demandBefore).flatMap { ($0.slope ?? 0) < 0 ? $0 : nil }
        let supplyBefore = ChartLine(chart.supplyBefore).flatMap { line in line.slope.map { $0 >= 0 } ?? true ? line : nil }

        func positive(_ point: (q: Double, p: Double)?) -> (q: Double, p: Double)? {
            guard let point, point.q > 0, point.p > 0 else { return nil }
            return point
        }
        let equilibrium = supply.flatMap { positive(demand.crossing($0)) }
        if supply != nil, equilibrium == nil { return nil }
        let before: (q: Double, p: Double)? = {
            guard demandBefore != nil || supplyBefore != nil, let s = supplyBefore ?? supply else { return nil }
            return positive((demandBefore ?? demand).crossing(s))
        }()

        var facts: [String] = []
        let q = Self.number, money = Self.money
        let units = chart.quantityLabel.map { $0.lowercased() } ?? "units"
        if let before, let equilibrium {
            facts.append("Before the shift the market cleared at \(q(before.q)) \(units) at \(money(before.p)); after it, at \(q(equilibrium.q)) at \(money(equilibrium.p)).")
        } else if let equilibrium, chart.ceiling == nil, chart.floor == nil, chart.tax == nil {
            facts.append("Demand meets supply at \(q(equilibrium.q)) \(units) and \(money(equilibrium.p)): the price where the amount buyers want equals the amount sellers offer.")
        }

        // In a labor market the sellers are workers, the buyers employers,
        // the price a wage, and a surplus is people who can't find work.
        let labor = [chart.priceLabel, chart.quantityLabel].compactMap { $0?.lowercased() }
            .contains { $0.contains("wage") || $0.contains("worker") || $0.contains("labor") }
        let (buyersWord, sellersWord, priceWord) = labor ? ("employers", "workers", "wage") : ("buyers", "sellers", "price")
        var control: MarketPicture.Control?
        if let supply, let equilibrium {
            if let ceiling = chart.ceiling, ceiling > 0 {
                let binds = ceiling < equilibrium.p - 1e-9
                let demanded = demand.quantity(at: ceiling) ?? equilibrium.q
                let supplied = supply.quantity(at: ceiling) ?? supply.points[0].q
                // Buyers bid for the few units sold, in money or time, up to what the last of them is worth.
                let full = binds ? demand.price(at: supplied) : nil
                control = .ceiling(price: ceiling, binds: binds, demanded: demanded, supplied: supplied, fullPrice: full)
                if binds {
                    facts.append("The \(money(ceiling)) ceiling is below the \(money(equilibrium.p)) market price, so it binds: buyers want \(q(demanded)), sellers offer \(q(supplied)), a shortage of \(q(demanded - supplied)).")
                    facts.append("Only the \(q(supplied)) offered are traded, not the \(q(demanded)) wanted.")
                    if let full, full > ceiling + 1e-9 {
                        facts.append("Buyers compete for them until the full price (money plus time, side payments or other costs) reaches \(money(full)), what the last unit is worth to them.")
                    }
                } else {
                    facts.append("The \(money(ceiling)) ceiling is above the \(money(equilibrium.p)) market price, so it does not bind and changes nothing.")
                }
            } else if let floor = chart.floor, floor > 0 {
                let binds = floor > equilibrium.p + 1e-9
                let demanded = demand.quantity(at: floor) ?? equilibrium.q
                let supplied = supply.quantity(at: floor) ?? supply.points[0].q
                control = .floor(price: floor, binds: binds, demanded: demanded, supplied: supplied)
                if binds {
                    facts.append("The \(money(floor)) floor is above the \(money(equilibrium.p)) market \(priceWord), so it binds: \(sellersWord) offer \(q(supplied)), \(buyersWord) want only \(q(demanded)), a surplus of \(q(supplied - demanded))\(labor ? " people who want work and can't find it" : "").")
                    facts.append(labor
                        ? "Only \(q(demanded)) are hired, fewer than the \(q(equilibrium.q)) without the floor: those kept on gain, those cut lose their jobs."
                        : "Only \(q(demanded)) are traded, fewer than the \(q(equilibrium.q)) without the floor.")
                } else {
                    facts.append("The \(money(floor)) floor is below the \(money(equilibrium.p)) market \(priceWord), so it does not bind and changes nothing.")
                }
            } else if let tax = chart.tax, tax > 0, !supply.isVertical, let ds = demand.slope, let ss = supply.slope,
                      let d0 = demand.price(at: 0), let s0 = supply.price(at: 0) {
                // Buyers' price − sellers' price = tax: (d0 + ds q) − (s0 + ss q) = tax.
                let taxed = (d0 - s0 - tax) / (ss - ds)
                if taxed > 0, taxed < equilibrium.q {
                    let buyers = d0 + ds * taxed, sellers = s0 + ss * taxed
                    control = .tax(amount: tax, quantity: taxed, buyersPay: buyers, sellersGet: sellers)
                    facts.append("The \(money(tax)) tax opens a wedge: buyers pay \(money(buyers)), sellers keep \(money(sellers)), and \(q(taxed)) are traded instead of \(q(equilibrium.q)).")
                    let buyerShare = buyers - equilibrium.p, sellerShare = equilibrium.p - sellers
                    if abs(buyerShare - sellerShare) < 0.005 {
                        facts.append("Buyers and sellers each bear \(money(buyerShare)) of each unit's tax: here they respond to the price equally.")
                    } else {
                        let more = buyerShare > sellerShare ? "Buyers" : "Sellers"
                        facts.append("Buyers bear \(money(buyerShare)) of each unit's tax and sellers \(money(sellerShare)). \(more) bear more because they cut back less.")
                    }
                    facts.append("The state collects \(money(tax)) × \(q(taxed)) = \(money(tax * taxed)). The deadweight loss is ½ × \(q(equilibrium.q - taxed)) × \(money(tax)) = \(money(0.5 * (equilibrium.q - taxed) * tax)): trades worth more than they cost that no longer happen.")
                }
            }
        }

        var seller: MarketPicture.SingleSeller?
        if supply == nil, let cost = chart.marginalCost, cost > 0, let d0 = demand.price(at: 0), d0 > cost {
            // Marginal revenue on a straight demand falls twice as fast: d0 + 2·slope·q.
            let quantity = (cost - d0) / (2 * slope)
            let price = d0 + slope * quantity
            let efficient = (cost - d0) / slope
            let s = MarketPicture.SingleSeller(
                marginalCost: cost, quantity: quantity, price: price, efficientQuantity: efficient,
                profit: (price - cost) * quantity,
                consumerSurplus: 0.5 * quantity * (d0 - price),
                deadweightLoss: 0.5 * (efficient - quantity) * (price - cost)
            )
            seller = s
            facts.append("Marginal revenue meets the \(money(cost)) marginal cost at \(q(quantity)) \(units); the price is read up to demand: \(money(price)), not \(money(cost)).")
            facts.append("Profit is \(q(quantity)) × (\(money(price)) − \(money(cost))) = \(money(s.profit)); buyers gain ½ × \(q(quantity)) × (\(money(d0)) − \(money(price))) = \(money(s.consumerSurplus)).")
            facts.append("At a price equal to cost, \(q(efficient)) would sell. The units in between are worth more than they cost but are not made: a deadweight loss of \(money(s.deadweightLoss)).")
        }

        var surplus: (consumer: Double, producer: Double)?
        if chart.showSurplus == true, control == nil, let equilibrium, let d0 = demand.price(at: 0), let supply,
           let s0 = supply.price(at: 0), s0 >= 0, d0 > equilibrium.p {
            surplus = (0.5 * equilibrium.q * (d0 - equilibrium.p), 0.5 * equilibrium.q * (equilibrium.p - s0))
            facts.append("Buyers' gain (consumer surplus) is the triangle under demand and above the price: ½ × \(q(equilibrium.q)) × \(money(d0 - equilibrium.p)) = \(money(surplus!.consumer)).")
            facts.append("Sellers' gain (producer surplus) is the triangle above supply and below the price: ½ × \(q(equilibrium.q)) × \(money(equilibrium.p - s0)) = \(money(surplus!.producer)).")
        }

        // A spec with nothing to say beyond two lines that never meet is not worth drawing.
        guard equilibrium != nil || seller != nil else { return nil }
        return MarketPicture(demand: demand, supply: supply, demandBefore: demandBefore, supplyBefore: supplyBefore,
                             equilibrium: equilibrium, before: before, control: control, seller: seller,
                             surplus: surplus, facts: facts)
    }

    /// What each person gives up to make one of each good, and who makes
    /// which at the lower cost.
    public static func frontierFacts(_ chart: OverviewChart) -> [String]? {
        guard chart.isFrontiers, let list = chart.frontiers, !list.isEmpty, list.count <= 3,
              list.allSatisfy({ $0.maxX > 0 && $0.maxY > 0 }) else { return nil }
        let x = (chart.xGood ?? "x").lowercased(), y = (chart.yGood ?? "y").lowercased()
        let f = Self.number
        var facts = list.map { item -> String in
            let who = item.name.isEmpty ? "The economy" : item.name
            let xCost = item.maxY / item.maxX, yCost = item.maxX / item.maxY
            return "\(who): one \(Self.singular(x)) costs \(f(xCost)) \(Self.counted(y, xCost)); one \(Self.singular(y)) costs \(f(yCost)) \(Self.counted(x, yCost))."
        }
        if list.count == 2 {
            let (a, b) = (list[0], list[1])
            let costA = a.maxY / a.maxX, costB = b.maxY / b.maxX
            if abs(costA - costB) > 1e-9, !a.name.isEmpty, !b.name.isEmpty {
                let cheapX = costA < costB ? a : b, cheapY = costA < costB ? b : a
                facts.append("\(cheapX.name) makes \(x) at the lower cost and \(cheapY.name) makes \(y) at the lower cost: that is comparative advantage, whoever makes more of either.")
                let low = min(costA, costB), high = max(costA, costB)
                facts.append("Both gain when one \(Self.singular(x)) trades for between \(f(low)) and \(f(high)) \(y).")
            }
        }
        return facts
    }

    /// 1,750 or 0.5 or 12.5: whole numbers whole, others to two places at most.
    public static func number(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 2
        formatter.minimumFractionDigits = 0
        formatter.locale = Locale(identifier: "en_US")
        return formatter.string(from: NSNumber(value: (value * 100).rounded() / 100)) ?? String(value)
    }

    public static func money(_ value: Double) -> String {
        let rounded = (value * 100).rounded() / 100
        if rounded == rounded.rounded() { return "$" + number(rounded) }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        formatter.locale = Locale(identifier: "en_US")
        return "$" + (formatter.string(from: NSNumber(value: rounded)) ?? String(rounded))
    }

    /// "1 hat", "2 hats", "0.5 hats".
    static func counted(_ plural: String, _ amount: Double) -> String {
        abs(amount - 1) < 1e-9 ? singular(plural) : plural
    }

    static func singular(_ word: String) -> String {
        word.hasSuffix("ies") ? String(word.dropLast(3)) + "y" : word.hasSuffix("s") ? String(word.dropLast()) : word
    }

    /// A cleaned copy of `chart`, or nil when it can't be drawn.
    public static func validate(_ chart: OverviewChart) -> OverviewChart? {
        var chart = chart
        if chart.tax != nil {
            if let before = chart.supplyBefore { chart.supply = before; chart.supplyBefore = nil }
            if let before = chart.demandBefore { chart.demand = before; chart.demandBefore = nil }
        }
        switch chart.kind {
        case "market": return market(chart) == nil ? nil : chart
        case "frontiers": return frontierFacts(chart) == nil ? nil : chart
        default: return nil
        }
    }

    // MARK: - Grounding

    /// Every number in the chart is one the note wrote down (0 aside). A
    /// model-invented graph beside the student's notes is worse than none.
    public static func isGrounded(_ chart: OverviewChart, in text: String) -> Bool {
        let withoutCommas = text.replacingOccurrences(of: #"(?<=\d),(?=\d{3}\b)"#, with: "", options: .regularExpression)
        let available = NoteMath.numbers(in: withoutCommas)
        var values: [Double] = []
        for line in [chart.demand, chart.supply, chart.demandBefore, chart.supplyBefore] { values += (line ?? []).flatMap { $0 } }
        values += [chart.ceiling, chart.floor, chart.tax, chart.marginalCost].compactMap { $0 }
        values += (chart.frontiers ?? []).flatMap { [$0.maxX, $0.maxY] }
        guard !values.isEmpty else { return false }
        return values.allSatisfy { value in
            abs(value) < 1e-9 || available.contains { abs($0 - abs(value)) < 1e-6 }
        }
    }

    /// Whether a note talks about the things these charts draw, so the
    /// chart call is only made where it can find something.
    public static func mightHaveCharts(_ text: String) -> Bool {
        let lower = text.lowercased()
        let marketWords = ["demand", "supply", "price ceiling", "price floor", "surplus", "shortage", "marginal cost",
                           "tax", "subsid", "rent control", "minimum wage", "equilibrium"]
        let frontierWords = ["production possibilit", "frontier", "comparative advantage", "opportunity cost"]
        let hits = (marketWords + frontierWords).filter { lower.contains($0) }.count
        return hits >= 2 && NoteMath.numbers(in: lower).count >= 3
    }
}
