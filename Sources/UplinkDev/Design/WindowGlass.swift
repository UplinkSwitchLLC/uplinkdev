import AppKit
import Core
import SwiftUI

extension View {
    func glassWindowGround() -> some View {
        modifier(WindowGroundModifier())
    }
}

private struct WindowGroundModifier: ViewModifier {
    @AppStorage(WindowGround.defaultsKey) private var stored = WindowGround.standard.rawValue
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var frosting: Double {
        WindowGround.frosting(increasedContrast: contrast == .increased)
    }

    func body(content: Content) -> some View {
        let ground = WindowGround.shown(stored: stored, reduceTransparency: reduceTransparency)
        content
            .scrollEdgeEffectStyle(ground.isSeeThrough ? .soft : nil, for: .top)
            .toolbarBackgroundVisibility(ground.isSeeThrough ? .hidden : .automatic, for: .windowToolbar)
            .containerBackground(for: .window) {
                ZStack {
                    if !ground.isSeeThrough { Palette.windowBackground }
                    WindowBackdrop(ground: ground)
                    if ground == .frosted { Palette.windowBackground.opacity(frosting) }
                }
                .ignoresSafeArea()
            }
    }
}

struct WindowBackdrop: NSViewRepresentable {
    let ground: WindowGround

    func makeNSView(context: Context) -> BackdropView { BackdropView() }

    func updateNSView(_ view: BackdropView, context: Context) { view.show(ground) }

    final class BackdropView: NSView {
        private var ground: WindowGround?

        func show(_ wanted: WindowGround) {
            if ground != wanted {
                ground = wanted
                subviews.forEach { $0.removeFromSuperview() }
                if let effect = Self.effect(for: wanted) {
                    effect.frame = bounds
                    effect.autoresizingMask = [.width, .height]
                    addSubview(effect)
                }
            }
            applyToWindow()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyToWindow()
        }

        private func applyToWindow() {
            guard let window, let ground else { return }
            let opaque = !ground.isSeeThrough
            if window.isOpaque != opaque {
                window.isOpaque = opaque
                window.invalidateShadow()
            }
            let separator: NSTitlebarSeparatorStyle = opaque ? .automatic : .none
            if window.titlebarSeparatorStyle != separator { window.titlebarSeparatorStyle = separator }
        }

        private static func effect(for ground: WindowGround) -> NSView? {
            switch ground {
            case .solid:
                return nil
            case .glass, .frosted:
                let glass = NSGlassEffectView()
                glass.cornerRadius = 0
                return glass
            }
        }
    }
}
