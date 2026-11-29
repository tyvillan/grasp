#if DEBUG && os(macOS)
import SwiftUI
import GRASPCore

/// Debug builds only: `GRASP_RENDER_CHARTS=<charts.json>` draws each
/// `OverviewChart` in the file to `<charts.json>-<n>.png`, in dark and light,
/// and quits. For checking a graph's layout without opening a library.
enum ChartSnapshots {
    @MainActor static func renderIfAsked() {
        guard let path = ProcessInfo.processInfo.environment["GRASP_RENDER_CHARTS"],
              let data = FileManager.default.contents(atPath: path),
              let charts = try? JSONDecoder().decode([OverviewChart].self, from: data)
        else { return }
        for (index, chart) in charts.enumerated() {
            for scheme in [ColorScheme.dark, .light] {
                let view = EconChartCard(chart: chart)
                    .frame(width: 620)
                    .padding(20)
                    .background(GRASPColor.canvas)
                    .environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                      let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { continue }
                try? png.write(to: URL(fileURLWithPath: "\(path)-\(index)-\(scheme == .dark ? "dark" : "light").png"))
            }
        }
        exit(0)
    }
}
#endif
