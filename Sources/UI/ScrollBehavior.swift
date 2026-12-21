import AppKit
import SwiftUI

struct HistoryWheel {
    static func horizontalDistance(for event: NSEvent) -> CGFloat? {
        let modifiers = event.modifierFlags
        guard event.scrollingDeltaX == 0, event.scrollingDeltaY != 0,
              modifiers.intersection([.control, .option, .command]).isEmpty else { return nil }

        let hasGesturePhase = !event.phase.isEmpty || !event.momentumPhase.isEmpty
        guard !hasGesturePhase || modifiers.contains(.shift) else { return nil }

        // AppKit reports precise deltas in points and conventional wheel deltas in lines.
        return event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 48)
    }
}

struct NativeScrollBehavior: NSViewRepresentable {
    func makeNSView(context: Context) -> ScrollAttachment { ScrollAttachment() }
    func updateNSView(_ view: ScrollAttachment, context: Context) { view.configureIndicatorsSoon() }

    static func dismantleNSView(_ view: ScrollAttachment, coordinator: ()) {
        view.stopObserving()
    }

    final class ScrollAttachment: NSView {
        private var styleObserver: NSObjectProtocol?
        private var configurationPending = false

        init() {
            super.init(frame: .zero)
            setAccessibilityElement(false)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("Use init()") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopObserving()
            guard window != nil else { return }

            styleObserver = NotificationCenter.default.addObserver(forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                                                                  object: nil, queue: .main) { [weak self] _ in
                self?.configureIndicatorsSoon()
            }
            configureIndicatorsSoon()
        }

        override func layout() {
            super.layout()
            configureIndicatorsSoon()
        }

        func stopObserving() {
            if let styleObserver { NotificationCenter.default.removeObserver(styleObserver) }
            styleObserver = nil
        }

        func configureIndicatorsSoon() {
            guard window != nil, !configurationPending else { return }
            configurationPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                configurationPending = false
                guard let content = window?.contentView else { return }
                for scrollView in Self.scrollViews(in: content) where scrollView.hasVerticalScroller {
                    if scrollView.scrollerStyle != .overlay { scrollView.scrollerStyle = .overlay }
                }
            }
        }

        private static func scrollViews(in view: NSView) -> [NSScrollView] {
            var matches: [NSScrollView] = []
            if let scroll = view as? NSScrollView { matches.append(scroll) }
            for child in view.subviews { matches.append(contentsOf: scrollViews(in: child)) }
            return matches
        }
    }
}
