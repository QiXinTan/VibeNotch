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

    @Test("resolveStaticDropSlot resolves section midpoints and suppresses no-op origin slots")
    func resolveStaticDropSlotSections() {
        // Dragging index 1 (44..84) without nesting:
        // Hovering own frame -> .none
        #expect(DragReorderMath.resolveStaticDropSlot(cursorY: 60, originRange: 1...1, frozenFrames: sampleFrames, allowNest: false) == .none)
        // Hovering bottom half of index 0 (right above origin 1) -> no-op .none
        #expect(DragReorderMath.resolveStaticDropSlot(cursorY: 30, originRange: 1...1, frozenFrames: sampleFrames, allowNest: false) == .none)
        // Hovering top half of index 0 -> .insertBefore(0)
        #expect(DragReorderMath.resolveStaticDropSlot(cursorY: 10, originRange: 1...1, frozenFrames: sampleFrames, allowNest: false) == .insertBefore(index: 0))
        // Hovering top half of index 2 (right below origin 1) -> no-op .none
        #expect(DragReorderMath.resolveStaticDropSlot(cursorY: 95, originRange: 1...1, frozenFrames: sampleFrames, allowNest: false) == .none)
        // Hovering bottom half of index 2 -> .insertAfter(2)
        #expect(DragReorderMath.resolveStaticDropSlot(cursorY: 120, originRange: 1...1, frozenFrames: sampleFrames, allowNest: false) == .insertAfter(index: 2))
        // Below last item -> .insertAfter(3)
        #expect(DragReorderMath.resolveStaticDropSlot(cursorY: 200, originRange: 1...1, frozenFrames: sampleFrames, allowNest: false) == .insertAfter(index: 3))
    }

    @Test("resolveStaticDropSlot supports top/bottom insertion edges, center nest, subtree origin, and cross-group moves")
    func resolveStaticDropSlotNestSubtreeAndCrossGroup() {
        // Subtree origin 0...1 (indices 0 & 1): hovering either 0 or 1 is .none
        #expect(DragReorderMath.resolveStaticDropSlot(cursorY: 20, originRange: 0...1, frozenFrames: sampleFrames, allowNest: true) == .none)
        #expect(DragReorderMath.resolveStaticDropSlot(cursorY: 60, originRange: 0...1, frozenFrames: sampleFrames, allowNest: true) == .none)
        // Top edge of index 2 (88..128) is adjacent to subtree 0...1 in same list -> no-op .none
        #expect(DragReorderMath.resolveStaticDropSlot(cursorY: 92, originRange: 0...1, frozenFrames: sampleFrames, allowNest: true) == .none)
        // Middle of index 2 -> .nestInto(2)
        #expect(DragReorderMath.resolveStaticDropSlot(cursorY: 108, originRange: 0...1, frozenFrames: sampleFrames, allowNest: true) == .nestInto(index: 2))
        // Bottom edge of index 2 -> .insertAfter(2)
        #expect(DragReorderMath.resolveStaticDropSlot(cursorY: 124, originRange: 0...1, frozenFrames: sampleFrames, allowNest: true) == .insertAfter(index: 2))

        // Cross-group cards: index 1 is in "projA", index 2 is in "projB"
        // Dragging index 1 to top edge of index 2 IS a valid cross-project move (.insertBefore(2))!
        let groups = ["projA", "projA", "projB", "projB"]
        #expect(
            DragReorderMath.resolveStaticDropSlot(
                cursorY: 92,
                originRange: 1...1,
                frozenFrames: sampleFrames,
                allowNest: true,
                groupKeys: groups
            ) == .insertBefore(index: 2)
        )
    }
}
