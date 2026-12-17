import SwiftUI

/// App actions share geometry. Keep system menus, dialogs, pickers and toolbars native.
struct StudioButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, destructive, link, icon, row }
    let kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, kind: kind)
    }

    // Keep hover local to each button, even when a container supplies the style.
    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let kind: Kind
        @Environment(\.isEnabled) private var enabled
        @Environment(\.colorScheme) private var scheme
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.isFocused) private var focused
        @State private var hovered = false

        private var accent: Color {
            scheme == .light ? InvoiceStudio.cobalt : Color(red: 0.55, green: 0.75, blue: 1)
        }

        private var ink: Color {
            if kind == .destructive || configuration.role == .destructive {
                return scheme == .light ? Color(red: 0.70, green: 0.12, blue: 0.13) : Color(red: 1, green: 0.59, blue: 0.56)
            }
            return accent
        }

        private var highlight: Double {
            guard enabled else { return 0 }
            return configuration.isPressed ? 0.17 : hovered ? 0.08 : 0
        }

        private var shape: RoundedRectangle {
            RoundedRectangle(cornerRadius: kind == .row || kind == .link ? 5 : 9, style: .continuous)
        }

        @ViewBuilder private var face: some View {
            switch kind {
            case .primary, .secondary, .destructive:
                let primary = kind == .primary
                configuration.label
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(primary ? Color.white : ink)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 15).padding(.vertical, 7)
                    .frame(minWidth: 68, minHeight: 36)
                    .background {
                        if primary {
                            shape.fill(LinearGradient(colors: [InvoiceStudio.cobalt, InvoiceStudio.emphasis],
                                                      startPoint: .top, endPoint: .bottom))
                                .brightness(enabled && hovered && !configuration.isPressed ? 0.045 : 0)
                                .overlay(shape.fill(.black.opacity(configuration.isPressed ? 0.16 : 0)))
                        } else {
                            shape.fill(InvoiceStudio.paper).overlay(shape.fill(ink.opacity(highlight)))
                        }
                    }
                    .overlay {
                        let stronger = contrast == .increased || (enabled && hovered)
                        shape.strokeBorder((primary ? Color.white : ink).opacity(stronger ? 0.85 : primary ? 0.12 : 0.40),
                                           lineWidth: contrast == .increased ? 1.5 : 1)
                    }
            case .link:
                configuration.label
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(ink)
                    .underline(enabled && hovered)
                    .frame(minHeight: 24)
                    .background(shape.fill(ink.opacity(configuration.isPressed ? 0.12 : 0)))
            case .icon:
                configuration.label
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(ink)
                    .frame(width: 26, height: 26)
                    .background(shape.fill(ink.opacity(highlight)))
            case .row:
                configuration.label.background(shape.fill(accent.opacity(highlight)))
            }
        }

        var body: some View {
            face
                .contentShape(shape)
                .overlay {
                    if focused && enabled {
                        shape.inset(by: -2).stroke(accent, lineWidth: 2).allowsHitTesting(false)
                    }
                }
                .opacity(enabled ? 1 : contrast == .increased ? 0.72 : 0.50)
                .onHover { hovered = $0 }
        }
    }
}

extension ButtonStyle where Self == StudioButtonStyle {
    static var studioPrimary: Self { Self(kind: .primary) }
    static var studioSecondary: Self { Self(kind: .secondary) }
    static var studioDestructive: Self { Self(kind: .destructive) }
    static var studioLink: Self { Self(kind: .link) }
    static var studioIcon: Self { Self(kind: .icon) }
    static var studioRow: Self { Self(kind: .row) }
}
