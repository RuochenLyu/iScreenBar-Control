import AppKit
import SwiftUI

/// Visual style for the two Row 2 Control Center-style slim sliders.
enum CapsuleSliderStyle {
    /// Slim accent-filled bar with an elevated white circular knob (`1–100%`).
    case brightness
    /// Slim warm → neutral → cool tinted bar with an elevated white circular knob (`2700–6500K`).
    case colorTemperature
}

/// Slim macOS Control Center-style slider (`5pt` track, `18pt` elevated white knob, no outer box)
/// supporting click-to-jump, drag, arrow keys, two-finger scroll (momentum ignored, natural scrolling
/// respected), and VoiceOver `accessibilityRepresentation`.
struct CapsuleSlider: View {
    let style: CapsuleSliderStyle
    let symbolName: String
    let isPowerOn: Bool
    let value: Int
    let range: ClosedRange<Int>
    let step: Int
    let readoutText: String
    let longestReadoutSample: String
    let accessibilityLabelText: String
    let accessibilityValueText: String
    var height: CGFloat = 24
    let onChange: (_ newValue: Int, _ isDragging: Bool) -> Void
    let onDragEnded: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @FocusState private var isFocused: Bool
    @State private var isPressingThumb: Bool = false
    @State private var lastDragSentValue: Int?

    private let trackHeight: CGFloat = 5
    private let thumbDiameter: CGFloat = 18

    private var needsHighContrastOutline: Bool {
        AccessibilityAppearance.prefersHighContrastOutline(
            reduceTransparency: reduceTransparency,
            colorSchemeContrast: colorSchemeContrast
        )
    }

    private var normalizedProgress: CGFloat {
        let span = CGFloat(max(1, range.upperBound - range.lowerBound))
        let clamped = CGFloat(value.clamped(to: range) - range.lowerBound)
        return min(max(clamped / span, 0), 1)
    }

    private var emptyTrackColor: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.15)
            : Color.black.opacity(0.09)
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbolName)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 16, alignment: .center)

            trackBody

            // Shared fixed-width readout column so both sliders have identical track length.
            ZStack(alignment: .trailing) {
                Text(longestReadoutSample)
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .lineLimit(1)
                    .hidden()

                Text(readoutText)
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .overlay {
            ScrollWheelHandlerView(
                pointsPerStep: style == .brightness ? 3.5 : 8.0,
                onStepDelta: { stepDelta, isContinuous in
                    stepBy(stepDelta, isDragging: isContinuous)
                },
                onScrollEnded: {
                    onDragEnded()
                }
            )
        }
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) {
            stepBy(-1, isDragging: false)
            return .handled
        }
        .onKeyPress(.downArrow) {
            stepBy(-1, isDragging: false)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            stepBy(1, isDragging: false)
            return .handled
        }
        .onKeyPress(.upArrow) {
            stepBy(1, isDragging: false)
            return .handled
        }
        .accessibilityRepresentation {
            Slider(
                value: Binding(
                    get: { Double(value) },
                    set: { newVal in
                        let quantized = quantize(Double(newVal))
                        onChange(quantized, false)
                    }
                ),
                in: Double(range.lowerBound)...Double(range.upperBound),
                step: Double(step)
            ) {
                Text(accessibilityLabelText)
            }
            .accessibilityValue(accessibilityValueText)
        }
    }

    @ViewBuilder
    private var trackBody: some View {
        GeometryReader { proxy in
            let width = max(thumbDiameter, proxy.size.width)
            let midHeight = proxy.size.height
            let usableTravel = max(0, width - thumbDiameter)
            let thumbOffset = usableTravel * normalizedProgress
            let activeFillWidth = thumbOffset + (thumbDiameter * 0.5)

            ZStack(alignment: .leading) {
                switch style {
                case .brightness:
                    Capsule(style: .continuous)
                        .fill(emptyTrackColor)
                        .frame(height: trackHeight)
                        .overlay {
                            if needsHighContrastOutline {
                                Capsule(style: .continuous)
                                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                            }
                        }

                    Capsule(style: .continuous)
                        .fill(isPowerOn ? Color.accentColor : Color.secondary.opacity(0.38))
                        .frame(width: min(width, max(trackHeight, activeFillWidth)), height: trackHeight)

                case .colorTemperature:
                    Capsule(style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.99, green: 0.70, blue: 0.34),
                                    Color(red: 0.97, green: 0.93, blue: 0.87),
                                    Color(red: 0.73, green: 0.86, blue: 1.00)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(height: trackHeight)
                        .overlay {
                            Capsule(style: .continuous)
                                .strokeBorder(
                                    needsHighContrastOutline
                                        ? Color(nsColor: .separatorColor)
                                        : Color.black.opacity(colorScheme == .dark ? 0.0 : 0.06),
                                    lineWidth: needsHighContrastOutline ? 1 : 0.5
                                )
                        }
                }

                Circle()
                    .fill(Color.white)
                    .overlay {
                        Circle()
                            .strokeBorder(
                                isFocused ? Color.accentColor : Color.black.opacity(0.08),
                                lineWidth: isFocused ? 1.5 : 0.5
                            )
                    }
                    .shadow(color: Color.black.opacity(0.16), radius: 2.5, x: 0, y: 1)
                    .frame(width: thumbDiameter, height: thumbDiameter)
                    .scaleEffect(isPressingThumb ? 1.06 : 1.0)
                    .animation(.easeOut(duration: 0.12), value: isPressingThumb)
                    .offset(x: thumbOffset)
            }
            .frame(width: width, height: midHeight, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        if !isPressingThumb {
                            isPressingThumb = true
                        }
                        let newVal = valueForLocation(x: gesture.location.x, trackWidth: width)
                        if lastDragSentValue != newVal {
                            lastDragSentValue = newVal
                            onChange(newVal, true)
                        }
                    }
                    .onEnded { gesture in
                        isPressingThumb = false
                        let newVal = valueForLocation(x: gesture.location.x, trackWidth: width)
                        let alreadySentDuringDrag = (lastDragSentValue == newVal)
                        lastDragSentValue = nil
                        if alreadySentDuringDrag {
                            onDragEnded()
                        } else {
                            onChange(newVal, false)
                            onDragEnded()
                        }
                    }
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func valueForLocation(x: CGFloat, trackWidth: CGFloat) -> Int {
        let thumbRadius = thumbDiameter * 0.5
        let effectiveWidth = max(1, trackWidth - thumbDiameter)
        let ratio = min(max((x - thumbRadius) / effectiveWidth, 0), 1)
        let raw = Double(range.lowerBound) + Double(range.upperBound - range.lowerBound) * Double(ratio)
        return quantize(raw)
    }

    private func quantize(_ raw: Double) -> Int {
        let stepped = Int((raw / Double(step)).rounded()) * step
        return stepped.clamped(to: range)
    }

    private func stepBy(_ count: Int, isDragging: Bool) {
        guard count != 0 else { return }
        let next = (value + count * step).clamped(to: range)
        guard next != value else { return }
        onChange(next, isDragging)
    }
}

private struct ScrollWheelHandlerView: NSViewRepresentable {
    let pointsPerStep: CGFloat
    let onStepDelta: (_ stepDelta: Int, _ isContinuous: Bool) -> Void
    let onScrollEnded: () -> Void

    func makeNSView(context: Context) -> ScrollInterceptorNSView {
        let view = ScrollInterceptorNSView()
        view.pointsPerStep = pointsPerStep
        view.onStepDelta = onStepDelta
        view.onScrollEnded = onScrollEnded
        return view
    }

    func updateNSView(_ nsView: ScrollInterceptorNSView, context: Context) {
        nsView.pointsPerStep = pointsPerStep
        nsView.onStepDelta = onStepDelta
        nsView.onScrollEnded = onScrollEnded
    }

    static func dismantleNSView(_ nsView: ScrollInterceptorNSView, coordinator: ()) {
        nsView.removeMonitor()
    }
}

@MainActor
private final class ScrollInterceptorNSView: NSView {
    var pointsPerStep: CGFloat = 4.0
    var onStepDelta: ((Int, Bool) -> Void)?
    var onScrollEnded: (() -> Void)?

    private var accumulatedDelta: CGFloat = 0
    private var monitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitorIfNeeded()
        } else {
            removeMonitor()
        }
    }

    private func installMonitorIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, let win = self.window, event.window === win else {
                return event
            }
            let localPoint = self.convert(event.locationInWindow, from: nil)
            guard self.bounds.contains(localPoint) else {
                return event
            }
            self.handleScroll(event)
            return nil
        }
    }

    func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        accumulatedDelta = 0
    }

    private func handleScroll(_ event: NSEvent) {
        guard event.momentumPhase.isEmpty else { return }

        if event.phase == .ended || event.phase == .cancelled {
            accumulatedDelta = 0
            onScrollEnded?()
            return
        }

        let primaryDelta = abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY)
            ? event.scrollingDeltaX
            : event.scrollingDeltaY

        if event.hasPreciseScrollingDeltas {
            accumulatedDelta += primaryDelta
            let steps = Int((accumulatedDelta / pointsPerStep).rounded(.towardZero))
            if steps != 0 {
                accumulatedDelta -= CGFloat(steps) * pointsPerStep
                onStepDelta?(steps, true)
            }
        } else if primaryDelta != 0 {
            let discreteSteps = primaryDelta > 0 ? 1 : -1
            onStepDelta?(discreteSteps, false)
        }
    }
}
