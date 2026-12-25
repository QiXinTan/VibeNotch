import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import VibeNotch

@Suite("ThemeWallpaperManager Presets, Custom Import, Readability Veil & Persistence")
@MainActor
struct ThemeWallpaperManagerTests {
    private func withTempEnv(_ body: (UserDefaults, URL, URL) throws -> Void) throws {
        let suiteName = "com.vibenotch.tests.wallpaper.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("vibenotch-wp-tests-\(UUID().uuidString)", isDirectory: true)
        let customDir = root.appendingPathComponent("custom", isDirectory: true)
        let bundledDir = root.appendingPathComponent("bundled", isDirectory: true)
        try FileManager.default.createDirectory(at: customDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bundledDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try body(defaults, customDir, bundledDir)
    }

    private func writeSamplePNG(to url: URL, width: Int = 64, height: Int = 48) throws {
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            throw NSError(domain: "TestPNG", code: 1)
        }
        ctx.setFillColor(CGColor(red: 0.45, green: 0.38, blue: 0.85, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImg = try #require(ctx.makeImage())
        let data = try #require(NSBitmapImageRep(cgImage: cgImg).representation(using: .png, properties: [:]))
        try data.write(to: url, options: .atomic)
    }

    @Test("Default Star-Sea cat preset, readability veil clamping, and reload persistence")
    func defaultsVeilClampingAndPersistence() throws {
        try withTempEnv { defaults, customDir, bundledDir in
            try writeSamplePNG(to: bundledDir.appendingPathComponent("starcat_starsea.jpg"))
            try writeSamplePNG(to: bundledDir.appendingPathComponent("starcat_closeup.jpg"))

            let manager = ThemeWallpaperManager(
                defaults: defaults,
                keyPrefix: "test.theme.",
                customDirectory: customDir,
                bundledDirectory: bundledDir
            )

            #expect(manager.selectedWallpaperId == BuiltinCatWallpaper.starsea.id)
            #expect(manager.hasActiveWallpaperImage)
            #expect(manager.alignment == .trailing)
            #expect(abs(manager.readabilityVeil - ThemeWallpaperManager.defaultReadabilityVeil) < 0.001)

            // Veil clamps safely to keep text readable
            manager.readabilityVeil = 0.05
            #expect(manager.readabilityVeil == ThemeWallpaperManager.minReadabilityVeil)
            manager.readabilityVeil = 1.50
            #expect(manager.readabilityVeil == ThemeWallpaperManager.maxReadabilityVeil)

            // Switch to pure color mode & reload
            manager.selectWallpaper(BuiltinCatWallpaper.none.id)
            #expect(!manager.hasActiveWallpaperImage)
            manager.readabilityVeil = 0.72
            manager.alignment = .leading

            let reloaded = ThemeWallpaperManager(
                defaults: defaults,
                keyPrefix: "test.theme.",
                customDirectory: customDir,
                bundledDirectory: bundledDir
            )
            #expect(reloaded.selectedWallpaperId == BuiltinCatWallpaper.none.id)
            #expect(!reloaded.hasActiveWallpaperImage)
            #expect(abs(reloaded.readabilityVeil - 0.72) < 0.001)
            #expect(reloaded.alignment == .leading)
        }
    }

    @Test("Custom wallpaper import, folder discovery, delete fallback, and unsupported format guard")
    func customImportDiscoveryAndDeleteFallback() throws {
        try withTempEnv { defaults, customDir, bundledDir in
            try writeSamplePNG(to: bundledDir.appendingPathComponent("starcat_starsea.jpg"))

            let sourceDir = customDir.deletingLastPathComponent().appendingPathComponent("src", isDirectory: true)
            try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
            let samplePNG = sourceDir.appendingPathComponent("mycat.png")
            let badFile = sourceDir.appendingPathComponent("notes.txt")
            try writeSamplePNG(to: samplePNG, width: 120, height: 80)
            try Data("not an image".utf8).write(to: badFile)

            let manager = ThemeWallpaperManager(
                defaults: defaults,
                keyPrefix: "test.custom.",
                customDirectory: customDir,
                bundledDirectory: bundledDir
            )

            // Unsupported file extension is rejected cleanly
            #expect(throws: Error.self) {
                _ = try manager.importCustomImage(from: badFile)
            }

            // Valid image import copies into custom directory, activates, and defaults to .center alignment
            let imported = try manager.importCustomImage(from: samplePNG)
            #expect(imported.isCustom)
            #expect(imported.label == "mycat")
            #expect(manager.selectedWallpaperId == imported.id)
            #expect(manager.alignment == .center)
            #expect(manager.hasActiveWallpaperImage)
            #expect(manager.customOptions.count == 1)

            // Deleting the active custom wallpaper falls back cleanly to Star-Sea Cat preset
            let filename = try #require(imported.customFilename)
            manager.deleteCustomWallpaper(filename: filename)
            #expect(manager.customOptions.isEmpty)
            #expect(manager.selectedWallpaperId == BuiltinCatWallpaper.starsea.id)
            #expect(manager.hasActiveWallpaperImage)

            // Dropping an image directly into ~/.vibe-notch-multi/wallpapers/ is auto-discovered on reload
            let dropped = customDir.appendingPathComponent("dropped_neko.png")
            try writeSamplePNG(to: dropped)
            manager.reloadCustomWallpapers()
            #expect(manager.customOptions.contains(where: { $0.customFilename == "dropped_neko.png" }))
        }
    }
}
