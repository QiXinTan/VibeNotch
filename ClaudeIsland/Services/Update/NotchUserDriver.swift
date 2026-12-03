//
//  NotchUserDriver.swift
//  ClaudeIsland (VibeNotch Multi-Harness Fork)
//
//  Local build update manager (no external Sparkle dependency)
//

import Combine
import Foundation

enum UpdateState: Equatable {
    case idle
    case checking
    case upToDate
    case found(version: String, releaseNotes: String?)
    case downloading(progress: Double)
    case extracting(progress: Double)
    case readyToInstall(version: String)
    case installing
    case error(message: String)

    var isActive: Bool {
        switch self {
        case .idle, .upToDate, .error:
            return false
        default:
            return true
        }
    }
}

@MainActor
class UpdateManager: NSObject, ObservableObject {
    static let shared = UpdateManager()

    @Published var state: UpdateState = .idle
    @Published var hasUnseenUpdate: Bool = false

    override init() {
        super.init()
    }

    func checkForUpdates() {
        state = .upToDate
    }

    func downloadAndInstall() {}
    func installAndRelaunch() {}
    func markUpdateSeen() { hasUnseenUpdate = false }
}
