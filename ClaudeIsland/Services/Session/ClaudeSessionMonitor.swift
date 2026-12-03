//
//  ClaudeSessionMonitor.swift
//  VibeNotchMulti (Fork of farouqaldori/vibe-notch)
//
//  MainActor wrapper combining live Claude Code hook sessions (SessionStore)
//  with zero-config Antigravity (agy), Codex, and passive CC watchers (MultiHarnessMonitor).
//

import AppKit
import Combine
import Foundation

@MainActor
class ClaudeSessionMonitor: ObservableObject {
    @Published var instances: [SessionState] = []
    @Published var pendingInstances: [SessionState] = []
    @Published private(set) var unreadFinishedSessionIds: Set<String> = []

    var unreadFinishedCount: Int { unreadFinishedSessionIds.count }
    var pendingApprovalCount: Int { instances.filter { $0.phase.isWaitingForApproval }.count }

    private var hookSessions: [SessionState] = []
    private var externalSessions: [SessionState] = []
    private var cancellables = Set<AnyCancellable>()

    // Unread-finished conversation state machine (zero false positives on startup, auto-clears on user reply)
    private let monitorStartedAt = Date()
    private var lastObservedPhase: [String: SessionPhase] = [:]
    private var lastObservedActivity: [String: Date] = [:]
    private var unreadMarkedUserDate: [String: Date] = [:]

    init() {
        SessionStore.shared.sessionsPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] sessions in
                self?.hookSessions = sessions
                self?.mergeSessions()
            }
            .store(in: &cancellables)

        MultiHarnessMonitor.shared.$externalSessions
            .receive(on: DispatchQueue.main)
            .sink { [weak self] sessions in
                self?.externalSessions = sessions
                self?.mergeSessions()
            }
            .store(in: &cancellables)

        InterruptWatcherManager.shared.delegate = self
    }

    // MARK: - Monitoring Lifecycle

    func startMonitoring() {
        // AI session polling (MultiHarnessMonitor & SessionStore periodic check) is started strictly ON-DEMAND
        // by PowerSleepManager only while the user is actively viewing the "AI 状态" tab!
        // Keep only the passive zero-CPU Unix socket server listening for optional CC hook events.
        HookSocketServer.shared.start(
            onEvent: { event in
                Task {
                    await SessionStore.shared.process(.hookReceived(event))
                }

                if event.sessionPhase == .processing {
                    Task { @MainActor in
                        InterruptWatcherManager.shared.startWatching(
                            sessionId: event.sessionId,
                            cwd: event.cwd
                        )
                    }
                }

                if event.status == "ended" {
                    Task { @MainActor in
                        InterruptWatcherManager.shared.stopWatching(sessionId: event.sessionId)
                    }
                }

                if event.event == "Stop" {
                    HookSocketServer.shared.cancelPendingPermissions(sessionId: event.sessionId)
                }

                if event.event == "PostToolUse", let toolUseId = event.toolUseId {
                    HookSocketServer.shared.cancelPendingPermission(toolUseId: toolUseId)
                }
            },
            onPermissionFailure: { sessionId, toolUseId in
                Task {
                    await SessionStore.shared.process(
                        .permissionSocketFailed(sessionId: sessionId, toolUseId: toolUseId)
                    )
                }
            }
        )
    }

    func stopMonitoring() {
        MultiHarnessMonitor.shared.stop()
        HookSocketServer.shared.stop()
        Task {
            await SessionStore.shared.stopPeriodicStatusCheck()
        }
    }

    // MARK: - Permission Handling

    func approvePermission(sessionId: String) {
        Task {
            guard let session = await SessionStore.shared.session(for: sessionId),
                  let permission = session.activePermission else {
                return
            }

            HookSocketServer.shared.respondToPermission(
                toolUseId: permission.toolUseId,
                decision: "allow"
            )

            await SessionStore.shared.process(
                .permissionApproved(sessionId: sessionId, toolUseId: permission.toolUseId)
            )
        }
    }

    func denyPermission(sessionId: String, reason: String?) {
        Task {
            guard let session = await SessionStore.shared.session(for: sessionId),
                  let permission = session.activePermission else {
                return
            }

            HookSocketServer.shared.respondToPermission(
                toolUseId: permission.toolUseId,
                decision: "deny",
                reason: reason
            )

            await SessionStore.shared.process(
                .permissionDenied(sessionId: sessionId, toolUseId: permission.toolUseId, reason: reason)
            )
        }
    }

    /// Archive (remove) a session from either live hook store or passive watcher
    func archiveSession(sessionId: String) {
        markAsRead(sessionId: sessionId)
        if let ext = externalSessions.first(where: { $0.sessionId == sessionId }) {
            MultiHarnessMonitor.shared.archive(sessionId: sessionId, lastActivity: ext.lastActivity)
        }
        Task {
            await SessionStore.shared.process(.sessionEnded(sessionId: sessionId))
        }
    }

    // MARK: - Unread Finished Tracking

    func isUnreadFinished(_ sessionId: String) -> Bool {
        unreadFinishedSessionIds.contains(sessionId)
    }

    func markAsRead(sessionId: String) {
        unreadFinishedSessionIds.remove(sessionId)
        unreadMarkedUserDate.removeValue(forKey: sessionId)
    }

    func markAllAsRead() {
        unreadFinishedSessionIds.removeAll()
        unreadMarkedUserDate.removeAll()
    }

    private func reconcileUnreadFinished(with sessions: [SessionState]) {
        let now = Date()
        let activeIds = Set(sessions.map(\.sessionId))

        // Drop archived / disappeared sessions
        let vanished = unreadFinishedSessionIds.subtracting(activeIds)
        for id in vanished {
            unreadFinishedSessionIds.remove(id)
            unreadMarkedUserDate.removeValue(forKey: id)
        }

        let pastStartupBaseline = now.timeIntervalSince(monitorStartedAt) > 4.0

        for s in sessions {
            let sid = s.sessionId
            let prevPhase = lastObservedPhase[sid]
            let prevActivity = lastObservedActivity[sid]

            // 1. Auto-clear when user goes back and replies (session becomes active or newer user message arrives)
            if s.phase.isActive || s.phase == .ended {
                if unreadFinishedSessionIds.contains(sid) {
                    unreadFinishedSessionIds.remove(sid)
                    unreadMarkedUserDate.removeValue(forKey: sid)
                }
            } else if unreadFinishedSessionIds.contains(sid),
                      let markedUserDate = unreadMarkedUserDate[sid],
                      let curUserDate = s.conversationInfo.lastUserMessageDate,
                      curUserDate.timeIntervalSince(markedUserDate) > 1.5 {
                unreadFinishedSessionIds.remove(sid)
                unreadMarkedUserDate.removeValue(forKey: sid)
            }

            // 2. Detect newly finished conversations (Claude Code / Antigravity / Codex)
            let transitionedFromWork =
                (prevPhase?.isActive == true || prevPhase?.isWaitingForApproval == true)
                && s.phase == .waitingForInput

            let fastTurnFinished =
                (prevPhase == .waitingForInput || prevPhase == .idle)
                && s.phase == .waitingForInput
                && prevActivity != nil
                && s.lastActivity.timeIntervalSince(prevActivity!) > 1.5
                && s.conversationInfo.lastMessageRole != "user"

            let freshPostBootFinish =
                prevPhase == nil
                && pastStartupBaseline
                && s.phase == .waitingForInput
                && now.timeIntervalSince(s.lastActivity) < 15.0
                && s.conversationInfo.lastMessageRole != "user"

            if transitionedFromWork || fastTurnFinished || freshPostBootFinish {
                unreadFinishedSessionIds.insert(sid)
                unreadMarkedUserDate[sid] = s.conversationInfo.lastUserMessageDate ?? s.lastActivity
            }

            lastObservedPhase[sid] = s.phase
            lastObservedActivity[sid] = s.lastActivity
        }
    }

    // MARK: - State Merge

    private func mergeSessions() {
        let liveHookIds = Set(hookSessions.map(\.sessionId))
        let dedupedExternal = externalSessions.filter { !liveHookIds.contains($0.sessionId) }
        let merged = hookSessions + dedupedExternal
        reconcileUnreadFinished(with: merged)
        instances = merged
        pendingInstances = merged.filter { $0.needsAttention }

        NotificationCenter.default.post(
            name: .vibeNotchSessionsDidUpdate,
            object: nil,
            userInfo: ["sessions": merged]
        )
    }

    // MARK: - History Loading (for UI)

    func loadHistory(sessionId: String, cwd: String) {
        Task {
            await SessionStore.shared.process(.loadHistory(sessionId: sessionId, cwd: cwd))
        }
    }
}

extension Notification.Name {
    static let vibeNotchSessionsDidUpdate = Notification.Name("vibeNotchSessionsDidUpdate")
}

// MARK: - Interrupt Watcher Delegate

extension ClaudeSessionMonitor: JSONLInterruptWatcherDelegate {
    nonisolated func didDetectInterrupt(sessionId: String) {
        Task {
            await SessionStore.shared.process(.interruptDetected(sessionId: sessionId))
        }

        Task { @MainActor in
            InterruptWatcherManager.shared.stopWatching(sessionId: sessionId)
        }
    }
}
