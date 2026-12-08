//
//  TodoItem.swift
//  VibeNotchMulti
//
//  Task threads with serial ("下一个任务") and parallel steps linked to projects & AI harnesses
//

import Foundation

enum StepRelation: String, Codable, CaseIterable, Sendable {
    case serial    // ↳ 主任务的下一个任务（串行接力，主任务完成后自动接上）
    case parallel  // ∥ 与当前主任务并行推进的任务

    var symbol: String {
        switch self {
        case .serial: return "↳"
        case .parallel: return "∥"
        }
    }

    var label: String {
        switch self {
        case .serial: return "串行"
        case .parallel: return "并行"
        }
    }
}

struct PersonalSubtask: Codable, Identifiable, Equatable, Sendable {
    static let maxIndentLevel = 6

    let id: String
    var title: String
    var notes: String
    var isCompleted: Bool
    var harness: AgentHarness?
    var relation: StepRelation
    /// `0` = 主任务 under this 标题 (no 串/并行 tag); `1...maxIndentLevel` = 自动缩进的小任务 / 子任务 (with ∥并行 / ↳串行)
    var indentLevel: Int
    var reminderAt: Date?
    var reminderFired: Bool

    var isIndentedSubtask: Bool {
        indentLevel >= 1
    }

    enum CodingKeys: String, CodingKey {
        case id, title, notes, isCompleted, harness, relation, indentLevel
        case reminderAt, reminderFired
    }

    init(
        id: String = UUID().uuidString,
        title: String,
        notes: String = "",
        isCompleted: Bool = false,
        harness: AgentHarness? = nil,
        relation: StepRelation = .serial,
        indentLevel: Int? = nil,
        reminderAt: Date? = nil,
        reminderFired: Bool = false
    ) {
        self.id = id
        self.title = title
        self.notes = notes
        self.isCompleted = isCompleted
        self.harness = harness
        self.relation = relation
        self.indentLevel = max(0, min(indentLevel ?? (relation == .serial ? 1 : 0), Self.maxIndentLevel))
        self.reminderAt = reminderAt
        self.reminderFired = reminderFired
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.title = try c.decode(String.self, forKey: .title)
        self.notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        self.isCompleted = try c.decodeIfPresent(Bool.self, forKey: .isCompleted) ?? false
        self.harness = try c.decodeIfPresent(AgentHarness.self, forKey: .harness)
        self.relation = try c.decodeIfPresent(StepRelation.self, forKey: .relation) ?? .serial
        let defaultLevel = self.relation == .serial ? 1 : 0
        self.indentLevel = max(0, min(try c.decodeIfPresent(Int.self, forKey: .indentLevel) ?? defaultLevel, Self.maxIndentLevel))
        self.reminderAt = try c.decodeIfPresent(Date.self, forKey: .reminderAt)
        self.reminderFired = try c.decodeIfPresent(Bool.self, forKey: .reminderFired) ?? false
    }
}

private struct LegacySubtaskProbe: Decodable {
    let id: String
    let title: String
    let notes: String?
    let isCompleted: Bool?
    let harness: AgentHarness?
    let relation: StepRelation?
    let indentLevel: Int?
    let reminderAt: Date?
    let reminderFired: Bool?
}

struct PersonalTodoItem: Codable, Identifiable, Equatable, Sendable {
    let id: String
    var projectName: String
    var projectPath: String?
    var title: String
    var notes: String
    var sourceHarness: AgentHarness?
    var isPinned: Bool
    var isCompleted: Bool
    var subtasks: [PersonalSubtask]
    let createdAt: Date
    var completedAt: Date?
    var reminderAt: Date?
    var reminderFired: Bool

    enum CodingKeys: String, CodingKey {
        case id, projectName, projectPath, title, notes, sourceHarness
        case isPinned, isCompleted, subtasks, createdAt, completedAt
        case reminderAt, reminderFired
    }

    init(
        id: String = UUID().uuidString,
        projectName: String,
        projectPath: String? = nil,
        title: String,
        notes: String = "",
        sourceHarness: AgentHarness? = nil,
        isPinned: Bool = false,
        isCompleted: Bool = false,
        subtasks: [PersonalSubtask] = [],
        createdAt: Date = Date(),
        completedAt: Date? = nil,
        reminderAt: Date? = nil,
        reminderFired: Bool = false
    ) {
        self.id = id
        self.projectName = projectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "全局计划" : projectName
        self.projectPath = projectPath
        self.title = title
        self.notes = notes
        self.sourceHarness = sourceHarness
        self.isPinned = isPinned
        self.isCompleted = isCompleted
        self.subtasks = subtasks
        self.createdAt = createdAt
        self.completedAt = completedAt
        self.reminderAt = reminderAt
        self.reminderFired = reminderFired
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.projectName = try c.decode(String.self, forKey: .projectName)
        self.projectPath = try c.decodeIfPresent(String.self, forKey: .projectPath)
        self.title = try c.decode(String.self, forKey: .title)
        self.notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        self.sourceHarness = try c.decodeIfPresent(AgentHarness.self, forKey: .sourceHarness)
        self.isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        self.isCompleted = try c.decodeIfPresent(Bool.self, forKey: .isCompleted) ?? false
        if let probes = try c.decodeIfPresent([LegacySubtaskProbe].self, forKey: .subtasks) {
            var serialLevel = 0
            self.subtasks = probes.map { p in
                let rel = p.relation ?? .serial
                let level: Int
                if let explicit = p.indentLevel {
                    level = max(0, min(explicit, PersonalSubtask.maxIndentLevel))
                    serialLevel = level
                } else {
                    if rel == .serial {
                        serialLevel = min(serialLevel + 1, PersonalSubtask.maxIndentLevel)
                    }
                    level = serialLevel
                }
                return PersonalSubtask(
                    id: p.id,
                    title: p.title,
                    notes: p.notes ?? "",
                    isCompleted: p.isCompleted ?? false,
                    harness: p.harness,
                    relation: rel,
                    indentLevel: level,
                    reminderAt: p.reminderAt,
                    reminderFired: p.reminderFired ?? false
                )
            }
        } else {
            self.subtasks = []
        }
        self.createdAt = try c.decode(Date.self, forKey: .createdAt)
        self.completedAt = try c.decodeIfPresent(Date.self, forKey: .completedAt)
        self.reminderAt = try c.decodeIfPresent(Date.self, forKey: .reminderAt)
        self.reminderFired = try c.decodeIfPresent(Bool.self, forKey: .reminderFired) ?? false
    }

    var completedSubtaskCount: Int {
        subtasks.filter(\.isCompleted).count
    }

    var hasNextSerialStep: Bool {
        subtasks.contains { !$0.isCompleted }
    }
}
