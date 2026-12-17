import Foundation
import Testing
@testable import VibeNotch

@Suite("TodoFoldStateStore Persistence & Orphan Pruning")
@MainActor
struct TodoFoldStateStoreTests {
    private func withIsolatedDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suiteName = "com.vibenotch.tests.fold.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        try body(defaults)
    }

    @Test("Fold, note open state, and stretched note heights survive full reload")
    func foldAndNoteStatePersistenceRoundTrip() throws {
        try withIsolatedDefaults { defaults in
            let prefix = "test.ui."
            let store = TodoFoldStateStore(defaults: defaults, keyPrefix: prefix)

            store.setProjectCollapsed("proj-a", collapsed: true)
            store.setTodoCollapsed("todo-1", collapsed: true)
            store.setStepCollapsed("step-1", collapsed: true)
            store.showCompleted = true
            store.setTopicNoteOpen("todo-1", open: true)
            store.setSubtaskNoteOpen("step-2", open: true)
            store.setSavedNoteHeight(96.4, for: "topic:todo-1")
            store.setSavedNoteHeight(500, for: "step:step-2") // clamps to 220
            store.setSavedNoteHeight(18, for: "topic:removed") // <= 19 stays unset

            // Reload fresh instance backed by the same isolated UserDefaults suite
            let reloaded = TodoFoldStateStore(defaults: defaults, keyPrefix: prefix)
            #expect(reloaded.isProjectCollapsed("proj-a"))
            #expect(!reloaded.isProjectCollapsed("proj-b"))
            #expect(reloaded.isTodoCollapsed("todo-1"))
            #expect(reloaded.isStepCollapsed("step-1"))
            #expect(reloaded.showCompleted)
            #expect(reloaded.isTopicNoteOpen("todo-1"))
            #expect(reloaded.isSubtaskNoteOpen("step-2"))
            #expect(reloaded.savedNoteHeight(for: "topic:todo-1") == 96)
            #expect(reloaded.savedNoteHeight(for: "step:step-2") == 220)
            #expect(reloaded.savedNoteHeight(for: "topic:removed", defaultHeight: 22) == 22)
        }
    }

    @Test("pruneOrphanedIds deletes stale IDs while keeping valid ones intact")
    func pruneOrphanedIdsCleansDeletedEntriesOnly() throws {
        try withIsolatedDefaults { defaults in
            let prefix = "test.prune."
            let store = TodoFoldStateStore(defaults: defaults, keyPrefix: prefix)

            store.setProjectCollapsed("proj-keep", collapsed: true)
            store.setProjectCollapsed("proj-gone", collapsed: true)
            store.setTodoCollapsed("todo-keep", collapsed: true)
            store.setTodoCollapsed("todo-gone", collapsed: true)
            store.setStepCollapsed("step-keep", collapsed: true)
            store.setStepCollapsed("step-gone", collapsed: true)
            store.setTopicNoteOpen("todo-keep", open: true)
            store.setTopicNoteOpen("todo-gone", open: true)
            store.setSubtaskNoteOpen("step-keep", open: true)
            store.setSubtaskNoteOpen("step-gone", open: true)
            store.setSavedNoteHeight(80, for: "topic:todo-keep")
            store.setSavedNoteHeight(80, for: "topic:todo-gone")
            store.setSavedNoteHeight(64, for: "step:step-keep")
            store.setSavedNoteHeight(64, for: "step:step-gone")

            store.pruneOrphanedIds(
                validTodoIds: ["todo-keep"],
                validSubtaskIds: ["step-keep"],
                validProjectKeys: ["proj-keep"]
            )

            let reloaded = TodoFoldStateStore(defaults: defaults, keyPrefix: prefix)
            #expect(reloaded.collapsedProjectKeys == ["proj-keep"])
            #expect(reloaded.collapsedTodoIds == ["todo-keep"])
            #expect(reloaded.collapsedStepIds == ["step-keep"])
            #expect(reloaded.openTopicNoteIds == ["todo-keep"])
            #expect(reloaded.openSubtaskNoteIds == ["step-keep"])
            #expect(reloaded.savedNoteHeight(for: "topic:todo-keep") == 80)
            #expect(reloaded.savedNoteHeight(for: "topic:todo-gone") == 18)
            #expect(reloaded.savedNoteHeight(for: "step:step-keep") == 64)
            #expect(reloaded.savedNoteHeight(for: "step:step-gone") == 18)
        }
    }

    @Test("Top AI harness selection persists across reloads including explicit nil (self) vs default")
    func preferredHarnessSelectionPersistsAcrossReloads() throws {
        try withIsolatedDefaults { defaults in
            let prefix = "test.harness."

            // Fresh store defaults to .claudeCode for quick-add and nil ("全部") for AI instances filter
            let initial = TodoFoldStateStore(defaults: defaults, keyPrefix: prefix)
            #expect(initial.preferredDraftHarness == .claudeCode)
            #expect(initial.preferredInstancesHarnessFilter == nil)

            // Select AGY and Codex filter -> persisted
            initial.preferredDraftHarness = .antigravity
            initial.preferredInstancesHarnessFilter = .codex
            let reloaded1 = TodoFoldStateStore(defaults: defaults, keyPrefix: prefix)
            #expect(reloaded1.preferredDraftHarness == .antigravity)
            #expect(reloaded1.preferredInstancesHarnessFilter == .codex)

            // Explicitly select "自己" (nil) and "全部" (nil) -> persists nil instead of reverting to .claudeCode
            reloaded1.preferredDraftHarness = nil
            reloaded1.preferredInstancesHarnessFilter = nil
            let reloaded2 = TodoFoldStateStore(defaults: defaults, keyPrefix: prefix)
            #expect(reloaded2.preferredDraftHarness == nil)
            #expect(reloaded2.preferredInstancesHarnessFilter == nil)

            // Select Codex -> persisted
            reloaded2.preferredDraftHarness = .codex
            let reloaded3 = TodoFoldStateStore(defaults: defaults, keyPrefix: prefix)
            #expect(reloaded3.preferredDraftHarness == .codex)
        }
    }
}
