import AppKit
import SwiftUI

/// Quiet, compact inline mode chip (`28pt` default height) used in the Row 3 footer.
/// Styled to stay visually subordinate to the primary sliders and presets — using a soft translucent
/// accent tint and accent icon when active rather than a loud solid accent block.
struct ModeChipButton: View {
    let title: String
    let symbolName: String
    let isOn: Bool
    var height: CGFloat = 28
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var isHovered: Bool = false

    private var needsHighContrastOutline: Bool {
        AccessibilityAppearance.prefersHighContrastOutline(
            reduceTransparency: reduceTransparency,
            colorSchemeContrast: colorSchemeContrast
        )
    }

    private var chipBackground: Color {
        if isOn {
            return Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.12)
        }
        if isHovered {
            return colorScheme == .dark
                ? Color.white.opacity(0.09)
                : Color.black.opacity(0.055)
        }
        return colorScheme == .dark
            ? Color.white.opacity(0.04)
            : Color.black.opacity(0.025)
    }

    private var borderStrokeColor: Color? {
        if isOn {
            return Color.accentColor.opacity(colorScheme == .dark ? 0.35 : 0.24)
        }
        if needsHighContrastOutline {
            return Color(nsColor: .separatorColor)
        }
        return nil
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                Image(systemName: symbolName)
                    .font(.system(size: 11, weight: isOn ? .semibold : .medium))
                    .foregroundStyle(isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))

                Text(title)
                    .font(.system(size: 11, weight: isOn ? .medium : .regular))
                    .foregroundStyle(isOn ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background {
                Capsule(style: .continuous)
                    .fill(chipBackground)
            }
            .overlay {
                if let borderStrokeColor {
                    Capsule(style: .continuous)
                        .strokeBorder(borderStrokeColor, lineWidth: needsHighContrastOutline ? 1 : 0.5)
                }
            }
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .animation(.easeOut(duration: 0.14), value: isOn)
        .accessibilityRepresentation {
            Toggle(
                title,
                isOn: Binding(
                    get: { isOn },
                    set: { _ in action() }
                )
            )
        }
    }
}
