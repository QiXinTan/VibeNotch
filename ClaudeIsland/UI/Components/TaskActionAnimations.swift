//
//  TaskActionAnimations.swift
//  VibeNotchMulti
//
//  Rich, tactile AppKit-driven animations & Force Touch haptics for macOS NSPanel:
//  - TaskHaptics: progressive hold ticks + strong multi-beat Force Touch celebration / delete impact
//  - SparkleStarShape & CompletionSparkleBurst: dual shockwaves + 12 multi-shape stars/confetti/dots
//  - AnimatedStrikethroughOverlay: glowing left-to-right slash with luminous moving spark head
//  - RowProgressWashBackground: 60fps glowing progress sweep + border energy + completion light sheen
//  - HoldToCompleteCheckbox & HoldToDeleteButton: AppKit NSView-backed controls (acceptsFirstMouse = true)
//  - RowTitleInteractionOverlay: unified press-and-hold to complete + double-click to edit, zero drag conflict
//

import AppKit
import QuartzCore
import SwiftUI

// MARK: - 0. Supercharged Force Touch Taptic + Synchronized Musical Chime Engine

@MainActor
enum TaskHaptics {
    /// Gentle escalating native Taptic ticks during hold-to-complete sweep (zero noise, zero speaker!)
    static func holdCompleteTick(stage: Int) {
        TrackpadMusicEngine.shared.playHoldCompleteTick(stage: stage)
    }

    /// Continuous accelerating native Taptic tick driven by exact hold progress (0...1 across 5.0s)
    static func holdCompleteTick(progress: Double) {
        TrackpadMusicEngine.shared.playHoldCompleteTick(progress: progress)
    }

    /// Calm native Taptic ticks during hold-to-delete sweep
    static func holdDeleteTick(stage: Int) {
        TrackpadMusicEngine.shared.playHoldDeleteTick(stage: stage)
    }

    /// Plays a gentle, dynamic-frequency native Taptic rhythm (< 5s total, varies every completion in autoMix mode!)
    static func playReward(_ event: TaskRewardEvent, fromHold: Bool = false) {
        switch TaskRewardEngine.shared.audioMode {
        case .gentleRhythm:
            let duration = fromHold
                ? TrackpadMusicEngine.postHoldCelebrationDuration
                : TrackpadMusicEngine.celebrationDuration
            TrackpadMusicEngine.shared.playCelebration(
                theme: event.resolvedTheme,
                comboCount: event.comboCount,
                isLegendary: event.playLegendaryFanfare,
                duration: duration
            )
        case .minimalTap:
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
    }

    /// Clean two-tap tactile confirmation on hold-to-delete
    static func deleteImpact() {
        TrackpadMusicEngine.shared.playDeleteConfirm()
    }

    /// Feather-light tap when unchecking a completed item
    static func uncheck() {
        TrackpadMusicEngine.shared.playUncheckTap()
    }

    /// Crisp, whisper-light native Taptic click when expanding/collapsing a task or project group
    static func toggleFold() {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
}

// MARK: - 0.5. Non-Reactive Frame Cache, Scroll Activity Guard & 120fps Hardware Clipped Accordion

/// Reference box for storing geometry frames without triggering SwiftUI `@State` re-renders
/// during expand/collapse or scroll (frames are only read imperatively when a drag begins).
final class FrameCache {
    var frames: [String: CGRect] = [:]
}

/// Non-reactive scroll-activity guard attached to `NSScrollView`s.
/// Uses a plain `Bool` (zero `@Published` SwiftUI invalidations) so rows suppress mid-scroll
/// `.onHover` thrashing (mounting/unmounting AppKit subviews & relayouts at 60-120Hz).
@MainActor
final class ScrollActivityTracker {
    static let shared = ScrollActivityTracker()

    private(set) var isScrolling: Bool = false

    private var activeLiveScrollCount: Int = 0
    private var endCooldownWork: DispatchWorkItem?

    private final class Attachment {
        weak var scrollView: NSScrollView?
        var lastOriginY: CGFloat?
        var tokens: [NSObjectProtocol] = []

        @MainActor
        init(scrollView: NSScrollView) {
            self.scrollView = scrollView
            self.lastOriginY = scrollView.contentView.bounds.origin.y
        }

        deinit {
            for token in tokens {
                NotificationCenter.default.removeObserver(token)
            }
        }
    }

    private var attachments: [ObjectIdentifier: Attachment] = [:]

    private init() {}

    func attach(scrollView: NSScrollView) {
        pruneDead()
        let key = ObjectIdentifier(scrollView)
        guard attachments[key] == nil else { return }

        scrollView.contentView.postsBoundsChangedNotifications = true
        let att = Attachment(scrollView: scrollView)
        let nc = NotificationCenter.default

        att.tokens.append(
            nc.addObserver(
                forName: NSScrollView.willStartLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.liveScrollStarted()
                }
            }
        )

        att.tokens.append(
            nc.addObserver(
                forName: NSScrollView.didEndLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.liveScrollEnded()
                }
            }
        )

        att.tokens.append(
            nc.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleBoundsDidChange(for: key)
                }
            }
        )

        attachments[key] = att
    }

    private func handleBoundsDidChange(for key: ObjectIdentifier) {
        guard let att = attachments[key], let sv = att.scrollView else { return }
        let originY = sv.contentView.bounds.origin.y
        if let prev = att.lastOriginY {
            guard abs(originY - prev) > 0.5 else { return }
        }
        att.lastOriginY = originY
        boundsDidScroll()
    }

    private func liveScrollStarted() {
        activeLiveScrollCount += 1
        endCooldownWork?.cancel()
        endCooldownWork = nil
        isScrolling = true
    }

    private func liveScrollEnded() {
        activeLiveScrollCount = max(0, activeLiveScrollCount - 1)
        if activeLiveScrollCount == 0 {
            scheduleClear(after: 0.14)
        }
    }

    private func boundsDidScroll() {
        isScrolling = true
        if activeLiveScrollCount == 0 {
            scheduleClear(after: 0.16)
        }
    }

    private func scheduleClear(after delay: TimeInterval) {
        endCooldownWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.activeLiveScrollCount == 0 {
                self.isScrolling = false
            }
        }
        endCooldownWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func pruneDead() {
        attachments = attachments.filter { $0.value.scrollView != nil }
    }
}

private struct RowSensorInteractiveKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

extension EnvironmentValues {
    var isRowSensorInteractive: Bool {
        get { self[RowSensorInteractiveKey.self] }
        set { self[RowSensorInteractiveKey.self] = newValue }
    }
}

private struct SmoothAccordionLayout: Layout, Animatable {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else {
            return CGSize(width: proposal.width ?? 0, height: 0)
        }
        let natural = child.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let clamped = max(0, min(1, progress))
        return CGSize(
            width: proposal.width ?? natural.width,
            height: natural.height * clamped
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let natural = child.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        let clamped = max(0, min(1, progress))
        let slideY = -6.0 * (1.0 - clamped)
        child.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + slideY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: natural.height)
        )
    }
}

/// Silky 120fps hardware-clipped curtain accordion (zero custom-Shape CAShapeLayer masks, zero structural view rebuild!):
/// - Smoothly interpolates exact container height `0 <-> naturalHeight` via `Animatable` `Layout`
/// - Fully interruptible mid-animation: clicking again while half-open or half-closed smoothly reverses the spring in place
/// - Never swaps structural view branches, so child `RowSensorNSView`s and `@State` are never torn down mid-click
/// - Keeps AppKit hit-testing disabled immediately on collapse and unmounts content only after collapse fully settles
struct SmoothAccordion<Content: View>: View {
    let isExpanded: Bool
    var unclipWhenSettled: Bool = false
    var expandAnimation: Animation = .spring(response: 0.24, dampingFraction: 0.90)
    var collapseAnimation: Animation = .spring(response: 0.20, dampingFraction: 0.94)
    @ViewBuilder let content: () -> Content

    @Environment(\.isRowSensorInteractive) private var parentSensorInteractive
    @State private var isMounted: Bool
    @State private var animatedProgress: CGFloat
    @State private var expandWork: DispatchWorkItem?
    @State private var unmountWork: DispatchWorkItem?

    init(
        isExpanded: Bool,
        unclipWhenSettled: Bool = false,
        expandAnimation: Animation = .spring(response: 0.24, dampingFraction: 0.90),
        collapseAnimation: Animation = .spring(response: 0.20, dampingFraction: 0.94),
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.isExpanded = isExpanded
        self.unclipWhenSettled = unclipWhenSettled
        self.expandAnimation = expandAnimation
        self.collapseAnimation = collapseAnimation
        self.content = content
        _isMounted = State(initialValue: isExpanded)
        _animatedProgress = State(initialValue: isExpanded ? 1.0 : 0.0)
    }

    var body: some View {
        let effectiveInteractive = parentSensorInteractive && isExpanded
        SmoothAccordionLayout(progress: animatedProgress) {
            if isMounted {
                content()
                    .opacity(Double(animatedProgress))
                    .allowsHitTesting(effectiveInteractive)
                    .environment(\.isRowSensorInteractive, effectiveInteractive)
            }
        }
        .clipped()
        .onChange(of: isExpanded) { _, expanded in
            expandWork?.cancel()
            expandWork = nil
            unmountWork?.cancel()
            unmountWork = nil

            if expanded {
                if !isMounted {
                    var t = Transaction()
                    t.disablesAnimations = true
                    withTransaction(t) {
                        isMounted = true
                        animatedProgress = 0.0
                    }
                    let work = DispatchWorkItem {
                        withAnimation(expandAnimation) {
                            animatedProgress = 1.0
                        }
                    }
                    expandWork = work
                    DispatchQueue.main.async(execute: work)
                } else {
                    // Mid-collapse reversal: smoothly retarget spring right from current progress!
                    withAnimation(expandAnimation) {
                        animatedProgress = 1.0
                    }
                }
            } else {
                // Mid-expand or idle collapse: smoothly reverse spring in place!
                withAnimation(collapseAnimation) {
                    animatedProgress = 0.0
                }

                let work = DispatchWorkItem {
                    var t = Transaction()
                    t.disablesAnimations = true
                    withTransaction(t) {
                        isMounted = false
                    }
                }
                unmountWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: work)
            }
        }
        .onDisappear {
            expandWork?.cancel()
            expandWork = nil
            unmountWork?.cancel()
            unmountWork = nil
        }
    }
}

// MARK: - 1. Rich Multi-Layer Completion Sparkle & Confetti Burst

private struct SparkleStarShape: Shape {
    func path(in rect: CGRect) -> Path {
        let cx = rect.midX
        let cy = rect.midY
        let rx = rect.width / 2
        let ry = rect.height / 2
        let inner: CGFloat = 0.28

        var p = Path()
        p.move(to: CGPoint(x: cx, y: cy - ry))
        p.addQuadCurve(to: CGPoint(x: cx + rx, y: cy), control: CGPoint(x: cx + rx * inner, y: cy - ry * inner))
        p.addQuadCurve(to: CGPoint(x: cx, y: cy + ry), control: CGPoint(x: cx + rx * inner, y: cy + ry * inner))
        p.addQuadCurve(to: CGPoint(x: cx - rx, y: cy), control: CGPoint(x: cx - rx * inner, y: cy + ry * inner))
        p.addQuadCurve(to: CGPoint(x: cx, y: cy - ry), control: CGPoint(x: cx - rx * inner, y: cy - ry * inner))
        p.closeSubpath()
        return p
    }
}

struct CompletionSparkleBurst: View {
    let progress: CGFloat
    var color: Color = TerminalColors.green

    private struct ParticleSpec {
        let angleDeg: Double
        let distance: CGFloat
        let size: CGFloat
        let kind: Int // 0 = 4-pt star, 1 = confetti capsule, 2 = glowing dot
        let spinDeg: Double
        let tintIdx: Int
    }

    private let particles: [ParticleSpec] = [
        .init(angleDeg: 8,   distance: 20, size: 6.2, kind: 0, spinDeg: 95,  tintIdx: 0),
        .init(angleDeg: 38,  distance: 15, size: 4.8, kind: 1, spinDeg: 140, tintIdx: 1),
        .init(angleDeg: 70,  distance: 19, size: 3.4, kind: 2, spinDeg: 0,   tintIdx: 2),
        .init(angleDeg: 102, distance: 17, size: 5.5, kind: 0, spinDeg: -85, tintIdx: 1),
        .init(angleDeg: 135, distance: 21, size: 5.0, kind: 1, spinDeg: -130, tintIdx: 0),
        .init(angleDeg: 168, distance: 14, size: 3.0, kind: 2, spinDeg: 0,   tintIdx: 3),
        .init(angleDeg: 198, distance: 19, size: 6.0, kind: 0, spinDeg: 110, tintIdx: 0),
        .init(angleDeg: 228, distance: 16, size: 4.6, kind: 1, spinDeg: 150, tintIdx: 2),
        .init(angleDeg: 256, distance: 20, size: 3.3, kind: 2, spinDeg: 0,   tintIdx: 1),
        .init(angleDeg: 288, distance: 18, size: 5.8, kind: 0, spinDeg: -95, tintIdx: 3),
        .init(angleDeg: 320, distance: 21, size: 4.8, kind: 1, spinDeg: -145, tintIdx: 0),
        .init(angleDeg: 345, distance: 14, size: 3.2, kind: 2, spinDeg: 0,   tintIdx: 1)
    ]

    private func particleColor(_ idx: Int) -> Color {
        switch idx {
        case 0: return color
        case 1: return TerminalColors.amber
        case 2: return Color(red: 0.42, green: 0.96, blue: 0.78) // bright mint
        default: return Color(red: 0.48, green: 0.84, blue: 1.0)  // crisp cyan
        }
    }

    var body: some View {
        let p = min(1.0, max(0.0, progress))
        // Fast ease-out curve for crisp radial burst physics
        let eased = 1.0 - pow(1.0 - p, 2.4)
        let secondaryP = max(0.0, min(1.0, (p - 0.12) / 0.88))
        let secondaryEased = 1.0 - pow(1.0 - secondaryP, 2.0)

        ZStack {
            // Soft emerald core bloom flash
            Circle()
                .fill(color.opacity(max(0, (1.0 - p * 1.4)) * 0.45))
                .frame(width: 18, height: 18)
                .scaleEffect(0.8 + eased * 1.45)

            // Primary emerald shockwave ring
            Circle()
                .stroke(color.opacity(max(0, 1.0 - p) * 0.9), lineWidth: max(0.5, 2.2 * (1.0 - p)))
                .frame(width: 15, height: 15)
                .scaleEffect(0.75 + eased * 1.85)

            // Secondary golden-mint shockwave ring
            if secondaryP > 0.01 {
                Circle()
                    .stroke(
                        Color(red: 0.45, green: 0.98, blue: 0.80).opacity(max(0, 1.0 - secondaryP) * 0.7),
                        lineWidth: max(0.4, 1.4 * (1.0 - secondaryP))
                    )
                    .frame(width: 13, height: 13)
                    .scaleEffect(0.65 + secondaryEased * 1.45)
            }

            // 12 Multi-shape stars, confetti capsules & glowing dots
            ForEach(Array(particles.enumerated()), id: \.offset) { _, spec in
                let rad = spec.angleDeg * .pi / 180.0
                let radius = 4.5 + eased * spec.distance
                let fade = max(0.0, 1.0 - pow(p, 1.45))
                let scale = max(0.25, 1.12 - p * 0.72)
                let tint = particleColor(spec.tintIdx)
                let dx = cos(rad) * radius
                let dy = sin(rad) * radius + p * p * 3.0 // subtle celebratory gravity arc

                Group {
                    if spec.kind == 0 {
                        SparkleStarShape()
                            .fill(tint)
                            .frame(width: spec.size, height: spec.size)
                            .rotationEffect(.degrees(spec.spinDeg * p))
                            .shadow(color: tint.opacity(0.8), radius: 2)
                    } else if spec.kind == 1 {
                        Capsule()
                            .fill(tint)
                            .frame(width: spec.size, height: spec.size * 0.44)
                            .rotationEffect(.degrees(spec.angleDeg + spec.spinDeg * p))
                    } else {
                        Circle()
                            .fill(tint)
                            .frame(width: spec.size, height: spec.size)
                            .shadow(color: tint.opacity(0.65), radius: 1.5)
                    }
                }
                .scaleEffect(scale)
                .opacity(fade)
                .offset(x: dx, y: dy)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - 2. Animated Left-to-Right Strikethrough Slash with Traveling Spark Head

struct AnimatedStrikethroughOverlay: View {
    let progress: CGFloat
    let color: Color
    var lineWidth: CGFloat = 1.6
    var glowRadius: CGFloat = 3.0

    var body: some View {
        GeometryReader { geo in
            let p = min(1.0, max(0.0, progress))
            if p > 0.001 {
                let tipX = geo.size.width * p
                let midY = geo.size.height / 2

                ZStack(alignment: .leading) {
                    // Glowing slash stroke
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [color.opacity(0.75), color, Color.white.opacity(0.88)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(2, tipX), height: lineWidth)
                        .shadow(color: glowRadius > 0 ? color.opacity(0.85) : .clear, radius: glowRadius)
                        .position(x: max(1, tipX / 2), y: midY)

                    // Luminous spark head riding the tip of the slash
                    if p < 0.99 {
                        ZStack {
                            Circle()
                                .fill(color.opacity(0.55))
                                .frame(width: 9, height: 9)
                                .blur(radius: 1.5)
                            Circle()
                                .fill(Color.white)
                                .frame(width: 3.4, height: 3.4)
                        }
                        .position(x: tipX, y: midY)
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - 3. Row Progress Sweep Background + Completion Light Sheen

struct RowProgressWashBackground: View {
    let completeProgress: CGFloat
    let isCompleteSlashing: Bool
    var completeSheenProgress: CGFloat = 0
    let deleteProgress: CGFloat
    let isDeleteSlashing: Bool
    var cornerRadius: CGFloat = 8

    private var isActive: Bool {
        completeProgress > 0.001 || isCompleteSlashing || deleteProgress > 0.001 || isDeleteSlashing
    }

    var body: some View {
        if isActive {
            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height

                ZStack(alignment: .leading) {
                    // Emerald left-to-right hold-to-complete luminous sweep
                    let cp = isCompleteSlashing ? 1.0 : min(1.0, max(0.0, completeProgress))
                    if cp > 0.001 {
                        let barWidth = w * cp
                        ZStack(alignment: .trailing) {
                            LinearGradient(
                                colors: [
                                    TerminalColors.green.opacity(isCompleteSlashing ? 0.24 : 0.13),
                                    Color(red: 0.22, green: 0.88, blue: 0.58).opacity(isCompleteSlashing ? 0.34 : 0.24),
                                    Color(red: 0.42, green: 0.98, blue: 0.76).opacity(isCompleteSlashing ? 0.36 : 0.34)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )

                            // Luminous laser leading edge during sweep — gently intensifies as progress nears 100%
                            if !isCompleteSlashing && cp < 0.995 {
                                let edgeIntensity = 0.55 + Double(cp) * 0.45
                                ZStack(alignment: .trailing) {
                                    Rectangle()
                                        .fill(
                                            LinearGradient(
                                                colors: [.clear, TerminalColors.green.opacity(0.32 + Double(cp) * 0.30)],
                                                startPoint: .leading,
                                                endPoint: .trailing
                                            )
                                        )
                                        .frame(width: 14 + cp * 10)

                                    Rectangle()
                                        .fill(Color(red: 0.68, green: 1.0, blue: 0.88).opacity(edgeIntensity))
                                        .frame(width: 2.2 + cp * 0.6)
                                        .shadow(color: TerminalColors.green.opacity(edgeIntensity), radius: 4 + cp * 4)
                                }
                            }
                        }
                        .frame(width: barWidth)

                        // Subtle diagonal celebration shimmer gliding across on completion
                        if isCompleteSlashing && completeSheenProgress > 0.001 && completeSheenProgress < 0.999 {
                            let sheenWidth: CGFloat = max(44, w * 0.28)
                            let travel = w + sheenWidth * 1.4
                            let xOffset = -sheenWidth + travel * completeSheenProgress

                            LinearGradient(
                                colors: [
                                    .clear,
                                    Color.white.opacity(0.28),
                                    Color(red: 0.55, green: 1.0, blue: 0.82).opacity(0.36),
                                    .clear
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            .frame(width: sheenWidth, height: h * 1.6)
                            .rotationEffect(.degrees(14))
                            .offset(x: xOffset)
                        }
                    }

                    // Crimson left-to-right hold-to-delete sweep
                    let dp = isDeleteSlashing ? 1.0 : min(1.0, max(0.0, deleteProgress))
                    if dp > 0.001 {
                        let barWidth = w * dp
                        ZStack(alignment: .trailing) {
                            LinearGradient(
                                colors: [
                                    Color.red.opacity(isDeleteSlashing ? 0.24 : 0.14),
                                    Color(red: 1.0, green: 0.28, blue: 0.32).opacity(isDeleteSlashing ? 0.36 : 0.28),
                                    Color(red: 1.0, green: 0.45, blue: 0.40).opacity(isDeleteSlashing ? 0.38 : 0.36)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )

                            if !isDeleteSlashing && dp < 0.995 {
                                ZStack(alignment: .trailing) {
                                    Rectangle()
                                        .fill(
                                            LinearGradient(
                                                colors: [.clear, Color.red.opacity(0.45)],
                                                startPoint: .leading,
                                                endPoint: .trailing
                                            )
                                        )
                                        .frame(width: 14)

                                    Rectangle()
                                        .fill(Color(red: 1.0, green: 0.62, blue: 0.60))
                                        .frame(width: 2.2)
                                        .shadow(color: Color.red, radius: 5)
                                }
                            }
                        }
                        .frame(width: barWidth)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(activeBorderColor, lineWidth: activeBorderOpacity > 0.01 ? 1.0 : 0)
            )
            .allowsHitTesting(false)
        }
    }

    private var activeBorderOpacity: Double {
        if isDeleteSlashing { return 0.72 }
        if deleteProgress > 0.01 { return Double(deleteProgress) * 0.62 }
        if isCompleteSlashing { return 0.75 }
        if completeProgress > 0.01 { return Double(completeProgress) * 0.58 }
        return 0
    }

    private var activeBorderColor: Color {
        if isDeleteSlashing || deleteProgress > 0.01 {
            return Color.red.opacity(activeBorderOpacity)
        }
        if isCompleteSlashing || completeProgress > 0.01 {
            return TerminalColors.green.opacity(activeBorderOpacity)
        }
        return .clear
    }
}

// MARK: - 4. Floating Completion Micro-Badge ("✓" / "✓ 下一项顶上")

struct CompletionFloatingBadge: View {
    let text: String
    var accentColor: Color = TerminalColors.green
    let progress: CGFloat

    var body: some View {
        let p = min(1.0, max(0.0, progress))
        let fadeIn = min(1.0, p / 0.16)
        let fadeOut = p > 0.66 ? max(0.0, 1.0 - (p - 0.66) / 0.34) : 1.0

        Text(text)
            .font(.system(size: 9.5, weight: .bold))
            .foregroundColor(.white)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(accentColor.opacity(0.28))
                    .overlay(
                        Capsule().strokeBorder(accentColor.opacity(0.68), lineWidth: 0.75)
                    )
            )
            .shadow(color: accentColor.opacity(0.42), radius: 5)
            .scaleEffect(0.84 + min(1.0, p * 2.4) * 0.16)
            .offset(y: -p * 12)
            .opacity(fadeIn * fadeOut)
            .allowsHitTesting(false)
    }
}

// MARK: - 5. Bulletproof AppKit NSView Hold-Press Hit Target (for ○ and 🗑/✕)

private struct NativeHoldMouseCatcher: NSViewRepresentable {
    let holdDuration: TimeInterval
    let isHoldEnabled: Bool
    var instantCompleteOnClick: Bool = false
    let autoFinishOnShortTap: Bool
    let isDeleteAction: Bool
    let isPromotingNext: Bool
    let onProgress: (CGFloat) -> Void
    let onPressChange: (Bool) -> Void
    let onShortTap: () -> Void
    let onHoldComplete: () -> Void

    @Environment(\.isRowSensorInteractive) private var isSensorInteractive

    func makeNSView(context: Context) -> HoldPressNSView {
        let view = HoldPressNSView()
        applyCallbacks(to: view)
        return view
    }

    func updateNSView(_ nsView: HoldPressNSView, context: Context) {
        applyCallbacks(to: nsView)
    }

    private func applyCallbacks(to view: HoldPressNSView) {
        view.isInteractive = isSensorInteractive
        view.holdDuration = holdDuration
        view.isHoldEnabled = isHoldEnabled
        view.instantCompleteOnClick = instantCompleteOnClick
        view.autoFinishOnShortTap = autoFinishOnShortTap
        view.isDeleteAction = isDeleteAction
        view.isPromotingNext = isPromotingNext
        view.onProgress = onProgress
        view.onPressChange = onPressChange
        view.onShortTap = onShortTap
        view.onHoldComplete = onHoldComplete
    }
}

/// Accelerating 11-stage gentle Taptic checkpoints across the ~2.6s ceremonial completion sweep:
/// wide calm breathing at the start (~310ms), smoothly tightening into crisp anticipation (~130ms) right before 100%!
private let ceremonialHoldCheckpoints: [CGFloat] = [
    0.10, 0.22, 0.34, 0.44, 0.53, 0.62, 0.70, 0.77, 0.83, 0.89, 0.94
]

final class HoldPressNSView: NSView {
    var isInteractive: Bool = true
    var holdDuration: TimeInterval = 2.60
    var isHoldEnabled: Bool = true
    var instantCompleteOnClick: Bool = false
    var autoFinishOnShortTap: Bool = false
    var isDeleteAction: Bool = false
    var isPromotingNext: Bool = false
    var onProgress: ((CGFloat) -> Void)?
    var onPressChange: ((Bool) -> Void)?
    var onShortTap: (() -> Void)?
    var onHoldComplete: (() -> Void)?

    private var timer: Timer?
    private var startTime: Date?
    private var startPointInWindow: NSPoint = .zero
    private var isPressing = false
    private var isAutoFinishing = false
    private var autoStartProgress: CGFloat = 0
    private var autoStartTime: Date?
    private var didTrigger = false
    private var tickStage = 0

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { isInteractive }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isInteractive else { return nil }
        return super.hitTest(point)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            stopTimer()
            isPressing = false
            isAutoFinishing = false
            didTrigger = false
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func mouseDown(with event: NSEvent) {
        if !isHoldEnabled {
            onShortTap?()
            return
        }
        // Option+Click on delete button deletes immediately (backed by ⌘Z / 1-click Undo!)
        if isDeleteAction && event.modifierFlags.contains(.option) {
            stopTimer()
            isPressing = false
            isAutoFinishing = false
            didTrigger = true
            TaskHaptics.deleteImpact()
            onHoldComplete?()
            return
        }
        startPointInWindow = event.locationInWindow
        if instantCompleteOnClick {
            stopTimer()
            isPressing = true
            isAutoFinishing = false
            didTrigger = false
            onPressChange?(true)
            return
        }
        // Clicking again during an auto-sweep gracefully cancels back to 0
        if isAutoFinishing {
            cancelHold(wasShortTap: false)
            return
        }
        startHold()
    }

    override func mouseDragged(with event: NSEvent) {
        guard isPressing, !isAutoFinishing else { return }
        let p = event.locationInWindow
        let dist = hypot(p.x - startPointInWindow.x, p.y - startPointInWindow.y)
        if instantCompleteOnClick {
            if dist > 20 {
                isPressing = false
                onPressChange?(false)
            }
            return
        }
        if dist > 28 {
            cancelHold(wasShortTap: false)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if instantCompleteOnClick {
            guard isPressing else { return }
            isPressing = false
            onPressChange?(false)
            let p = event.locationInWindow
            let dist = hypot(p.x - startPointInWindow.x, p.y - startPointInWindow.y)
            if dist <= 20 && isHoldEnabled {
                didTrigger = true
                onHoldComplete?()
            }
            return
        }
        if isAutoFinishing { return }
        if !didTrigger && isPressing {
            let elapsed = startTime.map { Date().timeIntervalSince($0) } ?? 1.0
            let p = event.locationInWindow
            let dist = hypot(p.x - startPointInWindow.x, p.y - startPointInWindow.y)
            let isQuickTap = elapsed < 0.24 && dist < 12
            if isQuickTap && autoFinishOnShortTap {
                beginAutoFinish(currentProgress: min(0.85, CGFloat(elapsed / max(0.08, holdDuration))))
            } else {
                cancelHold(wasShortTap: isQuickTap)
            }
        } else {
            stopTimer()
            isPressing = false
            didTrigger = false
            onPressChange?(false)
        }
    }

    private func startHold() {
        stopTimer()
        isPressing = true
        isAutoFinishing = false
        didTrigger = false
        tickStage = 0
        startTime = Date()
        onPressChange?(true)
        onProgress?(0.04)

        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.handleTimerTick()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        self.timer = t
    }

    private func beginAutoFinish(currentProgress: CGFloat) {
        isPressing = false
        isAutoFinishing = true
        autoStartProgress = max(0.08, currentProgress)
        autoStartTime = Date()
        onPressChange?(false)
    }

    @MainActor
    private func handleTimerTick() {
        guard !didTrigger else { return }
        let p: CGFloat
        if isAutoFinishing {
            guard let autoStart = autoStartTime else { return }
            // Unhurried ~2.6s ceremonial glide with smooth ease-in-out curve + 11 accelerating Taptic checkpoints!
            let remainingDuration = max(0.35, holdDuration * Double(1.0 - autoStartProgress))
            let frac = min(1.0, CGFloat(Date().timeIntervalSince(autoStart) / remainingDuration))
            let eased = frac < 0.5
                ? 2.0 * frac * frac
                : 1.0 - pow(-2.0 * frac + 2.0, 2.0) / 2.0
            p = autoStartProgress + (1.0 - autoStartProgress) * eased
            while tickStage < ceremonialHoldCheckpoints.count && p >= ceremonialHoldCheckpoints[tickStage] {
                tickStage += 1
                TaskHaptics.holdCompleteTick(stage: tickStage)
            }
        } else {
            guard isPressing, let start = startTime else { return }
            let elapsed = Date().timeIntervalSince(start)
            p = min(1.0, CGFloat(elapsed / max(0.08, holdDuration)))
            if isDeleteAction {
                if tickStage == 0 && p >= 0.25 {
                    tickStage = 1
                    TaskHaptics.holdDeleteTick(stage: 1)
                } else if tickStage == 1 && p >= 0.55 {
                    tickStage = 2
                    TaskHaptics.holdDeleteTick(stage: 2)
                } else if tickStage == 2 && p >= 0.85 {
                    tickStage = 3
                    TaskHaptics.holdDeleteTick(stage: 3)
                }
            } else {
                while tickStage < ceremonialHoldCheckpoints.count && p >= ceremonialHoldCheckpoints[tickStage] {
                    tickStage += 1
                    TaskHaptics.holdCompleteTick(stage: tickStage)
                }
            }
        }

        onProgress?(p)
        if p >= 1.0 {
            didTrigger = true
            isPressing = false
            isAutoFinishing = false
            stopTimer()
            onPressChange?(false)
            if isDeleteAction {
                TaskHaptics.deleteImpact()
            }
            onHoldComplete?()
        }
    }

    private func cancelHold(wasShortTap: Bool) {
        stopTimer()
        isPressing = false
        isAutoFinishing = false
        startTime = nil
        tickStage = 0
        onPressChange?(false)
        onProgress?(0)
        if wasShortTap {
            onShortTap?()
        }
    }

    func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    deinit {
        timer?.invalidate()
    }
}

// MARK: - 6. Hold-to-Complete Checkbox Circle (Supports Both Live Hold AND Quick Click Sweep)

struct HoldToCompleteCheckbox: View {
    let isCompleted: Bool
    let isAnimatingComplete: Bool
    let burstProgress: CGFloat
    var celebrationColor: Color = TerminalColors.green
    let idleColor: Color
    var iconSize: CGFloat = 13.5
    var frameSize: CGFloat = 18
    var holdDuration: TimeInterval = 2.60
    var isPromotingNext: Bool = false
    @Binding var progress: CGFloat
    let onShortTapWhenCompleted: () -> Void
    let onShortTapWhenActive: () -> Void
    var onCancelCompleting: (() -> Void)? = nil
    let onHoldComplete: () -> Void

    @State private var isPressing = false

    var body: some View {
        ZStack {
            if isAnimatingComplete {
                CompletionSparkleBurst(progress: burstProgress, color: celebrationColor)
            }

            if progress > 0.01 && !isCompleted && !isAnimatingComplete {
                // Soft emerald energy aura growing with progress
                Circle()
                    .fill(TerminalColors.green.opacity(Double(progress) * 0.24))
                    .frame(width: frameSize + 4, height: frameSize + 4)

                Circle()
                    .stroke(TerminalColors.green.opacity(0.24), lineWidth: 1.5)
                    .frame(width: frameSize, height: frameSize)

                Circle()
                    .trim(from: 0, to: min(1.0, progress))
                    .stroke(TerminalColors.green, style: StrokeStyle(lineWidth: 1.9, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: frameSize, height: frameSize)
                    .shadow(color: TerminalColors.green.opacity(0.6), radius: 2)
            }

            Image(systemName: (isCompleted || isAnimatingComplete) ? "checkmark.circle.fill" : "circle")
                .font(.system(size: iconSize))
                .foregroundColor(
                    isAnimatingComplete
                        ? celebrationColor
                        : (isCompleted
                            ? TerminalColors.green
                            : ((isPressing || progress > 0.01) ? TerminalColors.green.opacity(0.95) : idleColor))
                )
                .shadow(color: isAnimatingComplete ? celebrationColor.opacity(0.8) : .clear, radius: isAnimatingComplete ? 5 : 0)
                .scaleEffect(isAnimatingComplete ? 1.24 : ((isPressing || progress > 0.01) ? 0.90 : 1.0))
                .animation(.spring(response: 0.22, dampingFraction: 0.46), value: isAnimatingComplete)

            NativeHoldMouseCatcher(
                holdDuration: holdDuration,
                isHoldEnabled: !isCompleted && !isAnimatingComplete,
                instantCompleteOnClick: true,
                autoFinishOnShortTap: false,
                isDeleteAction: false,
                isPromotingNext: isPromotingNext,
                onProgress: { p in
                    if p == 0 {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                            progress = 0
                        }
                    } else {
                        progress = p
                    }
                },
                onPressChange: { pressing in
                    isPressing = pressing
                },
                onShortTap: {
                    if isAnimatingComplete {
                        onCancelCompleting?()
                    } else if isCompleted {
                        TaskHaptics.uncheck()
                        onShortTapWhenCompleted()
                    }
                },
                onHoldComplete: onHoldComplete
            )
            .frame(width: frameSize, height: frameSize)
        }
        .frame(width: frameSize, height: frameSize)
        .contentShape(Circle())
    }
}

// MARK: - 7. Hold-to-Delete Button

struct HoldToDeleteButton: View {
    let iconName: String
    var iconSize: CGFloat = 10
    var frameSize: CGFloat = 18
    var holdDuration: TimeInterval = 0.50
    @Binding var progress: CGFloat
    let onShortTap: () -> Void
    let onHoldComplete: () -> Void

    @State private var isPressing = false

    var body: some View {
        ZStack {
            if progress > 0.01 {
                Circle()
                    .fill(Color.red.opacity(Double(progress) * 0.2))
                    .frame(width: frameSize + 3, height: frameSize + 3)

                Circle()
                    .stroke(Color.red.opacity(0.24), lineWidth: 1.5)
                    .frame(width: frameSize, height: frameSize)

                Circle()
                    .trim(from: 0, to: min(1.0, progress))
                    .stroke(Color.red.opacity(0.95), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: frameSize, height: frameSize)
                    .shadow(color: Color.red.opacity(0.6), radius: 2)
            }

            Image(systemName: iconName)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundColor(isPressing ? Color.red : Color.red.opacity(0.75))
                .scaleEffect(isPressing ? 0.86 : 1.0)

            NativeHoldMouseCatcher(
                holdDuration: holdDuration,
                isHoldEnabled: true,
                autoFinishOnShortTap: false,
                isDeleteAction: true,
                isPromotingNext: false,
                onProgress: { p in
                    if p == 0 {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                            progress = 0
                        }
                    } else {
                        progress = p
                    }
                },
                onPressChange: { pressing in
                    isPressing = pressing
                },
                onShortTap: onShortTap,
                onHoldComplete: onHoldComplete
            )
            .frame(width: frameSize, height: frameSize)
        }
        .frame(width: frameSize, height: frameSize)
        .contentShape(Circle())
        .help("长按删除（⌥+点击可直接删除，支持 ⌘Z 撤回）")
    }
}

// MARK: - 8. Row Title Interaction Overlay (Press & Hold Row to Complete, Double-Click to Edit, Drag-Reorder Safe!)

/// Transparent pass-through sensor (`hitTest -> nil`) backed by a single shared local event monitor:
/// - Stationary press & hold on the task row (`0.40s`) -> live emerald progress sweep across full row -> completes!
/// - Dragging `>= 6pt` -> immediately cancels hold and lets SwiftUI's 120fps `DragGesture` reorder uninterrupted!
/// - Double-click (`clickCount == 2`) -> immediately opens inline editing (single click NEVER opens edit)!
struct RowTitleInteractionOverlay: NSViewRepresentable {
    let isHoldEnabled: Bool
    var holdDuration: TimeInterval = 2.0
    var isPromotingNext: Bool = false
    let onProgress: (CGFloat) -> Void
    let onHoldComplete: () -> Void
    let onDoubleClick: () -> Void
    let onSingleTap: () -> Void

    @Environment(\.isRowSensorInteractive) private var isSensorInteractive

    func makeNSView(context: Context) -> RowSensorNSView {
        let view = RowSensorNSView()
        apply(to: view)
        return view
    }

    func updateNSView(_ nsView: RowSensorNSView, context: Context) {
        apply(to: nsView)
    }

    private func apply(to view: RowSensorNSView) {
        view.isInteractive = isSensorInteractive
        view.isHoldEnabled = isHoldEnabled
        if !isSensorInteractive {
            view.cancelHold(notifySingleTap: false)
        } else if !isHoldEnabled {
            // Preserve an in-flight single-tap press (e.g. folding a completed task) while stopping hold progress
            view.cancelHoldProgressOnly()
        }
        view.holdDuration = holdDuration
        view.isPromotingNext = isPromotingNext
        view.onProgress = onProgress
        view.onHoldComplete = onHoldComplete
        view.onDoubleClick = onDoubleClick
        view.onSingleTap = onSingleTap
    }
}

@MainActor
private final class RowInteractionHub {
    static let shared = RowInteractionHub()

    private final class WeakBox {
        weak var view: RowSensorNSView?
        init(_ view: RowSensorNSView) { self.view = view }
    }

    private var boxes: [ObjectIdentifier: WeakBox] = [:]
    private weak var activeView: RowSensorNSView?
    private weak var lastClickView: RowSensorNSView?
    private var lastClickTime: CFTimeInterval = 0
    private var lastClickPoint: NSPoint = .zero
    private var monitor: Any?

    func register(_ view: RowSensorNSView) {
        boxes[ObjectIdentifier(view)] = WeakBox(view)
        ensureMonitor()
    }

    func unregister(_ view: RowSensorNSView) {
        boxes.removeValue(forKey: ObjectIdentifier(view))
        if activeView === view {
            activeView = nil
        }
        if lastClickView === view {
            lastClickView = nil
        }
        cleanupDeadBoxes()
    }

    private func cleanupDeadBoxes() {
        boxes = boxes.filter { $0.value.view != nil }
        if boxes.isEmpty, let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
    }

    private func ensureMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self else { return event }
            nonisolated(unsafe) let unsafeEvent = event
            nonisolated(unsafe) var result: NSEvent? = event
            MainActor.assumeIsolated {
                result = self.handleEvent(unsafeEvent)
            }
            return result
        }
    }

    private func handleEvent(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .leftMouseDown:
            cleanupDeadBoxes()
            if let prev = activeView {
                prev.cancelHold(notifySingleTap: false)
                activeView = nil
            }
            guard let win = event.window else { return event }
            // Never intercept dedicated hold buttons or native AppKit controls
            if let hit = win.contentView?.hitTest(event.locationInWindow),
               (hit is HoldPressNSView || hit is NSControl) {
                lastClickView = nil
                return event
            }
            let pt = event.locationInWindow
            guard let target = hitSensor(in: win, windowPoint: pt) else {
                lastClickView = nil
                return event
            }

            // Crisp double-click window (0.28s):
            // - Rapid tap-tap (<= 0.28s, <= 10pt) reliably opens inline rename (even across NSPanel activation)
            // - Clicking again >= 0.28s later (including mid-animation) cleanly toggles fold/unfold instead of hijacking into rename!
            let now = CACurrentMediaTime()
            let doubleClickWindow: CFTimeInterval = 0.28
            let isDoubleClick = (lastClickView === target)
                && ((now - lastClickTime) <= doubleClickWindow)
                && (hypot(pt.x - lastClickPoint.x, pt.y - lastClickPoint.y) <= 10.0)

            if isDoubleClick {
                lastClickView = nil
                lastClickTime = 0
                target.handleDoubleClick()
                return nil
            }

            lastClickView = target
            lastClickTime = now
            lastClickPoint = pt
            activeView = target
            target.handleMouseDown(windowPoint: pt)
            return event

        case .leftMouseDragged:
            if let view = activeView {
                let cancelledForDrag = view.handleMouseDragged(windowPoint: event.locationInWindow)
                if cancelledForDrag {
                    activeView = nil
                    lastClickView = nil
                }
            }
            return event

        case .leftMouseUp:
            if let view = activeView {
                activeView = nil
                view.handleMouseUp(windowPoint: event.locationInWindow)
            }
            return event

        default:
            return event
        }
    }

    private func hitSensor(in window: NSWindow, windowPoint: NSPoint) -> RowSensorNSView? {
        var exactBest: (view: RowSensorNSView, centerDist: CGFloat)? = nil
        var fallbackBest: (view: RowSensorNSView, centerDist: CGFloat)? = nil

        for box in boxes.values {
            guard let v = box.view,
                  v.isInteractive,
                  v.window === window,
                  !v.isHiddenOrHasHiddenAncestor,
                  v.bounds.width > 1,
                  v.bounds.height > 1 else { continue }

            // Check enclosing ScrollView clip viewport directly (immune to stale NSView.visibleRect after scroll/animation!)
            if let sv = v.enclosingScrollView {
                let clipPt = sv.contentView.convert(windowPoint, from: nil)
                if !sv.contentView.bounds.contains(clipPt) {
                    continue
                }
            }

            let local = v.convert(windowPoint, from: nil)
            let centerDist = abs(local.y - v.bounds.midY)
            if v.bounds.contains(local) {
                if exactBest == nil || centerDist < exactBest!.centerDist {
                    exactBest = (v, centerDist)
                }
            } else if v.bounds.insetBy(dx: -1.5, dy: -1.5).contains(local) {
                if fallbackBest == nil || centerDist < fallbackBest!.centerDist {
                    fallbackBest = (v, centerDist)
                }
            }
        }
        return exactBest?.view ?? fallbackBest?.view
    }
}

final class RowSensorNSView: NSView {
    var isInteractive: Bool = true
    var isHoldEnabled: Bool = true
    var holdDuration: TimeInterval = 2.0
    var isPromotingNext: Bool = false
    var onProgress: ((CGFloat) -> Void)?
    var onHoldComplete: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var onSingleTap: (() -> Void)?

    private var timer: Timer?
    private var holdEngageWork: DispatchWorkItem?
    private var startTime: Date?
    private var startPointInWindow: NSPoint = .zero
    private var startScreenPoint: NSPoint = .zero
    private var isPressing = false
    private var hasEngagedHold = false
    private var didTrigger = false
    private var nextTickMediaTime: CFTimeInterval = 0
    private var lastProgressEmitTime: CFTimeInterval = 0

    /// Generous stillness window (480ms) before progress bar or vibration starts:
    /// - During `0 ..< startGrace`, ZERO 120Hz timer runs and ZERO `NSEvent.pressedMouseButtons` polling occurs,
    ///   eliminating the hardware-release-before-leftMouseUp race (~50% click drop) and making Tap-to-Click 100% reliable!
    /// - `preEngageMaxDrift = 10.0pt` matches row-body `DragGesture(minimumDistance: 10)` cleanly.
    private let startGrace: TimeInterval = 0.48
    private let preEngageMaxDrift: CGFloat = 10.0
    private let postEngageMaxDrift: CGFloat = 16.0

    /// Completely transparent to AppKit hit testing so `.onHover`, `DragGesture`, and `.contextMenu` work 100% natively!
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            MainActor.assumeIsolated {
                RowInteractionHub.shared.register(self)
            }
        } else {
            cancelHold(notifySingleTap: false)
            MainActor.assumeIsolated {
                RowInteractionHub.shared.unregister(self)
            }
        }
    }

    @MainActor
    func handleDoubleClick() {
        cancelHold(notifySingleTap: false)
        onDoubleClick?()
    }

    @MainActor
    func handleMouseDown(windowPoint: NSPoint) {
        stopTimer()

        startPointInWindow = windowPoint
        startScreenPoint = NSEvent.mouseLocation
        startTime = Date()
        isPressing = true
        hasEngagedHold = false
        didTrigger = false
        nextTickMediaTime = 0
        lastProgressEmitTime = 0

        guard isHoldEnabled else { return }

        // Defer 120Hz hold timer until startGrace elapses so normal clicks & Tap-to-Click
        // NEVER race with NSEvent.pressedMouseButtons and consume 0 timer CPU!
        let work = DispatchWorkItem { [weak self] in
            self?.engageHoldAfterGrace()
        }
        holdEngageWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + startGrace, execute: work)
    }

    @MainActor
    private func engageHoldAfterGrace() {
        holdEngageWork = nil
        guard isPressing, !didTrigger, isHoldEnabled, isInteractive else { return }

        // If the mouse button was released outside our window while holding, cancel cleanly
        if (NSEvent.pressedMouseButtons & 1) == 0 {
            cancelHold(notifySingleTap: false)
            return
        }

        let curScreen = NSEvent.mouseLocation
        let screenDist = hypot(curScreen.x - startScreenPoint.x, curScreen.y - startScreenPoint.y)
        if screenDist >= preEngageMaxDrift {
            cancelHold(notifySingleTap: false)
            return
        }

        let now = CACurrentMediaTime()
        hasEngagedHold = true
        // Initial gentle confirmation pulse when long-press hold officially engages
        TaskHaptics.holdCompleteTick(progress: 0.0)
        nextTickMediaTime = now + TrackpadMusicEngine.holdTickInterval(for: 0.0)
        lastProgressEmitTime = now
        onProgress?(0.01)

        // 120Hz cadence keeps rapid climax Taptic pulses (down to 24ms) razor-even while visual progress emits at 60Hz
        let t = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.handleTimerTick()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        self.timer = t
    }

    /// Returns true if pointer shows drag intention (cancels silently with zero vibration!)
    @MainActor
    func handleMouseDragged(windowPoint: NSPoint) -> Bool {
        guard isPressing else { return false }
        let dist = hypot(windowPoint.x - startPointInWindow.x, windowPoint.y - startPointInWindow.y)
        let threshold = hasEngagedHold ? postEngageMaxDrift : preEngageMaxDrift
        if dist >= threshold {
            cancelHold(notifySingleTap: false)
            return true
        }
        return false
    }

    @MainActor
    func handleMouseUp(windowPoint: NSPoint) {
        guard isPressing else { return }
        if didTrigger {
            stopTimer()
            isPressing = false
            hasEngagedHold = false
            didTrigger = false
            return
        }
        let elapsed = startTime.map { Date().timeIntervalSince($0) } ?? 1.0
        let dist = hypot(windowPoint.x - startPointInWindow.x, windowPoint.y - startPointInWindow.y)
        // Any release before hold engages (within drift tolerance) is a clean single click!
        let maxClickDuration: TimeInterval = isHoldEnabled ? (startGrace + 0.15) : 0.55
        let wasQuickClick = !hasEngagedHold && elapsed < maxClickDuration && dist < preEngageMaxDrift
        cancelHold(notifySingleTap: wasQuickClick)
    }

    @MainActor
    private func handleTimerTick() {
        guard isPressing, hasEngagedHold, !didTrigger, let start = startTime else { return }

        // Hardware safety net (safe here because hold has already engaged past startGrace!)
        if (NSEvent.pressedMouseButtons & 1) == 0 {
            cancelHold(notifySingleTap: false)
            return
        }

        // Continuous pointer-stillness check while holding
        let curScreen = NSEvent.mouseLocation
        let screenDist = hypot(curScreen.x - startScreenPoint.x, curScreen.y - startScreenPoint.y)
        if screenDist >= postEngageMaxDrift {
            cancelHold(notifySingleTap: false)
            return
        }

        let elapsed = Date().timeIntervalSince(start)
        let now = CACurrentMediaTime()
        let effective = max(0, elapsed - startGrace)
        let p = min(1.0, CGFloat(effective / max(0.08, holdDuration)))

        if p < 1.0 && now >= nextTickMediaTime {
            TaskHaptics.holdCompleteTick(progress: Double(p))
            nextTickMediaTime = now + TrackpadMusicEngine.holdTickInterval(for: Double(p))
        }
        if p >= 1.0 || (now - lastProgressEmitTime) >= (1.0 / 60.0) {
            lastProgressEmitTime = now
            onProgress?(p)
        }

        if p >= 1.0 {
            didTrigger = true
            isPressing = false
            hasEngagedHold = false
            nextTickMediaTime = 0
            stopTimer()
            onHoldComplete?()
        }
    }

    /// Cancels any hold timer/visual progress without interrupting an in-flight single-click press.
    func cancelHoldProgressOnly() {
        stopTimer()
        let hadVisualProgress = hasEngagedHold
        hasEngagedHold = false
        nextTickMediaTime = 0
        lastProgressEmitTime = 0
        if hadVisualProgress {
            onProgress?(0)
        }
    }

    func cancelHold(notifySingleTap: Bool) {
        stopTimer()
        let hadVisualProgress = hasEngagedHold
        isPressing = false
        hasEngagedHold = false
        startTime = nil
        nextTickMediaTime = 0
        lastProgressEmitTime = 0
        if hadVisualProgress {
            onProgress?(0)
        }
        // Instant 0ms single-tap dispatch (zero 210ms input lag!) — double-click cleanly reverts any toggle!
        if notifySingleTap {
            onSingleTap?()
        }
    }

    private func stopTimer() {
        holdEngageWork?.cancel()
        holdEngageWork = nil
        timer?.invalidate()
        timer = nil
    }

    deinit {
        holdEngageWork?.cancel()
        timer?.invalidate()
    }
}
