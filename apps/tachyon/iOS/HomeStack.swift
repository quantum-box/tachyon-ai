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
    /// The list exists during a drag only, so a covered list does no work.
    @State private var dragging = false
    @State private var settling = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let hidden = max(0, min(1, width > 0 ? 1 - offset / width : 1))
        ZStack {
            if !showsTop || dragging {
                base()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .offset(x: showsTop && !reduceMotion ? -width * 0.3 * hidden : 0)
                    .overlay {
                        if showsTop {
                            Color.black.opacity(0.12 * hidden).ignoresSafeArea()
                        }
                    }
                    .allowsHitTesting(!showsTop)
                    .accessibilityHidden(showsTop)
                    .transition(reduceMotion ? .opacity : .offset(x: -width * 0.3))
            }
            if showsTop {
                top()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background {
                        HomeStyle.paper
                            .shadow(color: .black.opacity(dragging ? 0.16 : 0), radius: 12)
                            .ignoresSafeArea()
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
        .gesture(HomeEdgePan(enabled: showsTop && canSwipe, changed: drag, ended: release))
    }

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
    func homeSwipeBack(_ back: @escaping () -> Void) -> some View {
        gesture(HomeEdgePan(enabled: true, changed: { _ in }, ended: { velocity in
            if let velocity, velocity > 0 { back() }
        }))
        .accessibilityAction(.escape, back)
    }
}

private struct HomeStackClip: Shape {
    func path(in rect: CGRect) -> Path { Path(rect.insetBy(dx: 0, dy: -200)) }
}

private struct HomeEdgePan: UIGestureRecognizerRepresentable {
    let enabled: Bool
    let changed: (CGFloat) -> Void
    /// The speed at the end of the drag, or nil if it was cancelled.
    let ended: (CGFloat?) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        /// A list, a code block or a row's swipe action starts only after the edge is ruled out.
        func gestureRecognizer(_ gesture: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && !(other is UIScreenEdgePanGestureRecognizer)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIScreenEdgePanGestureRecognizer {
        let gesture = UIScreenEdgePanGestureRecognizer()
        gesture.edges = .left
        gesture.delegate = context.coordinator
        gesture.isEnabled = enabled
        return gesture
    }

    func updateUIGestureRecognizer(_ gesture: UIScreenEdgePanGestureRecognizer, context: Context) {
        if gesture.isEnabled != enabled { gesture.isEnabled = enabled }
    }

    func handleUIGestureRecognizerAction(_ gesture: UIScreenEdgePanGestureRecognizer, context: Context) {
        switch gesture.state {
        case .began, .changed: changed(gesture.translation(in: gesture.view).x)
        case .ended: ended(gesture.velocity(in: gesture.view).x)
        case .cancelled, .failed: ended(nil)
        default: break
        }
    }
}
