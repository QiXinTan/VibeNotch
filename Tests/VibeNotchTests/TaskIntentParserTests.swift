import Testing
@testable import VibeNotch

@Suite("TaskIntentParser Splitting & Prose Safety")
struct TaskIntentParserTests {
    @Test("Splits explicit serial, parallel, colon-parent, and @Project inputs")
    func explicitSerialAndParallelSplits() throws {
        let serialPlan = try #require(TaskIntentParser.parseMainInput("写接口 -> 补单测 -> 提 PR"))
        #expect(serialPlan.isExplicitSyntax)
        #expect(serialPlan.primaryKind == .serial)
        #expect(serialPlan.mainTitle == "写接口")
        #expect(serialPlan.steps.map(\.title) == ["补单测", "提 PR"])

        let parallelPlan = try #require(TaskIntentParser.parseMainInput("前端样式 || 后端接口 || 数据库迁移"))
        #expect(parallelPlan.isExplicitSyntax)
        #expect(parallelPlan.primaryKind == .parallel)
        #expect(parallelPlan.mainTitle == "前端样式")
        #expect(parallelPlan.steps.map(\.title) == ["后端接口", "数据库迁移"])

        let colonParent = try #require(TaskIntentParser.parseMainInput("发布准备：更新文档 + 跑回归测试"))
        #expect(colonParent.isExplicitSyntax)
        #expect(colonParent.mainTitle == "发布准备")
        #expect(colonParent.steps.map(\.title) == ["更新文档", "跑回归测试"])

        let atProject = try #require(TaskIntentParser.parseMainInput("@VibeNotch 设计 -> 实现"))
        #expect(atProject.mainTitle == "设计")
        #expect(atProject.steps.map(\.title) == ["实现"])
    }

    @Test("Distinguishes soft natural language and never false-splits ordinary prose")
    func softNaturalLanguageAndOrdinaryProseSafety() throws {
        let softPlan = try #require(TaskIntentParser.parseMainInput("整理需求，然后写方案"))
        #expect(!softPlan.isExplicitSyntax)
        #expect(softPlan.mainTitle == "整理需求")
        #expect(softPlan.steps.map(\.title) == ["写方案"])

        #expect(TaskIntentParser.parseMainInput("修复 C++ 编译告警") == nil)
        #expect(TaskIntentParser.parseMainInput("评估 Foo+Bar 兼容方案") == nil)
        #expect(TaskIntentParser.parseMainInput("整理一份周报") == nil)
        #expect(TaskIntentParser.parseMainInput("主题：方案A/方案B") == nil)
    }

    @Test("Detects explicit leading markers in child inputs without mutating plain prose")
    func childInputAndLeadingMarkerDetection() {
        let serialChild = TaskIntentParser.parseChildInput("-> 部署预发", fallbackRelation: .parallel)
        #expect(serialChild.detectedRelation == .serial)
        #expect(serialChild.isExplicitSyntax)
        #expect(serialChild.steps.map(\.title) == ["部署预发"])

        let parallelChild = TaskIntentParser.parseChildInput("|| 检查日志", fallbackRelation: .serial)
        #expect(parallelChild.detectedRelation == .parallel)
        #expect(parallelChild.steps.map(\.title) == ["检查日志"])

        let plainChild = TaskIntentParser.parseChildInput("普通的一行子任务", fallbackRelation: .serial)
        #expect(plainChild.detectedRelation == nil)
        #expect(!plainChild.isExplicitSyntax)
        #expect(plainChild.steps.map(\.title) == ["普通的一行子任务"])
    }
}
