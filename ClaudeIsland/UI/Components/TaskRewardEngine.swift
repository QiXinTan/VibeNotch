//
//  TaskRewardEngine.swift
//  VibeNotchMulti
//
//  Game-inspired reward, combo, RPG level, daily streak, and trackpad music coordinator
//  (drawing from Balatro escalating combos/crits, Duolingo daily streaks, Zelda discovery fanfare,
//  and Hades/Xbox non-intrusive floating trophy toasts).
//

import Combine
import Foundation
import SwiftUI

enum RewardRarity: String, Codable {
    case common       // Emerald clear
    case chainAdvance // Amber/Emerald promotion
    case epic         // Violet-gold thread clear / pinned / combo x2
    case legendary    // Radiant gold milestone / combo x3+ / level-up / crit / project clear

    var accentColor: Color {
        switch self {
        case .common: return TerminalColors.green
        case .chainAdvance: return Color(red: 0.36, green: 0.94, blue: 0.72)
        case .epic: return Color(red: 0.76, green: 0.56, blue: 1.0)
        case .legendary: return Color(red: 1.0, green: 0.82, blue: 0.28)
        }
    }

    var secondaryColor: Color {
        switch self {
        case .common: return TerminalColors.amber
        case .chainAdvance: return TerminalColors.amber
        case .epic: return Color(red: 1.0, green: 0.80, blue: 0.38)
        case .legendary: return Color(red: 1.0, green: 0.54, blue: 0.22)
        }
    }

    var sfSymbol: String {
        switch self {
        case .common: return "checkmark.seal.fill"
        case .chainAdvance: return "bolt.fill"
        case .epic: return "crown.fill"
        case .legendary: return "trophy.fill"
        }
    }
}

struct TaskRewardEvent: Identifiable, Equatable {
    let id = UUID()
    let rarity: RewardRarity
    let xpGained: Int
    let comboCount: Int
    let isCrit: Bool
    let didLevelUp: Bool
    let level: Int
    let levelTitle: String
    let levelProgress: Double
    let headline: String
    let subtitle: String
    let rowBadgeText: String
    let shouldShowBanner: Bool
    let shouldShowerConfetti: Bool
    let resolvedTheme: TrackpadMusicTheme
    let playLegendaryFanfare: Bool
}

private struct PersistedRewardProfile: Codable {
    var totalXP: Int = 0
    var totalCompleted: Int = 0
    var todayCount: Int = 0
    var lastCompletedDay: String = ""
    var dailyStreakDays: Int = 0
}

private struct RewardUndoState {
    let totalXP: Int
    let totalCompleted: Int
    let todayCount: Int
    let lastCompletedDay: String
    let dailyStreakDays: Int
    let comboCount: Int
    let lastCompletionAt: Date?
}

@MainActor
final class TaskRewardEngine: ObservableObject {
    static let shared = TaskRewardEngine()

    @Published private(set) var totalXP: Int = 0
    @Published private(set) var totalCompleted: Int = 0
    @Published private(set) var todayCount: Int = 0
    @Published private(set) var dailyStreakDays: Int = 0
    @Published private(set) var comboCount: Int = 0

    @Published var activeBanner: TaskRewardEvent? = nil
    @Published var confettiEvent: TaskRewardEvent? = nil

    @Published var musicTheme: TrackpadMusicTheme {
        didSet { UserDefaults.standard.set(musicTheme.rawValue, forKey: Self.themeKey) }
    }

    @Published var audioMode: FeedbackAudioMode {
        didSet { UserDefaults.standard.set(audioMode.rawValue, forKey: Self.audioModeKey) }
    }

    private static let themeKey = "vibenotch.hapticRhythmTheme"
    private static let audioModeKey = "vibenotch.gentleHapticMode"

    private let ioQueue = DispatchQueue(label: "com.vibenotch.rewards.io", qos: .utility)
    private let storageURL: URL
    private var lastCompletionAt: Date? = nil
    private var lastCompletedDay: String = ""
    private var bannerToken: Int = 0
    private var confettiToken: Int = 0
    private var rewardUndoStack: [RewardUndoState] = []

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private init() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".vibe-notch-multi", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.storageURL = dir.appendingPathComponent("rewards.json")

        let savedTheme = UserDefaults.standard.string(forKey: Self.themeKey).flatMap(TrackpadMusicTheme.init(rawValue:))
        self.musicTheme = savedTheme ?? .autoMix

        let savedMode = UserDefaults.standard.string(forKey: Self.audioModeKey).flatMap(FeedbackAudioMode.init(rawValue:))
        self.audioMode = savedMode ?? .gentleRhythm

        loadProfile()
    }

    // MARK: - RPG Level Curve

    var currentLevel: Int {
        levelInfo(for: totalXP).level
    }

    var levelProgress: Double {
        levelInfo(for: totalXP).progress
    }

    var levelXPText: String {
        let info = levelInfo(for: totalXP)
        return "\(info.xpInLevel)/\(info.xpNeeded) XP"
    }

    var levelTitle: String {
        Self.title(forLevel: currentLevel)
    }

    var activeComboCount: Int {
        guard let last = lastCompletionAt, Date().timeIntervalSince(last) <= 900 else { return 0 }
        return comboCount
    }

    private func levelInfo(for xp: Int) -> (level: Int, xpInLevel: Int, xpNeeded: Int, progress: Double) {
        var remaining = max(0, xp)
        var lv = 1
        while true {
            let need = 100 + (lv - 1) * 40
            if remaining < need {
                return (lv, remaining, need, Double(remaining) / Double(need))
            }
            remaining -= need
            lv += 1
        }
    }

    static func title(forLevel level: Int) -> String {
        switch level {
        case 1: return "启程"
        case 2: return "专注"
        case 3: return "心流"
        case 4: return "节奏师"
        case 5: return "连击手"
        case 6...7: return "效率猎人"
        case 8...10: return "任务收割者"
        default: return "传说架构师"
        }
    }

    // MARK: - Record Task Completion & Build Game Reward

    func recordCompletion(
        isPromotingNext: Bool,
        isThreadFinalClear: Bool,
        isPinned: Bool,
        isProjectCleared: Bool
    ) -> TaskRewardEvent {
        // Save pre-completion snapshot so ⌘Z undo can cleanly roll back XP / streak / combo
        rewardUndoStack.append(
            RewardUndoState(
                totalXP: totalXP,
                totalCompleted: totalCompleted,
                todayCount: todayCount,
                lastCompletedDay: lastCompletedDay,
                dailyStreakDays: dailyStreakDays,
                comboCount: comboCount,
                lastCompletionAt: lastCompletionAt
            )
        )
        if rewardUndoStack.count > 30 {
            rewardUndoStack.removeFirst(rewardUndoStack.count - 30)
        }

        let now = Date()
        let todayStr = Self.dayFormatter.string(from: now)
        let yesterdayStr = Calendar.current.date(byAdding: .day, value: -1, to: now)
            .map { Self.dayFormatter.string(from: $0) } ?? ""

        // 1. Update Daily Streak & Today Count
        if lastCompletedDay != todayStr {
            if lastCompletedDay == yesterdayStr {
                dailyStreakDays = max(1, dailyStreakDays + 1)
            } else {
                dailyStreakDays = 1
            }
            todayCount = 1
            lastCompletedDay = todayStr
        } else {
            todayCount += 1
        }
        totalCompleted += 1

        // 2. Update Balatro-style live Combo Streak (15-min window)
        if let last = lastCompletionAt, now.timeIntervalSince(last) <= 900 {
            comboCount += 1
        } else {
            comboCount = 1
        }
        lastCompletionAt = now

        // 3. Roll Rarity, Milestones & Variable Lucky Crit
        let isMilestoneCount = [3, 5, 10, 15, 20, 30].contains(todayCount)
        let isHighCombo = comboCount >= 3
        let isLuckyCrit = !isProjectCleared && !isMilestoneCount && !isHighCombo && (Int.random(in: 0 ..< 100) < 15)

        var baseXP: Int = 20
        if isThreadFinalClear { baseXP = 45 }
        else if isPinned { baseXP = 35 }
        else if isPromotingNext { baseXP = 28 }

        let comboBonus = min(comboCount - 1, 5) * 6
        var xpGained = baseXP + comboBonus
        if isProjectCleared { xpGained += 50 }
        if isMilestoneCount { xpGained += 30 }
        if isLuckyCrit { xpGained *= 2 }

        let oldLevel = currentLevel
        totalXP += xpGained
        let newInfo = levelInfo(for: totalXP)
        let didLevelUp = newInfo.level > oldLevel
        let newTitle = Self.title(forLevel: newInfo.level)

        // 4. Determine Rarity Tier & Copy
        let rarity: RewardRarity
        let headline: String
        let rowBadge: String

        if didLevelUp {
            rarity = .legendary
            headline = "✨ 升级 Lv.\(newInfo.level) · \(newTitle)"
            rowBadge = "✨ Lv.\(newInfo.level) +\(xpGained)"
        } else if isProjectCleared {
            rarity = .legendary
            headline = "🏆 项目全部清空！"
            rowBadge = "🏆 全清 +\(xpGained)"
        } else if isMilestoneCount {
            rarity = .legendary
            headline = "🏆 今日达成 \(todayCount) 项任务"
            rowBadge = "🏆 今日第\(todayCount) +\(xpGained)"
        } else if isHighCombo {
            rarity = .legendary
            headline = "🔥 \(comboCount) 连击 · 势不可挡"
            rowBadge = "🔥 ×\(comboCount) +\(xpGained)"
        } else if isLuckyCrit {
            rarity = .legendary
            headline = "✦ 灵感暴击 ×2！"
            rowBadge = "✦ 暴击 +\(xpGained)"
        } else if isThreadFinalClear {
            rarity = .epic
            headline = "👑 完整任务链清空"
            rowBadge = "👑 链清 +\(xpGained)"
        } else if comboCount == 2 {
            rarity = .epic
            headline = "⚡ 2 连击 · 节奏渐起"
            rowBadge = "⚡ ×2 +\(xpGained)"
        } else if isPinned {
            rarity = .epic
            headline = "⭐ 攻克置顶核心任务"
            rowBadge = "⭐ 核心 +\(xpGained)"
        } else if isPromotingNext {
            rarity = .chainAdvance
            headline = "⚡ 推进完成 · 下一项顶上"
            rowBadge = "⚡ 顶上 +\(xpGained)"
        } else {
            rarity = .common
            headline = "✓ 任务完成"
            rowBadge = "✓ +\(xpGained) XP"
        }

        let subtitleParts: [String] = [
            "今日第 \(todayCount) 项",
            dailyStreakDays >= 2 ? "连续 \(dailyStreakDays) 天" : nil,
            comboCount >= 2 ? "连击 ×\(comboCount)" : nil,
            "Lv.\(newInfo.level) \(newTitle)"
        ].compactMap { $0 }

        // 5. Pick a fresh varying tactile rhythm pattern each time!
        let resolvedTheme = TrackpadMusicEngine.shared.pickNextPattern(for: musicTheme)

        let isLegendaryFanfare = (rarity == .legendary) || didLevelUp
        let showBanner = (rarity == .epic || rarity == .legendary || didLevelUp || comboCount >= 2)
        let showerConfetti = (rarity == .legendary || didLevelUp || isThreadFinalClear)

        let event = TaskRewardEvent(
            rarity: rarity,
            xpGained: xpGained,
            comboCount: comboCount,
            isCrit: isLuckyCrit,
            didLevelUp: didLevelUp,
            level: newInfo.level,
            levelTitle: newTitle,
            levelProgress: newInfo.progress,
            headline: headline,
            subtitle: subtitleParts.joined(separator: " · "),
            rowBadgeText: rowBadge,
            shouldShowBanner: showBanner,
            shouldShowerConfetti: showerConfetti,
            resolvedTheme: resolvedTheme,
            playLegendaryFanfare: isLegendaryFanfare
        )

        saveProfileAsync()
        presentVisualRewards(for: event)
        return event
    }

    /// Quietly audition any dynamic-frequency tactile rhythm pattern on the trackpad!
    func previewTheme(_ theme: TrackpadMusicTheme, legendary: Bool = false) {
        let resolved = TrackpadMusicEngine.shared.pickNextPattern(for: theme)
        let event = TaskRewardEvent(
            rarity: legendary ? .legendary : .epic,
            xpGained: legendary ? 50 : 25,
            comboCount: 1,
            isCrit: false,
            didLevelUp: false,
            level: currentLevel,
            levelTitle: levelTitle,
            levelProgress: levelProgress,
            headline: legendary ? "🏆 感受震动：史诗双浪" : "✦ 感受震动：\(resolved.displayName)",
            subtitle: "轻柔原生触控板变频震动（零尖锐音 · 零音响）",
            rowBadgeText: "✦ 试震",
            shouldShowBanner: true,
            shouldShowerConfetti: legendary,
            resolvedTheme: resolved,
            playLegendaryFanfare: legendary
        )
        TaskHaptics.playReward(event)
        presentVisualRewards(for: event)
    }

    /// Immediately stops the 10s trackpad vibration, dismisses any toast/confetti celebration,
    /// and optionally rolls back the most recent completion's XP / count / combo (on ⌘Z undo).
    func cancelCelebration(rollbackLastReward: Bool) {
        TrackpadMusicEngine.shared.stopCurrentPlayback()

        bannerToken += 1
        confettiToken += 1
        withAnimation(.easeOut(duration: 0.16)) {
            activeBanner = nil
            confettiEvent = nil
        }

        if rollbackLastReward, let prev = rewardUndoStack.popLast() {
            totalXP = prev.totalXP
            totalCompleted = prev.totalCompleted
            todayCount = prev.todayCount
            lastCompletedDay = prev.lastCompletedDay
            dailyStreakDays = prev.dailyStreakDays
            comboCount = prev.comboCount
            lastCompletionAt = prev.lastCompletionAt
            saveProfileAsync()
        }
    }

    private func presentVisualRewards(for event: TaskRewardEvent) {
        if event.shouldShowBanner {
            bannerToken += 1
            let token = bannerToken
            withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) {
                activeBanner = event
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [weak self] in
                guard let self, self.bannerToken == token else { return }
                withAnimation(.easeOut(duration: 0.28)) {
                    self.activeBanner = nil
                }
            }
        }

        if event.shouldShowerConfetti {
            confettiToken += 1
            let token = confettiToken
            confettiEvent = event
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.65) { [weak self] in
                guard let self, self.confettiToken == token else { return }
                self.confettiEvent = nil
            }
        }
    }

    // MARK: - Persistence (Non-blocking Background Queue)

    private func loadProfile() {
        guard let data = try? Data(contentsOf: storageURL),
              let profile = try? JSONDecoder().decode(PersistedRewardProfile.self, from: data) else {
            return
        }
        totalXP = profile.totalXP
        totalCompleted = profile.totalCompleted
        dailyStreakDays = profile.dailyStreakDays
        lastCompletedDay = profile.lastCompletedDay

        let todayStr = Self.dayFormatter.string(from: Date())
        todayCount = (profile.lastCompletedDay == todayStr) ? profile.todayCount : 0
    }

    private func saveProfileAsync() {
        let snapshot = PersistedRewardProfile(
            totalXP: totalXP,
            totalCompleted: totalCompleted,
            todayCount: todayCount,
            lastCompletedDay: lastCompletedDay,
            dailyStreakDays: dailyStreakDays
        )
        let url = storageURL
        ioQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    /// Synchronously drains all queued disk writes (called on app termination).
    func flushSync() {
        ioQueue.sync {}
    }
}
