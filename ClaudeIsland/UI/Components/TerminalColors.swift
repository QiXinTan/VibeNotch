//
//  TerminalColors.swift
//  VibeNotchMulti
//
//  Star-Sea Cat color palette harmonized with AGY "Gemini 猫娘 · 星海" (01-gemini-starsea-dark),
//  with dedicated high-contrast frosted glass tokens so text remains razor-sharp over any wallpaper.
//

import SwiftUI

struct TerminalColors {
    // MARK: - Star-Sea Cat Semantic Accents
    static let green = Color(red: 0.431, green: 0.906, blue: 0.784)     // #6EE7C8 Star-mint
    static let amber = Color(red: 1.000, green: 0.839, blue: 0.400)     // #FFD666 Star-gold
    static let red = Color(red: 1.000, green: 0.580, blue: 0.659)       // #FF94A8 Soft rose
    static let cyan = Color(red: 0.447, green: 0.894, blue: 0.973)      // #72E4F8 Starlight cyan
    static let blue = Color(red: 0.455, green: 0.792, blue: 1.000)      // #74CAFF Sky star blue
    static let magenta = Color(red: 0.831, green: 0.698, blue: 1.000)   // #D4B2FF Lilac
    static let dim = Color(red: 0.937, green: 0.945, blue: 0.980).opacity(0.55)
    static let dimmer = Color(red: 0.937, green: 0.945, blue: 0.980).opacity(0.28)
    static let prompt = Color(red: 0.686, green: 0.635, blue: 1.000)    // #AFA2FF Primary lavender

    // MARK: - Star-Cat Signature Tokens
    static let catMidnight = Color(red: 0.082, green: 0.090, blue: 0.169)     // #15172B
    static let catMidnightDeep = Color(red: 0.055, green: 0.062, blue: 0.125) // #0E1020
    static let catLavender = Color(red: 0.686, green: 0.635, blue: 1.000)     // #AFA2FF
    static let catPink = Color(red: 1.000, green: 0.620, blue: 0.780)         // #FF9EC7
    static let catStarlight = Color(red: 0.937, green: 0.945, blue: 0.980)    // #EFF1FA

    // MARK: - High-Contrast Frosted Glass Card Surfaces (keeps text crisp over any wallpaper)
    static let catCardGlass = Color(red: 0.075, green: 0.084, blue: 0.165).opacity(0.70)
    static let catCardGlassStrong = Color(red: 0.075, green: 0.084, blue: 0.165).opacity(0.80)
    static let catCardGlassSubtle = Color(red: 0.082, green: 0.092, blue: 0.178).opacity(0.58)
    static let catCardHover = Color(red: 0.125, green: 0.138, blue: 0.258).opacity(0.78)
    static let catCardBorder = Color(red: 0.722, green: 0.678, blue: 0.980).opacity(0.20)
    static let catCardBorderFocused = Color(red: 0.686, green: 0.635, blue: 1.000).opacity(0.50)

    static let background = Color(red: 0.095, green: 0.106, blue: 0.204).opacity(0.52)
    static let backgroundHover = Color(red: 0.145, green: 0.160, blue: 0.295).opacity(0.68)
}
