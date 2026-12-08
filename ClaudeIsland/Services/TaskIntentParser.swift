//
//  TaskIntentParser.swift
//  VibeNotchMulti
//
//  Lightweight, zero-latency intent parser for silky serial/parallel task creation:
//  - Splits natural chains ("A，然后B，然后C", "A -> B -> C") into main task + serial steps
//  - Splits parallel expressions ("主任务：A + B", "A，同时B", "A || B") into parallel steps
//  - Detects serial vs parallel cues live while typing inside a task thread
//

import Foundation

struct ParsedSubstepDraft: Equatable {
    let title: String
    let relation: StepRelation
}

struct ParsedTaskPlan: Equatable {
    let mainTitle: String
    let steps: [ParsedSubstepDraft]
    let primaryKind: StepRelation
    /// True when explicit workflow symbols (`->`, `→`, `=>`, `||`, `Parent: A + B`) were typed;
    /// false when soft natural-language conjunctions (`，然后`, `，同时`) were detected (offered as 1-click suggestion, never forced on plain Enter).
    let isExplicitSyntax: Bool

    init(
        mainTitle: String,
        steps: [ParsedSubstepDraft],
        primaryKind: StepRelation,
        isExplicitSyntax: Bool = true
    ) {
        self.mainTitle = mainTitle
        self.steps = steps
        self.primaryKind = primaryKind
        self.isExplicitSyntax = isExplicitSyntax
    }

    var isMultiStep: Bool { !steps.isEmpty }
    var totalCount: Int { 1 + steps.count }
}

struct ParsedChildPlan: Equatable {
    let steps: [ParsedSubstepDraft]
    let detectedRelation: StepRelation?
    let isExplicitSyntax: Bool

    init(steps: [ParsedSubstepDraft], detectedRelation: StepRelation?, isExplicitSyntax: Bool = false) {
        self.steps = steps
        self.detectedRelation = detectedRelation
        self.isExplicitSyntax = isExplicitSyntax
    }

    var isMultiStep: Bool { steps.count > 1 }
}

enum TaskIntentParser {
    // Explicit arrow/chain delimiters (unambiguous user intent -> auto-splits cleanly)
    private static let explicitSerialRegex = try! NSRegularExpression(
        pattern: #"\s*(?:->|→|=>)\s*"#,
        options: []
    )

    // Combined serial regex (explicit arrows OR comma/semicolon-separated Chinese serial connectors)
    private static let serialSplitRegex = try! NSRegularExpression(
        pattern: #"(?:\s*(?:->|→|=>)\s*|[，,；;]\s*(?:然后再|然后|接着再|接着|之后再|完成后再|完成后|下一步|再接着)\s*)"#,
        options: []
    )

    // Explicit parallel operator: "||"
    private static let explicitParallelRegex = try! NSRegularExpression(
        pattern: #"\s*\|\|\s*"#,
        options: []
    )

    // Parallel splitters: "||", spaced " + " (never matches "Foo+Bar" or "C++"), spaced " & ", or punctuated Chinese parallel conjunctions
    private static let parallelSplitRegex = try! NSRegularExpression(
        pattern: #"(?:\s*\|\|\s*|\s+\+\s+|\s+&\s+|[，,；;]\s*(?:同时|并行|同步)\s*)"#,
        options: []
    )

    // Leading shorthand markers to strip from single-step child titles
    private static let serialLeadingPrefixes = ["->", "→", "=>", ">"]
    private static let parallelLeadingPrefixes = ["||", "∥", "+ ", "& "]

    /// Parses text entered in the main Quick-Add composer (or an existing main task title)
    /// into a structured main task + serial/parallel steps when clear connectors are present.
    static func parseMainInput(_ raw: String) -> ParsedTaskPlan? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        // Preserve leading @Project shorthand outside parsing (handled by TodoStore.add)
        if text.hasPrefix("@") {
            let parts = text.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            if parts.count == 2 {
                text = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        // 1. Check "Parent：item1 + item2" / "Parent: item1 || item2" parallel breakdown
        if let parentSplit = parseParentWithParallelChildren(text) {
            return parentSplit
        }

        let hasExplicitSerial = hasRegexMatch(text, using: explicitSerialRegex)
        let hasExplicitParallel = hasRegexMatch(text, using: explicitParallelRegex)

        // 2. Check serial stages first (each stage may itself contain parallel items)
        let serialStages = split(text, using: serialSplitRegex)
        if serialStages.count >= 2 {
            var mainTitle = ""
            var steps: [ParsedSubstepDraft] = []

            for (idx, stage) in serialStages.enumerated() {
                let parallelParts = split(stage, using: parallelSplitRegex)
                if idx == 0 {
                    mainTitle = parallelParts[0]
                    if parallelParts.count > 1 {
                        for p in parallelParts.dropFirst() {
                            steps.append(ParsedSubstepDraft(title: p, relation: .parallel))
                        }
                    }
                } else {
                    steps.append(ParsedSubstepDraft(title: parallelParts[0], relation: .serial))
                    if parallelParts.count > 1 {
                        for p in parallelParts.dropFirst() {
                            steps.append(ParsedSubstepDraft(title: p, relation: .parallel))
                        }
                    }
                }
            }

            if !mainTitle.isEmpty && !steps.isEmpty {
                return ParsedTaskPlan(
                    mainTitle: mainTitle,
                    steps: steps,
                    primaryKind: .serial,
                    isExplicitSyntax: hasExplicitSerial
                )
            }
        }

        // 3. Check pure parallel split ("A + B", "A，同时B", "A || B")
        let parallelParts = split(text, using: parallelSplitRegex)
        if parallelParts.count >= 2 {
            let mainTitle = parallelParts[0]
            let steps = parallelParts.dropFirst().map {
                ParsedSubstepDraft(title: $0, relation: .parallel)
            }
            return ParsedTaskPlan(
                mainTitle: mainTitle,
                steps: steps,
                primaryKind: .parallel,
                isExplicitSyntax: hasExplicitParallel
            )
        }

        return nil
    }

    /// Parses live input inside a main task's child-step composer.
    /// Supports both multi-step splits ("A + B", "A -> B") and leading shorthand detection.
    static func parseChildInput(_ raw: String, fallbackRelation: StepRelation) -> ParsedChildPlan {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ParsedChildPlan(steps: [], detectedRelation: nil, isExplicitSyntax: false)
        }

        let hasExplicitSerial = hasRegexMatch(trimmed, using: explicitSerialRegex)
        let hasExplicitParallel = hasRegexMatch(trimmed, using: explicitParallelRegex)

        // Multi-step serial chain inside child composer
        let serialStages = split(trimmed, using: serialSplitRegex)
        if serialStages.count >= 2 {
            var steps: [ParsedSubstepDraft] = []
            for (idx, stage) in serialStages.enumerated() {
                let parallelParts = split(stage, using: parallelSplitRegex)
                let firstRelation: StepRelation = (idx == 0) ? fallbackRelation : .serial
                steps.append(ParsedSubstepDraft(title: stripLeadingMarker(parallelParts[0]), relation: firstRelation))
                for p in parallelParts.dropFirst() {
                    steps.append(ParsedSubstepDraft(title: stripLeadingMarker(p), relation: .parallel))
                }
            }
            return ParsedChildPlan(
                steps: steps,
                detectedRelation: .serial,
                isExplicitSyntax: hasExplicitSerial
            )
        }

        // Multi-step parallel batch inside child composer
        let parallelParts = split(trimmed, using: parallelSplitRegex)
        if parallelParts.count >= 2 {
            let steps = parallelParts.map {
                ParsedSubstepDraft(title: stripLeadingMarker($0), relation: .parallel)
            }
            return ParsedChildPlan(
                steps: steps,
                detectedRelation: .parallel,
                isExplicitSyntax: hasExplicitParallel
            )
        }

        // Single step: detect intent ONLY from explicit leading shorthand markers (`->`, `||`, etc.)
        let detected = detectSingleStepIntent(trimmed)
        let cleaned = stripLeadingMarker(trimmed)
        let finalTitle = cleaned.isEmpty ? trimmed : cleaned
        return ParsedChildPlan(
            steps: [ParsedSubstepDraft(title: finalTitle, relation: detected ?? fallbackRelation)],
            detectedRelation: detected,
            isExplicitSyntax: detected != nil
        )
    }

    /// Lightweight live intent detector for single-step child typing:
    /// Only triggers on explicit leading prefixes (`->`, `→`, `||`, `∥`) so normal Chinese prose never flips mode mid-sentence!
    static func detectSingleStepIntent(_ raw: String) -> StepRelation? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        for prefix in parallelLeadingPrefixes where trimmed.hasPrefix(prefix) {
            return .parallel
        }
        for prefix in serialLeadingPrefixes where trimmed.hasPrefix(prefix) {
            return .serial
        }
        return nil
    }

    // MARK: - Helpers

    private static func hasRegexMatch(_ text: String, using regex: NSRegularExpression) -> Bool {
        let ns = text as NSString
        return regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)) != nil
    }

    private static func parseParentWithParallelChildren(_ text: String) -> ParsedTaskPlan? {
        // Match first ":" or "：" separating a parent title from parallel subtasks
        guard let colonRange = text.rangeOfCharacter(from: CharacterSet(charactersIn: ":：")) else {
            return nil
        }
        let parent = cleanSegment(String(text[..<colonRange.lowerBound]))
        let rhs = String(text[colonRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard parent.count >= 2, !rhs.isEmpty else { return nil }

        // Require explicit parallel delimiter on RHS so normal descriptions like "主题：方案A/方案B" don't false-trigger
        let rhsParts = split(rhs, using: parallelSplitRegex)
        guard rhsParts.count >= 2 else { return nil }

        let steps = rhsParts.map { ParsedSubstepDraft(title: $0, relation: .parallel) }
        return ParsedTaskPlan(mainTitle: parent, steps: steps, primaryKind: .parallel, isExplicitSyntax: true)
    }

    private static func split(_ text: String, using regex: NSRegularExpression) -> [String] {
        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        let matches = regex.matches(in: text, options: [], range: fullRange)
        guard !matches.isEmpty else { return [cleanSegment(text)].filter { !$0.isEmpty } }

        var results: [String] = []
        var cursor = 0
        for m in matches {
            if m.range.location > cursor {
                let seg = ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
                let cleaned = cleanSegment(seg)
                if !cleaned.isEmpty {
                    results.append(cleaned)
                }
            }
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length {
            let tail = ns.substring(from: cursor)
            let cleaned = cleanSegment(tail)
            if !cleaned.isEmpty {
                results.append(cleaned)
            }
        }
        return results
    }

    private static func cleanSegment(_ seg: String) -> String {
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,；;、。"))
        return seg.trimmingCharacters(in: trimSet)
    }

    private static func stripLeadingMarker(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in serialLeadingPrefixes + parallelLeadingPrefixes {
            if trimmed.hasPrefix(prefix) {
                let rest = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !rest.isEmpty {
                    return rest
                }
            }
        }
        return trimmed
    }
}
