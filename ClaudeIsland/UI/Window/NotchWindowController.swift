//
//  NotchWindowController.swift
//  ClaudeIsland
//
//  Controls the notch window positioning and lifecycle
//

import AppKit
import Combine
import SwiftUI

class NotchWindowController: NSWindowController {
    let viewModel: NotchViewModel
    private let screen: NSScreen
    private var cancellables = Set<AnyCancellable>()
    private var orderOutWork: DispatchWorkItem?

    init(screen: NSScreen, animateOnLaunch: Bool = true) {
        self.screen = screen

        let screenFrame = screen.frame
        let notchSize = screen.notchSize

        // Window covers full width at top, tall enough for largest content (chat view)
        let windowHeight: CGFloat = 750
        let windowFrame = NSRect(
            x: screenFrame.origin.x,
            y: screenFrame.maxY - windowHeight,
            width: screenFrame.width,
            height: windowHeight
        )

        // Device notch rect - positioned at center
        let deviceNotchRect = CGRect(
            x: (screenFrame.width - notchSize.width) / 2,
            y: 0,
            width: notchSize.width,
            height: notchSize.height
        )

        // Create view model
        self.viewModel = NotchViewModel(
            deviceNotchRect: deviceNotchRect,
            screenRect: screenFrame,
            windowHeight: windowHeight,
            hasPhysicalNotch: screen.hasPhysicalNotch
        )

        // Create the window
        let notchWindow = NotchPanel(
            contentRect: windowFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        super.init(window: notchWindow)

        // Create the SwiftUI view with pass-through hosting
        let hostingController = NotchViewController(viewModel: viewModel)
        notchWindow.contentViewController = hostingController

        notchWindow.setFrame(windowFrame, display: true)

        // Dynamically toggle mouse events & backing GPU surface based on notch state:
        // - Opened: order front immediately and accept mouse/key events
        // - Closed (on notched displays): orderOut after close animation finishes to free Retina IOSurface VRAM!
        viewModel.$status
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak notchWindow, weak viewModel] status in
                guard let self else { return }
                self.orderOutWork?.cancel()
                self.orderOutWork = nil

                switch status {
                case .opened:
                    notchWindow?.orderFrontRegardless()
                    notchWindow?.ignoresMouseEvents = false
                    if viewModel?.openReason == .click {
                        NSApp.activate(ignoringOtherApps: true)
                        notchWindow?.makeKeyAndOrderFront(nil)
                    } else if viewModel?.openReason != .notification {
                        NSApp.activate(ignoringOtherApps: false)
                        notchWindow?.makeKey()
                    }
                case .popping:
                    notchWindow?.orderFrontRegardless()
                    notchWindow?.ignoresMouseEvents = true
                case .closed:
                    notchWindow?.ignoresMouseEvents = true
                    if viewModel?.hasPhysicalNotch == true {
                        let work = DispatchWorkItem { [weak notchWindow, weak viewModel] in
                            if viewModel?.status == .closed {
                                notchWindow?.orderOut(nil)
                            }
                        }
                        self.orderOutWork = work
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.36, execute: work)
                    }
                }
            }
            .store(in: &cancellables)

        // Start with ignoring mouse events (closed state)
        notchWindow.ignoresMouseEvents = true

        // Perform boot animation after a brief delay (only on initial launch)
        if animateOnLaunch {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.viewModel.performBootAnimation()
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
