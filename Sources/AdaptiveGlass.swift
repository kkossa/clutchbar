import SwiftUI

/// Wraps `GlassEffectContainer` on macOS 26+ (when compiled with `-DUSE_LIQUID_GLASS`),
/// and passes content through directly on macOS 14–15.
struct AdaptiveGlassContainer<Content: View>: View {
    let spacing: CGFloat?
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        #if USE_LIQUID_GLASS
        if #available(macOS 26.0, *) {
            if let spacing {
                GlassEffectContainer(spacing: spacing, content: content)
            } else {
                GlassEffectContainer(content: content)
            }
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}

extension View {
    /// Applies Liquid Glass on macOS 26+ (`-DUSE_LIQUID_GLASS`) or native `.ultraThinMaterial` on macOS 14–15.
    @ViewBuilder
    func adaptiveGlass<S: InsettableShape>(
        tint: Color? = nil,
        interactive: Bool = false,
        in shape: S
    ) -> some View {
        #if USE_LIQUID_GLASS
        if #available(macOS 26.0, *) {
            let style: Glass = {
                var glass = Glass.regular
                if let tint {
                    glass = glass.tint(tint)
                }
                if interactive {
                    glass = glass.interactive()
                }
                return glass
            }()
            self.glassEffect(style, in: shape)
        } else {
            self.fallbackMaterialSurface(tint: tint, in: shape)
        }
        #else
        self.fallbackMaterialSurface(tint: tint, in: shape)
        #endif
    }

    @ViewBuilder
    private func fallbackMaterialSurface<S: InsettableShape>(
        tint: Color?,
        in shape: S
    ) -> some View {
        self.background {
            shape
                .fill(.ultraThinMaterial)
                .overlay {
                    if let tint {
                        shape.fill(tint)
                    }
                }
                .overlay {
                    shape.strokeBorder(
                        tint != nil ? Color.primary.opacity(0.16) : Color.primary.opacity(0.10),
                        lineWidth: 0.75
                    )
                }
        }
    }

    @ViewBuilder
    func adaptiveGlassButtonStyle() -> some View {
        #if USE_LIQUID_GLASS
        if #available(macOS 26.0, *) {
            self.buttonStyle(.glass)
        } else {
            self.buttonStyle(.bordered)
        }
        #else
        self.buttonStyle(.bordered)
        #endif
    }

    @ViewBuilder
    func adaptiveProminentButtonStyle() -> some View {
        #if USE_LIQUID_GLASS
        if #available(macOS 26.0, *) {
            self.buttonStyle(.glassProminent)
        } else {
            self.buttonStyle(.borderedProminent)
        }
        #else
        self.buttonStyle(.borderedProminent)
        #endif
    }
}
