//
//  MultiHarnessMonitor.swift
//  VibeNotchMulti (Fork of farouqaldori/vibe-notch)
//
//  Zero-config local session watcher for Antigravity (agy), Codex, and Claude Code (cc)
//

import AppKit
import Combine
import Darwin
import Foundation
import SQLite3

final class MultiHarnessMonitor: ObservableObject, @unchecked Sendable {
    static let shared = MultiHarnessMonitor()

    @Published private(set) var externalSessions: [SessionState] = []

    private let queue = DispatchQueue(label: "com.vibenotch.multiharness", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var isScanning = false

    // Cached index for huge CLI brain directory (e.g., 24k+ historical folders)
    private var cachedCLIBrainMtime: TimeInterval = 0
    private var cachedRecentCLIDirs: [String] = []

    // Dismissed sessions stay hidden until the file gets newer activity
    private let dismissLock = NSLock()
    private var dismissedAtActivity: [String: Date] = [:]

    private init() {}

    func start(interval: TimeInterval = 3.0) {
        queue.async { [weak self] in
            guard let self, self.timer == nil else { return }
            self.scanOnce()
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(500))
            t.setEventHandler { [weak self] in
                self?.scanOnce()
            }
            t.resume()
            self.timer = t
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.timer?.cancel()
            self?.timer = nil
        }
    }

    /// Stops polling and frees cached session arrays & directory indexes during sleep/hibernation
    func pauseAndPurgeCache() {
        queue.async { [weak self] in
            guard let self else { return }
            self.timer?.cancel()
            self.timer = nil
            self.cachedCLIBrainMtime = 0
            self.cachedRecentCLIDirs.removeAll(keepingCapacity: false)
            DispatchQueue.main.async { [weak self] in
                if self?.externalSessions.isEmpty == false {
                    self?.externalSessions = []
                }
            }
        }
    }

    func archive(sessionId: String, lastActivity: Date) {
        dismissLock.lock()
        dismissedAtActivity[sessionId] = lastActivity
        dismissLock.unlock()

        DispatchQueue.main.async { [weak self] in
            self?.externalSessions.removeAll { $0.sessionId == sessionId }
        }
    }

    private func isDismissed(sessionId: String, activity: Date) -> Bool {
        dismissLock.lock()
        defer { dismissLock.unlock() }
        guard let dismissed = dismissedAtActivity[sessionId] else { return false }
        return activity.timeIntervalSince(dismissed) <= 1.0
    }

    // MARK: - Main Poll

    private func scanOnce() {
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false }

        let now = Date()
        var found: [SessionState] = []

        found.append(contentsOf: scanAntigravity(now: now))
        found.append(contentsOf: scanCodex(now: now))
        found.append(contentsOf: scanClaudeCodePassive(now: now))

        let filtered = found.filter { !isDismissed(sessionId: $0.sessionId, activity: $0.lastActivity) }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.externalSessions != filtered {
                self.externalSessions = filtered
            }
        }
    }

    // MARK: - 1. Antigravity (agy) Scanner

    private func scanAntigravity(now: Date) -> [SessionState] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let desktopRoot = home + "/.gemini/antigravity/brain"
        let cliRoot = home + "/.gemini/antigravity-cli/brain"

        var candidates: [(convId: String, transcriptPath: String, rootBase: String, mtime: Date, isCLI: Bool)] = []

        // Desktop Antigravity brain (~tens of dirs)
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: desktopRoot) {
            for entry in entries {
                let transcript = desktopRoot + "/" + entry + "/.system_generated/logs/transcript.jsonl"
                if let mtime = statMtime(transcript) {
                    candidates.append((entry, transcript, home + "/.gemini/antigravity", mtime, false))
                }
            }
        }

        // Antigravity CLI brain (can have 20,000+ dirs -> only re-index if dir mtime changed)
        if let dirMtime = statMtime(cliRoot)?.timeIntervalSince1970 {
            if cachedRecentCLIDirs.isEmpty || abs(dirMtime - cachedCLIBrainMtime) > 0.5 {
                cachedCLIBrainMtime = dirMtime
                var dirEntries: [(String, TimeInterval)] = []
                if let dir = opendir(cliRoot) {
                    defer { closedir(dir) }
                    while let ent = readdir(dir) {
                        let name = withUnsafePointer(to: &ent.pointee.d_name) {
                            $0.withMemoryRebound(to: CChar.self, capacity: 256) { String(cString: $0) }
                        }
                        if name == "." || name == ".." { continue }
                        let full = cliRoot + "/" + name
                        var st = stat()
                        if stat(full, &st) == 0 {
                            let ts = TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1e9
                            dirEntries.append((name, ts))
                        }
                    }
                }
                dirEntries.sort { $0.1 > $1.1 }
                cachedRecentCLIDirs = Array(dirEntries.prefix(35).map(\.0))
            }

            for entry in cachedRecentCLIDirs {
                let transcript = cliRoot + "/" + entry + "/.system_generated/logs/transcript.jsonl"
                if let mtime = statMtime(transcript) {
                    candidates.append((entry, transcript, home + "/.gemini/antigravity-cli", mtime, true))
                }
            }
        }

        candidates.sort { $0.mtime > $1.mtime }

        // Keep up to 6 recent sessions within last 8 hours (or always show active/waiting)
        let maxAge: TimeInterval = 8 * 3600
        var results: [SessionState] = []
        for item in candidates.prefix(12) {
            let age = now.timeIntervalSince(item.mtime)
            if age > maxAge && results.count >= 2 { break }
            if age > 48 * 3600 { break }

            if let session = parseAntigravitySession(
                convId: item.convId,
                transcriptPath: item.transcriptPath,
                rootBase: item.rootBase,
                mtime: item.mtime,
                isCLI: item.isCLI,
                now: now
            ) {
                results.append(session)
                if results.count >= 6 { break }
            }
        }
        return results
    }

    private func parseAntigravitySession(
        convId: String,
        transcriptPath: String,
        rootBase: String,
        mtime: Date,
        isCLI: Bool,
        now: Date
    ) -> SessionState? {
        let headData = readHead(path: transcriptPath, bytes: 24 * 1024)
        let tailData = readTail(path: transcriptPath, bytes: 80 * 1024)
        guard let tailData else { return nil }

        // Parse head for first user prompt & workspace path
        var firstUserPrompt: String?
        var detectedCwd: String?
        if let headData {
            let headLines = headData.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
            for line in headLines.prefix(25) {
                guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
                let type = obj["type"] as? String ?? ""
                if firstUserPrompt == nil, type == "USER_INPUT", let content = obj["content"] as? String {
                    let cleaned = cleanAntigravityUserPrompt(content)
                    if !cleaned.isEmpty {
                        firstUserPrompt = String(cleaned.prefix(80))
                    }
                }
                if detectedCwd == nil {
                    detectedCwd = extractWorkspacePath(fromAntigravityObj: obj)
                }
            }
        }

        // Parse tail in reverse for exact live phase, last tool, last message, and fallback cwd
        let tailLines = tailData.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
        var isTurnOver = false
        var detectedPhase: SessionPhase = .idle
        var lastMessage: String?
        var lastMessageRole: String?
        var lastToolName: String?
        var waitingQuestion: String?
        var lastUserDate: Date?

        for line in tailLines.reversed() {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let type = obj["type"] as? String else { continue }

            if detectedCwd == nil {
                detectedCwd = extractWorkspacePath(fromAntigravityObj: obj)
            }

            if lastUserDate == nil, type == "USER_INPUT", let createdStr = obj["created_at"] as? String {
                lastUserDate = parseISO8601(createdStr)
            }

            if type == "EPHEMERAL_MESSAGE" || type == "CONVERSATION_HISTORY" || type == "KNOWLEDGE_ARTIFACTS" || type == "CHECKPOINT" {
                continue
            }

            if type == "PLANNER_RESPONSE" {
                if let toolCalls = obj["tool_calls"] as? [[String: Any]], !toolCalls.isEmpty {
                    let lastCall = toolCalls.last ?? toolCalls[0]
                    let callName = (lastCall["name"] as? String) ?? "Tool"
                    let args = lastCall["arguments"] as? [String: Any]

                    if lastToolName == nil {
                        lastToolName = formatAntigravityToolName(callName)
                        if lastMessage == nil {
                            lastMessageRole = "tool"
                            lastMessage = summarizeToolArgs(args)
                        }
                    }

                    // Check explicit human-blocking tool calls
                    for call in toolCalls {
                        let name = (call["name"] as? String) ?? ""
                        let callArgs = call["arguments"] as? [String: Any]
                        if name.contains("ask_question") {
                            let ctx = PermissionContext(
                                toolUseId: "agy-q-\(convId)",
                                toolName: "AskUserQuestion",
                                toolInput: nil,
                                receivedAt: mtime
                            )
                            detectedPhase = .waitingForApproval(ctx)
                            waitingQuestion = "等待回答问题"
                            break
                        }
                        if let meta = callArgs?["ArtifactMetadata"] as? [String: Any],
                           meta["RequestFeedback"] as? Bool == true {
                            let summary = (meta["Summary"] as? String).map { String($0.prefix(60)) } ?? "等待确认文档/方案"
                            let ctx = PermissionContext(
                                toolUseId: "agy-review-\(convId)",
                                toolName: "Review Artifact",
                                toolInput: ["summary": AnyCodable(summary)],
                                receivedAt: mtime
                            )
                            detectedPhase = .waitingForApproval(ctx)
                            waitingQuestion = summary
                            break
                        }
                    }

                    if detectedPhase.isWaitingForApproval {
                        break
                    }
                    if !isTurnOver {
                        detectedPhase = .processing
                        break
                    }
                } else {
                    // Final assistant message without tool calls -> turn is complete
                    isTurnOver = true
                    if lastMessage == nil, let content = obj["content"] as? String {
                        let clean = collapseWhitespace(content)
                        if !clean.isEmpty {
                            lastMessageRole = "assistant"
                            lastMessage = String(clean.prefix(110))
                        }
                    }
                }
            } else if type == "USER_INPUT" {
                if lastMessage == nil, let content = obj["content"] as? String {
                    let clean = cleanAntigravityUserPrompt(content)
                    if !clean.isEmpty {
                        lastMessageRole = "user"
                        lastMessage = String(clean.prefix(110))
                    }
                }
                if isTurnOver {
                    detectedPhase = .waitingForInput
                } else {
                    detectedPhase = .processing
                }
                break
            } else {
                // Tool response / step execution
                if !isTurnOver {
                    detectedPhase = .processing
                    if lastMessage == nil, let content = obj["content"] as? String {
                        let clean = collapseWhitespace(content)
                        if !clean.isEmpty && !clean.hasPrefix("Created At:") {
                            lastMessage = String(clean.prefix(90))
                        }
                    }
                    break
                }
            }
        }

        // Check Antigravity conversation SQLite DB for live CortexStepStatus == 9 (WAITING permission)
        if detectedPhase == .processing {
            let dbPath = rootBase + "/conversations/" + convId + ".db"
            if let latestStatus = queryAntigravityLatestStepStatus(dbPath: dbPath), latestStatus == 9 {
                let ctx = PermissionContext(
                    toolUseId: "agy-perm-\(convId)",
                    toolName: lastToolName ?? "Permission",
                    toolInput: lastMessage.map { ["command": AnyCodable($0)] },
                    receivedAt: mtime
                )
                detectedPhase = .waitingForApproval(ctx)
            }
        }

        // Recency decay so stale transcripts never spin forever
        let age = now.timeIntervalSince(mtime)
        if detectedPhase == .processing {
            if age > 90 {
                detectedPhase = age < 15 * 60 ? .waitingForInput : .idle
            }
        } else if detectedPhase == .waitingForInput {
            if age > 20 * 60 {
                detectedPhase = .idle
            }
        } else if detectedPhase == .idle && isTurnOver && age < 10 * 60 {
            detectedPhase = .waitingForInput
        }

        let effectiveCwd = detectedCwd ?? ""
        let projectName: String
        if !effectiveCwd.isEmpty {
            projectName = URL(fileURLWithPath: effectiveCwd).lastPathComponent
        } else {
            projectName = isCLI ? "AGY CLI" : "Antigravity"
        }

        let title = firstUserPrompt ?? projectName
        let convInfo = ConversationInfo(
            summary: title,
            lastMessage: waitingQuestion ?? lastMessage,
            lastMessageRole: lastMessageRole,
            lastToolName: lastToolName,
            firstUserMessage: firstUserPrompt,
            lastUserMessageDate: lastUserDate ?? mtime
        )

        return SessionState(
            sessionId: "agy-\(convId)",
            cwd: effectiveCwd,
            projectName: projectName,
            harness: .antigravity,
            sourceFilePath: transcriptPath,
            phase: detectedPhase,
            conversationInfo: convInfo,
            lastActivity: mtime,
            createdAt: lastUserDate ?? mtime
        )
    }

    private func queryAntigravityLatestStepStatus(dbPath: String) -> Int? {
        guard FileManager.default.fileExists(atPath: dbPath) else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db else {
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 100)

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT status FROM steps ORDER BY idx DESC LIMIT 1;", -1, &stmt, nil) == SQLITE_OK,
              let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW {
            return Int(sqlite3_column_int(stmt, 0))
        }
        return nil
    }

    private func cleanAntigravityUserPrompt(_ raw: String) -> String {
        var text = raw
        if let start = text.range(of: "<USER_REQUEST>"), let end = text.range(of: "</USER_REQUEST>") {
            text = String(text[start.upperBound..<end.lowerBound])
        }
        // Strip @[Quote] metadata lines if present
        if let metaStart = text.range(of: "<ADDITIONAL_METADATA>") {
            text = String(text[..<metaStart.lowerBound])
        }
        return collapseWhitespace(text)
    }

    private func extractWorkspacePath(fromAntigravityObj obj: [String: Any]) -> String? {
        // 1. Check tool_calls arguments for Path / Directory / cwd
        if let toolCalls = obj["tool_calls"] as? [[String: Any]] {
            for call in toolCalls {
                if let args = call["arguments"] as? [String: Any] {
                    for key in ["Path", "path", "TargetFile", "DirectoryPath", "SearchDirectory", "Cwd"] {
                        if let p = args[key] as? String, p.hasPrefix("/Users/") {
                            if let proj = inferProjectRoot(fromPath: p) {
                                return proj
                            }
                        }
                    }
                    if let cmd = args["CommandLine"] as? String {
                        if let proj = extractPathFromString(cmd) {
                            return proj
                        }
                    }
                }
            }
        }
        // 2. Check content for /Users/.../Documents/<project>
        if let content = obj["content"] as? String {
            if let proj = extractPathFromString(content) {
                return proj
            }
        }
        return nil
    }

    private func extractPathFromString(_ text: String) -> String? {
        let pattern = #"/Users/[A-Za-z0-9._-]+/(?:Documents|Projects|Code|Desktop|Workspace|dev|src)(?:/[A-Za-z0-9._-]+){1,3}"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        for match in matches {
            let candidate = ns.substring(with: match.range)
            if let proj = inferProjectRoot(fromPath: candidate) {
                return proj
            }
        }
        return nil
    }

    private func inferProjectRoot(fromPath path: String) -> String? {
        let cleaned = path.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r\"'`<>()[],:;"))
        if cleaned.contains("/.gemini/") || cleaned.contains("/.claude/") || cleaned.contains("/.codex/") {
            return nil
        }

        // Walk up if path points to a file instead of a directory
        var current = cleaned
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: current, isDirectory: &isDir) {
            if !isDir.boolValue {
                current = URL(fileURLWithPath: current).deletingLastPathComponent().path
            }
        }

        let comps = current.split(separator: "/").map(String.init)
        let candidate: String
        if comps.count >= 5 && comps[2] == "Documents" && (comps[3] == "python" || comps[3] == "cpp" || comps[3] == "web") {
            candidate = "/" + comps.prefix(5).joined(separator: "/")
        } else if comps.count >= 4 {
            candidate = "/" + comps.prefix(4).joined(separator: "/")
        } else {
            return nil
        }

        // Only accept real existing directories as project roots (filters out .html files & markdown artifacts)
        var candidateIsDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidate, isDirectory: &candidateIsDir),
              candidateIsDir.boolValue else {
            return nil
        }
        let name = URL(fileURLWithPath: candidate).lastPathComponent
        if name.contains(".") && !name.hasPrefix(".") {
            return nil
        }
        return candidate
    }

    private func formatAntigravityToolName(_ raw: String) -> String {
        let stripped = raw.replacingOccurrences(of: "default_api:", with: "")
        switch stripped {
        case "run_command": return "Bash"
        case "read_file", "view_file": return "Read"
        case "write_file", "write_to_file": return "Write"
        case "edit_file", "replace_file_content", "multi_replace_file_content": return "Edit"
        case "search_web": return "WebSearch"
        case "grep_search": return "Grep"
        case "find_by_name": return "Glob"
        default: return stripped
        }
    }

    private func summarizeToolArgs(_ args: [String: Any]?) -> String? {
        guard let args else { return nil }
        for key in ["toolSummary", "CommandLine", "Path", "TargetFile", "query", "Query", "Description"] {
            if let val = args[key] as? String, !val.isEmpty {
                let cleaned = collapseWhitespace(val)
                if key == "Path" || key == "TargetFile" {
                    return URL(fileURLWithPath: cleaned).lastPathComponent
                }
                return String(cleaned.prefix(80))
            }
        }
        return nil
    }

    // MARK: - 2. Codex Scanner

    private func scanCodex(now: Date) -> [SessionState] {
        let sessionsRoot = FileManager.default.homeDirectoryForCurrentUser.path + "/.codex/sessions"
        guard FileManager.default.fileExists(atPath: sessionsRoot) else { return [] }

        // Traverse newest YYYY / MM / DD directories only (fast even with 10,000+ historical files!)
        var recentFiles: [(path: String, mtime: Date)] = []

        let years = ((try? FileManager.default.contentsOfDirectory(atPath: sessionsRoot)) ?? [])
            .filter { $0.count == 4 && Int($0) != nil }
            .sorted(by: >)

        var inspectedDays = 0
        outer: for y in years.prefix(2) {
            let yPath = sessionsRoot + "/" + y
            let months = ((try? FileManager.default.contentsOfDirectory(atPath: yPath)) ?? [])
                .filter { $0.count == 2 && Int($0) != nil }
                .sorted(by: >)
            for m in months.prefix(3) {
                let mPath = yPath + "/" + m
                let days = ((try? FileManager.default.contentsOfDirectory(atPath: mPath)) ?? [])
                    .filter { $0.count == 2 && Int($0) != nil }
                    .sorted(by: >)
                for d in days {
                    let dPath = mPath + "/" + d
                    if let files = try? FileManager.default.contentsOfDirectory(atPath: dPath) {
                        for f in files where f.hasSuffix(".jsonl") {
                            let full = dPath + "/" + f
                            if let mtime = statMtime(full) {
                                recentFiles.append((full, mtime))
                            }
                        }
                    }
                    inspectedDays += 1
                    if inspectedDays >= 4 && !recentFiles.isEmpty {
                        break outer
                    }
                }
            }
        }

        recentFiles.sort { $0.mtime > $1.mtime }

        var results: [SessionState] = []
        let maxAge: TimeInterval = 72 * 3600
        for item in recentFiles.prefix(10) {
            if now.timeIntervalSince(item.mtime) > maxAge && results.count >= 2 { break }
            if let session = parseCodexSession(filePath: item.path, mtime: item.mtime, now: now) {
                results.append(session)
                if results.count >= 5 { break }
            }
        }
        return results
    }

    private func parseCodexSession(filePath: String, mtime: Date, now: Date) -> SessionState? {
        let headData = readHead(path: filePath, bytes: 32 * 1024)
        let tailData = readTail(path: filePath, bytes: 80 * 1024)
        guard let tailData else { return nil }

        var sessionId = URL(fileURLWithPath: filePath).deletingPathExtension().lastPathComponent
        var cwd = ""
        var firstUserPrompt: String?

        if let headData {
            let lines = headData.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
            for line in lines.prefix(30) {
                guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
                let type = obj["type"] as? String ?? ""
                let payload = obj["payload"] as? [String: Any] ?? [:]

                if type == "session_meta" {
                    if let id = (payload["session_id"] as? String) ?? (payload["id"] as? String), !id.isEmpty {
                        sessionId = id
                    }
                    if let c = payload["cwd"] as? String, !c.isEmpty {
                        cwd = c
                    }
                } else if firstUserPrompt == nil, type == "event_msg", payload["type"] as? String == "user_message" {
                    if let msg = payload["message"] as? String {
                        let clean = collapseWhitespace(msg)
                        if !clean.isEmpty { firstUserPrompt = String(clean.prefix(80)) }
                    }
                } else if firstUserPrompt == nil, type == "response_item", payload["role"] as? String == "user" {
                    if let text = extractCodexContentText(payload["content"]) {
                        let clean = collapseWhitespace(text)
                        if !clean.isEmpty && !clean.hasPrefix("# AGENTS.md") && !clean.hasPrefix("<environment_context>") {
                            firstUserPrompt = String(clean.prefix(80))
                        }
                    }
                }
            }
        }

        // Parse tail in reverse for exact lifecycle phase
        let tailLines = tailData.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
        var phase: SessionPhase = .idle
        var foundLifecycle = false
        var lastMessage: String?
        var lastMessageRole: String?
        var lastToolName: String?

        for line in tailLines.reversed() {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let type = obj["type"] as? String else { continue }
            let payload = obj["payload"] as? [String: Any] ?? [:]

            if type == "event_msg", let evType = payload["type"] as? String {
                if !foundLifecycle {
                    switch evType {
                    case "task_started":
                        phase = .processing
                        foundLifecycle = true
                    case "task_complete":
                        phase = .waitingForInput
                        foundLifecycle = true
                        if lastMessage == nil, let msg = payload["last_agent_message"] as? String {
                            let clean = collapseWhitespace(msg)
                            if !clean.isEmpty {
                                lastMessageRole = "assistant"
                                lastMessage = String(clean.prefix(110))
                            }
                        }
                    case "turn_aborted":
                        phase = .idle
                        foundLifecycle = true
                    default:
                        break
                    }
                }
                if lastMessage == nil, evType == "agent_message", let msg = payload["message"] as? String {
                    let clean = collapseWhitespace(msg)
                    if !clean.isEmpty {
                        lastMessageRole = "assistant"
                        lastMessage = String(clean.prefix(110))
                    }
                }
            } else if type == "response_item" {
                let itemType = payload["type"] as? String ?? ""
                if lastToolName == nil, (itemType == "function_call" || itemType == "custom_tool_call"),
                   let name = payload["name"] as? String {
                    lastToolName = name
                    if lastMessage == nil {
                        lastMessageRole = "tool"
                        if let rawArgs = payload["arguments"] as? String,
                           let argData = rawArgs.data(using: .utf8),
                           let argDict = try? JSONSerialization.jsonObject(with: argData) as? [String: Any] {
                            lastMessage = summarizeCodexToolArgs(argDict)
                        } else if let input = payload["input"] as? String {
                            lastMessage = String(collapseWhitespace(input).prefix(80))
                        }
                    }
                } else if lastMessage == nil, itemType == "message", payload["role"] as? String == "assistant" {
                    if let text = extractCodexContentText(payload["content"]) {
                        let clean = collapseWhitespace(text)
                        if !clean.isEmpty {
                            lastMessageRole = "assistant"
                            lastMessage = String(clean.prefix(110))
                        }
                    }
                }
            }

            if foundLifecycle && lastMessage != nil {
                break
            }
        }

        let age = now.timeIntervalSince(mtime)
        if phase == .processing && age > 90 {
            phase = age < 20 * 60 ? .waitingForInput : .idle
        } else if phase == .waitingForInput && age > 30 * 60 {
            phase = .idle
        }

        let projectName = cwd.isEmpty ? "Codex" : URL(fileURLWithPath: cwd).lastPathComponent
        let convInfo = ConversationInfo(
            summary: firstUserPrompt ?? projectName,
            lastMessage: lastMessage,
            lastMessageRole: lastMessageRole,
            lastToolName: lastToolName,
            firstUserMessage: firstUserPrompt,
            lastUserMessageDate: mtime
        )

        return SessionState(
            sessionId: "codex-\(sessionId)",
            cwd: cwd,
            projectName: projectName,
            harness: .codex,
            sourceFilePath: filePath,
            phase: phase,
            conversationInfo: convInfo,
            lastActivity: mtime,
            createdAt: mtime
        )
    }

    private func extractCodexContentText(_ raw: Any?) -> String? {
        if let str = raw as? String { return str }
        if let arr = raw as? [[String: Any]] {
            let parts = arr.compactMap { ($0["text"] as? String) ?? ($0["input_text"] as? String) ?? ($0["output_text"] as? String) }
            return parts.isEmpty ? nil : parts.joined(separator: " ")
        }
        return nil
    }

    private func summarizeCodexToolArgs(_ args: [String: Any]) -> String? {
        for key in ["cmd", "command", "path", "file_path", "query", "pattern"] {
            if let v = args[key] as? String, !v.isEmpty {
                return String(collapseWhitespace(v).prefix(80))
            }
            if let arr = args[key] as? [String], !arr.isEmpty {
                return String(arr.joined(separator: " ").prefix(80))
            }
        }
        return nil
    }

    // MARK: - 3. Claude Code Passive Fallback (catches already-running CC terminals)

    private func scanClaudeCodePassive(now: Date) -> [SessionState] {
        let projectsDir = ClaudePaths.projectsDir.path
        guard let projectFolders = try? FileManager.default.contentsOfDirectory(atPath: projectsDir) else {
            return []
        }

        var files: [(path: String, sessionId: String, folderName: String, mtime: Date)] = []
        for folder in projectFolders {
            let folderPath = projectsDir + "/" + folder
            guard let items = try? FileManager.default.contentsOfDirectory(atPath: folderPath) else { continue }
            for file in items where file.hasSuffix(".jsonl") && !file.hasPrefix("agent-") {
                let full = folderPath + "/" + file
                if let mtime = statMtime(full), now.timeIntervalSince(mtime) < 12 * 3600 {
                    let sid = String(file.dropLast(6))
                    files.append((full, sid, folder, mtime))
                }
            }
        }

        files.sort { $0.mtime > $1.mtime }

        var results: [SessionState] = []
        for item in files.prefix(6) {
            if let session = parseClaudePassiveSession(
                sessionId: item.sessionId,
                filePath: item.path,
                encodedFolder: item.folderName,
                mtime: item.mtime,
                now: now
            ) {
                results.append(session)
            }
        }
        return results
    }

    private func parseClaudePassiveSession(
        sessionId: String,
        filePath: String,
        encodedFolder: String,
        mtime: Date,
        now: Date
    ) -> SessionState? {
        let headData = readHead(path: filePath, bytes: 32 * 1024)
        let tailData = readTail(path: filePath, bytes: 80 * 1024)
        guard let tailData else { return nil }

        var cwd = decodeClaudeProjectFolder(encodedFolder)
        var firstUserPrompt: String?

        if let headData {
            let lines = headData.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
            for line in lines.prefix(40) {
                guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
                if let c = obj["cwd"] as? String, !c.isEmpty {
                    cwd = c
                }
                if firstUserPrompt == nil, obj["type"] as? String == "user",
                   let msg = obj["message"] as? [String: Any],
                   let text = extractClaudeMessageText(msg["content"]) {
                    let clean = collapseWhitespace(text)
                    if !clean.isEmpty && !clean.hasPrefix("<local-command") && !clean.hasPrefix("<command-name>") {
                        firstUserPrompt = String(clean.prefix(80))
                    }
                }
            }
        }

        let tailLines = tailData.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
        var lastMessage: String?
        var lastMessageRole: String?
        var lastToolName: String?
        var lastEventType: String?
        var sawToolUseWithoutResult = false

        for line in tailLines.reversed() {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let type = obj["type"] as? String else { continue }
            if let c = obj["cwd"] as? String, !c.isEmpty, cwd.isEmpty {
                cwd = c
            }

            if lastEventType == nil, (type == "assistant" || type == "user" || type == "api-request") {
                lastEventType = type
            }

            if type == "assistant", let msg = obj["message"] as? [String: Any] {
                if let blocks = msg["content"] as? [[String: Any]] {
                    for b in blocks.reversed() {
                        let bType = b["type"] as? String ?? ""
                        if bType == "tool_use" {
                            if lastToolName == nil {
                                lastToolName = b["name"] as? String
                                if lastMessage == nil {
                                    lastMessageRole = "tool"
                                    lastMessage = summarizeToolArgs(b["input"] as? [String: Any])
                                }
                            }
                            if lastEventType == "assistant" {
                                sawToolUseWithoutResult = true
                            }
                        } else if bType == "text", lastMessage == nil, let t = b["text"] as? String {
                            let clean = collapseWhitespace(t)
                            if !clean.isEmpty {
                                lastMessageRole = "assistant"
                                lastMessage = String(clean.prefix(110))
                            }
                        }
                    }
                } else if lastMessage == nil, let t = extractClaudeMessageText(msg["content"]) {
                    let clean = collapseWhitespace(t)
                    if !clean.isEmpty {
                        lastMessageRole = "assistant"
                        lastMessage = String(clean.prefix(110))
                    }
                }
            } else if type == "user", lastMessage == nil, let msg = obj["message"] as? [String: Any],
                      let t = extractClaudeMessageText(msg["content"]) {
                let clean = collapseWhitespace(t)
                if !clean.isEmpty {
                    lastMessageRole = "user"
                    lastMessage = String(clean.prefix(110))
                }
            }

            if lastMessage != nil && lastEventType != nil {
                break
            }
        }

        let age = now.timeIntervalSince(mtime)
        let phase: SessionPhase
        if age < 35 && (lastEventType == "api-request" || lastEventType == "user" || sawToolUseWithoutResult) {
            phase = .processing
        } else if age < 20 * 60 {
            phase = .waitingForInput
        } else {
            phase = .idle
        }

        let projectName = cwd.isEmpty ? "Claude Code" : URL(fileURLWithPath: cwd).lastPathComponent
        let convInfo = ConversationInfo(
            summary: firstUserPrompt ?? projectName,
            lastMessage: lastMessage,
            lastMessageRole: lastMessageRole,
            lastToolName: lastToolName,
            firstUserMessage: firstUserPrompt,
            lastUserMessageDate: mtime
        )

        return SessionState(
            sessionId: sessionId,
            cwd: cwd,
            projectName: projectName,
            harness: .claudeCode,
            sourceFilePath: filePath,
            phase: phase,
            conversationInfo: convInfo,
            lastActivity: mtime,
            createdAt: mtime
        )
    }

    private func decodeClaudeProjectFolder(_ encoded: String) -> String {
        // e.g. "-Users-alice-Documents-my-project" -> best effort path
        guard encoded.hasPrefix("-") else { return encoded }
        let candidate = "/" + encoded.dropFirst().replacingOccurrences(of: "-", with: "/")
        if FileManager.default.fileExists(atPath: candidate) {
            return candidate
        }
        return encoded.split(separator: "-").last.map(String.init) ?? encoded
    }

    private func extractClaudeMessageText(_ raw: Any?) -> String? {
        if let str = raw as? String { return str }
        if let arr = raw as? [[String: Any]] {
            let texts = arr.compactMap { ($0["type"] as? String == "text") ? ($0["text"] as? String) : nil }
            return texts.isEmpty ? nil : texts.joined(separator: " ")
        }
        return nil
    }

    // MARK: - Full Chat History Loaders for Dynamic Island ChatView

    func loadChatHistory(for session: SessionState) -> [ChatHistoryItem] {
        guard let filePath = session.sourceFilePath else { return [] }
        switch session.harness {
        case .antigravity:
            return parseAntigravityChatHistory(filePath: filePath)
        case .codex:
            return parseCodexChatHistory(filePath: filePath)
        case .claudeCode:
            return []
        }
    }

    private func parseAntigravityChatHistory(filePath: String) -> [ChatHistoryItem] {
        guard let data = readTail(path: filePath, bytes: 400 * 1024) else { return [] }
        let lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
        var items: [ChatHistoryItem] = []

        for (idx, line) in lines.enumerated() {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let type = obj["type"] as? String else { continue }
            let ts = (obj["created_at"] as? String).flatMap(parseISO8601) ?? Date()

            if type == "USER_INPUT", let content = obj["content"] as? String {
                let clean = cleanAntigravityUserPrompt(content)
                if !clean.isEmpty {
                    items.append(ChatHistoryItem(id: "agy-u-\(idx)", type: .user(clean), timestamp: ts))
                }
            } else if type == "PLANNER_RESPONSE" {
                if let content = obj["content"] as? String {
                    let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        items.append(ChatHistoryItem(id: "agy-a-\(idx)", type: .assistant(trimmed), timestamp: ts))
                    }
                }
                if let calls = obj["tool_calls"] as? [[String: Any]] {
                    for (cIdx, call) in calls.enumerated() {
                        let name = formatAntigravityToolName((call["name"] as? String) ?? "Tool")
                        let summary = summarizeToolArgs(call["arguments"] as? [String: Any]) ?? ""
                        let toolItem = ToolCallItem(
                            name: name,
                            input: summary.isEmpty ? [:] : ["command": summary],
                            status: .success,
                            result: nil,
                            structuredResult: nil,
                            subagentTools: []
                        )
                        items.append(ChatHistoryItem(id: "agy-t-\(idx)-\(cIdx)", type: .toolCall(toolItem), timestamp: ts))
                    }
                }
            }
        }
        return Array(items.suffix(60))
    }

    private func parseCodexChatHistory(filePath: String) -> [ChatHistoryItem] {
        guard let data = readTail(path: filePath, bytes: 400 * 1024) else { return [] }
        let lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
        var items: [ChatHistoryItem] = []

        for (idx, line) in lines.enumerated() {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let type = obj["type"] as? String else { continue }
            let payload = obj["payload"] as? [String: Any] ?? [:]
            let ts = (obj["timestamp"] as? String).flatMap(parseISO8601) ?? Date()

            if type == "event_msg", let evType = payload["type"] as? String {
                if evType == "user_message", let msg = payload["message"] as? String {
                    let clean = msg.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty {
                        items.append(ChatHistoryItem(id: "cx-u-\(idx)", type: .user(clean), timestamp: ts))
                    }
                } else if evType == "task_complete", let msg = payload["last_agent_message"] as? String {
                    let clean = msg.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty {
                        items.append(ChatHistoryItem(id: "cx-a-\(idx)", type: .assistant(clean), timestamp: ts))
                    }
                }
            } else if type == "response_item" {
                let itemType = payload["type"] as? String ?? ""
                if (itemType == "function_call" || itemType == "custom_tool_call"), let name = payload["name"] as? String {
                    var summary = ""
                    if let rawArgs = payload["arguments"] as? String,
                       let argData = rawArgs.data(using: .utf8),
                       let argDict = try? JSONSerialization.jsonObject(with: argData) as? [String: Any] {
                        summary = summarizeCodexToolArgs(argDict) ?? ""
                    }
                    let toolItem = ToolCallItem(
                        name: name,
                        input: summary.isEmpty ? [:] : ["command": summary],
                        status: .success,
                        result: nil,
                        structuredResult: nil,
                        subagentTools: []
                    )
                    items.append(ChatHistoryItem(id: "cx-t-\(idx)", type: .toolCall(toolItem), timestamp: ts))
                } else if itemType == "message", payload["role"] as? String == "assistant",
                          let text = extractCodexContentText(payload["content"]) {
                    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty {
                        items.append(ChatHistoryItem(id: "cx-m-\(idx)", type: .assistant(clean), timestamp: ts))
                    }
                }
            }
        }
        return Array(items.suffix(60))
    }

    // MARK: - 1-Click Focus Host App

    @MainActor
    func focusApp(for session: SessionState) {
        let running = NSWorkspace.shared.runningApplications
        switch session.harness {
        case .antigravity:
            if let app = running.first(where: {
                ($0.localizedName?.localizedCaseInsensitiveContains("Antigravity") == true) ||
                ($0.bundleIdentifier?.localizedCaseInsensitiveContains("antigravity") == true)
            }) {
                app.activate(options: [.activateAllWindows])
                return
            }
            if !session.cwd.isEmpty {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: session.cwd)
            }

        case .codex, .claudeCode:
            let preferredNames = ["Ghostty", "iTerm2", "Warp", "WezTerm", "kitty", "Alacritty", "Codex", "Terminal", "Cursor", "Code"]
            for name in preferredNames {
                if let app = running.first(where: { $0.localizedName == name }) {
                    app.activate(options: [.activateAllWindows])
                    return
                }
            }
            if !session.cwd.isEmpty {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: session.cwd)
            }
        }
    }

    // MARK: - Fast File Utilities

    private func statMtime(_ path: String) -> Date? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        let sec = TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000
        return Date(timeIntervalSince1970: sec)
    }

    private func readHead(path: String, bytes: Int) -> Data? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: bytes)
    }

    private func readTail(path: String, bytes: Int) -> Data? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd() else { return nil }
        let start = end > UInt64(bytes) ? end - UInt64(bytes) : 0
        guard (try? handle.seek(toOffset: start)) != nil else { return nil }
        return try? handle.readToEnd()
    }

    private func collapseWhitespace(_ raw: String) -> String {
        raw.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private func parseISO8601(_ str: String) -> Date? {
        let f1 = ISO8601DateFormatter()
        f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f1.date(from: str) { return d }
        let f2 = ISO8601DateFormatter()
        f2.formatOptions = [.withInternetDateTime]
        return f2.date(from: str)
    }
}
