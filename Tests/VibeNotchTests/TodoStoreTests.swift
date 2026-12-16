import Foundation
import Testing
@testable import VibeNotch

@Suite("TodoStore Core, Hierarchy, Notes, Undo & Recovery")
@MainActor
struct TodoStoreTests {
    private func withTempDir(_ body: (URL) throws -> Void) throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vibenotch-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try body(tempDir)
    }

    @Test("Add, @Project shorthand, edit title, delete, and pendingCount")
    func addEditDeleteAndProjectShorthand() throws {
        try withTempDir { tempDir in
            let store = TodoStore(storageDirectory: tempDir, enableSideEffects: false)
            #expect(store.items.isEmpty)
            #expect(store.add(rawTitle: "   \n  ", defaultProject: "全局计划") == nil)

            let first = try #require(store.add(rawTitle: "梳理发布清单", defaultProject: "全局计划"))
            let second = try #require(store.add(rawTitle: "@VibeNotch 补充单元测试", defaultProject: "全局计划"))

            #expect(store.items.count == 2)
            #expect(store.pendingCount == 2)
            #expect(second.projectName == "VibeNotch")
            #expect(second.title == "补充单元测试")
            #expect(first.projectName == "全局计划")

            store.updateTitle(first, title: "梳理 1.5 发布清单")
            #expect(store.items.first(where: { $0.id == first.id })?.title == "梳理 1.5 发布清单")

            store.delete(second)
            #expect(store.items.count == 1)
            #expect(store.pendingCount == 1)
        }
    }

    @Test("Pure indentation hierarchy, max level clamp, Shift+Tab outdent, and delete promotes children")
    func pureIndentationHierarchyMaxClampAndDeletePromotesChildren() throws {
        try withTempDir { tempDir in
            let store = TodoStore(storageDirectory: tempDir, enableSideEffects: false)
            let card = try #require(store.add(rawTitle: "架构重构", defaultProject: "Demo"))

            let m1Id = try #require(store.addMainTasksUnderTitle(to: card, titles: ["模块 A"]))
            let m2Id = try #require(store.addMainTasksUnderTitle(to: card, titles: ["模块 B"]))

            // Clicking + on a task adds an indented child (parentLevel + 1)
            let c1Id = try #require(
                store.addIndentedChildSubtasks(
                    to: store.items[0],
                    parentStepId: m1Id,
                    drafts: [ParsedSubstepDraft(title: "子步骤 1", relation: .serial)]
                )
            )
            // Pressing Enter adds a sibling at the same indent level (no extra indent)
            let c2Id = try #require(
                store.addIndentedChildSubtasks(
                    to: store.items[0],
                    parentStepId: m1Id,
                    afterSiblingStepId: c1Id,
                    explicitLevel: 1,
                    drafts: [ParsedSubstepDraft(title: "子步骤 2", relation: .serial)]
                )
            )
            // Deeper child under c1
            let gc1Id = try #require(
                store.addIndentedChildSubtasks(
                    to: store.items[0],
                    parentStepId: c1Id,
                    drafts: [ParsedSubstepDraft(title: "孙步骤 1", relation: .serial)]
                )
            )

            var steps = store.items[0].subtasks
            #expect(steps.map(\.id) == [m1Id, c1Id, gc1Id, c2Id, m2Id])
            #expect(steps.map(\.indentLevel) == [0, 1, 2, 1, 0])

            // Shift+Tab outdent c1 (with its child gc1) -> moves after m1's remaining siblings and shifts both left by 1
            store.adjustSubtaskIndent(in: store.items[0], subtaskId: c1Id, delta: -1)
            steps = store.items[0].subtasks
            #expect(steps.map(\.id) == [m1Id, c2Id, c1Id, gc1Id, m2Id])
            #expect(steps.map(\.indentLevel) == [0, 1, 0, 1, 0])

            // Deleting c1 pulls its child gc1 left by 1 level so no orphan indentation gap remains
            store.deleteSubtask(in: store.items[0], subtaskId: c1Id)
            steps = store.items[0].subtasks
            #expect(steps.map(\.id) == [m1Id, c2Id, gc1Id, m2Id])
            #expect(steps.first(where: { $0.id == gc1Id })?.indentLevel == 0)

            // Clamp check at PersonalSubtask.maxIndentLevel
            var parentId = m2Id
            for depth in 1...(PersonalSubtask.maxIndentLevel + 2) {
                parentId = try #require(
                    store.addIndentedChildSubtasks(
                        to: store.items[0],
                        parentStepId: parentId,
                        drafts: [ParsedSubstepDraft(title: "深度 \(depth)", relation: .serial)]
                    )
                )
            }
            let maxActual = store.items[0].subtasks.map(\.indentLevel).max() ?? 0
            #expect(maxActual == PersonalSubtask.maxIndentLevel)
        }
    }

    @Test("Subtree nesting and cycle guard against nesting parent inside descendant")
    func subtreeMoveAndCycleGuard() throws {
        try withTempDir { tempDir in
            let store = TodoStore(storageDirectory: tempDir, enableSideEffects: false)
            let card = try #require(store.add(rawTitle: "任务树移动测试", defaultProject: "Demo"))
            let aId = try #require(store.addMainTasksUnderTitle(to: card, titles: ["A"]))
            let a1Id = try #require(
                store.addIndentedChildSubtasks(
                    to: store.items[0],
                    parentStepId: aId,
                    drafts: [ParsedSubstepDraft(title: "A1", relation: .serial)]
                )
            )
            let bId = try #require(store.addMainTasksUnderTitle(to: store.items[0], titles: ["B"]))

            // Cycle guard: nesting parent A under its own descendant A1 MUST be ignored
            store.nestSubtaskUnderParent(in: store.items[0], draggedStepId: aId, targetParentStepId: a1Id, relation: .serial)
            #expect(store.items[0].subtasks.map(\.id) == [aId, a1Id, bId])
            #expect(store.items[0].subtasks.map(\.indentLevel) == [0, 1, 0])

            // Valid nesting: drag A (with A1) under B -> A becomes level 1, A1 becomes level 2
            store.nestSubtaskUnderParent(in: store.items[0], draggedStepId: aId, targetParentStepId: bId, relation: .serial)
            #expect(store.items[0].subtasks.map(\.id) == [bId, aId, a1Id])
            #expect(store.items[0].subtasks.map(\.indentLevel) == [0, 1, 2])
        }
    }

    @Test("Cross-card move, detach, and nest preserve notes, reminders, and hierarchy")
    func crossCardMoveNestAndDetachPreservesNotesAndReminders() throws {
        try withTempDir { tempDir in
            let store = TodoStore(storageDirectory: tempDir, enableSideEffects: false)
            let reminderA = Date(timeIntervalSince1970: 1_900_000_000)
            let reminderSub = Date(timeIntervalSince1970: 1_900_003_600)

            let cardA = try #require(store.add(rawTitle: "卡片 A", defaultProject: "ProjA", notes: "卡片A备注"))
            let cardB = try #require(store.add(rawTitle: "卡片 B", defaultProject: "ProjB", notes: "卡片B备注"))
            store.setReminder(for: cardA, at: reminderA)

            let currentA1 = try #require(store.items.first(where: { $0.id == cardA.id }))
            let subId = try #require(store.addMainTasksUnderTitle(to: currentA1, titles: ["主步骤"]))
            let currentA2 = try #require(store.items.first(where: { $0.id == cardA.id }))
            let childId = try #require(
                store.addIndentedChildSubtasks(
                    to: currentA2,
                    parentStepId: subId,
                    drafts: [ParsedSubstepDraft(title: "附属步骤", relation: .serial)]
                )
            )
            let currentA3 = try #require(store.items.first(where: { $0.id == cardA.id }))
            store.updateSubtaskNotes(in: currentA3, subtaskId: subId, notes: "主步骤专属备注")
            store.setSubtaskReminder(in: currentA3, subtaskId: subId, at: reminderSub)

            // 1. Move subtask subtree from cardA -> cardB
            store.moveSubtask(subId, from: cardA.id, to: cardB.id)
            let updatedB = try #require(store.items.first(where: { $0.id == cardB.id }))
            #expect(updatedB.subtasks.map(\.id) == [subId, childId])
            #expect(updatedB.subtasks[0].notes == "主步骤专属备注")
            #expect(updatedB.subtasks[0].reminderAt == reminderSub)
            #expect(updatedB.subtasks[1].indentLevel == 1)

            // 2. Detach subtask from cardB to standalone top-level card
            store.detachSubtaskToMain(subId, from: cardB.id, toProjectName: "ProjC", projectPath: nil)
            let detached = try #require(store.items.first(where: { $0.title == "主步骤" }))
            #expect(detached.projectName == "ProjC")
            #expect(detached.notes == "主步骤专属备注")
            #expect(detached.reminderAt == reminderSub)
            #expect(detached.subtasks.count == 1)
            #expect(detached.subtasks[0].id == childId)
            #expect(detached.subtasks[0].indentLevel == 0)

            // 3. Nest cardA into cardB -> preserves cardA notes & reminder
            store.nestMainItem(cardA.id, into: cardB.id)
            let finalB = try #require(store.items.first(where: { $0.id == cardB.id }))
            let nestedA = try #require(finalB.subtasks.first(where: { $0.title == "卡片 A" }))
            #expect(nestedA.notes == "卡片A备注")
            #expect(nestedA.reminderAt == reminderA)
            #expect(nestedA.indentLevel == 0)
        }
    }

    @Test("Per-row independent notes are isolated across rows and coalesce rapid edits for Undo")
    func perRowIndependentNotesAndUndoCoalescing() throws {
        try withTempDir { tempDir in
            let store = TodoStore(storageDirectory: tempDir, enableSideEffects: false)
            let card = try #require(store.add(rawTitle: "备注隔离测试", defaultProject: "Demo"))
            let s1Id = try #require(store.addMainTasksUnderTitle(to: card, titles: ["子任务 1"]))
            let s2Id = try #require(store.addMainTasksUnderTitle(to: store.items[0], titles: ["子任务 2"]))

            store.updateNotes(store.items[0], notes: "仅标题行备注")
            store.updateSubtaskNotes(in: store.items[0], subtaskId: s1Id, notes: "子")
            // Rapid consecutive edits coalesce into one undo snapshot
            store.updateSubtaskNotes(in: store.items[0], subtaskId: s1Id, notes: "子任务1专属备注")

            #expect(store.items[0].notes == "仅标题行备注")
            #expect(store.items[0].subtasks.first(where: { $0.id == s1Id })?.notes == "子任务1专属备注")
            #expect(store.items[0].subtasks.first(where: { $0.id == s2Id })?.notes == "")

            // Single undo reverts coalesced subtask note edits back to "" while keeping topic note intact
            #expect(store.undo())
            #expect(store.items[0].notes == "仅标题行备注")
            #expect(store.items[0].subtasks.first(where: { $0.id == s1Id })?.notes == "")

            // Redo brings subtask note back
            #expect(store.redo())
            #expect(store.items[0].subtasks.first(where: { $0.id == s1Id })?.notes == "子任务1专属备注")
        }
    }

    @Test("Multi-step undo/redo and pending completion cancellation priority")
    func multiStepUndoRedoAndPendingCompletionCancel() throws {
        try withTempDir { tempDir in
            let store = TodoStore(storageDirectory: tempDir, enableSideEffects: false)
            let card = try #require(store.add(rawTitle: "初始标题", defaultProject: "Demo"))
            store.updateTitle(card, title: "修改后标题")
            store.toggleCompleted(store.items[0])
            #expect(store.items[0].isCompleted)
            #expect(store.canUndo)
            #expect(!store.canRedo)

            var didCancelPending = false
            let pendingToken = store.registerPendingCompletion(label: "完成动画中") {
                didCancelPending = true
            }
            // First undo cancels the in-flight completion without popping committed history
            #expect(store.undo())
            #expect(didCancelPending)
            #expect(store.items[0].isCompleted)
            store.unregisterPendingCompletion(pendingToken)

            // Next undo reverts toggleCompleted
            #expect(store.undo())
            #expect(!store.items[0].isCompleted)
            #expect(store.canRedo)

            // Next undo reverts title edit
            #expect(store.undo())
            #expect(store.items[0].title == "初始标题")

            // Redo restores title and completion
            #expect(store.redo())
            #expect(store.items[0].title == "修改后标题")
            #expect(store.redo())
            #expect(store.items[0].isCompleted)
        }
    }

    @Test("Persistence round-trip, rolling .bak backup, and automatic corrupt-file recovery")
    func persistenceRoundTripRollingBackupAndCorruptRecovery() throws {
        try withTempDir { tempDir in
            let store = TodoStore(storageDirectory: tempDir, enableSideEffects: false)
            let card = try #require(store.add(rawTitle: "持久化任务", defaultProject: "Demo"))
            store.updateNotes(card, notes: "重要备注内容")
            // flushSync drains debounced note save + background ioQueue synchronously
            store.flushSync()

            // Reload in a brand new TodoStore instance
            let reloaded = TodoStore(storageDirectory: tempDir, enableSideEffects: false)
            #expect(reloaded.items.count == 1)
            #expect(reloaded.items[0].title == "持久化任务")
            #expect(reloaded.items[0].notes == "重要备注内容")

            // Second mutation triggers rolling .bak creation
            reloaded.updateTitle(reloaded.items[0], title: "持久化任务 v2")
            reloaded.flushSync()

            let primaryURL = tempDir.appendingPathComponent("todos.json")
            let bakURL = tempDir.appendingPathComponent("todos.json.bak")
            #expect(FileManager.default.fileExists(atPath: primaryURL.path))
            #expect(FileManager.default.fileExists(atPath: bakURL.path))

            // Corrupt primary todos.json and ensure auto-recovery from todos.json.bak + forensic quarantine file
            try Data("{corrupted json!!!".utf8).write(to: primaryURL, options: .atomic)
            let recovered = TodoStore(storageDirectory: tempDir, enableSideEffects: false)
            #expect(recovered.items.count == 1)
            #expect(recovered.items[0].title == "持久化任务")
            #expect(recovered.items[0].notes == "重要备注内容")

            let files = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
            #expect(files.contains(where: { $0.hasPrefix("todos.json.corrupt-") }))
        }
    }

    @Test("Legacy JSON decoding compatibility with missing fields and out-of-range indentLevel")
    func legacyJsonDecodingCompatibility() throws {
        let legacyJSON = """
        [
          {
            "id": "legacy-1",
            "projectName": "OldProj",
            "title": "旧版任务",
            "createdAt": "2026-01-01T12:00:00Z",
            "subtasks": [
              {
                "id": "sub-1",
                "title": "旧串行子任务",
                "relation": "serial"
              },
              {
                "id": "sub-2",
                "title": "越界缩进子任务",
                "indentLevel": 99
              }
            ]
          }
        ]
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let items = try decoder.decode([PersonalTodoItem].self, from: Data(legacyJSON.utf8))
        #expect(items.count == 1)
        #expect(items[0].notes == "")
        #expect(!items[0].isCompleted)
        #expect(!items[0].reminderFired)
        #expect(items[0].subtasks.count == 2)
        #expect(items[0].subtasks[0].indentLevel == 1)
        #expect(items[0].subtasks[0].notes == "")
        #expect(items[0].subtasks[1].indentLevel == PersonalSubtask.maxIndentLevel)
    }

    @Test("Main card reorder, cross-project move, and clearCompleted undo")
    func mainCardReorderCrossProjectMoveAndClearCompletedUndo() throws {
        try withTempDir { tempDir in
            let store = TodoStore(storageDirectory: tempDir, enableSideEffects: false)
            let c = try #require(store.add(rawTitle: "任务 C", defaultProject: "Proj2"))
            let b = try #require(store.add(rawTitle: "任务 B", defaultProject: "Proj1"))
            let a = try #require(store.add(rawTitle: "任务 A", defaultProject: "Proj1"))
            // Insertion prepends at index 0 -> [A, B, C]
            #expect(store.items.map(\.id) == [a.id, b.id, c.id])

            // Reorder A onto C -> moves to end and adopts C's project
            store.reorderMainItem(fromId: a.id, toId: c.id)
            #expect(store.items.map(\.id) == [b.id, c.id, a.id])
            #expect(store.items.last?.projectName == "Proj2")

            // Static blue-line relative reorder: insert A directly before C -> [B, A, C]
            store.reorderMainItem(fromId: a.id, relativeToId: c.id, insertAfter: false)
            #expect(store.items.map(\.id) == [b.id, a.id, c.id])
            // Insert B directly after A -> [A, B, C] and adopts A's project ("Proj2")
            store.reorderMainItem(fromId: b.id, relativeToId: a.id, insertAfter: true)
            #expect(store.items.map(\.id) == [a.id, b.id, c.id])
            #expect(store.items[1].projectName == "Proj2")

            // Move A to Proj3 at top
            store.moveMainItem(fromId: a.id, toProjectName: "Proj3", projectPath: "/tmp/proj3", atTop: true)
            #expect(store.items.first?.id == a.id)
            #expect(store.items.first?.projectName == "Proj3")
            #expect(store.items.first?.projectPath == "/tmp/proj3")

            // Complete A & B, clearCompleted, then undo restores both completed items
            store.toggleCompleted(store.items[0])
            store.toggleCompleted(store.items[1])
            #expect(store.completedItems.count == 2)
            store.clearCompleted()
            #expect(store.items.count == 1)
            #expect(store.completedItems.isEmpty)

            #expect(store.undo())
            #expect(store.items.count == 3)
            #expect(store.completedItems.count == 2)
        }
    }

    @Test("Reminder lifecycle: set, mark fired, snooze, and completeByIds")
    func reminderLifecycleSetFireSnoozeComplete() throws {
        try withTempDir { tempDir in
            let store = TodoStore(storageDirectory: tempDir, enableSideEffects: false)
            let card = try #require(store.add(rawTitle: "提醒测试", defaultProject: "Demo"))
            let subId = try #require(store.addMainTasksUnderTitle(to: card, titles: ["子提醒"]))
            let due = Date().addingTimeInterval(600)

            store.setReminder(for: store.items[0], at: due)
            store.setSubtaskReminder(in: store.items[0], subtaskId: subId, at: due)
            #expect(store.items[0].reminderAt == due)
            #expect(!store.items[0].reminderFired)
            #expect(store.items[0].subtasks[0].reminderAt == due)
            #expect(!store.items[0].subtasks[0].reminderFired)

            store.markReminderFired(itemId: card.id, subtaskId: nil)
            store.markReminderFired(itemId: card.id, subtaskId: subId)
            #expect(store.items[0].reminderFired)
            #expect(store.items[0].subtasks[0].reminderFired)

            let beforeSnooze = Date()
            store.snoozeReminder(itemId: card.id, subtaskId: subId, minutes: 10)
            #expect(!store.items[0].subtasks[0].reminderFired)
            let snoozedAt = try #require(store.items[0].subtasks[0].reminderAt)
            #expect(snoozedAt >= beforeSnooze.addingTimeInterval(590))

            store.completeByIds(itemId: card.id, subtaskId: subId)
            #expect(store.items[0].subtasks[0].isCompleted)
            #expect(!store.items[0].isCompleted)

            store.completeByIds(itemId: card.id, subtaskId: nil)
            #expect(store.items[0].isCompleted)
        }
    }

    @Test("Whitespace-only notes normalize to empty string for clean UI pills")
    func whitespaceNotesNormalizeToEmpty() throws {
        try withTempDir { tempDir in
            let store = TodoStore(storageDirectory: tempDir, enableSideEffects: false)
            let card = try #require(store.add(rawTitle: "空白备注测试", defaultProject: "Demo"))
            let subId = try #require(store.addMainTasksUnderTitle(to: card, titles: ["子项"]))

            store.updateNotes(store.items[0], notes: "实际内容")
            #expect(store.items[0].notes == "实际内容")
            store.updateNotes(store.items[0], notes: "   \n\t  ")
            #expect(store.items[0].notes == "")

            store.updateSubtaskNotes(in: store.items[0], subtaskId: subId, notes: "子内容")
            #expect(store.items[0].subtasks[0].notes == "子内容")
            store.updateSubtaskNotes(in: store.items[0], subtaskId: subId, notes: "   \n  ")
            #expect(store.items[0].subtasks[0].notes == "")
        }
    }
}
