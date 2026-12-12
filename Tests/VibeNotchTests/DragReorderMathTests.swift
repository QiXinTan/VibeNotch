import CoreGraphics
import Testing
@testable import VibeNotch

@Suite("DragReorderMath Geometry")
struct DragReorderMathTests {
    private let sampleFrames: [CGRect] = [
        CGRect(x: 0, y: 0, width: 300, height: 40),   // 0..40
        CGRect(x: 0, y: 44, width: 300, height: 40),  // 44..84
        CGRect(x: 0, y: 88, width: 300, height: 40),  // 88..128
        CGRect(x: 0, y: 132, width: 300, height: 40)  // 132..172
    ]

    @Test("computeTargetIndex handles down, up, and hysteresis cleanly")
    func computeTargetIndexDraggingDownAndUp() {
        let downTarget = DragReorderMath.computeTargetIndex(
            originIdx: 0,
            currentTargetIdx: 0,
            dragOffsetY: 95,
            frozenFrames: sampleFrames
        )
        #expect(downTarget == 2)

        // Hysteresis prevents oscillation when pulling slightly upward from target 2
        let hysteresisHold = DragReorderMath.computeTargetIndex(
            originIdx: 0,
            currentTargetIdx: 2,
            dragOffsetY: 60,
            frozenFrames: sampleFrames
        )
        #expect(hysteresisHold == 2)

        // Drag index 3 upward past index 0
        let upTarget = DragReorderMath.computeTargetIndex(
            originIdx: 3,
            currentTargetIdx: 3,
            dragOffsetY: -120,
            frozenFrames: sampleFrames
        )
        #expect(upTarget == 0)
    }

    @Test("computeTargetIndex guards out-of-bounds origin index")
    func computeTargetIndexOutOfBoundsOriginReturnsCurrentTarget() {
        let result = DragReorderMath.computeTargetIndex(
            originIdx: 99,
            currentTargetIdx: 1,
            dragOffsetY: 50,
            frozenFrames: sampleFrames
        )
        #expect(result == 1)
    }

    @Test("siblingDisplacement shifts only intervening siblings in opposite drag direction")
    func siblingDisplacement() {
        // Dragging item 0 down to index 2 shifts items 1 & 2 upward by -(40 + 4) = -44
        #expect(DragReorderMath.siblingDisplacement(itemIdx: 0, originIdx: 0, targetIdx: 2, draggedHeight: 40, spacing: 4) == 0)
        #expect(DragReorderMath.siblingDisplacement(itemIdx: 1, originIdx: 0, targetIdx: 2, draggedHeight: 40, spacing: 4) == -44)
        #expect(DragReorderMath.siblingDisplacement(itemIdx: 2, originIdx: 0, targetIdx: 2, draggedHeight: 40, spacing: 4) == -44)
        #expect(DragReorderMath.siblingDisplacement(itemIdx: 3, originIdx: 0, targetIdx: 2, draggedHeight: 40, spacing: 4) == 0)

        // Dragging item 3 up to index 1 shifts items 1 & 2 downward by +(40 + 4) = +44
        #expect(DragReorderMath.siblingDisplacement(itemIdx: 0, originIdx: 3, targetIdx: 1, draggedHeight: 40, spacing: 4) == 0)
        #expect(DragReorderMath.siblingDisplacement(itemIdx: 1, originIdx: 3, targetIdx: 1, draggedHeight: 40, spacing: 4) == 44)
        #expect(DragReorderMath.siblingDisplacement(itemIdx: 2, originIdx: 3, targetIdx: 1, draggedHeight: 40, spacing: 4) == 44)
        #expect(DragReorderMath.siblingDisplacement(itemIdx: 3, originIdx: 3, targetIdx: 1, draggedHeight: 40, spacing: 4) == 0)
    }

    @Test("residualSettleOffset maintains visual continuity on drop")
    func residualSettleOffset() {
        #expect(DragReorderMath.residualSettleOffset(originIdx: 1, targetIdx: 1, dragOffsetY: 12, frozenFrames: sampleFrames) == 12)
        #expect(DragReorderMath.residualSettleOffset(originIdx: 0, targetIdx: 2, dragOffsetY: 95, frozenFrames: sampleFrames) == 7)
        #expect(DragReorderMath.residualSettleOffset(originIdx: 2, targetIdx: 0, dragOffsetY: -80, frozenFrames: sampleFrames) == 8)
    }
}
