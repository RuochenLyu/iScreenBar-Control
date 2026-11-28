import AppKit
import SwiftUI

/// Centralized localization lookup for `Localizable.xcstrings`.
enum L10n {
    static func string(_ key: String) -> String {
        Bundle.main.localizedString(forKey: key, value: nil, table: "Localizable")
    }

    static func brightnessReadout(percent: Int, isAutoDimming: Bool) -> String {
        let formattedPercent = percent.formatted(.percent)
        guard isAutoDimming else {
            return formattedPercent
        }
        return String(format: string("slider.brightness.auto_fmt"), formattedPercent)
    }

    static var longestBrightnessReadoutSample: String {
        String(format: string("slider.brightness.auto_fmt"), 100.formatted(.percent))
    }

    static func presetTitle(_ preset: LightPreset) -> String {
        string(preset.localizationKey)
    }
}

enum AccessibilityAppearance {
    @MainActor
    static func prefersHighContrastOutline(
        reduceTransparency: Bool,
        colorSchemeContrast: ColorSchemeContrast
    ) -> Bool {
        reduceTransparency
            || colorSchemeContrast == .increased
            || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }
}

/// Non-reactive weak holder for an AppKit anchor `NSView`, avoiding `@State` mutations during SwiftUI updates.
@MainActor
final class WeakAnchorViewBox {
    weak var view: NSView?
}

/// Primary `304 × 176pt` zero-divider Control Center-style menu bar view.
/// Elevates presets and slim sliders as primary controls while keeping rare mode toggles in a quiet footer.
struct PopoverContentView: View {
    static let popoverWidth: CGFloat = 304
    static let popoverHeight: CGFloat = 176

    let store: LightStore
    let onShowMoreMenu: (NSView?) -> Void

    @Namespace private var presetAnimationNamespace
    @State private var moreButtonAnchor = WeakAnchorViewBox()
    @State private var isHoveringMore: Bool = false
    @State private var isHoveringPower: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var needsHighContrastOutline: Bool {
        AccessibilityAppearance.prefersHighContrastOutline(
            reduceTransparency: reduceTransparency,
            colorSchemeContrast: colorSchemeContrast
        )
    }

    var body: some View {
        Group {
            if store.isConnected {
                connectedLayout
            } else {
                disconnectedLayout
            }
        }
        .frame(width: Self.popoverWidth, height: Self.popoverHeight)
    }

    // MARK: - Connected Layout

    private var connectedLayout: some View {
        let showingBanner = store.isOfficialAppRunning
        let verticalPadding: CGFloat = showingBanner ? 8 : 15
        let groupGap: CGFloat = showingBanner ? 8 : 16
        let innerSliderGap: CGFloat = showingBanner ? 6 : 10
        let headerHeight: CGFloat = showingBanner ? 26 : 28
        let sliderHeight: CGFloat = showingBanner ? 22 : 24
        let chipHeight: CGFloat = showingBanner ? 26 : 28

        let sharedLongestReadout = store.isAutoDimming
            ? L10n.longestBrightnessReadoutSample
            : "6500K"
        let brightnessReadoutText = L10n.brightnessReadout(
            percent: store.brightness,
            isAutoDimming: store.isAutoDimming
        )

        return VStack(spacing: 0) {
            if showingBanner {
                conflictBanner
                    .padding(.bottom, 6)
            }

            row1Header(height: headerHeight)
                .padding(.bottom, groupGap)

            VStack(spacing: innerSliderGap) {
                CapsuleSlider(
                    style: .brightness,
                    symbolName: "sun.max.fill",
                    isPowerOn: store.isPowerOn,
                    value: store.brightness,
                    range: ScreenBarProtocol.brightnessRange,
                    step: 1,
                    readoutText: brightnessReadoutText,
                    longestReadoutSample: sharedLongestReadout,
                    accessibilityLabelText: L10n.string("a11y.brightness"),
                    accessibilityValueText: brightnessReadoutText,
                    height: sliderHeight,
                    onChange: { newValue, dragging in
                        store.setBrightness(newValue, isDragging: dragging)
                    },
                    onDragEnded: {
                        store.endBrightnessDrag()
                    }
                )

                CapsuleSlider(
                    style: .colorTemperature,
                    symbolName: "thermometer.sun",
                    isPowerOn: store.isPowerOn,
                    value: store.colorTemperature,
                    range: ScreenBarProtocol.colorTemperatureRange,
                    step: 100,
                    readoutText: "\(store.colorTemperature)K",
                    longestReadoutSample: sharedLongestReadout,
                    accessibilityLabelText: L10n.string("a11y.color_temperature"),
                    accessibilityValueText: "\(store.colorTemperature) K",
                    height: sliderHeight,
                    onChange: { newKelvin, dragging in
                        store.setColorTemperature(newKelvin, isDragging: dragging)
                    },
                    onDragEnded: {
                        store.endColorTemperatureDrag()
                    }
                )
            }
            .padding(.bottom, groupGap)

            HStack(spacing: 6) {
                ModeChipButton(
                    title: L10n.string("mode.auto_dimming"),
                    symbolName: "wand.and.rays",
                    isOn: store.isAutoDimming,
                    height: chipHeight
                ) {
                    store.toggleAutoDimming()
                }

                ModeChipButton(
                    title: L10n.string("mode.presence"),
                    symbolName: "person.wave.2",
                    isOn: store.isPresenceEnabled,
                    height: chipHeight
                ) {
                    store.togglePresence()
                }

                ModeChipButton(
                    title: L10n.string("mode.video"),
                    symbolName: "video",
                    isOn: store.isVideoMode,
                    height: chipHeight
                ) {
                    store.toggleVideoMode()
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, verticalPadding)
    }

    // MARK: - Row 1: Power (28pt) + White-Pill Segmented Presets + Borderless More (28pt)

    private func row1Header(height: CGFloat) -> some View {
        HStack(spacing: 8) {
            Button {
                store.togglePower()
            } label: {
                Image(systemName: "power")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(store.isPowerOn ? AnyShapeStyle(Color.white) : AnyShapeStyle(.secondary))
                    .frame(width: height, height: height)
                    .background {
                        Circle()
                            .fill(powerButtonFill)
                    }
                    .overlay {
                        if needsHighContrastOutline && !store.isPowerOn {
                            Circle()
                                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                        }
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { isHoveringPower = $0 }
            .accessibilityLabel(L10n.string("a11y.power"))
            .accessibilityAddTraits(store.isPowerOn ? [.isSelected] : [])

            presetSegmentedControl
                .frame(maxWidth: .infinity)
                .frame(height: height)

            moreOptionsButton(size: height)
        }
        .frame(height: height)
    }

    private func moreOptionsButton(size: CGFloat) -> some View {
        Button {
            onShowMoreMenu(moreButtonAnchor.view)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(isHoveringMore ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .frame(width: size, height: size)
                .background {
                    if isHoveringMore {
                        Circle()
                            .fill(colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06))
                    }
                }
                .background(AnchorNSViewReader(box: moreButtonAnchor))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHoveringMore = $0 }
        .accessibilityLabel(L10n.string("a11y.more"))
    }

    private var powerButtonFill: Color {
        if store.isPowerOn {
            return Color.accentColor
        }
        if isHoveringPower {
            return colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.09)
        }
        return colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.055)
    }

    private var presetSegmentedControl: some View {
        let trackFill = colorScheme == .dark
            ? Color.white.opacity(0.08)
            : Color.black.opacity(0.055)
        let activePillFill = colorScheme == .dark
            ? Color.white.opacity(0.22)
            : Color.white

        return HStack(spacing: 2) {
            ForEach(LightPreset.allCases) { preset in
                let isSelected = (store.selectedPreset == preset)
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        store.selectPreset(preset)
                    }
                } label: {
                    Text(L10n.presetTitle(preset))
                        .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .foregroundStyle(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background {
                            if isSelected {
                                Capsule(style: .continuous)
                                    .fill(activePillFill)
                                    .shadow(
                                        color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.10),
                                        radius: 2,
                                        x: 0,
                                        y: 1
                                    )
                                    .overlay {
                                        Capsule(style: .continuous)
                                            .strokeBorder(Color.black.opacity(0.04), lineWidth: 0.5)
                                    }
                                    .matchedGeometryEffect(id: "activePresetPill", in: presetAnimationNamespace)
                            }
                        }
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
        }
        .padding(2.5)
        .background {
            Capsule(style: .continuous)
                .fill(trackFill)
        }
        .overlay {
            if needsHighContrastOutline {
                Capsule(style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
            }
        }
    }

    // MARK: - Disconnected State

    private var disconnectedLayout: some View {
        let showingBanner = store.isOfficialAppRunning
        return VStack(spacing: 0) {
            if showingBanner {
                conflictBanner
                    .padding(.bottom, 4)
            }

            HStack {
                Spacer()
                moreOptionsButton(size: 26)
            }

            Spacer(minLength: 0)

            VStack(spacing: 5) {
                Image(systemName: "cable.connector.slash")
                    .font(.system(size: showingBanner ? 20 : 24, weight: .regular))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 1)

                Text(L10n.string("empty.disconnected.title"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)

                Text(L10n.string("empty.disconnected.subtitle"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, showingBanner ? 8 : 12)
    }

    // MARK: - Official App Conflict Banner

    private var conflictBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.orange)

            Text(L10n.string("conflict.official_app"))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.045))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
        }
    }
}

private struct AnchorNSViewReader: NSViewRepresentable {
    let box: WeakAnchorViewBox

    func makeCoordinator() -> WeakAnchorViewBox {
        box
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if context.coordinator.view !== nsView {
            context.coordinator.view = nsView
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: WeakAnchorViewBox) {
        if coordinator.view === nsView {
            coordinator.view = nil
        }
    }
}
