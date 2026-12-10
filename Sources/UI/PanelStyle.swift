import AppKit
import SwiftUI

// Shared by horizontal history, vertical history and sequential paste.
enum PanelStyle {
    fileprivate static let material: NSVisualEffectView.Material = .popover
    fileprivate static let cornerRadius: CGFloat = 17
    static var opaqueBackground: Color { Color(nsColor: .windowBackgroundColor) }
    static var selectionBackground: Color { Color(nsColor: .selectedContentBackgroundColor) }
    static var selectionText: Color { Color(nsColor: .alternateSelectedControlTextColor) }
    static var cardBackground: Color { Color(nsColor: .textBackgroundColor) }
    static var primaryText: Color { Color(nsColor: .labelColor) }
    static var secondaryText: Color { Color(nsColor: .secondaryLabelColor) }

    static func background(isSelected: Bool, isCard: Bool = false) -> Color {
        isSelected ? selectionBackground : (isCard ? cardBackground : .clear)
    }

    static func text(isSelected: Bool, secondary: Bool = false) -> Color {
        isSelected ? selectionText : (secondary ? secondaryText : primaryText)
    }

    fileprivate static func makeMaterialView() -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        // Nonactivating panels should retain their material while another app is active.
        view.state = .active
        return view
    }

    static func makeRoundedContentView<Content: View>(rootView: Content) -> NSVisualEffectView {
        let materialView = makeMaterialView()
        // AppKit derives the window shadow from its content view's material mask.
        materialView.maskImage = roundedMask

        let host = NSHostingView(rootView: rootView)
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        materialView.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: materialView.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: materialView.trailingAnchor),
            host.topAnchor.constraint(equalTo: materialView.topAnchor),
            host.bottomAnchor.constraint(equalTo: materialView.bottomAnchor)
        ])
        return materialView
    }

    private static let roundedMask: NSImage = {
        let radius = cornerRadius
        let side = 2 * radius + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { bounds in
            NSColor.white.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }()
}

private struct NativePanelMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        PanelStyle.makeMaterialView()
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = PanelStyle.material
    }
}

struct PanelBackground: ViewModifier {
    var fullWidth = false
    var usesWindowMaterial = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder private var material: some View {
        if reduceTransparency { PanelStyle.opaqueBackground }
        else if !usesWindowMaterial { NativePanelMaterial().allowsHitTesting(false) }
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if fullWidth {
            content
                .background { material }
        } else {
            let shape = RoundedRectangle(cornerRadius: PanelStyle.cornerRadius,
                                         style: usesWindowMaterial ? .circular : .continuous)
            content
                .background { material }
                .overlay { shape.strokeBorder(.primary.opacity(0.12)).allowsHitTesting(false) }
                .clipShape(shape)
        }
    }
}

