import SwiftUI
import AppKit

/// Scrolling past the end of Home, Calendar, Study guides or Library moves
/// on to the next of the four, in the sidebar's order, and scrolling past
/// the top goes back. A page only moves on when the scroll view under the
/// pointer was already at that end when the gesture began, so a fast scroll
/// that merely reaches the bottom never flips the page by accident; a hint
/// fills as you keep going and the page changes when it's full.
enum PageFlow {
    static let order = [ContentView.homeRoute, ContentView.calendarRoute,
                        ContentView.studyGuideRoute, ContentView.libraryRoute]

    static func title(of route: String) -> String {
        switch route {
        case ContentView.homeRoute: return "Home"
        case ContentView.calendarRoute: return "Calendar"
        case ContentView.studyGuideRoute: return "Study guides"
        default: return "Library"
        }
    }

    /// The page one step away in `direction` (+1 down, -1 up), or nil past either end.
    static func neighbor(of route: String?, _ direction: Int) -> String? {
        guard let route, let index = order.firstIndex(of: route) else { return nil }
        let next = index + direction
        return order.indices.contains(next) ? order[next] : nil
    }

    /// How far past the end you scroll, in points, before the page changes.
    static let threshold: CGFloat = 170
}

@MainActor @Observable
final class PageFlowTracker {
    /// 0 to 1: how full the hint is.
    private(set) var progress: CGFloat = 0
    /// +1 when heading to the next page, -1 to the previous one.
    private(set) var direction = 0

    /// Whether the current page takes part, and which way it can go.
    @ObservationIgnored var canGo: (Int) -> Bool = { _ in false }
    /// The window x where the page starts (pointer events left of it, over the sidebar, are ignored).
    @ObservationIgnored var pageMinX: () -> CGFloat = { 0 }
    @ObservationIgnored var onFlip: (Int) -> Void = { _ in }

    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var accumulated: CGFloat = 0
    @ObservationIgnored private var armedDown = false
    @ObservationIgnored private var armedUp = false
    @ObservationIgnored private var consumed = false
    @ObservationIgnored private var lastEvent = Date.distantPast

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        reset(animated: false)
    }

    private func handle(_ event: NSEvent) {
        guard let window = event.window, window.attachedSheet == nil, !window.isSheet,
              event.locationInWindow.x >= pageMinX(),
              abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX)
        else { return }
        // Momentum after the fingers lift never counts: only a deliberate push does.
        guard event.momentumPhase.isEmpty else { return }

        let now = Date()
        let wheel = event.phase.isEmpty
        let begins = event.phase.contains(.began) || (wheel && now.timeIntervalSince(lastEvent) > 0.4)
        lastEvent = now
        let edges = Self.edges(under: event)
        if begins {
            consumed = false
            accumulated = 0
            armedDown = edges.bottom && canGo(1)
            armedUp = edges.top && canGo(-1)
        }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            reset(animated: true)
            consumed = false
            return
        }
        guard !consumed else { return }

        // Negative scrollingDeltaY scrolls the content toward its end.
        let push = -event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 12)
        let way = push > 0 ? 1 : -1
        guard (way == 1 && armedDown && edges.bottom) || (way == -1 && armedUp && edges.top) else {
            if accumulated > 0 { reset(animated: true) }
            return
        }
        if direction != way { accumulated = 0; direction = way }
        accumulated += abs(push)
        progress = min(1, accumulated / PageFlow.threshold)
        if progress >= 1 {
            consumed = true
            let way = direction
            reset(animated: false)
            onFlip(way)
        }
    }

    private func reset(animated: Bool) {
        accumulated = 0
        if animated {
            withAnimation(Motion.fade) { progress = 0 }
        } else {
            progress = 0
        }
    }

    /// Whether the scroll view under the pointer is at its top and its bottom.
    /// A page with nothing to scroll is at both.
    private static func edges(under event: NSEvent) -> (top: Bool, bottom: Bool) {
        guard let content = event.window?.contentView else { return (false, false) }
        let point = content.convert(event.locationInWindow, from: nil)
        var view = content.hitTest(point)
        while let current = view, !(current is NSScrollView) { view = current.superview }
        guard let scroll = view as? NSScrollView, let document = scroll.documentView else { return (true, true) }
        let visible = scroll.contentView.bounds
        let height = document.bounds.height
        if height <= visible.height + 1 { return (true, true) }
        let slack: CGFloat = 2
        if document.isFlipped {
            return (visible.minY <= document.bounds.minY + slack, visible.maxY >= document.bounds.maxY - slack)
        } else {
            return (visible.maxY >= document.bounds.maxY - slack, visible.minY <= document.bounds.minY + slack)
        }
    }
}

/// The hint at the page's bottom (or top) edge while you scroll past it:
/// the next page's name in a pill that fills as you keep going.
struct PageFlowHint: View {
    let title: String
    let direction: Int
    let progress: CGFloat

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: direction > 0 ? "chevron.down" : "chevron.up")
                .font(.graspUI(size: 11, weight: .semibold))
            Text(progress >= 0.98 ? title : "Keep scrolling for \(title)")
                .font(.graspUI(size: 12, weight: .semibold))
        }
        .foregroundStyle(GRASPColor.textPrimary)
        .padding(.horizontal, 16).padding(.vertical, 9)
        .background {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(GRASPColor.surfaceRaised)
                    Capsule().fill(GRASPColor.accent.opacity(0.28))
                        .frame(width: geometry.size.width * progress)
                }
            }
        }
        .overlay(Capsule().stroke(GRASPColor.accent.opacity(0.35 + 0.5 * progress)))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
        .opacity(Double(min(1, progress * 2.2)))
        .scaleEffect(0.92 + 0.08 * progress)
        .offset(y: CGFloat(direction) * (1 - progress) * 14)
        .allowsHitTesting(false)
    }
}

/// The page change itself: the old page dims, drifts away and softens; the
/// new one rises in from the direction you scrolled, out of a blur.
struct PageFade: ViewModifier {
    let opacity: Double
    let offset: CGFloat
    let blur: CGFloat
    let scale: CGFloat

    func body(content: Content) -> some View {
        content
            .opacity(opacity)
            .blur(radius: blur)
            .scaleEffect(scale)
            .offset(y: offset)
    }
}

extension AnyTransition {
    static func pageFlow(direction: Int) -> AnyTransition {
        guard !Motion.isReduced else { return .opacity }
        let d = CGFloat(direction == 0 ? 1 : direction)
        return .asymmetric(
            insertion: .modifier(active: PageFade(opacity: 0, offset: 48 * d, blur: 14, scale: 0.98),
                                 identity: PageFade(opacity: 1, offset: 0, blur: 0, scale: 1)),
            removal: .modifier(active: PageFade(opacity: 0, offset: -36 * d, blur: 10, scale: 1.015),
                               identity: PageFade(opacity: 1, offset: 0, blur: 0, scale: 1)))
    }
}
