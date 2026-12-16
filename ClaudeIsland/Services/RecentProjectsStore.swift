//
//  RecentProjectsStore.swift
//  VibeNotchMulti
//
//  Discovers real local coding projects and ranks them by selection/usage frequency
//  (most frequently chosen projects stay right at the front).
//

import Combine
import Foundation

struct RecentProject: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String { name.lowercased() }
    let name: String
    let path: String?
    var lastActive: Date
    var isPinned: Bool
}

@MainActor
final class RecentProjectsStore: ObservableObject {
    static let shared = RecentProjectsStore()

    static let globalPlanName = "全局计划"

    @Published private(set) var projects: [RecentProject] = []
    @Published private(set) var usageCounts: [String: Int] = [:]
    @Published private(set) var manualProjectOrder: [String] = []

    private let customURL: URL
    private let hiddenURL: URL
    private let usageURL: URL
    private let orderURL: URL
    private let ioQueue = DispatchQueue(label: "com.vibenotch.projects.io", qos: .utility)
    private var customProjects: [RecentProject] = []
    private var hiddenNames: Set<String> = []
    private var discoveredProjects: [RecentProject] = []
    private var lastRefreshAt: Date? = nil
    private var isRefreshing: Bool = false

    private init() {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".vibe-notch-multi", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.customURL = dir.appendingPathComponent("custom_projects.json")
        self.hiddenURL = dir.appendingPathComponent("hidden_projects.json")
        self.usageURL = dir.appendingPathComponent("project_usage.json")
        self.orderURL = dir.appendingPathComponent("project_order.json")
        loadPersisted()
        refresh()
    }

    func refreshIfStale(minInterval: TimeInterval = 300) {
        if let last = lastRefreshAt, Date().timeIntervalSince(last) < minInterval {
            return
        }
        refresh()
    }

    func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        lastRefreshAt = Date()
        Task.detached(priority: .utility) {
            let scanned = Self.scanRealLocalProjects()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isRefreshing = false
                self.discoveredProjects = scanned
                self.rebuildMergedList()
            }
        }
    }

    /// Increment usage frequency whenever user selects or adds a todo under a project
    func recordUsage(projectName: String) {
        let trimmed = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != Self.globalPlanName else { return }
        let key = trimmed.lowercased()
        usageCounts[key, default: 0] += 1
        saveUsage()
        rebuildMergedList()
    }

    func usageCount(for projectName: String) -> Int {
        usageCounts[projectName.lowercased()] ?? 0
    }

    func manualOrderIndex(for projectName: String) -> Int? {
        manualProjectOrder.firstIndex(of: projectName.lowercased())
    }

    /// Reorders project group cards according to user drag-and-drop and persists the order.
    func reorderProjectGroups(currentVisibleKeys: [String], fromKey: String, toKey: String) {
        let from = fromKey.lowercased()
        let to = toKey.lowercased()
        guard from != to else { return }

        var order = manualProjectOrder
        // Ensure all currently visible keys exist in `order` preserving their current visual order
        for key in currentVisibleKeys.map({ $0.lowercased() }) where !order.contains(key) {
            order.append(key)
        }
        guard let fromIdx = order.firstIndex(of: from),
              let toIdx = order.firstIndex(of: to) else { return }
        let moved = order.remove(at: fromIdx)
        order.insert(moved, at: toIdx)
        manualProjectOrder = order
        saveOrder()
    }

    /// Places `fromKey` directly before or after `relativeToKey` so static blue-line drop matches 1:1.
    func reorderProjectGroups(
        currentVisibleKeys: [String],
        fromKey: String,
        relativeToKey: String,
        insertAfter: Bool
    ) {
        let from = fromKey.lowercased()
        let target = relativeToKey.lowercased()
        guard from != target else { return }

        var order = manualProjectOrder
        for key in currentVisibleKeys.map({ $0.lowercased() }) where !order.contains(key) {
            order.append(key)
        }
        guard let fromIdx = order.firstIndex(of: from) else { return }
        let moved = order.remove(at: fromIdx)
        guard let targetIdx = order.firstIndex(of: target) else {
            order.insert(moved, at: fromIdx)
            return
        }
        let insertIdx = insertAfter ? (targetIdx + 1) : targetIdx
        order.insert(moved, at: insertIdx)
        manualProjectOrder = order
        saveOrder()
    }

    func moveProjectGroupToTop(currentVisibleKeys: [String], key: String) {
        let target = key.lowercased()
        var order = manualProjectOrder
        for k in currentVisibleKeys.map({ $0.lowercased() }) where !order.contains(k) {
            order.append(k)
        }
        order.removeAll { $0 == target }
        order.insert(target, at: 0)
        manualProjectOrder = order
        saveOrder()
    }

    func addProject(name: String, path: String? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != Self.globalPlanName else { return }
        let key = trimmed.lowercased()
        hiddenNames.remove(key)
        customProjects.removeAll { $0.name.lowercased() == key }
        customProjects.insert(
            RecentProject(name: trimmed, path: path, lastActive: Date(), isPinned: true),
            at: 0
        )
        usageCounts[key, default: 0] += 1
        savePersisted()
        saveUsage()
        rebuildMergedList()
    }

    func hideProject(name: String) {
        let key = name.lowercased()
        customProjects.removeAll { $0.name.lowercased() == key }
        hiddenNames.insert(key)
        savePersisted()
        rebuildMergedList()
    }

    func resetHidden() {
        hiddenNames.removeAll()
        savePersisted()
        rebuildMergedList()
    }

    private func rebuildMergedList() {
        var byKey: [String: RecentProject] = [:]

        for proj in discoveredProjects {
            let key = proj.name.lowercased()
            guard !hiddenNames.contains(key), key != Self.globalPlanName.lowercased() else { continue }
            byKey[key] = proj
        }

        for proj in customProjects {
            let key = proj.name.lowercased()
            guard !hiddenNames.contains(key), key != Self.globalPlanName.lowercased() else { continue }
            if var existing = byKey[key] {
                existing.isPinned = true
                byKey[key] = existing
            } else {
                byKey[key] = proj
            }
        }

        // Primary sort: selection/usage frequency descending (most chosen projects first!)
        // Secondary sort: pinned/custom projects before unpinned
        // Tertiary sort: most recently modified on disk
        let sorted = byKey.values.sorted { a, b in
            let ua = usageCounts[a.name.lowercased()] ?? 0
            let ub = usageCounts[b.name.lowercased()] ?? 0
            if ua != ub { return ua > ub }
            if a.isPinned != b.isPinned { return a.isPinned }
            return a.lastActive > b.lastActive
        }

        projects = Array(sorted.prefix(24))
    }

    // MARK: - Persistence

    private func loadPersisted() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: customURL),
           let decoded = try? decoder.decode([RecentProject].self, from: data) {
            customProjects = decoded
        }
        if let hData = try? Data(contentsOf: hiddenURL),
           let decoded = try? JSONDecoder().decode([String].self, from: hData) {
            hiddenNames = Set(decoded.map { $0.lowercased() })
        }
        if let uData = try? Data(contentsOf: usageURL),
           let decoded = try? JSONDecoder().decode([String: Int].self, from: uData) {
            usageCounts = decoded
        }
        if let oData = try? Data(contentsOf: orderURL),
           let decoded = try? JSONDecoder().decode([String].self, from: oData) {
            manualProjectOrder = decoded.map { $0.lowercased() }
        }
    }

    private func savePersisted() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        let cData = try? encoder.encode(customProjects)
        let hData = try? JSONEncoder().encode(Array(hiddenNames))
        let cURL = customURL
        let hURL = hiddenURL
        ioQueue.async {
            if let cData { try? cData.write(to: cURL, options: .atomic) }
            if let hData { try? hData.write(to: hURL, options: .atomic) }
        }
    }

    private func saveUsage() {
        guard let uData = try? JSONEncoder().encode(usageCounts) else { return }
        let url = usageURL
        ioQueue.async {
            try? uData.write(to: url, options: .atomic)
        }
    }

    private func saveOrder() {
        guard let oData = try? JSONEncoder().encode(manualProjectOrder) else { return }
        let url = orderURL
        ioQueue.async {
            try? oData.write(to: url, options: .atomic)
        }
    }

    /// Synchronously drains all queued disk writes (called on app termination).
    func flushSync() {
        ioQueue.sync {}
    }

    // MARK: - Strict Real Project Directory Scanner (No conversations, no files, no junk)

    nonisolated private static func scanRealLocalProjects() -> [RecentProject] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        var byPath: [String: RecentProject] = [:]

        let skipNames: Set<String> = [
            "python", "cpp", "web", "documents", "desktop", "downloads",
            "app_data", "zoom", "chatgpt", "cline", "outputs", "assets",
            "deliverables", "deployments", "verification", "work", "tmp", "temp", "scratch"
        ]

        func registerCandidate(path rawPath: String, activityDate: Date, requireMarker: Bool) {
            let path = URL(fileURLWithPath: rawPath).standardizedFileURL.path
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return }

            let name = URL(fileURLWithPath: path).lastPathComponent
            if name.isEmpty || name.hasPrefix(".") || skipNames.contains(name.lowercased()) { return }
            if name.contains("](") || name.contains("file:") { return }

            if requireMarker && !hasProjectMarker(at: path, fm: fm) {
                return
            }

            if let existing = byPath[path] {
                if activityDate > existing.lastActive {
                    byPath[path] = RecentProject(name: name, path: path, lastActive: activityDate, isPinned: false)
                }
            } else {
                byPath[path] = RecentProject(name: name, path: path, lastActive: activityDate, isPinned: false)
            }
        }

        // Source A: Recent Claude Code project folders (~/.claude/projects/*)
        let claudeProjectsDir = ClaudePaths.projectsDir.path
        if let encodedDirs = try? fm.contentsOfDirectory(atPath: claudeProjectsDir) {
            for encoded in encodedDirs {
                let fullEncoded = claudeProjectsDir + "/" + encoded
                guard let mtime = modDate(of: fullEncoded, fm: fm) else { continue }
                if let resolved = resolveClaudeProjectPath(encodedFolder: encoded, folderFullPath: fullEncoded, fm: fm) {
                    registerCandidate(path: resolved, activityDate: mtime, requireMarker: false)
                }
            }
        }

        // Source B: Recent Codex session cwds (~/.codex/sessions/YYYY/MM/DD/*.jsonl)
        let codexRoot = home + "/.codex/sessions"
        let years = ((try? fm.contentsOfDirectory(atPath: codexRoot)) ?? []).filter { $0.count == 4 && Int($0) != nil }.sorted(by: >)
        var codexDaysScanned = 0
        outer: for y in years.prefix(2) {
            let yPath = codexRoot + "/" + y
            let months = ((try? fm.contentsOfDirectory(atPath: yPath)) ?? []).filter { $0.count == 2 && Int($0) != nil }.sorted(by: >)
            for m in months.prefix(3) {
                let mPath = yPath + "/" + m
                let days = ((try? fm.contentsOfDirectory(atPath: mPath)) ?? []).filter { $0.count == 2 && Int($0) != nil }.sorted(by: >)
                for d in days {
                    let dPath = mPath + "/" + d
                    if let files = try? fm.contentsOfDirectory(atPath: dPath) {
                        for f in files where f.hasSuffix(".jsonl") {
                            let full = dPath + "/" + f
                            if let mtime = modDate(of: full, fm: fm),
                               let cwd = readCodexCwd(filePath: full) {
                                registerCandidate(path: cwd, activityDate: mtime, requireMarker: false)
                            }
                        }
                    }
                    codexDaysScanned += 1
                    if codexDaysScanned >= 5 { break outer }
                }
            }
        }

        // Source C: Real project directories under ~/Documents (and ~/Documents/{python,cpp,web})
        let docsRoot = home + "/Documents"
        let containerFolders: Set<String> = ["python", "cpp", "web"]
        if let entries = try? fm.contentsOfDirectory(atPath: docsRoot) {
            for entry in entries {
                if entry.hasPrefix(".") { continue }
                let full = docsRoot + "/" + entry
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: full, isDirectory: &isDir), isDir.boolValue else { continue }

                if containerFolders.contains(entry.lowercased()) {
                    if let subs = try? fm.contentsOfDirectory(atPath: full) {
                        for sub in subs where !sub.hasPrefix(".") {
                            let sfull = full + "/" + sub
                            if let mtime = modDate(of: sfull, fm: fm) {
                                registerCandidate(path: sfull, activityDate: mtime, requireMarker: true)
                            }
                        }
                    }
                } else {
                    if let mtime = modDate(of: full, fm: fm) {
                        registerCandidate(path: full, activityDate: mtime, requireMarker: true)
                    }
                }
            }
        }

        // Deduplicate by case-insensitive project name (keeping most recent)
        var byName: [String: RecentProject] = [:]
        for proj in byPath.values {
            let key = proj.name.lowercased()
            if let existing = byName[key] {
                if proj.lastActive > existing.lastActive {
                    byName[key] = proj
                }
            } else {
                byName[key] = proj
            }
        }

        return byName.values.sorted { $0.lastActive > $1.lastActive }
    }

    nonisolated private static func hasProjectMarker(at dirPath: String, fm: FileManager) -> Bool {
        let markers = [
            ".git", "Package.swift", "pyproject.toml", "setup.py", "requirements.txt",
            "package.json", "Cargo.toml", "go.mod", "CMakeLists.txt", "Makefile",
            "README.md", "CLAUDE.md", "AGENTS.md"
        ]
        for m in markers {
            if fm.fileExists(atPath: dirPath + "/" + m) {
                return true
            }
        }
        // Also treat directories containing direct source/project files as real projects
        let codeExts: Set<String> = ["py", "swift", "ts", "tsx", "js", "jsx", "cpp", "cc", "c", "h", "go", "rs", "ipynb", "sh", "yaml", "yml", "md"]
        if let contents = try? fm.contentsOfDirectory(atPath: dirPath) {
            for item in contents.prefix(40) {
                let ext = URL(fileURLWithPath: item).pathExtension.lowercased()
                if codeExts.contains(ext) {
                    return true
                }
            }
        }
        return false
    }

    nonisolated private static func modDate(of path: String, fm: FileManager) -> Date? {
        (try? fm.attributesOfItem(atPath: path)[.modificationDate]) as? Date
    }

    nonisolated private static func resolveClaudeProjectPath(encodedFolder: String, folderFullPath: String, fm: FileManager) -> String? {
        if let files = try? fm.contentsOfDirectory(atPath: folderFullPath) {
            let jsonls = files.filter { $0.hasSuffix(".jsonl") && !$0.hasPrefix("agent-") }
            for f in jsonls.prefix(3) {
                let full = folderFullPath + "/" + f
                if let handle = FileHandle(forReadingAtPath: full) {
                    defer { try? handle.close() }
                    if let data = try? handle.read(upToCount: 16 * 1024),
                       let text = String(data: data, encoding: .utf8) {
                        for line in text.components(separatedBy: .newlines).prefix(20) {
                            guard let ld = line.data(using: .utf8),
                                  let obj = try? JSONSerialization.jsonObject(with: ld) as? [String: Any],
                                  let cwd = obj["cwd"] as? String, !cwd.isEmpty else { continue }
                            var isDir: ObjCBool = false
                            if fm.fileExists(atPath: cwd, isDirectory: &isDir), isDir.boolValue {
                                return cwd
                            }
                        }
                    }
                }
            }
        }

        if encodedFolder.hasPrefix("-") {
            let decoded = "/" + encodedFolder.dropFirst().replacingOccurrences(of: "-", with: "/")
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: decoded, isDirectory: &isDir), isDir.boolValue {
                return decoded
            }
        }
        return nil
    }

    nonisolated private static func readCodexCwd(filePath: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: filePath) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 8192),
              let text = String(data: data, encoding: .utf8),
              let firstLine = text.components(separatedBy: .newlines).first,
              let lineData = firstLine.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
              obj["type"] as? String == "session_meta",
              let payload = obj["payload"] as? [String: Any],
              let cwd = payload["cwd"] as? String,
              !cwd.isEmpty else { return nil }
        return cwd
    }
}
