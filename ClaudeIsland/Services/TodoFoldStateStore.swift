//
//  TodoFoldStateStore.swift
//  VibeNotchMulti
//
//  Persistent fold/expand & per-row note state shared across Dynamic Island and Desktop Floating Window.
//  Survives panel close/reopen and app restarts without touching user task JSON data.
//

import Combine
import CoreGraphics
import Foundation

@MainActor
final class TodoFoldStateStore: ObservableObject {
    static let shared = TodoFoldStateStore()

    @Published var collapsedProjectKeys: Set<String> {
        didSet { saveStringSet(collapsedProjectKeys, forKey: collapsedProjectsKey) }
    }

    @Published var collapsedTodoIds: Set<String> {
        didSet { saveStringSet(collapsedTodoIds, forKey: collapsedTodosKey) }
    }

    @Published var collapsedStepIds: Set<String> {
        didSet { saveStringSet(collapsedStepIds, forKey: collapsedStepsKey) }
    }

    @Published var showCompleted: Bool {
        didSet { defaults.set(showCompleted, forKey: showCompletedKey) }
    }

    @Published var openTopicNoteIds: Set<String> {
        didSet { saveStringSet(openTopicNoteIds, forKey: openTopicNotesKey) }
    }

    @Published var openSubtaskNoteIds: Set<String> {
        didSet { saveStringSet(openSubtaskNoteIds, forKey: openSubtaskNotesKey) }
    }

    /// Remembered default AI harness for top quick-add bar (`nil` = "自己").
    @Published var preferredDraftHarness: AgentHarness? {
        didSet {
            defaults.set(preferredDraftHarness?.rawValue ?? Self.selfHarnessSentinel, forKey: preferredDraftHarnessKey)
        }
    }

    /// Remembered top AI harness filter on the AI instances tab (`nil` = "全部").
    @Published var preferredInstancesHarnessFilter: AgentHarness? {
        didSet {
            if let raw = preferredInstancesHarnessFilter?.rawValue {
                defaults.set(raw, forKey: preferredInstancesHarnessKey)
            } else {
                defaults.removeObject(forKey: preferredInstancesHarnessKey)
            }
        }
    }

    private var noteHeights: [String: Double]
    private let defaults: UserDefaults

    private static let selfHarnessSentinel = "__self__"

    private let collapsedProjectsKey: String
    private let collapsedTodosKey: String
    private let collapsedStepsKey: String
    private let showCompletedKey: String
    private let openTopicNotesKey: String
    private let openSubtaskNotesKey: String
    private let noteHeightsKey: String
    private let preferredDraftHarnessKey: String
    private let preferredInstancesHarnessKey: String

    init(defaults: UserDefaults = .standard, keyPrefix: String = "vibenotch.ui.") {
        self.defaults = defaults
        let cProjKey = keyPrefix + "collapsedProjectKeys"
        let cTodoKey = keyPrefix + "collapsedTodoIds"
        let cStepKey = keyPrefix + "collapsedStepIds"
        let showKey = keyPrefix + "showCompleted"
        let openTopicKey = keyPrefix + "openTopicNoteIds"
        let openSubKey = keyPrefix + "openSubtaskNoteIds"
        let heightsKey = keyPrefix + "noteHeights"
        let draftHarnessKey = keyPrefix + "preferredDraftHarness"
        let instancesHarnessKey = keyPrefix + "preferredInstancesHarnessFilter"

        self.collapsedProjectsKey = cProjKey
        self.collapsedTodosKey = cTodoKey
        self.collapsedStepsKey = cStepKey
        self.showCompletedKey = showKey
        self.openTopicNotesKey = openTopicKey
        self.openSubtaskNotesKey = openSubKey
        self.noteHeightsKey = heightsKey
        self.preferredDraftHarnessKey = draftHarnessKey
        self.preferredInstancesHarnessKey = instancesHarnessKey

        self.collapsedProjectKeys = Set(defaults.stringArray(forKey: cProjKey) ?? [])
        self.collapsedTodoIds = Set(defaults.stringArray(forKey: cTodoKey) ?? [])
        self.collapsedStepIds = Set(defaults.stringArray(forKey: cStepKey) ?? [])
        self.showCompleted = defaults.bool(forKey: showKey)
        self.openTopicNoteIds = Set(defaults.stringArray(forKey: openTopicKey) ?? [])
        self.openSubtaskNoteIds = Set(defaults.stringArray(forKey: openSubKey) ?? [])
        self.noteHeights = defaults.dictionary(forKey: heightsKey) as? [String: Double] ?? [:]

        if let savedDraftRaw = defaults.string(forKey: draftHarnessKey) {
            if savedDraftRaw == Self.selfHarnessSentinel {
                self.preferredDraftHarness = nil
            } else {
                self.preferredDraftHarness = AgentHarness(rawValue: savedDraftRaw) ?? .claudeCode
            }
        } else {
            self.preferredDraftHarness = .claudeCode
        }

        if let savedInstancesRaw = defaults.string(forKey: instancesHarnessKey) {
            self.preferredInstancesHarnessFilter = AgentHarness(rawValue: savedInstancesRaw)
        } else {
            self.preferredInstancesHarnessFilter = nil
        }
    }

    // MARK: - Project Group Fold

    func isProjectCollapsed(_ key: String) -> Bool {
        collapsedProjectKeys.contains(key)
    }

    func toggleProject(_ key: String) {
        if collapsedProjectKeys.contains(key) {
            collapsedProjectKeys.remove(key)
        } else {
            collapsedProjectKeys.insert(key)
        }
    }

    func setProjectCollapsed(_ key: String, collapsed: Bool) {
        if collapsed {
            collapsedProjectKeys.insert(key)
        } else {
            collapsedProjectKeys.remove(key)
        }
    }

    // MARK: - Topic Card Fold

    func isTodoCollapsed(_ id: String) -> Bool {
        collapsedTodoIds.contains(id)
    }

    func setTodoCollapsed(_ id: String, collapsed: Bool) {
        if collapsed {
            collapsedTodoIds.insert(id)
        } else {
            collapsedTodoIds.remove(id)
        }
    }

    // MARK: - Subtask Subtree Fold

    func isStepCollapsed(_ id: String) -> Bool {
        collapsedStepIds.contains(id)
    }

    func toggleStep(_ id: String) {
        if collapsedStepIds.contains(id) {
            collapsedStepIds.remove(id)
        } else {
            collapsedStepIds.insert(id)
        }
    }

    func setStepCollapsed(_ id: String, collapsed: Bool) {
        if collapsed {
            collapsedStepIds.insert(id)
        } else {
            collapsedStepIds.remove(id)
        }
    }

    // MARK: - Independent Per-Row Note Open State

    func isTopicNoteOpen(_ id: String) -> Bool {
        openTopicNoteIds.contains(id)
    }

    func setTopicNoteOpen(_ id: String, open: Bool) {
        if open {
            openTopicNoteIds.insert(id)
        } else {
            openTopicNoteIds.remove(id)
        }
    }

    func isSubtaskNoteOpen(_ id: String) -> Bool {
        openSubtaskNoteIds.contains(id)
    }

    func setSubtaskNoteOpen(_ id: String, open: Bool) {
        if open {
            openSubtaskNoteIds.insert(id)
        } else {
            openSubtaskNoteIds.remove(id)
        }
    }

    // MARK: - Per-Row Stretched Note Height Memory (Non-Reactive)

    func savedNoteHeight(for key: String, defaultHeight: CGFloat = 18) -> CGFloat {
        guard let h = noteHeights[key] else { return defaultHeight }
        return min(220, max(18, CGFloat(h)))
    }

    func setSavedNoteHeight(_ height: CGFloat, for key: String) {
        let clamped = Double(min(220, max(18, height)).rounded())
        if clamped <= 19 {
            if noteHeights.removeValue(forKey: key) != nil {
                defaults.set(noteHeights, forKey: noteHeightsKey)
            }
        } else if noteHeights[key] != clamped {
            noteHeights[key] = clamped
            defaults.set(noteHeights, forKey: noteHeightsKey)
        }
    }

    // MARK: - Orphan Cleanup (prevents unbounded UserDefaults growth after task deletions)

    func pruneOrphanedIds(
        validTodoIds: Set<String>,
        validSubtaskIds: Set<String>,
        validProjectKeys: Set<String>? = nil
    ) {
        let nextCollapsedTodos = collapsedTodoIds.intersection(validTodoIds)
        if nextCollapsedTodos != collapsedTodoIds {
            collapsedTodoIds = nextCollapsedTodos
        }

        let nextCollapsedSteps = collapsedStepIds.intersection(validSubtaskIds)
        if nextCollapsedSteps != collapsedStepIds {
            collapsedStepIds = nextCollapsedSteps
        }

        let nextOpenTopicNotes = openTopicNoteIds.intersection(validTodoIds)
        if nextOpenTopicNotes != openTopicNoteIds {
            openTopicNoteIds = nextOpenTopicNotes
        }

        let nextOpenSubtaskNotes = openSubtaskNoteIds.intersection(validSubtaskIds)
        if nextOpenSubtaskNotes != openSubtaskNoteIds {
            openSubtaskNoteIds = nextOpenSubtaskNotes
        }

        if let validProjectKeys {
            let nextCollapsedProjects = collapsedProjectKeys.intersection(validProjectKeys)
            if nextCollapsedProjects != collapsedProjectKeys {
                collapsedProjectKeys = nextCollapsedProjects
            }
        }

        let filteredHeights = noteHeights.filter { key, _ in
            if key.hasPrefix("topic:") {
                return validTodoIds.contains(String(key.dropFirst("topic:".count)))
            }
            if key.hasPrefix("step:") {
                return validSubtaskIds.contains(String(key.dropFirst("step:".count)))
            }
            return true
        }
        if filteredHeights.count != noteHeights.count {
            noteHeights = filteredHeights
            defaults.set(noteHeights, forKey: noteHeightsKey)
        }
    }

    // MARK: - Persistence Helpers

    private func saveStringSet(_ set: Set<String>, forKey key: String) {
        defaults.set(Array(set), forKey: key)
    }
}
