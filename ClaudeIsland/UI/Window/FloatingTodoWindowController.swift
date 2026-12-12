//
//  FloatingTodoWindowController.swift
//  VibeNotchMulti
//
//  Detachable dark-glass macOS Desktop Floating Window sharing live TodoStore.shared:
//  - Freely draggable via top bar & natively resizable on all edges
//  - Always-on-top toggle (stays visible across Spaces & fullscreen apps, hidesOnDeactivate = false)
//  - 3-level glass opacity toggle (100% / 90% / 78%)
//  - Persists frame, pin state, opacity, and open state across launches
//

import AppKit
import Combine
import SwiftUI

private final class FloatingTodoPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if handleStandardTextEditingKeyEquivalent(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown && (!NSApp.isActive || !self.isKeyWindow) {
            NSApp.activate(ignoringOtherApps: true)
            self.makeKey()
        }
        super.sendEvent(event)
    }
}

@MainActor
final class FloatingTodoWindowController: NSWindowController, NSWindowDelegate, ObservableObject {
    static let shared = FloatingTodoWindowController()

    @Published private(set) var isVisible: Bool = false
    @Published var isAlwaysOnTop: Bool {
        didSet {
            UserDefaults.standard.set(isAlwaysOnTop, forKey: Self.pinKey)
            applyWindowBehavior()
        }
    }
    @Published var windowOpacity: Double {
        didSet {
            UserDefaults.standard.set(windowOpacity, forKey: Self.opacityKey)
            window?.alphaValue = windowOpacity
        }
    }

    private static let frameKey = "vibenotch.floatingWindow.frame"
    private static let visibleKey = "vibenotch.floatingWindow.visible"
    private static let pinKey = "vibenotch.floatingWindow.alwaysOnTop"
    private static let opacityKey = "vibenotch.floatingWindow.opacity"

    private let opacitySteps: [Double] = [1.0, 0.90, 0.78]
    private var releaseWindowWork: DispatchWorkItem?

    var wasOpenOnLastQuit: Bool {
        UserDefaults.standard.bool(forKey: Self.visibleKey)
    }

    private init() {
        let savedPin = UserDefaults.standard.object(forKey: Self.pinKey) as? Bool ?? true
        let savedOpacity = UserDefaults.standard.object(forKey: Self.opacityKey) as? Double ?? 0.96
        self.isAlwaysOnTop = savedPin
        self.windowOpacity = savedOpacity
        super.init(window: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func toggle() {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    func show(activate: Bool = true) {
        releaseWindowWork?.cancel()
        releaseWindowWork = nil

        ensureWindowCreated()
        guard let panel = window else { return }

        applyWindowBehavior()
        panel.alphaValue = windowOpacity

        if activate {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }

        isVisible = true
        UserDefaults.standard.set(true, forKey: Self.visibleKey)
        PowerSleepManager.shared.updateFloatingWindowState(visible: true)
    }

    func hide(releaseImmediately: Bool = false) {
        releaseWindowWork?.cancel()
        releaseWindowWork = nil
        persistFrame()
        window?.orderOut(nil)
        isVisible = false
        UserDefaults.standard.set(false, forKey: Self.visibleKey)
        PowerSleepManager.shared.updateFloatingWindowState(visible: false)

        if releaseImmediately {
            releaseHiddenWindowIfNeeded()
        } else {
            // Release hidden window's SwiftUI/CoreAnimation backing store after 20s to save RAM
            let work = DispatchWorkItem { [weak self] in
                self?.releaseHiddenWindowIfNeeded()
            }
            releaseWindowWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 20.0, execute: work)
        }
    }

    /// Destroys the hidden window's NSHostingController & IOSurface so closed floating windows use 0 RAM
    func releaseHiddenWindowIfNeeded() {
        releaseWindowWork?.cancel()
        releaseWindowWork = nil
        guard !isVisible, let panel = window else { return }
        persistFrame()
        panel.delegate = nil
        panel.orderOut(nil)
        panel.contentViewController = nil
        panel.close()
        self.window = nil
    }

    func cycleOpacity() {
        let currentIdx = opacitySteps.firstIndex(where: { abs($0 - windowOpacity) < 0.04 }) ?? 0
        let nextIdx = (currentIdx + 1) % opacitySteps.count
        windowOpacity = opacitySteps[nextIdx]
        TaskHaptics.toggleFold()
    }

    func toggleAlwaysOnTop() {
        isAlwaysOnTop.toggle()
        TaskHaptics.toggleFold()
    }

    // MARK: - Window Construction

    private func ensureWindowCreated() {
        guard window == nil else { return }

        let initialFrame = loadSavedFrame() ?? defaultFrame()
        let panel = FloatingTodoPanel(
            contentRect: initialFrame,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.delegate = self
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isMovableByWindowBackground = false
        panel.minSize = NSSize(width: 390, height: 360)
        panel.maxSize = NSSize(width: 820, height: 1100)
        panel.isReleasedWhenClosed = false

        // Hide native traffic light buttons for clean custom dark-glass top bar
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true

        let host = NSHostingController(rootView: FloatingTodoWindowView(controller: self))
        host.view.wantsLayer = true
        host.view.layer?.backgroundColor = .clear
        panel.contentViewController = host

        self.window = panel
        applyWindowBehavior()
    }

    private func applyWindowBehavior() {
        guard let panel = window else { return }
        if isAlwaysOnTop {
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        } else {
            panel.level = .normal
            panel.collectionBehavior = [.managed]
        }
    }

    private func defaultFrame() -> NSRect {
        let screen = ScreenSelector.shared.selectedScreen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 100, y: 100, width: 1200, height: 800)
        let w: CGFloat = min(460, max(390, visible.width * 0.30))
        let h: CGFloat = min(600, max(420, visible.height * 0.68))
        return NSRect(
            x: visible.maxX - w - 24,
            y: visible.maxY - h - 24,
            width: w,
            height: h
        )
    }

    private func loadSavedFrame() -> NSRect? {
        guard let raw = UserDefaults.standard.string(forKey: Self.frameKey) else { return nil }
        let rect = NSRectFromString(raw)
        guard rect.width >= 360, rect.height >= 320 else { return nil }
        // Verify saved rect intersects at least one connected screen
        let onAnyScreen = NSScreen.screens.contains { $0.visibleFrame.intersects(rect) }
        return onAnyScreen ? rect : nil
    }

    private func persistFrame() {
        guard let frame = window?.frame else { return }
        UserDefaults.standard.set(NSStringFromRect(frame), forKey: Self.frameKey)
    }

    // MARK: - NSWindowDelegate

    func windowDidMove(_ notification: Notification) {
        persistFrame()
    }

    func windowDidResize(_ notification: Notification) {
        persistFrame()
    }

    func windowWillClose(_ notification: Notification) {
        persistFrame()
        isVisible = false
        UserDefaults.standard.set(false, forKey: Self.visibleKey)
        PowerSleepManager.shared.updateFloatingWindowState(visible: false)
    }
}

// MARK: - SwiftUI Content View for Floating Desktop Widget

private struct FloatingTodoWindowView: View {
    @ObservedObject var controller: FloatingTodoWindowController
    @ObservedObject private var todoStore = TodoStore.shared

    private var opacityPercentText: String {
        "\(Int((controller.windowOpacity * 100).rounded()))%"
    }

    var body: some View {
        VStack(spacing: 0) {
            // Sleek draggable top header bar (dragging here moves the window without interfering with task drags!)
            ZStack {
                WindowDragHandleView()

                HStack(spacing: 7) {
                    ClaudeCrabIcon(size: 13, animateLegs: false)

                    Text("VibeNotch 待办")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.90))

                    if todoStore.pendingCount > 0 {
                        Text("\(todoStore.pendingCount)")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundColor(.black.opacity(0.8))
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(TerminalColors.amber)
                            .clipShape(Capsule())
                    }

                    Spacer()

                    // Always-on-top pin toggle
                    Button {
                        controller.toggleAlwaysOnTop()
                    } label: {
                        Image(systemName: controller.isAlwaysOnTop ? "pin.fill" : "pin")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(controller.isAlwaysOnTop ? TerminalColors.amber : .white.opacity(0.42))
                            .frame(width: 22, height: 22)
                            .background(controller.isAlwaysOnTop ? TerminalColors.amber.opacity(0.14) : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(controller.isAlwaysOnTop ? "已置顶在桌面最前（点击取消置顶）" : "普通窗口（点击置顶在最前）")

                    // Opacity cycle button (100% / 90% / 78%)
                    Button {
                        controller.cycleOpacity()
                    } label: {
                        HStack(spacing: 2.5) {
                            Image(systemName: "circle.lefthalf.filled")
                                .font(.system(size: 10))
                            Text(opacityPercentText)
                                .font(.system(size: 9, weight: .medium, design: .monospaced))
                        }
                        .foregroundColor(.white.opacity(0.55))
                        .padding(.horizontal, 5)
                        .frame(height: 22)
                        .background(Color.white.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("点击切换浮窗透明度（100% / 90% / 78%）")

                    // Close floating window
                    Button {
                        controller.hide()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.white.opacity(0.48))
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("关闭桌面浮窗 (⌥⇧F)")
                }
                .padding(.horizontal, 12)
            }
            .frame(height: 36)

            Divider()
                .background(Color.white.opacity(0.08))

            // Live shared TodosView
            TodosView(todoStore: todoStore)
        }
        .background(
            RoundedRectangle(cornerRadius: 15)
                .fill(Color(red: 0.055, green: 0.058, blue: 0.070))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 15)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.9)
        )
        .clipShape(RoundedRectangle(cornerRadius: 15))
        .preferredColorScheme(.dark)
    }
}

private struct WindowDragHandleView: NSViewRepresentable {
    func makeNSView(context: Context) -> DragHandleNSView {
        DragHandleNSView()
    }

    func updateNSView(_ nsView: DragHandleNSView, context: Context) {}

    final class DragHandleNSView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}
