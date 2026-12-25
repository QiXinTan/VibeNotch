//
//  ThemeWallpaperManager.swift
//  VibeNotchMulti
//
//  Replaceable background wallpaper & readability-veil manager shared across
//  Dynamic Island and Desktop Floating Window:
//  - Built-in Star-Cat wallpapers bundled in Contents/Resources/Wallpapers
//  - Any custom PNG / JPG / WebP / HEIC placed in ~/.vibe-notch-multi/wallpapers/
//    or imported via NSOpenPanel (safely downscaled to keep RAM lightweight)
//  - Adjustable readability veil & focal alignment so text is always crisp
//

import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum WallpaperAlignment: String, CaseIterable, Identifiable, Sendable {
    case trailing
    case center
    case leading

    var id: String { rawValue }

    var label: String {
        switch self {
        case .trailing: return "靠右"
        case .center: return "居中"
        case .leading: return "靠左"
        }
    }

    var swiftUIAlignment: Alignment {
        switch self {
        case .trailing: return .trailing
        case .center: return .center
        case .leading: return .leading
        }
    }
}

enum BuiltinCatWallpaper: String, CaseIterable, Identifiable, Sendable {
    case starsea
    case closeup
    case aurora
    case chibi
    case none

    var id: String { "builtin:\(rawValue)" }

    var label: String {
        switch self {
        case .starsea: return "星海猫娘"
        case .closeup: return "星眸特写"
        case .aurora: return "极光星湖"
        case .chibi: return "Q版星语"
        case .none: return "纯色星空"
        }
    }

    var bundledFilename: String? {
        switch self {
        case .starsea: return "starcat_starsea.jpg"
        case .closeup: return "starcat_closeup.jpg"
        case .aurora: return "starcat_aurora.jpg"
        case .chibi: return "starcat_chibi.jpg"
        case .none: return nil
        }
    }

    /// Fallback source filename inside AGY ai-girls-themes plugin when running unpackaged debug builds
    var fallbackAgyFilename: String? {
        switch self {
        case .starsea: return "starcat_A_dark_4k.webp"
        case .closeup: return "starcat_B_dark_4k.webp"
        case .aurora: return "aurora_dark_static.webp"
        case .chibi: return "gemini_wink_dark_static.webp"
        case .none: return nil
        }
    }

    var recommendedAlignment: WallpaperAlignment {
        switch self {
        case .starsea, .closeup, .aurora, .chibi:
            return .trailing
        case .none:
            return .center
        }
    }
}

struct WallpaperOption: Identifiable, Equatable {
    let id: String
    let label: String
    let fileURL: URL?
    let isCustom: Bool
    let customFilename: String?
    let recommendedAlignment: WallpaperAlignment
}

@MainActor
final class ThemeWallpaperManager: ObservableObject {
    static let shared = ThemeWallpaperManager()

    static let supportedExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "heic", "tiff"]
    static let minReadabilityVeil: Double = 0.40
    static let maxReadabilityVeil: Double = 0.88
    static let defaultReadabilityVeil: Double = 0.62

    @Published private(set) var selectedWallpaperId: String
    @Published var readabilityVeil: Double {
        didSet {
            let clamped = Self.clampVeil(readabilityVeil)
            if clamped != readabilityVeil {
                readabilityVeil = clamped
                return
            }
            defaults.set(clamped, forKey: veilKey)
        }
    }
    @Published var alignment: WallpaperAlignment {
        didSet {
            defaults.set(alignment.rawValue, forKey: alignmentKey)
        }
    }
    @Published private(set) var customOptions: [WallpaperOption] = []
    @Published private(set) var currentImage: NSImage? = nil
    @Published var isPickerExpanded: Bool = false

    private let defaults: UserDefaults
    private let customDirectory: URL
    private let bundledDirectory: URL?
    private let selectedKey: String
    private let veilKey: String
    private let alignmentKey: String
    private var thumbnailCache: [String: NSImage] = [:]

    var expandedPickerHeight: CGFloat {
        guard isPickerExpanded else { return 0 }
        let total = allOptions.count
        let rows = max(1, Int(ceil(Double(total) / 3.0)))
        return CGFloat(rows) * 58 + 116
    }

    var allOptions: [WallpaperOption] {
        let builtins = BuiltinCatWallpaper.allCases.map { preset in
            WallpaperOption(
                id: preset.id,
                label: preset.label,
                fileURL: resolveBuiltinURL(for: preset),
                isCustom: false,
                customFilename: nil,
                recommendedAlignment: preset.recommendedAlignment
            )
        }
        return builtins + customOptions
    }

    var selectedOption: WallpaperOption {
        allOptions.first(where: { $0.id == selectedWallpaperId })
            ?? allOptions.first!
    }

    var hasActiveWallpaperImage: Bool {
        currentImage != nil
    }

    var customWallpapersDirectory: URL {
        customDirectory
    }

    init(
        defaults: UserDefaults = .standard,
        keyPrefix: String = "vibenotch.theme.",
        customDirectory: URL? = nil,
        bundledDirectory: URL? = nil
    ) {
        self.defaults = defaults
        self.selectedKey = keyPrefix + "selectedWallpaperId"
        self.veilKey = keyPrefix + "readabilityVeil"
        self.alignmentKey = keyPrefix + "wallpaperAlignment"

        let dir = customDirectory ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".vibe-notch-multi/wallpapers", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.customDirectory = dir

        if let bundledDirectory {
            self.bundledDirectory = bundledDirectory
        } else {
            self.bundledDirectory = Bundle.main.resourceURL?.appendingPathComponent("Wallpapers", isDirectory: true)
        }

        let savedId = defaults.string(forKey: self.selectedKey) ?? BuiltinCatWallpaper.starsea.id
        let savedVeil = defaults.object(forKey: self.veilKey) as? Double ?? Self.defaultReadabilityVeil
        let savedAlignRaw = defaults.string(forKey: self.alignmentKey) ?? WallpaperAlignment.trailing.rawValue

        self.selectedWallpaperId = savedId
        self.readabilityVeil = Self.clampVeil(savedVeil)
        self.alignment = WallpaperAlignment(rawValue: savedAlignRaw) ?? .trailing

        reloadCustomWallpapers()
        reloadCurrentImage()
    }

    // MARK: - Selection & Custom Wallpaper Management

    func selectWallpaper(_ id: String, applyRecommendedAlignment: Bool = true) {
        let validOption = allOptions.first(where: { $0.id == id })
        let resolvedId = validOption?.id ?? BuiltinCatWallpaper.starsea.id
        selectedWallpaperId = resolvedId
        defaults.set(resolvedId, forKey: selectedKey)

        if applyRecommendedAlignment, let opt = validOption {
            alignment = opt.recommendedAlignment
        }
        reloadCurrentImage()
    }

    func reloadCustomWallpapers() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: customDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            customOptions = []
            return
        }

        let validFiles = files.filter { url in
            Self.supportedExtensions.contains(url.pathExtension.lowercased())
        }.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if da != db { return da > db }
            return a.lastPathComponent.localizedCaseInsensitiveCompare(b.lastPathComponent) == .orderedAscending
        }

        customOptions = validFiles.map { url in
            let filename = url.lastPathComponent
            let baseName = url.deletingPathExtension().lastPathComponent
            let cleanLabel = Self.displayLabelForCustomFilename(baseName)
            return WallpaperOption(
                id: "custom:\(filename)",
                label: cleanLabel,
                fileURL: url,
                isCustom: true,
                customFilename: filename,
                recommendedAlignment: .center
            )
        }

        // If previously selected custom file was deleted externally, gracefully fall back to Star-Sea cat
        if selectedWallpaperId.hasPrefix("custom:")
            && !customOptions.contains(where: { $0.id == selectedWallpaperId }) {
            selectedWallpaperId = BuiltinCatWallpaper.starsea.id
            defaults.set(selectedWallpaperId, forKey: selectedKey)
            reloadCurrentImage()
        }
    }

    /// Imports an arbitrary local image (PNG/JPG/WebP/HEIC/TIFF) into ~/.vibe-notch-multi/wallpapers/,
    /// safely capping resolution at 2048px so memory stays lightweight, and activates it immediately.
    @discardableResult
    func importCustomImage(from sourceURL: URL) throws -> WallpaperOption {
        let ext = sourceURL.pathExtension.lowercased()
        guard Self.supportedExtensions.contains(ext) else {
            throw NSError(
                domain: "ThemeWallpaperManager",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "不支持的图片格式：.\(ext)"]
            )
        }

        try FileManager.default.createDirectory(at: customDirectory, withIntermediateDirectories: true)

        let rawBase = sourceURL.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safeBase = rawBase.isEmpty ? "wallpaper" : String(rawBase.prefix(32))
        let uniqueSuffix = String(UUID().uuidString.prefix(6)).lowercased()

        guard let image = NSImage(contentsOf: sourceURL),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw NSError(
                domain: "ThemeWallpaperManager",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "无法解码该图片文件"]
            )
        }

        let maxDim: CGFloat = 2048
        let origW = CGFloat(cgImage.width)
        let origH = CGFloat(cgImage.height)
        let needsResize = max(origW, origH) > maxDim

        let destFilename: String
        let destURL: URL

        if needsResize {
            let scale = maxDim / max(origW, origH)
            let newW = max(1, Int((origW * scale).rounded()))
            let newH = max(1, Int((origH * scale).rounded()))
            destFilename = "\(safeBase)-\(uniqueSuffix).jpg"
            destURL = customDirectory.appendingPathComponent(destFilename)

            if let ctx = CGContext(
                data: nil,
                width: newW,
                height: newH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) {
                ctx.interpolationQuality = .high
                ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: newW, height: newH))
                if let resized = ctx.makeImage(),
                   let jpeg = NSBitmapImageRep(cgImage: resized).representation(using: .jpeg, properties: [.compressionFactor: 0.88]) {
                    try jpeg.write(to: destURL, options: .atomic)
                } else {
                    try FileManager.default.copyItem(at: sourceURL, to: destURL)
                }
            } else {
                try FileManager.default.copyItem(at: sourceURL, to: destURL)
            }
        } else {
            destFilename = "\(safeBase)-\(uniqueSuffix).\(ext)"
            destURL = customDirectory.appendingPathComponent(destFilename)
            try FileManager.default.copyItem(at: sourceURL, to: destURL)
        }

        reloadCustomWallpapers()
        let newId = "custom:\(destFilename)"
        selectWallpaper(newId, applyRecommendedAlignment: true)
        return selectedOption
    }

    func deleteCustomWallpaper(filename: String) {
        let targetURL = customDirectory.appendingPathComponent(filename)
        try? FileManager.default.removeItem(at: targetURL)
        let removedId = "custom:\(filename)"
        thumbnailCache.removeValue(forKey: removedId)
        reloadCustomWallpapers()
        if selectedWallpaperId == removedId {
            selectWallpaper(BuiltinCatWallpaper.starsea.id, applyRecommendedAlignment: true)
        }
    }

    func openWallpapersFolderInFinder() {
        try? FileManager.default.createDirectory(at: customDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(customDirectory)
    }

    func presentImportPanel() {
        let panel = NSOpenPanel()
        panel.title = "选择自定义背景图片"
        panel.message = "支持 PNG、JPG、WebP、HEIC 等图片格式，导入后自动加入可替换背景库。"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.image]
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor [weak self] in
                _ = try? self?.importCustomImage(from: url)
            }
        }
    }

    func thumbnail(for option: WallpaperOption) -> NSImage? {
        guard let url = option.fileURL else { return nil }
        if let cached = thumbnailCache[option.id] {
            return cached
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 220
        ]
        guard let cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else {
            return nil
        }
        let img = NSImage(cgImage: cgThumb, size: NSSize(width: cgThumb.width, height: cgThumb.height))
        thumbnailCache[option.id] = img
        return img
    }

    func purgeTransientThumbnails() {
        thumbnailCache.removeAll()
    }

    // MARK: - Internal Helpers

    private func reloadCurrentImage() {
        guard let url = selectedOption.fileURL else {
            currentImage = nil
            return
        }
        currentImage = NSImage(contentsOf: url)
    }

    private func resolveBuiltinURL(for preset: BuiltinCatWallpaper) -> URL? {
        guard let filename = preset.bundledFilename else { return nil }
        let fm = FileManager.default

        if let bundledDir = bundledDirectory {
            let candidate = bundledDir.appendingPathComponent(filename)
            if fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }

        // Fallback for unpackaged dev runs (`swift run` / tests)
        if let agyName = preset.fallbackAgyFilename {
            let agyURL = fm.homeDirectoryForCurrentUser
                .appendingPathComponent(".gemini/config/plugins/ai-girls-themes/assets/wallpapers/\(agyName)")
            if fm.fileExists(atPath: agyURL.path) {
                return agyURL
            }
        }
        return nil
    }

    private static func clampVeil(_ value: Double) -> Double {
        min(maxReadabilityVeil, max(minReadabilityVeil, value))
    }

    private static func displayLabelForCustomFilename(_ baseName: String) -> String {
        // Strip trailing "-xxxxxx" random suffix added during import
        if let dashIdx = baseName.lastIndex(of: "-") {
            let tail = baseName[baseName.index(after: dashIdx)...]
            if tail.count == 6 && tail.allSatisfy({ $0.isHexDigit }) {
                let prefix = String(baseName[..<dashIdx])
                if !prefix.isEmpty {
                    return String(prefix.prefix(10))
                }
            }
        }
        return String(baseName.prefix(10))
    }
}
