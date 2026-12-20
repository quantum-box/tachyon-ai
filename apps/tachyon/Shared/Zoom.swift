import SwiftUI

/// The chat window's magnification (⌘+ / ⌘- / ⌘0). Text is laid out at the larger
/// size rather than scaled as an image, so it stays sharp and still wraps to the window.
enum Zoom {
    static let range: ClosedRange<CGFloat> = 0.8...2.0
    static let step: CGFloat = 0.1

    static func clamped(_ value: CGFloat) -> CGFloat {
        // Rounded so repeated steps land back on exactly 1.0.
        let rounded = (value * 10).rounded() / 10
        return min(max(rounded, range.lowerBound), range.upperBound)
    }
}

/// The platform's standard text sizes, in points at 100%.
enum TextSize {
    case caption
    case callout
    case body
    case title3
    case title2
    case title

    #if os(macOS)
    var points: CGFloat {
        switch self {
        case .caption: return 10
        case .callout: return 12
        case .body: return 13
        case .title3: return 15
        case .title2: return 17
        case .title: return 22
        }
    }
    #else
    var textStyle: Font.TextStyle {
        switch self {
        case .caption: return .caption
        case .callout: return .callout
        case .body: return .body
        case .title3: return .title3
        case .title2: return .title2
        case .title: return .title
        }
    }
    #endif
}

private struct ZoomKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

extension EnvironmentValues {
    var zoom: CGFloat {
        get { self[ZoomKey.self] }
        set { self[ZoomKey.self] = newValue }
    }
}

private struct ZoomedFont: ViewModifier {
    @Environment(\.zoom) private var zoom
    let size: TextSize
    let weight: Font.Weight
    let design: Font.Design

    func body(content: Content) -> some View {
        #if os(macOS)
        content.font(.system(size: size.points * zoom, weight: weight, design: design))
        #else
        // iPhone and iPad use the reader’s Dynamic Type setting.
        content.font(.system(size.textStyle, design: design, weight: weight))
        #endif
    }
}

extension View {
    /// A system font that follows the window's magnification.
    func zoomedFont(_ size: TextSize = .body, weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        modifier(ZoomedFont(size: size, weight: weight, design: design))
    }
}
