import Foundation
import Testing
@testable import VibeNotch

@Suite("RowSensorNSView Single-Click Reliability & Drag/Hold Isolation")
@MainActor
struct RowSensorTests {
    @Test("Quick clicks succeed 100% even when NSEvent.pressedMouseButtons is 0 (Tap-to-Click / kernel-release race)")
    func quickClicksNeverRaceWithPressedMouseButtons() async {
        let sensor = RowSensorNSView()
        sensor.isInteractive = true
        sensor.isHoldEnabled = true

        var tapCount = 0
        sensor.onSingleTap = { tapCount += 1 }

        // Simulate 10 real clicks where 20ms elapses between mouseDown and mouseUp while hardware
        // NSEvent.pressedMouseButtons == 0 (identical to Tap-to-Click and the pre-leftMouseUp race window).
        for _ in 0..<10 {
            let pt = NSPoint(x: 120, y: 40)
            sensor.handleMouseDown(windowPoint: pt)
            try? await Task.sleep(for: .milliseconds(20))
            sensor.handleMouseUp(windowPoint: NSPoint(x: pt.x + 2, y: pt.y + 1))
        }

        #expect(tapCount == 10)
    }

    @Test("Small finger squish (< 10pt) still triggers single click, while >= 10pt drag cancels click")
    func driftToleranceAndDragCancellation() {
        let sensor = RowSensorNSView()
        sensor.isInteractive = true
        sensor.isHoldEnabled = true

        var tapCount = 0
        sensor.onSingleTap = { tapCount += 1 }

        // 8pt slight trackpad squish -> NOT a drag -> triggers single tap
        sensor.handleMouseDown(windowPoint: NSPoint(x: 100, y: 50))
        #expect(!sensor.handleMouseDragged(windowPoint: NSPoint(x: 106, y: 55)))
        sensor.handleMouseUp(windowPoint: NSPoint(x: 106, y: 55))
        #expect(tapCount == 1)

        // 12pt drag -> cancels single tap cleanly
        sensor.handleMouseDown(windowPoint: NSPoint(x: 100, y: 50))
        #expect(sensor.handleMouseDragged(windowPoint: NSPoint(x: 112, y: 50)))
        sensor.handleMouseUp(windowPoint: NSPoint(x: 112, y: 50))
        #expect(tapCount == 1)
    }

    @Test("cancelHoldProgressOnly preserves an in-flight single-click press on completed rows")
    func cancelHoldProgressOnlyPreservesSingleTap() {
        let sensor = RowSensorNSView()
        sensor.isInteractive = true
        sensor.isHoldEnabled = false

        var tapCount = 0
        sensor.onSingleTap = { tapCount += 1 }

        sensor.handleMouseDown(windowPoint: NSPoint(x: 80, y: 30))
        sensor.cancelHoldProgressOnly()
        sensor.handleMouseUp(windowPoint: NSPoint(x: 80, y: 30))
        #expect(tapCount == 1)

        // Full cancelHold (e.g. row became non-interactive) does suppress single tap
        sensor.handleMouseDown(windowPoint: NSPoint(x: 80, y: 30))
        sensor.cancelHold(notifySingleTap: false)
        sensor.handleMouseUp(windowPoint: NSPoint(x: 80, y: 30))
        #expect(tapCount == 1)
    }
}
