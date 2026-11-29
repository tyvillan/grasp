import Foundation
import Testing
@testable import GRASPCore

@Suite("Overview economics graphs")
struct OverviewChartTests {
    private func market(_ build: (inout OverviewChart) -> Void) -> OverviewChart {
        var chart = OverviewChart(kind: "market")
        build(&chart)
        return chart
    }

    @Test("a rent freeze below the clearing rent: shortage, the units traded, and the full price, all computed")
    func ceiling() throws {
        // The lecture's numbers: 100 apartments, 120 wanted at $3,000, clearing at $4,000.
        let chart = market {
            $0.demand = [[100, 4000], [120, 3000]]
            $0.supply = [[100, 3000], [100, 4000]]
            $0.ceiling = 3000
        }
        let picture = try #require(OverviewCharts.market(chart))
        #expect(picture.equilibrium?.q == 100)
        #expect(picture.equilibrium?.p == 4000)
        guard case .ceiling(let price, let binds, let demanded, let supplied, let full)? = picture.control else {
            Issue.record("no ceiling"); return
        }
        #expect(price == 3000 && binds)
        #expect(demanded == 120 && supplied == 100)
        #expect(full == 4000)
        #expect(picture.facts.contains { $0.contains("a shortage of 20") })
    }

    @Test("a ceiling above the clearing price is said not to bind")
    func ceilingThatDoesNotBind() throws {
        let chart = market {
            $0.demand = [[0, 100], [100, 0]]
            $0.supply = [[0, 0], [100, 100]]
            $0.ceiling = 80
        }
        let picture = try #require(OverviewCharts.market(chart))
        #expect(picture.facts.contains { $0.contains("does not bind") })
    }

    @Test("a tax: the wedge, each side's share, revenue and deadweight loss")
    func tax() throws {
        // Demand p = 10 − q/2, supply p = q/2: clears at 10 units, $5. A $2 tax trades 8.
        let chart = market {
            $0.demand = [[0, 10], [20, 0]]
            $0.supply = [[0, 0], [10, 5]]
            $0.tax = 2
        }
        let picture = try #require(OverviewCharts.market(chart))
        guard case .tax(_, let q, let buyers, let sellers)? = picture.control else { Issue.record("no tax"); return }
        #expect(abs(q - 8) < 1e-9)
        #expect(abs(buyers - 6) < 1e-9 && abs(sellers - 4) < 1e-9)
        #expect(picture.facts.contains { $0.contains("= $16") })
        #expect(picture.facts.contains { $0.contains("= $2:") })
    }

    @Test("a tax given with a supply already shifted by it is not counted twice")
    func taxNotTwice() throws {
        let chart = market {
            $0.demand = [[8, 6], [10, 5]]
            $0.supply = [[8, 6], [10, 7]]
            $0.supplyBefore = [[8, 4], [10, 5]]
            $0.tax = 2
        }
        let picture = try #require(OverviewCharts.market(chart))
        guard case .tax(_, let q, let buyers, let sellers)? = picture.control else { Issue.record("no tax"); return }
        #expect(abs(q - 8) < 1e-9 && abs(buyers - 6) < 1e-9 && abs(sellers - 4) < 1e-9)
        #expect(picture.equilibrium.map { abs($0.q - 10) < 1e-9 && abs($0.p - 5) < 1e-9 } == true)
    }

    @Test("a single seller: output where marginal revenue meets cost, the price read from demand")
    func singleSeller() throws {
        // The lecture's airline: fare = $600 − seats, each seat costs $200.
        let chart = market {
            $0.demand = [[0, 600], [600, 0]]
            $0.marginalCost = 200
        }
        let seller = try #require(OverviewCharts.market(chart)?.seller)
        #expect(abs(seller.quantity - 200) < 1e-9)
        #expect(abs(seller.price - 400) < 1e-9)
        #expect(abs(seller.profit - 40_000) < 1e-6)
        #expect(abs(seller.consumerSurplus - 20_000) < 1e-6)
        #expect(abs(seller.deadweightLoss - 20_000) < 1e-6)
    }

    @Test("an upward demand or lines that never meet are not drawn")
    func rejects() {
        #expect(OverviewCharts.market(market { $0.demand = [[0, 0], [10, 10]]; $0.supply = [[0, 0], [10, 5]] }) == nil)
        #expect(OverviewCharts.market(market { $0.demand = [[0, 10], [10, 0]]; $0.supply = [[0, 20], [10, 30]] }) == nil)
        #expect(OverviewCharts.validate(OverviewChart(kind: "pie")) == nil)
    }

    @Test("two people's frontiers: each one's cost of each good, comparative advantage and the trading range")
    func frontiers() throws {
        var chart = OverviewChart(kind: "frontiers")
        chart.xGood = "shirts"; chart.yGood = "hats"
        chart.frontiers = [.init(name: "Ana", maxX: 6, maxY: 3), .init(name: "Ben", maxX: 2, maxY: 2)]
        let facts = try #require(OverviewCharts.frontierFacts(chart))
        #expect(facts[0].contains("one hat costs 2 shirts"))
        #expect(facts[1].contains("one hat costs 1 shirt."))
        #expect(facts.contains { $0.contains("Ana makes shirts at the lower cost") })
        #expect(facts.contains { $0.contains("between 0.5 and 1 hats") })
    }

    @Test("a graph whose numbers are not all in the note is not grounded; thousands separators are read")
    func grounding() {
        let chart = market {
            $0.demand = [[100, 4000], [120, 3000]]
            $0.supply = [[100, 3000], [100, 4000]]
            $0.ceiling = 3000
        }
        let note = "Equilibrium rent $3,000 for 100 apartments; demand rises to $4,000; frozen, 120 are wanted."
        #expect(OverviewCharts.isGrounded(chart, in: note))
        #expect(!OverviewCharts.isGrounded(chart, in: "Rent rose to $4,000 for 100 apartments."))
    }

    @Test("a model's charts reply is read, and a chart that can't be drawn is dropped")
    func parses() {
        let reply = """
        {"charts": [{"section": 1, "kind": "market", "quantityLabel": "Apartments", "demand": [[100, "4000"], [120, 3000]],
          "supply": [[100, 3000], [100, 4000]], "ceiling": 3000},
          {"section": 2, "kind": "market", "demand": [[0, 0], [5, 5]]},
          {"section": 9, "kind": "frontiers", "frontiers": [{"name": "A", "maxX": 1, "maxY": 2}]}]}
        """
        let charts = OllamaGenerator.parseChartsResponse(reply, sectionCount: 3)
        #expect(charts.count == 1)
        #expect(charts.first?.sectionIndex == 0)
        #expect(charts.first?.chart.ceiling == 3000)
    }

    @Test("an older lesson without charts still decodes, and a chart survives a round trip")
    func coding() throws {
        let old = #"{"objectives":[],"sections":[{"heading":"H","paragraphs":["p"],"terms":[]}],"takeaways":[],"formulas":[]}"#
        let document = try JSONDecoder().decode(OverviewDocument.self, from: Data(old.utf8))
        #expect(document.sections.first?.chart == nil)
        var section = OverviewSection(heading: "H", paragraphs: ["p"])
        section.chart = market { $0.demand = [[0, 10], [10, 0]]; $0.supply = [[0, 0], [10, 10]] }
        let data = try JSONEncoder().encode(section)
        #expect(try JSONDecoder().decode(OverviewSection.self, from: data) == section)
    }
}

@Suite("Worked example steps without echoes")
struct WorkedExampleEchoTests {
    private func step(_ label: String, _ action: String, _ result: String?, nodes: [String]?, highlight: Int?) -> OverviewExampleStep {
        var step = OverviewExampleStep(action: action)
        step.label = label
        step.result = result
        if let nodes {
            step.visual = OverviewStepVisual(kind: .flow, nodes: nodes, highlight: highlight)
        }
        return step
    }

    @Test("the same flow on every step, its highlight moving a box a step, is dropped, and so are results that repeat the label")
    func sameFlow() {
        let nodes = ["If", "Then", "Test"]
        var example = OverviewWorkedExample(steps: [
            step("If", "A binding rent cap is imposed on the city", "if", nodes: nodes, highlight: 0),
            step("Then", "Predict that the number of apartments offered will fall", "then", nodes: nodes, highlight: 1),
            step("Test", "Compare the predicted reduction to actual rental market data", "test", nodes: nodes, highlight: 2),
        ])
        example = OverviewReview.withoutEchoes(example)
        #expect(example.steps.allSatisfy { $0.visual == nil })
        #expect(example.steps.allSatisfy { $0.result == nil })
    }

    @Test("the same flow on every step goes even with no highlight")
    func sameFlowNoHighlight() {
        let nodes = ["Initial Market Price", "Frost Shifts Supply Left", "Price Rises", "Surplus Reallocated"]
        var example = OverviewWorkedExample(steps: [
            step("Measure", "Calculate the area above the original price", "Regions A + B + C", nodes: nodes, highlight: nil),
            step("Track", "Shift the supply curve leftward", "Price rises", nodes: nodes, highlight: nil),
        ])
        example = OverviewReview.withoutEchoes(example)
        #expect(example.steps.allSatisfy { $0.visual == nil })
    }

    @Test("a flow that restates its own step goes; one that adds something stays; a real result stays")
    func echoedFlow() {
        var example = OverviewWorkedExample(steps: [
            step("Identify trade-off", "Attempt to increase food production while remaining on the frontier",
                 "Clean air levels must drop", nodes: ["Increase food", "Clean air drops"], highlight: 1),
            step("Price the line", "Count the hours spent waiting", "$240 a cottage",
                 nodes: ["Cap at $680", "Search grows", "Full price $920"], highlight: 2),
        ])
        example = OverviewReview.withoutEchoes(example)
        #expect(example.steps[0].visual == nil)
        #expect(example.steps[1].visual != nil)
        #expect(example.steps[1].result == "$240 a cottage")
    }

    @Test("the same flow on two of four steps is the example's outline, and goes; a flow on one step that adds something stays")
    func repeatedFlow() {
        let nodes = ["Demand increases", "Price is frozen", "Calculate gap"]
        var example = OverviewWorkedExample(steps: [
            step("Freeze price", "The government mandates that rent stays at $3,000", "Price = $3,000", nodes: nodes, highlight: 1),
            step("Measure demand", "Count how many want an apartment at the limit", "Qd = 120", nodes: nil, highlight: nil),
            step("Measure supply", "Count the apartments offered at the limit", "Qs = 100", nodes: ["Cap at $680", "Search grows"], highlight: 0),
            step("Find the gap", "Subtract quantity supplied from quantity demanded", "Shortage = 20", nodes: nodes, highlight: 2),
        ])
        example = OverviewReview.withoutEchoes(example)
        #expect(example.steps[0].visual == nil && example.steps[3].visual == nil)
        #expect(example.steps[2].visual != nil)
    }
}

@Suite("Money written as money")
struct MoneySignTests {
    @Test("spelled-out dollar amounts become dollar signs; words and other numbers are left alone")
    func amounts() {
        #expect(OverviewReview.moneySigns("rent of 3,000 dollars while the freeze is also 3,000 dollars") == "rent of $3,000 while the freeze is also $3,000")
        #expect(OverviewReview.moneySigns("a wage of 7 dollars an hour, 1 dollar more, 1.50 dollars a gallon")
                == "a wage of $7 an hour, $1 more, $1.50 a gallon")
        #expect(OverviewReview.moneySigns("parking passes for zero dollars, a few dollars, 30 units") == "parking passes for zero dollars, a few dollars, 30 units")
    }

    @Test("a whole lesson is rewritten, its graph kept")
    func lesson() {
        var section = OverviewSection(heading: "Rent", paragraphs: ["The rent is frozen at 3,000 dollars."])
        var chart = OverviewChart(kind: "market")
        chart.demand = [[100, 4000], [120, 3000]]; chart.supply = [[100, 3000], [100, 4000]]; chart.ceiling = 3000
        section.chart = chart
        let document = OverviewDocument(objectives: ["Find a full price of 4,000 dollars"], sections: [section], takeaways: [], formulas: [])
        let cleaned = OverviewReview.withMoneySigns(document)
        #expect(cleaned.sections[0].paragraphs == ["The rent is frozen at $3,000."])
        #expect(cleaned.objectives == ["Find a full price of $4,000"])
        #expect(cleaned.sections[0].chart == chart)
    }
}
