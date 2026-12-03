//
//  AchievementCelebrationViews.swift
//  VibeNotchMulti
//
//  Game-inspired reward visuals (zero layout shift, zero idle CPU):
//  - AchievementToastBanner: dark-glass trophy banner with animated shimmer border & XP bar
//  - CelebrationConfettiOverlay: GPU Canvas celebratory confetti/star fountain from the notch
//  - RewardStatusMusicPill: sleek Lv.X + streak + Trackpad Music theme & live preview menu
//

import SwiftUI

// MARK: - 1. Floating Game Achievement Toast Banner

struct AchievementToastBanner: View {
    let event: TaskRewardEvent
    @State private var shimmerPhase: CGFloat = -0.5
    @State private var iconPop = false

    var body: some View {
        HStack(spacing: 9) {
            // Glowing emblem badge
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [event.rarity.accentColor.opacity(0.38), event.rarity.accentColor.opacity(0.08)],
                            center: .center,
                            startRadius: 2,
                            endRadius: 16
                        )
                    )
                    .frame(width: 28, height: 28)

                Circle()
                    .strokeBorder(event.rarity.accentColor.opacity(0.7), lineWidth: 1.0)
                    .frame(width: 28, height: 28)

                Image(systemName: event.rarity.sfSymbol)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [event.rarity.accentColor, event.rarity.secondaryColor],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .shadow(color: event.rarity.accentColor.opacity(0.75), radius: 4)
                    .scaleEffect(iconPop ? 1.0 : 0.45)
                    .rotationEffect(.degrees(iconPop ? 0 : -18))
            }

            // Title + subtitle + live RPG XP bar
            VStack(alignment: .leading, spacing: 3) {
                Text(event.headline)
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(event.subtitle)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.68))
                        .lineLimit(1)

                    // Sleek mini RPG XP progress bar
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.white.opacity(0.12))
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [event.rarity.accentColor, event.rarity.secondaryColor],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(width: max(4, geo.size.width * min(1.0, max(0.05, event.levelProgress))))
                        }
                    }
                    .frame(width: 42, height: 3.5)
                }
            }

            Spacer(minLength: 4)

            // Punchy Balatro-style +XP multiplier badge
            Text("+\(event.xpGained) XP")
                .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                .foregroundColor(.black)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    LinearGradient(
                        colors: [event.rarity.accentColor, event.rarity.secondaryColor],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .clipShape(Capsule())
                .shadow(color: event.rarity.accentColor.opacity(0.55), radius: 5)
                .scaleEffect(iconPop ? 1.0 : 0.72)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7.5)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(red: 0.08, green: 0.09, blue: 0.11).opacity(0.95))

                RoundedRectangle(cornerRadius: 12)
                    .fill(
                        LinearGradient(
                            colors: [
                                event.rarity.accentColor.opacity(0.16),
                                Color.clear,
                                event.rarity.secondaryColor.opacity(0.10)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )

                // Sweeping metallic luster highlight
                GeometryReader { geo in
                    LinearGradient(
                        colors: [.clear, Color.white.opacity(0.18), .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 68)
                    .offset(x: shimmerPhase * (geo.size.width + 80))
                }
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(
                    LinearGradient(
                        colors: [event.rarity.accentColor.opacity(0.85), event.rarity.secondaryColor.opacity(0.55)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.0
                )
        )
        .shadow(color: Color.black.opacity(0.55), radius: 14, y: 6)
        .shadow(color: event.rarity.accentColor.opacity(0.28), radius: 10, y: 2)
        .allowsHitTesting(false)
        .onAppear {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.56)) {
                iconPop = true
            }
            withAnimation(.easeInOut(duration: 0.95).delay(0.1)) {
                shimmerPhase = 1.2
            }
        }
    }
}

// MARK: - 2. GPU Confetti & Star Fountain Overlay (Mounted Only During Epic/Legendary Wins)

struct CelebrationConfettiOverlay: View {
    let event: TaskRewardEvent
    @State private var startDate = Date()

    private struct Piece {
        let seedX: Double       // initial spread around center (-0.24 ... 0.24)
        let vx: Double          // horizontal velocity (pt/s)
        let vy: Double          // initial upward/outward velocity (pt/s)
        let gravity: Double
        let spinSpeed: Double   // deg/s
        let flutterPhase: Double
        let width: CGFloat
        let height: CGFloat
        let isStar: Bool
        let colorIdx: Int
    }

    private let pieces: [Piece]

    init(event: TaskRewardEvent) {
        self.event = event
        var rng = SeededRNG(seed: UInt64(abs(event.id.hashValue)) &+ 0x9E3779B97F4A7C15)
        var arr: [Piece] = []
        let count = event.rarity == .legendary ? 34 : 22
        for i in 0 ..< count {
            let angle = rng.nextDouble(in: -Double.pi * 0.85 ... -Double.pi * 0.15)
            let speed = rng.nextDouble(in: 120 ... 270)
            arr.append(Piece(
                seedX: rng.nextDouble(in: -0.22 ... 0.22),
                vx: cos(angle) * speed * 1.15,
                vy: -sin(angle) * speed * 0.45 + rng.nextDouble(in: 15 ... 75),
                gravity: rng.nextDouble(in: 240 ... 340),
                spinSpeed: rng.nextDouble(in: -380 ... 380),
                flutterPhase: rng.nextDouble(in: 0 ... 6.28),
                width: CGFloat(rng.nextDouble(in: 4.5 ... 8.0)),
                height: CGFloat(rng.nextDouble(in: 2.8 ... 4.8)),
                isStar: i % 4 == 0,
                colorIdx: i % 5
            ))
        }
        self.pieces = arr
    }

    private func paletteColor(_ idx: Int) -> Color {
        switch idx {
        case 0: return event.rarity.accentColor
        case 1: return event.rarity.secondaryColor
        case 2: return TerminalColors.green
        case 3: return Color(red: 0.45, green: 0.86, blue: 1.0)
        default: return Color(red: 1.0, green: 0.90, blue: 0.55)
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
            let elapsed = max(0, timeline.date.timeIntervalSince(startDate))
            let duration = 1.55
            let progress = min(1.0, elapsed / duration)

            Canvas { ctx, size in
                guard progress < 1.0 else { return }
                let originY: Double = 24
                let fade = progress > 0.65 ? max(0.0, 1.0 - (progress - 0.65) / 0.35) : 1.0

                for piece in pieces {
                    let drag = 1.0 - 0.22 * elapsed
                    let x = size.width * (0.5 + piece.seedX) + piece.vx * elapsed * max(0.35, drag)
                        + sin(elapsed * 8.5 + piece.flutterPhase) * 8.0 * elapsed
                    let y = originY + piece.vy * elapsed + 0.5 * piece.gravity * elapsed * elapsed
                    guard y < size.height + 20 else { continue }

                    let rot = Angle.degrees(piece.spinSpeed * elapsed)
                    let scaleY = 0.45 + 0.55 * abs(cos(elapsed * 7.0 + piece.flutterPhase))
                    let color = paletteColor(piece.colorIdx).opacity(fade * 0.92)

                    var copy = ctx
                    copy.translateBy(x: x, y: y)
                    copy.rotate(by: rot)
                    copy.scaleBy(x: 1.0, y: piece.isStar ? 1.0 : scaleY)

                    if piece.isStar {
                        let r = piece.width * 0.62
                        var p = Path()
                        p.move(to: CGPoint(x: 0, y: -r))
                        p.addQuadCurve(to: CGPoint(x: r, y: 0), control: CGPoint(x: r * 0.24, y: -r * 0.24))
                        p.addQuadCurve(to: CGPoint(x: 0, y: r), control: CGPoint(x: r * 0.24, y: r * 0.24))
                        p.addQuadCurve(to: CGPoint(x: -r, y: 0), control: CGPoint(x: -r * 0.24, y: r * 0.24))
                        p.addQuadCurve(to: CGPoint(x: 0, y: -r), control: CGPoint(x: -r * 0.24, y: -r * 0.24))
                        p.closeSubpath()
                        copy.fill(p, with: .color(color))
                    } else {
                        let rect = CGRect(x: -piece.width / 2, y: -piece.height / 2, width: piece.width, height: piece.height)
                        copy.fill(Path(roundedRect: rect, cornerRadius: 1.4), with: .color(color))
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .onAppear {
            startDate = Date()
        }
    }
}

private struct SeededRNG {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed == 0 ? 0x123456789ABCDEF : seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func nextDouble(in range: ClosedRange<Double>) -> Double {
        let unit = Double(next() >> 11) / Double(1 << 53)
        return range.lowerBound + unit * (range.upperBound - range.lowerBound)
    }
}

// MARK: - 3. Minimalist Level + Streak + Trackpad Music Theme Pill

struct RewardStatusMusicPill: View {
    @ObservedObject private var rewards = TaskRewardEngine.shared

    var body: some View {
        Menu {
            // RPG Status Summary Header
            Section {
                Text("Lv.\(rewards.currentLevel) \(rewards.levelTitle) · \(rewards.levelXPText)")
                Text("今日完成 \(rewards.todayCount) 项 · 连续 \(max(1, rewards.dailyStreakDays)) 天\(rewards.activeComboCount >= 2 ? " · 连击 ×\(rewards.activeComboCount)" : "")")
            }

            // Pure Gentle Tactile Mode
            Section("触控板反馈模式（静音轻柔）") {
                ForEach(FeedbackAudioMode.allCases) { mode in
                    Button {
                        rewards.audioMode = mode
                    } label: {
                        if rewards.audioMode == mode {
                            Label(mode.displayName, systemImage: "checkmark")
                        } else {
                            Text(mode.displayName)
                        }
                    }
                }
            }

            // Dynamic-Frequency Tactile Rhythm Picker
            Section("震动频率节奏") {
                ForEach(TrackpadMusicTheme.allCases) { theme in
                    Button {
                        rewards.musicTheme = theme
                        rewards.previewTheme(theme, legendary: false)
                    } label: {
                        if rewards.musicTheme == theme {
                            Label(theme.displayName, systemImage: "checkmark")
                        } else {
                            Text(theme.displayName)
                        }
                    }
                }
            }

            // Quiet Tactile Pattern Audition Submenu
            Menu("感受不同震动节奏 ✦") {
                ForEach(TrackpadMusicTheme.individualPatterns) { pattern in
                    Button(pattern.displayName) { rewards.previewTheme(pattern) }
                }
                Divider()
                Button("🏆 史诗连震（4s · 升级/连击/里程碑）") { rewards.previewTheme(.autoMix, legendary: true) }
                Divider()
                Button("停止当前震动") { TrackpadMusicEngine.shared.stopCurrentPlayback() }
            }
        } label: {
            HStack(spacing: 4) {
                // Mini circular RPG XP ring around level number
                ZStack {
                    Circle()
                        .stroke(Color.white.opacity(0.14), lineWidth: 1.4)
                        .frame(width: 14, height: 14)
                    Circle()
                        .trim(from: 0, to: max(0.08, rewards.levelProgress))
                        .stroke(TerminalColors.amber, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 14, height: 14)
                    Text("\(rewards.currentLevel)")
                        .font(.system(size: 7.5, weight: .heavy, design: .monospaced))
                        .foregroundColor(TerminalColors.amber)
                }

                if rewards.todayCount > 0 {
                    Text("🔥\(rewards.todayCount)")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(.white.opacity(0.78))
                }

                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(rewards.audioMode == .gentleRhythm ? TerminalColors.green.opacity(0.85) : .white.opacity(0.45))
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.white.opacity(0.08))
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.7)
            )
            .clipShape(Capsule())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Lv.\(rewards.currentLevel) \(rewards.levelTitle)（今日 \(rewards.todayCount) 项）· 点击切换/感受不同触控板震动节奏")
    }
}
