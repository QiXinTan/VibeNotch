//
//  ThemeWallpaperPickerRow.swift
//  VibeNotchMulti
//
//  Expandable wallpaper switcher & readability control used in Settings (NotchMenuView)
//  and as a compact inline drawer inside the Desktop Floating Window.
//

import SwiftUI

struct ThemeWallpaperPickerRow: View {
    @ObservedObject var manager: ThemeWallpaperManager
    @State private var isHovered = false

    private var isExpanded: Bool {
        manager.isPickerExpanded
    }

    var body: some View {
        VStack(spacing: 0) {
            Button {
                manager.reloadCustomWallpapers()
                withAnimation(.easeInOut(duration: 0.2)) {
                    manager.isPickerExpanded.toggle()
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 12))
                        .foregroundColor(TerminalColors.catLavender.opacity(isHovered ? 1.0 : 0.82))
                        .frame(width: 16)

                    Text("猫猫背景 / 壁纸")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white.opacity(isHovered ? 1.0 : 0.80))

                    Spacer()

                    Text(manager.selectedOption.label)
                        .font(.system(size: 11))
                        .foregroundColor(TerminalColors.catLavender.opacity(0.85))
                        .lineLimit(1)

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10))
                        .foregroundColor(.white.opacity(0.45))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(isHovered ? TerminalColors.catCardHover : Color.clear)
                )
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }

            if isExpanded {
                WallpaperSwitcherPanel(manager: manager)
                    .padding(.horizontal, 8)
                    .padding(.top, 4)
                    .padding(.bottom, 6)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

/// Reusable compact wallpaper & readability controls panel (used inside Settings & Floating Window drawer)
struct WallpaperSwitcherPanel: View {
    @ObservedObject var manager: ThemeWallpaperManager

    private let veilPresets: [(String, Double)] = [
        ("通透", 0.46),
        ("均衡", 0.62),
        ("护眼", 0.78)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 3-column thumbnail grid of built-in cat presets + user custom wallpapers
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach(manager.allOptions) { option in
                    WallpaperOptionTile(
                        option: option,
                        thumbnail: manager.thumbnail(for: option),
                        isSelected: manager.selectedWallpaperId == option.id,
                        onSelect: {
                            TaskHaptics.toggleFold()
                            withAnimation(.easeInOut(duration: 0.2)) {
                                manager.selectWallpaper(option.id)
                            }
                        },
                        onDelete: option.isCustom ? {
                            if let filename = option.customFilename {
                                TaskHaptics.deleteImpact()
                                manager.deleteCustomWallpaper(filename: filename)
                            }
                        } : nil
                    )
                }
            }

            // Readability Veil & Alignment controls (only relevant when an image wallpaper is active)
            if manager.selectedOption.fileURL != nil {
                HStack(spacing: 6) {
                    Text("文字遮罩")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.white.opacity(0.60))

                    ForEach(veilPresets, id: \.0) { preset in
                        let isClose = abs(manager.readabilityVeil - preset.1) < 0.05
                        Button(preset.0) {
                            TaskHaptics.toggleFold()
                            withAnimation(.easeInOut(duration: 0.16)) {
                                manager.readabilityVeil = preset.1
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 9.5, weight: isClose ? .semibold : .medium))
                        .foregroundColor(isClose ? TerminalColors.catMidnightDeep : .white.opacity(0.75))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(isClose ? TerminalColors.catLavender : Color.white.opacity(0.08))
                        .clipShape(Capsule())
                    }

                    Spacer(minLength: 4)

                    Text("\(Int((manager.readabilityVeil * 100).rounded()))%")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundColor(TerminalColors.catLavender.opacity(0.9))
                }

                Slider(
                    value: $manager.readabilityVeil,
                    in: ThemeWallpaperManager.minReadabilityVeil...ThemeWallpaperManager.maxReadabilityVeil,
                    step: 0.02
                )
                .controlSize(.mini)
                .tint(TerminalColors.catLavender)

                HStack(spacing: 5) {
                    Text("构图位置")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.white.opacity(0.60))

                    ForEach(WallpaperAlignment.allCases) { align in
                        let active = manager.alignment == align
                        Button(align.label) {
                            TaskHaptics.toggleFold()
                            withAnimation(.easeInOut(duration: 0.18)) {
                                manager.alignment = align
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 9.5, weight: active ? .semibold : .medium))
                        .foregroundColor(active ? TerminalColors.catMidnightDeep : .white.opacity(0.72))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(active ? TerminalColors.catPink.opacity(0.95) : Color.white.opacity(0.08))
                        .clipShape(Capsule())
                    }

                    Spacer()
                }
            }

            // Custom image import & folder buttons
            HStack(spacing: 6) {
                Button {
                    manager.presentImportPanel()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 10.5))
                        Text("导入自定义图片…")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundColor(TerminalColors.catMidnightDeep)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(TerminalColors.catLavender.opacity(0.95))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    manager.openWallpapersFolderInFinder()
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "folder")
                            .font(.system(size: 10))
                        Text("打开壁纸目录")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundColor(.white.opacity(0.75))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .background(Color.white.opacity(0.09))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("直接把 PNG/JPG/WebP/HEIC 放入 ~/.vibe-notch-multi/wallpapers/ 即可替换背景")

                Spacer()
            }
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(TerminalColors.catCardGlassStrong)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(TerminalColors.catCardBorder, lineWidth: 0.75)
        )
    }
}

private struct WallpaperOptionTile: View {
    let option: WallpaperOption
    let thumbnail: NSImage?
    let isSelected: Bool
    let onSelect: () -> Void
    let onDelete: (() -> Void)?

    @State private var isHovered = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ZStack(alignment: .bottomLeading) {
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(height: 50)
                        .frame(maxWidth: .infinity)
                        .clipped()
                } else {
                    LinearGradient(
                        colors: [
                            TerminalColors.catMidnightDeep,
                            Color(red: 0.14, green: 0.15, blue: 0.28)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .frame(height: 50)
                    .overlay {
                        Image(systemName: "sparkles")
                            .font(.system(size: 13))
                            .foregroundColor(TerminalColors.catLavender.opacity(0.65))
                            .offset(y: -6)
                    }
                }

                // Bottom label gradient strip
                LinearGradient(
                    colors: [Color.clear, TerminalColors.catMidnightDeep.opacity(0.88)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 24)

                HStack(spacing: 3) {
                    Text(option.label)
                        .font(.system(size: 9.5, weight: isSelected ? .bold : .medium))
                        .foregroundColor(.white.opacity(0.95))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 9.5))
                            .foregroundColor(TerminalColors.catLavender)
                    }
                }
                .padding(.horizontal, 5)
                .padding(.bottom, 3)
            }
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(
                        isSelected ? TerminalColors.catLavender : Color.white.opacity(isHovered ? 0.30 : 0.12),
                        lineWidth: isSelected ? 1.5 : 0.75
                    )
            )
            .contentShape(Rectangle())
            .onTapGesture(perform: onSelect)

            if let onDelete, isHovered {
                Button(action: onDelete) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.92))
                        .background(Circle().fill(Color.black.opacity(0.65)))
                }
                .buttonStyle(.plain)
                .padding(3)
                .help("移除此自定义背景")
            }
        }
        .onHover { isHovered = $0 }
    }
}
