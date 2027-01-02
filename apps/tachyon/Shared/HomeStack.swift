import SwiftUI

/// One screen over its list. Dragging from the left edge uncovers the list
/// under the finger, like the system's own back gesture, which is not
/// available because these screens draw their own header.
struct HomeStack<Base: View, Top: View>: View {
    let showsTop: Bool
    var canSwipe = true
    let back: () -> Void
    @ViewBuilder let base: () -> Base
    @ViewBuilder let top: () -> Top

    @State private var width: CGFloat = 0
    @State private var offset: CGFloat = 0
    @State private var dragging = false
    @State private var settling = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let hidden = max(0, min(1, width > 0 ? 1 - offset / width : 1))
        ZStack {
            // The list stays under the top screen. Building it when a drag
            // starts held the first movement back by a quarter of a second.
            base()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .offset(x: showsTop && !reduceMotion ? -width * 0.3 * hidden : 0)
                .overlay {
                    Color.black.opacity(showsTop ? 0.12 * hidden : 0).ignoresSafeArea().allowsHitTesting(false)
                }
                .allowsHitTesting(!showsTop)
                .accessibilityHidden(showsTop)
            if showsTop {
                top()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background {
                        HomeStyle.paper
                            .shadow(color: .black.opacity(dragging ? 0.16 : 0), radius: 12)
                            .ignoresSafeArea()
                    }
                    .overlay(alignment: .leading) {
                        // The shadow alone can't be seen in Dark Mode. Keep the line in
                        // place: one added during the drag could stay behind the edge.
                        Rectangle().fill(.separator).frame(width: 1)
                            .ignoresSafeArea(edges: .vertical)
                            .opacity(dragging ? 1 : 0)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                    .offset(x: offset)
                    .allowsHitTesting(!dragging)
                    .accessibilityAction(.escape, back)
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                    .zIndex(1)
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.3), value: showsTop)
        // On iPad the stack can be one of two columns. Keep a moving screen
        // inside its column, but let it reach under the status bar.
        .clipShape(HomeStackClip())
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        #if os(iOS)
        .gesture(HomeEdgePan(enabled: showsTop && canSwipe, changed: drag, ended: release))
        #endif
    }

    #if os(iOS)
    private func drag(_ x: CGFloat) {
        guard !settling else { return }
        if !dragging {
            dragging = true
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        offset = max(0, min(width, x))
    }

    private func release(_ velocity: CGFloat?) {
        guard dragging, !settling else { return }
        let leaves = HomeSwipe.leaves(offset: offset, width: width, velocity: velocity)
        settling = true
        withAnimation(.snappy(duration: 0.22)) {
            offset = leaves ? width : 0
        } completion: {
            // The list is already in place. Swap the screens without the push animation.
            var swap = Transaction()
            swap.disablesAnimations = true
            withTransaction(swap) {
                if leaves { back() }
                offset = 0
                dragging = false
                settling = false
            }
        }
    }
    #endif
}

enum HomeSwipe {
    /// `velocity` is nil when the system cancelled the touch.
    static func leaves(offset: CGFloat, width: CGFloat, velocity: CGFloat?) -> Bool {
        guard let velocity, width > 0 else { return false }
        if velocity < -200 { return false }
        return offset > width * 0.4 || (velocity > 500 && offset > 20)
    }
}

extension View {
    /// For a cover with its own back button. The cover leaves the way it came.
    func homeSwipeBack(enabled: Bool = true, _ back: @escaping () -> Void) -> some View {
        #if os(iOS)
        // The margin beside the content has to take the touch too.
        contentShape(Rectangle())
            .gesture(HomeEdgePan(enabled: enabled, changed: { _ in }, ended: { velocity in
                if let velocity, velocity > 0 { back() }
            }))
        #else
        self
        #endif
    }
}

private struct HomeStackClip: Shape {
    func path(in rect: CGRect) -> Path { Path(rect.insetBy(dx: 0, dy: -200)) }
}

#if os(iOS)
/// UIScreenEdgePanGestureRecognizer accepts only the outermost few points
/// here, so use a pan that takes the same width as the system's back gesture.
private struct HomeEdgePan: UIGestureRecognizerRepresentable {
    let enabled: Bool
    let changed: (CGFloat) -> Void
    /// The speed at the end of the drag, or nil if it was cancelled.
    let ended: (CGFloat?) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private static let reach: CGFloat = 24

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let window = touch.window else { return false }
            return touch.location(in: window).x <= window.safeAreaInsets.left + Self.reach
        }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer else { return false }
            let speed = pan.velocity(in: pan.view)
            return speed.x > abs(speed.y)
        }

        /// Scrolling, a row's swipe action and SwiftUI's own gestures wait until
        /// a touch at the edge turns out not to be a swipe. Other touches never
        /// reach this recognizer, so nothing waits for them.
        func gestureRecognizer(_ gesture: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            !(other.delegate is Coordinator)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let gesture = UIPanGestureRecognizer()
        gesture.maximumNumberOfTouches = 1
        gesture.delegate = context.coordinator
        gesture.isEnabled = enabled
        return gesture
    }

    func updateUIGestureRecognizer(_ gesture: UIPanGestureRecognizer, context: Context) {
        if gesture.isEnabled != enabled { gesture.isEnabled = enabled }
    }

    func handleUIGestureRecognizerAction(_ gesture: UIPanGestureRecognizer, context: Context) {
        switch gesture.state {
        case .began, .changed: changed(gesture.translation(in: gesture.view).x)
        case .ended: ended(gesture.velocity(in: gesture.view).x)
        case .cancelled, .failed: ended(nil)
        default: break
        }
    }
}
#endif
