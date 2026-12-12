import CoreGraphics
import Testing
@testable import VibeNotch

@Suite("NotchGeometry Hit-Testing & Panel Bounds")
struct NotchGeometryTests {
    private let geometry = NotchGeometry(
        deviceNotchRect: CGRect(x: 620, y: 0, width: 200, height: 32),
        screenRect: CGRect(x: 0, y: 0, width: 1440, height: 900),
        windowHeight: 750
    )

    @Test("notchScreenRect centers along the top edge of screenRect")
    func notchScreenRectPlacement() {
        let rect = geometry.notchScreenRect
        #expect(rect.origin.x == 620)
        #expect(rect.origin.y == 868)
        #expect(rect.width == 200)
        #expect(rect.height == 32)
    }

    @Test("isPointInNotch includes widened horizontal/vertical hit padding")
    func isPointInNotchIncludesPadding() {
        // Inside physical notch
        #expect(geometry.isPointInNotch(CGPoint(x: 720, y: 884)))
        // Within widened dx: -14, dy: -8 padding
        #expect(geometry.isPointInNotch(CGPoint(x: 610, y: 862)))
        #expect(geometry.isPointInNotch(CGPoint(x: 830, y: 862)))
        // Outside padded area
        #expect(!geometry.isPointInNotch(CGPoint(x: 600, y: 884)))
        #expect(!geometry.isPointInNotch(CGPoint(x: 720, y: 850)))
    }

    @Test("openedScreenRect and inside/outside hit tests match")
    func openedScreenRectHitTesting() {
        let panelSize = CGSize(width: 480, height: 520)
        let opened = geometry.openedScreenRect(for: panelSize)
        #expect(opened.width == 488)
        #expect(opened.height == 524)
        #expect(opened.maxY == 900)

        let insidePoint = CGPoint(x: 720, y: 500)
        let outsidePoint = CGPoint(x: 100, y: 500)
        #expect(geometry.isPointInOpenedPanel(insidePoint, size: panelSize))
        #expect(!geometry.isPointOutsidePanel(insidePoint, size: panelSize))
        #expect(!geometry.isPointInOpenedPanel(outsidePoint, size: panelSize))
        #expect(geometry.isPointOutsidePanel(outsidePoint, size: panelSize))
    }
}
