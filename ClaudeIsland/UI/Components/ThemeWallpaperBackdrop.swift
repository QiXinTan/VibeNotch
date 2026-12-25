//
//  ThemeWallpaperBackdrop.swift
//  VibeNotchMulti
//
//  Replaceable Star-Cat wallpaper backdrop with smart directional readability scrim:
//  - Renders the selected wallpaper cleanly with user-chosen focal alignment
//  - Applies a balanced midnight-indigo directional gradient veil + top/bottom header vignette
//    so text remains crisp and effortless to read over both Star-Cat presets and custom images
//

import AppKit
import SwiftUI

struct ThemeWallpaperBackdrop: View {
    @ObservedObject var manager: ThemeWallpaperManager = .shared

    private var veil: Double {
        manager.readabilityVeil
    }

    private var leftVeilOpacity: Double {
        switch manager.alignment {
        case .trailing:
            // Text sits mainly left/center while cat character is framed right -> stronger veil on left
            return min(0.92, veil + 0.16)
        case .leading:
            return max(0.28, veil - 0.12)
        case .center:
            return min(0.90, veil + 0.04)
        }
    }

    private var rightVeilOpacity: Double {
        switch manager.alignment {
        case .trailing:
            return max(0.28, veil - 0.14)
        case .leading:
            return min(0.92, veil + 0.16)
        case .center:
            return min(0.90, veil + 0.04)
        }
    }

    var body: some View {
        ZStack {
            // Base deep Star-Sea midnight gradient (also serves as "纯色星空" mode)
            LinearGradient(
                colors: [
                    Color(red: 0.068, green: 0.075, blue: 0.145),
                    Color(red: 0.095, green: 0.104, blue: 0.200),
                    Color(red: 0.074, green: 0.080, blue: 0.160)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // Replaceable wallpaper image layer
            if let nsImage = manager.currentImage {
                GeometryReader { geo in
                    Image(nsImage: nsImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(
                            width: geo.size.width,
                            height: geo.size.height,
                            alignment: manager.alignment.swiftUIAlignment
                        )
                        .clipped()
                }
                .allowsHitTesting(false)

                // Directional readability veil (protects text contrast across the entire panel)
                LinearGradient(
                    stops: [
                        .init(color: TerminalColors.catMidnightDeep.opacity(leftVeilOpacity), location: 0.0),
                        .init(color: TerminalColors.catMidnight.opacity(veil), location: 0.56),
                        .init(color: TerminalColors.catMidnight.opacity(rightVeilOpacity), location: 1.0)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .allowsHitTesting(false)

                // Top header & bottom footer vignette so navigation controls stay razor-sharp
                LinearGradient(
                    stops: [
                        .init(color: TerminalColors.catMidnightDeep.opacity(0.55), location: 0.0),
                        .init(color: Color.clear, location: 0.16),
                        .init(color: Color.clear, location: 0.86),
                        .init(color: TerminalColors.catMidnightDeep.opacity(0.45), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .allowsHitTesting(false)
            } else {
                // Pure Star-Sea subtle ambient nebula glow when wallpaper is set to "纯色星空"
                RadialGradient(
                    colors: [
                        TerminalColors.catLavender.opacity(0.16),
                        TerminalColors.catPink.opacity(0.06),
                        Color.clear
                    ],
                    center: .topTrailing,
                    startRadius: 10,
                    endRadius: 340
                )
                .allowsHitTesting(false)
            }
        }
    }
}
