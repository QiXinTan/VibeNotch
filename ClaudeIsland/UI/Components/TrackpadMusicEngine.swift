//
//  TrackpadMusicEngine.swift
//  VibeNotchMulti
//
//  Pure, gentle, zero-noise native macOS Force Touch tactile rhythm engine (NSHapticFeedbackManager only).
//  - Zero speaker audio, zero high-pitched glass buzzing — strictly crisp, velvety native Apple Taptic pulses.
//  - Full 10.0-second continuous dynamic-frequency vibrations across 7 distinct tactile styles (+ autoMix & grand cascade)
//    so every task completion feels unmistakably alive, rich, and freshly varied under your fingertip!
//

import AppKit
import Foundation
import QuartzCore

// MARK: - User-Selectable Tactile Rhythm Styles

enum TrackpadMusicTheme: String, CaseIterable, Codable, Identifiable {
    case autoMix = "autoMix"              // 随机变奏（每次不同频率变化）
    case rippleDecel = "rippleDecel"      // 水滴涟漪（由快渐慢波纹）
    case bouncingMarble = "bouncingMarble" // 弹跳微珠（物理回弹加速）
    case breathingWave = "breathingWave"  // 呼吸波浪（慢 → 快 → 慢潮汐）
    case risingPulse = "risingPulse"      // 心跳加速（层层递进攀升）
    case tactileWaltz = "tactileWaltz"    // 三连华尔兹（强-轻-轻摇曳）
    case warmHeartbeat = "warmHeartbeat"  // 温暖心跳（双拍呼吸连震）
    case swingGroove = "swingGroove"      // 双拍爵士（切分律动连震）

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .autoMix: return "随机变奏（每次不同 · 推荐）"
        case .rippleDecel: return "水滴涟漪（由快渐慢）"
        case .bouncingMarble: return "弹跳微珠（物理回弹）"
        case .breathingWave: return "呼吸波浪（慢 ↔ 快潮汐）"
        case .risingPulse: return "心跳加速（层层攀升）"
        case .tactileWaltz: return "三连华尔兹（强-轻-轻）"
        case .warmHeartbeat: return "温暖心跳（双拍连震）"
        case .swingGroove: return "双拍爵士（切分律动）"
        }
    }

    var shortLabel: String {
        switch self {
        case .autoMix: return "随机"
        case .rippleDecel: return "涟漪"
        case .bouncingMarble: return "弹珠"
        case .breathingWave: return "波浪"
        case .risingPulse: return "加速"
        case .tactileWaltz: return "华尔兹"
        case .warmHeartbeat: return "心跳"
        case .swingGroove: return "爵士"
        }
    }

    static var individualPatterns: [TrackpadMusicTheme] {
        [.rippleDecel, .bouncingMarble, .breathingWave, .risingPulse, .tactileWaltz, .warmHeartbeat, .swingGroove]
    }
}

enum FeedbackAudioMode: String, CaseIterable, Codable, Identifiable {
    case gentleRhythm = "gentleRhythm"
    case minimalTap = "minimalTap"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .gentleRhythm: return "轻柔变频连震（推荐 · 静音）"
        case .minimalTap: return "极简单次轻震"
        }
    }
}

// MARK: - Pure Native NSHapticFeedbackManager Continuous Rhythm Engine (< 5s Total)

@MainActor
final class TrackpadMusicEngine {
    static let shared = TrackpadMusicEngine()

    /// Crisp continuous tactile celebration after instant circle click (~4.2s, strictly under 5s)
    nonisolated static let celebrationDuration: TimeInterval = 4.2
    /// Tighter celebration after a title long-press (0.45s grace + 2.0s sweep + 2.4s = ~4.85s < 5s!)
    nonisolated static let postHoldCelebrationDuration: TimeInterval = 2.4

    private var activeBeats: [(delay: TimeInterval, pattern: NSHapticFeedbackManager.FeedbackPattern)] = []
    private var nextBeatIndex: Int = 0
    private var playbackStartMediaTime: CFTimeInterval = 0
    private var nextWorkItem: DispatchWorkItem?
    private var playbackGeneration: UInt64 = 0
    private var lastAutoPattern: TrackpadMusicTheme? = nil

    private init() {}

    func stopCurrentPlayback() {
        playbackGeneration &+= 1
        nextWorkItem?.cancel()
        nextWorkItem = nil
        activeBeats.removeAll(keepingCapacity: false)
        nextBeatIndex = 0
    }

    /// Picks a fresh tactile pattern each time when in `.autoMix` (never repeats back-to-back!)
    func pickNextPattern(for requested: TrackpadMusicTheme) -> TrackpadMusicTheme {
        guard requested == .autoMix else { return requested }
        let pool = TrackpadMusicTheme.individualPatterns.filter { $0 != lastAutoPattern }
        let chosen = pool.randomElement() ?? .breathingWave
        lastAutoPattern = chosen
        return chosen
    }

    // MARK: - Hold, Delete & Uncheck Gentle Tactile Ticks

    /// Smooth two-stage accelerating interval curve across the 2.0s hold-to-complete sweep:
    /// - 0% .. 68% (0.0s .. 1.36s): calm progressive climb from 240ms (~4.2 Hz) down to 88ms (~11.4 Hz)
    /// - 68% .. 100% (1.36s .. 2.0s): dramatic rapid climax from 88ms down to 24ms (~41.7 Hz)!
    nonisolated static func holdTickInterval(for progress: Double) -> TimeInterval {
        let p = min(1.0, max(0.0, progress))
        if p < 0.68 {
            let u = p / 0.68
            return 0.240 - 0.152 * pow(u, 1.3)
        } else {
            let u = (p - 0.68) / 0.32
            return 0.088 - 0.064 * pow(u, 1.12)
        }
    }

    /// Progress-driven gentle Taptic texture across the 5.0s hold sweep:
    /// 0..32%: calm velvety (.generic) -> 32..68%: crisp climbing (.alignment) -> 68..100%: fast rich climax (.levelChange)
    func playHoldCompleteTick(progress: Double) {
        let performer = NSHapticFeedbackManager.defaultPerformer
        if progress < 0.32 {
            performer.perform(.generic, performanceTime: .now)
        } else if progress < 0.68 {
            performer.perform(.alignment, performanceTime: .now)
        } else {
            performer.perform(.levelChange, performanceTime: .now)
        }
    }

    func playHoldCompleteTick(stage: Int) {
        let performer = NSHapticFeedbackManager.defaultPerformer
        switch stage {
        case 1...3:
            performer.perform(.generic, performanceTime: .now)
        case 4...8:
            performer.perform(.alignment, performanceTime: .now)
        default:
            performer.perform(.levelChange, performanceTime: .now)
        }
    }

    func playHoldDeleteTick(stage: Int) {
        let performer = NSHapticFeedbackManager.defaultPerformer
        if stage <= 2 {
            performer.perform(.alignment, performanceTime: .now)
        } else {
            performer.perform(.levelChange, performanceTime: .now)
        }
    }

    func playDeleteConfirm() {
        // Two-tap delete confirmation without cancelling any ongoing completion celebration
        let performer = NSHapticFeedbackManager.defaultPerformer
        performer.perform(.levelChange, performanceTime: .now)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            performer.perform(.alignment, performanceTime: .now)
        }
    }

    func playUncheckTap() {
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    }

    /// Gentle distinctive double-wave Taptic chime when a scheduled task reminder arrives (zero speaker audio)
    func playReminderPulse() {
        playPattern([
            (0.000, .alignment),
            (0.120, .levelChange),
            (0.240, .alignment),
            (0.540, .alignment),
            (0.660, .levelChange),
            (0.790, .generic),
            (1.120, .levelChange),
            (1.260, .alignment)
        ])
    }

    // MARK: - Continuous Dynamic-Frequency Completion Vibrations (< 5s, Velvety, Zero Noise)

    func playCelebration(
        theme: TrackpadMusicTheme,
        comboCount: Int = 1,
        isLegendary: Bool = false,
        duration: TimeInterval = TrackpadMusicEngine.celebrationDuration
    ) {
        if isLegendary {
            playGrandCascade(duration: duration)
            return
        }

        // Subtle organic tempo tilt per completion + combo lift (always stays strictly within comfortable tactile pulse band)
        let comboLift = max(0.88, 1.0 - Double(min(max(0, comboCount - 1), 4)) * 0.03)
        let organicTilt = Double.random(in: 0.94...1.06)
        let tempoScale = comboLift * organicTilt
        let phaseOffset = Double.random(in: 0.0...1.0)

        let beats = buildContinuousBeats(
            for: theme,
            duration: duration,
            tempoScale: tempoScale,
            phaseOffset: phaseOffset
        )
        playPattern(beats)
    }

    /// Proportional multi-movement grand tactile cascade for Milestones / Level-Up / Lucky Crits / Combo ×3+
    func playGrandCascade(duration: TimeInterval = TrackpadMusicEngine.celebrationDuration) {
        var beats: [(TimeInterval, NSHapticFeedbackManager.FeedbackPattern)] = []
        var t: TimeInterval = 0.0
        var step = 0
        let m1 = duration * 0.26
        let m2 = duration * 0.64
        let m3 = duration * 0.86

        while t < duration - 0.04 {
            let pattern: NSHapticFeedbackManager.FeedbackPattern
            let dt: TimeInterval

            if t < m1 {
                // Movement 1: Shimmering ascent (165ms -> 56ms)
                let u = t / max(0.1, m1)
                dt = 0.165 - 0.109 * pow(u, 1.1)
                pattern = u > 0.65 ? .levelChange : (u > 0.30 ? .alignment : .generic)
            } else if t < m2 {
                // Movement 2: Deep rolling swell (185ms <-> 58ms)
                let phase = 2.0 * Double.pi * ((t - m1) / max(0.5, (m2 - m1)))
                let crest = (1.0 - cos(phase)) * 0.5
                dt = 0.185 - 0.127 * crest
                pattern = crest > 0.68 ? .levelChange : (crest > 0.34 ? .alignment : .generic)
            } else if t < m3 {
                // Movement 3: Joyful syncopated celebration crest
                let groove: [(TimeInterval, NSHapticFeedbackManager.FeedbackPattern)] = [
                    (0.115, .levelChange),
                    (0.068, .alignment),
                    (0.060, .alignment),
                    (0.100, .levelChange),
                    (0.074, .generic)
                ]
                let pick = groove[step % groove.count]
                dt = pick.0
                pattern = pick.1
            } else {
                // Movement 4: Warm rippling resolution settling into final resonant pulse
                let u = min(1.0, (t - m3) / max(0.1, duration - m3))
                dt = 0.074 + 0.126 * pow(u, 1.2)
                pattern = u > 0.72 ? .generic : .alignment
            }

            beats.append((t, pattern))
            t += max(0.052, dt)
            step += 1
        }

        // Resonant finishing tap right at the end of the arc
        beats.append((duration, .levelChange))
        playPattern(beats)
    }

    private func buildContinuousBeats(
        for theme: TrackpadMusicTheme,
        duration: TimeInterval,
        tempoScale: Double,
        phaseOffset: Double
    ) -> [(TimeInterval, NSHapticFeedbackManager.FeedbackPattern)] {
        var beats: [(TimeInterval, NSHapticFeedbackManager.FeedbackPattern)] = []
        var t: TimeInterval = 0.0

        switch theme {
        case .rippleDecel, .autoMix:
            // 水滴涟漪 (10s): ~6 organic ripples bursting fast (58ms) and expanding smoothly out to gentle wide rings (220ms)
            let ringSteps: [(TimeInterval, NSHapticFeedbackManager.FeedbackPattern)] = [
                (0.060, .levelChange),
                (0.072, .levelChange),
                (0.088, .alignment),
                (0.108, .alignment),
                (0.132, .alignment),
                (0.160, .generic),
                (0.190, .generic),
                (0.220, .generic),
                (0.185, .alignment)
            ]
            var waveIdx = 0
            while t < duration - 0.04 {
                let waveMod = 0.90 + 0.18 * (0.5 + 0.5 * sin(Double(waveIdx) * 1.15 + phaseOffset * 6.28))
                for (baseDt, pat) in ringSteps {
                    guard t < duration - 0.04 else { break }
                    beats.append((t, pat))
                    t += max(0.052, baseDt * tempoScale * waveMod)
                }
                waveIdx += 1
            }

        case .bouncingMarble:
            // 弹跳微珠 (10s): repeated gravity-bounce arcs speeding up into crisp micro-rebounds, then gently rising again
            let bounceSteps: [(TimeInterval, NSHapticFeedbackManager.FeedbackPattern)] = [
                (0.220, .levelChange),
                (0.175, .levelChange),
                (0.138, .alignment),
                (0.108, .alignment),
                (0.084, .generic),
                (0.068, .generic),
                (0.056, .generic),
                (0.056, .alignment),
                (0.170, .generic) // soft lift to next drop (never silent!)
            ]
            var dropIdx = 0
            while t < duration - 0.04 {
                let dropMod = 0.92 + 0.16 * (0.5 + 0.5 * cos(Double(dropIdx) * 1.3 + phaseOffset * 6.28))
                for (baseDt, pat) in bounceSteps {
                    guard t < duration - 0.04 else { break }
                    beats.append((t, pat))
                    t += max(0.052, baseDt * tempoScale * dropMod)
                }
                dropIdx += 1
            }

        case .breathingWave:
            // 呼吸波浪: silky continuous sinusoidal frequency sweep completing 2 full lush waves in ~4.2s
            let wavePeriod: TimeInterval = max(1.3, min(2.0, duration * 0.5)) * tempoScale
            while t < duration - 0.04 {
                let phase = 2.0 * Double.pi * (t / max(1.2, wavePeriod) + phaseOffset * 0.35)
                let crest = (1.0 - cos(phase)) * 0.5 // 0.0 -> 1.0 -> 0.0
                let dt = 0.205 - 0.147 * crest
                let pat: NSHapticFeedbackManager.FeedbackPattern =
                    crest > 0.72 ? .levelChange : (crest > 0.34 ? .alignment : .generic)
                beats.append((t, pat))
                t += max(0.054, dt)
            }

        case .risingPulse:
            // 心跳加速: 2 smooth escalating surges (or 1 crisp surge for post-hold) climbing from calm to strong climax
            let surgeCount = duration >= 3.4 ? 2.0 : 1.0
            let surgeLen = duration / surgeCount
            while t < duration - 0.04 {
                let local = t.truncatingRemainder(dividingBy: surgeLen)
                let u = min(1.0, local / surgeLen)
                let dt = (0.210 - 0.154 * pow(u, 1.15)) * tempoScale
                let pat: NSHapticFeedbackManager.FeedbackPattern =
                    u > 0.74 ? .levelChange : (u > 0.36 ? .alignment : .generic)
                beats.append((t, pat))
                t += max(0.052, dt)
            }

        case .tactileWaltz:
            // 三连华尔兹 (10s): graceful 3/4 cadence (强-轻-中) breathing faster and slower across the full 10s
            var idx = 0
            while t < duration - 0.04 {
                let rubato = 0.5 + 0.5 * sin(2.0 * Double.pi * (t / 3.33 + phaseOffset))
                let baseDt = (0.088 + 0.098 * rubato) * tempoScale
                let pat: NSHapticFeedbackManager.FeedbackPattern
                let beatFactor: Double
                switch idx % 3 {
                case 0:
                    pat = .levelChange
                    beatFactor = 1.08
                case 1:
                    pat = .generic
                    beatFactor = 0.92
                default:
                    pat = .alignment
                    beatFactor = 1.00
                }
                beats.append((t, pat))
                t += max(0.056, baseDt * beatFactor)
                idx += 1
            }

        case .warmHeartbeat:
            // 温暖心跳 (10s): continuous soothing lub-dub-breath waves gently oscillating in rate
            let cycle: [(TimeInterval, NSHapticFeedbackManager.FeedbackPattern)] = [
                (0.092, .levelChange),
                (0.170, .alignment),
                (0.195, .generic)
            ]
            var idx = 0
            while t < duration - 0.04 {
                let breath = 0.78 + 0.38 * (0.5 + 0.5 * sin(2.0 * Double.pi * (t / 3.8 + phaseOffset)))
                let item = cycle[idx % cycle.count]
                beats.append((t, item.1))
                t += max(0.056, item.0 * tempoScale * breath)
                idx += 1
            }

        case .swingGroove:
            // 双拍爵士 (10s): playful syncopated swing alternating relaxed groove pocket and lively fills
            let phrase: [(TimeInterval, NSHapticFeedbackManager.FeedbackPattern)] = [
                (0.150, .levelChange),
                (0.086, .alignment),
                (0.072, .generic),
                (0.132, .alignment)
            ]
            var idx = 0
            while t < duration - 0.04 {
                let bar = (idx / 4) % 4
                let densityScale = (bar == 3) ? 0.72 : ((bar == 1) ? 0.88 : 1.08)
                let item = phrase[idx % phrase.count]
                beats.append((t, item.1))
                t += max(0.052, item.0 * tempoScale * densityScale)
                idx += 1
            }
        }

        // Gentle warm closing tap right at 10.0s so the 10-second tactile arc finishes with satisfaction
        beats.append((duration, .levelChange))
        return beats
    }

    // MARK: - Drift-Free Single-Cursor Scheduler

    private func playPattern(_ beats: [(delay: TimeInterval, pattern: NSHapticFeedbackManager.FeedbackPattern)]) {
        stopCurrentPlayback()
        guard !beats.isEmpty else { return }

        activeBeats = beats
        nextBeatIndex = 0
        playbackStartMediaTime = CACurrentMediaTime()
        let generation = playbackGeneration
        scheduleNextBeat(generation: generation)
    }

    private func scheduleNextBeat(generation: UInt64) {
        guard generation == playbackGeneration, nextBeatIndex < activeBeats.count else {
            nextWorkItem = nil
            return
        }

        let beat = activeBeats[nextBeatIndex]
        let elapsed = CACurrentMediaTime() - playbackStartMediaTime
        let wait = beat.delay - elapsed

        if wait <= 0.002 {
            NSHapticFeedbackManager.defaultPerformer.perform(beat.pattern, performanceTime: .now)
            nextBeatIndex += 1
            scheduleNextBeat(generation: generation)
        } else {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.playbackGeneration == generation else { return }
                NSHapticFeedbackManager.defaultPerformer.perform(beat.pattern, performanceTime: .now)
                self.nextBeatIndex += 1
                self.scheduleNextBeat(generation: generation)
            }
            nextWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
        }
    }
}
