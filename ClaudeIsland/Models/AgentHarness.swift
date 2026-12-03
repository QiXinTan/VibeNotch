//
//  AgentHarness.swift
//  VibeNotchMulti (Fork of farouqaldori/vibe-notch)
//
//  Identifies which AI coding harness owns a session: Antigravity (agy), Codex, or Claude Code (cc)
//

import SwiftUI

enum AgentHarness: String, Codable, CaseIterable, Identifiable, Sendable {
    case claudeCode = "cc"
    case codex = "codex"
    case antigravity = "agy"

    var id: String { rawValue }

    var shortBadge: String {
        switch self {
        case .claudeCode: return "CC"
        case .codex: return "Codex"
        case .antigravity: return "AGY"
        }
    }

    var displayName: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        }
    }

    var accentColor: Color {
        switch self {
        case .claudeCode:
            return Color(red: 0.85, green: 0.47, blue: 0.34) // Claude coral
        case .codex:
            return Color(red: 0.20, green: 0.83, blue: 0.60) // Codex emerald
        case .antigravity:
            return Color(red: 0.38, green: 0.65, blue: 0.98) // Antigravity sky blue
        }
    }

    var sfSymbol: String {
        switch self {
        case .claudeCode: return "terminal"
        case .codex: return "cpu"
        case .antigravity: return "sparkles"
        }
    }
}
