//
//  DiaryStore.swift
//  VibeNotchMulti
//
//  Local JSON-backed daily diary store inside ~/.vibe-notch-multi/diary.json
//  with debounced auto-save, rolling .bak backup, corrupt-file quarantine/recovery,
//  and delete-undo safety.
//

import Combine
import Foundation
import SwiftUI

struct DiaryMonthGroup: Identifiable, Equatable {
    let monthKey: String
    let displayTitle: String
    let entries: [DiaryEntry]

    var id: String { monthKey }
}

@MainActor
final class DiaryStore: ObservableObject {
    static let shared = DiaryStore()

    @Published private(set) var entriesByDate: [String: DiaryEntry] = [:]
    @Published private(set) var lastSavedAt: Date? = nil
    @Published private(set) var isSaving: Bool = false
    @Published private(set) var deletedUndoBanner: String? = nil

    private let storageURL: URL
    private let backupURL: URL
    private let ioQueue = DispatchQueue(label: "com.vibenotch.diarystore.io", qos: .utility)

    private var debouncedSaveWork: DispatchWorkItem?
    private var hasPendingDebouncedSave: Bool = false
    private var lastDeletedEntry: DiaryEntry?
    private var undoBannerToken: Int = 0

    init(storageDirectory: URL? = nil) {
        let dir = storageDirectory ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".vibe-notch-multi", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.storageURL = dir.appendingPathComponent("diary.json")
        self.backupURL = dir.appendingPathComponent("diary.json.bak")
        load()
    }

    // MARK: - Queries & Statistics

    var todayKey: String {
        DiaryDateHelper.dateKey(for: Date())
    }

    var sortedEntries: [DiaryEntry] {
        entriesByDate.values
            .filter { !$0.isMeaningfullyEmpty }
            .sorted { $0.dateKey > $1.dateKey }
    }

    var totalEntriesCount: Int {
        entriesByDate.values.reduce(into: 0) { count, entry in
            if !entry.isMeaningfullyEmpty { count += 1 }
        }
    }

    var writtenDateKeys: Set<String> {
        Set(entriesByDate.values.filter { !$0.isMeaningfullyEmpty }.map(\.dateKey))
    }

    var hasEntryForToday: Bool {
        hasEntry(for: todayKey)
    }

    func hasEntry(for dateKey: String) -> Bool {
        guard let entry = entriesByDate[dateKey] else { return false }
        return !entry.isMeaningfullyEmpty
    }

    func entry(for dateKey: String) -> DiaryEntry? {
        entriesByDate[dateKey]
    }

    func currentStreakDays(todayKey overrideToday: String? = nil, calendar: Calendar = .current) -> Int {
        DiaryDateHelper.currentStreak(
            writtenDateKeys: writtenDateKeys,
            todayKey: overrideToday ?? self.todayKey,
            calendar: calendar
        )
    }

    /// All distinct tags sorted by usage frequency then alphabetically
    var allTags: [String] {
        var counts: [String: Int] = [:]
        for entry in entriesByDate.values where !entry.isMeaningfullyEmpty {
            for tag in entry.tags {
                counts[tag, default: 0] += 1
            }
        }
        return counts.keys.sorted { a, b in
            let ca = counts[a] ?? 0
            let cb = counts[b] ?? 0
            if ca != cb { return ca > cb }
            return a.localizedCaseInsensitiveCompare(b) == .orderedAscending
        }
    }

    func searchEntries(query: String, moodFilter: DiaryMood? = nil) -> [DiaryEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return sortedEntries.filter { entry in
            if let moodFilter, entry.mood != moodFilter {
                return false
            }
            guard !trimmed.isEmpty else { return true }
            if entry.dateKey.lowercased().contains(trimmed) { return true }
            if entry.title.lowercased().contains(trimmed) { return true }
            if entry.content.lowercased().contains(trimmed) { return true }
            if entry.tags.contains(where: { $0.lowercased().contains(trimmed) }) { return true }
            if let mood = entry.mood, mood.label.lowercased().contains(trimmed) { return true }
            return false
        }
    }

    func groupedEntries(query: String = "", moodFilter: DiaryMood? = nil, calendar: Calendar = .current) -> [DiaryMonthGroup] {
        let filtered = searchEntries(query: query, moodFilter: moodFilter)
        var order: [String] = []
        var map: [String: [DiaryEntry]] = [:]

        for entry in filtered {
            let mKey = DiaryDateHelper.monthKey(for: entry.dateKey)
            if map[mKey] == nil {
                order.append(mKey)
            }
            map[mKey, default: []].append(entry)
        }

        return order.map { mKey in
            DiaryMonthGroup(
                monthKey: mKey,
                displayTitle: DiaryDateHelper.monthChineseLabel(for: mKey, calendar: calendar),
                entries: map[mKey] ?? []
            )
        }
    }

    /// Finds the nearest written date before or after `dateKey`
    func adjacentWrittenDateKey(from dateKey: String, older: Bool) -> String? {
        let keys = sortedEntries.map(\.dateKey) // descending
        if older {
            return keys.first(where: { $0 < dateKey })
        } else {
            return keys.last(where: { $0 > dateKey })
        }
    }

    // MARK: - Mutations

    func updateContent(for dateKey: String, title: String? = nil, content: String? = nil, immediate: Bool = false) {
        let now = Date()
        var current = entriesByDate[dateKey] ?? DiaryEntry(dateKey: dateKey, createdAt: now, updatedAt: now)

        var changed = false
        if let title, current.title != title {
            current.title = title
            changed = true
        }
        if let content, current.content != content {
            current.content = content
            changed = true
        }
        guard changed else { return }

        current.updatedAt = now
        applyEntryMutation(current, immediate: immediate)
    }

    func toggleMood(for dateKey: String, mood: DiaryMood) {
        let now = Date()
        var current = entriesByDate[dateKey] ?? DiaryEntry(dateKey: dateKey, createdAt: now, updatedAt: now)
        current.mood = (current.mood == mood) ? nil : mood
        current.updatedAt = now
        applyEntryMutation(current, immediate: true)
    }

    @discardableResult
    func addTag(for dateKey: String, rawTag: String) -> Bool {
        let cleaned = rawTag
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return false }

        let now = Date()
        var current = entriesByDate[dateKey] ?? DiaryEntry(dateKey: dateKey, createdAt: now, updatedAt: now)
        if current.tags.contains(where: { $0.caseInsensitiveCompare(cleaned) == .orderedSame }) {
            return false
        }
        current.tags.append(cleaned)
        current.updatedAt = now
        applyEntryMutation(current, immediate: true)
        return true
    }

    func removeTag(for dateKey: String, tag: String) {
        guard var current = entriesByDate[dateKey] else { return }
        let beforeCount = current.tags.count
        current.tags.removeAll { $0 == tag }
        guard current.tags.count != beforeCount else { return }
        current.updatedAt = Date()
        applyEntryMutation(current, immediate: true)
    }

    func appendContent(for dateKey: String, snippet: String) {
        let trimmedSnippet = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSnippet.isEmpty else { return }
        let now = Date()
        var current = entriesByDate[dateKey] ?? DiaryEntry(dateKey: dateKey, createdAt: now, updatedAt: now)
        let existingTrimmed = current.content.trimmingCharacters(in: .whitespacesAndNewlines)
        if existingTrimmed.isEmpty {
            current.content = snippet
        } else {
            let separator = current.content.hasSuffix("\n\n") ? "" : (current.content.hasSuffix("\n") ? "\n" : "\n\n")
            current.content += separator + snippet
        }
        current.updatedAt = now
        applyEntryMutation(current, immediate: true)
    }

    func deleteEntry(for dateKey: String) {
        guard let existing = entriesByDate[dateKey], !existing.isMeaningfullyEmpty else { return }
        lastDeletedEntry = existing
        entriesByDate.removeValue(forKey: dateKey)
        save()
        showDeletedUndoBanner(for: dateKey)
    }

    @discardableResult
    func undoLastDelete() -> DiaryEntry? {
        guard let restored = lastDeletedEntry else { return nil }
        lastDeletedEntry = nil
        entriesByDate[restored.dateKey] = restored
        save()
        withAnimation(.easeOut(duration: 0.2)) {
            deletedUndoBanner = nil
        }
        return restored
    }

    var canUndoDelete: Bool {
        lastDeletedEntry != nil
    }

    /// Exports all diary entries as a single structured Markdown document
    func exportAllAsMarkdown(calendar: Calendar = .current) -> String {
        let all = sortedEntries
        guard !all.isEmpty else { return "# VibeNotch 日记\n\n（暂无日记记录）\n" }
        var sections: [String] = ["# VibeNotch 每日日记（共 \(all.count) 篇）"]
        for entry in all {
            sections.append(entry.formattedMarkdown(calendar: calendar))
        }
        return sections.joined(separator: "\n\n---\n\n") + "\n"
    }

    // MARK: - Persistence & Recovery

    func flushPendingSave() {
        guard hasPendingDebouncedSave else { return }
        debouncedSaveWork?.cancel()
        debouncedSaveWork = nil
        hasPendingDebouncedSave = false
        save()
    }

    func flushSync() {
        flushPendingSave()
        ioQueue.sync {}
    }

    private func applyEntryMutation(_ entry: DiaryEntry, immediate: Bool) {
        if entry.isMeaningfullyEmpty {
            entriesByDate.removeValue(forKey: entry.dateKey)
        } else {
            entriesByDate[entry.dateKey] = entry
        }

        if immediate {
            save()
        } else {
            scheduleDebouncedSave()
        }
    }

    private func showDeletedUndoBanner(for dateKey: String) {
        undoBannerToken += 1
        let token = undoBannerToken
        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
            deletedUndoBanner = "已删除 \(dateKey) 的日记"
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
            guard let self, self.undoBannerToken == token else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                self.deletedUndoBanner = nil
            }
        }
    }

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if let data = try? Data(contentsOf: storageURL), !data.isEmpty {
            if let decoded = try? decoder.decode([DiaryEntry].self, from: data) {
                populateEntries(decoded)
                return
            } else {
                // Corrupt primary file: preserve forensic copy & auto-recover from rolling .bak
                let stamp = Int(Date().timeIntervalSince1970)
                let quarantineURL = storageURL.deletingLastPathComponent()
                    .appendingPathComponent("diary.json.corrupt-\(stamp)")
                try? data.write(to: quarantineURL, options: .atomic)

                if let bakData = try? Data(contentsOf: backupURL),
                   let recovered = try? decoder.decode([DiaryEntry].self, from: bakData) {
                    populateEntries(recovered)
                    return
                }
            }
        } else if let bakData = try? Data(contentsOf: backupURL),
                  let recovered = try? decoder.decode([DiaryEntry].self, from: bakData) {
            populateEntries(recovered)
        }
    }

    private func populateEntries(_ list: [DiaryEntry]) {
        var dict: [String: DiaryEntry] = [:]
        dict.reserveCapacity(list.count)
        for entry in list where !entry.isMeaningfullyEmpty {
            dict[entry.dateKey] = entry
        }
        self.entriesByDate = dict
    }

    private func scheduleDebouncedSave(delay: TimeInterval = 0.35) {
        debouncedSaveWork?.cancel()
        hasPendingDebouncedSave = true
        isSaving = true
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.debouncedSaveWork = nil
            self.hasPendingDebouncedSave = false
            self.save()
        }
        debouncedSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func save() {
        debouncedSaveWork?.cancel()
        debouncedSaveWork = nil
        hasPendingDebouncedSave = false

        let snapshot = sortedEntries
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(snapshot) else {
            isSaving = false
            return
        }

        let url = storageURL
        let bak = backupURL
        isSaving = false
        lastSavedAt = Date()

        ioQueue.async {
            if let existing = try? Data(contentsOf: url), !existing.isEmpty {
                try? existing.write(to: bak, options: .atomic)
            }
            try? data.write(to: url, options: .atomic)
        }
    }
}
