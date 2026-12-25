//
//  DiaryTextEditor.swift
//  VibeNotchMulti
//
//  Native AppKit NSTextView-backed multiline diary editor optimized for NSPanel:
//  - First-click focus activation (`acceptsFirstMouse = true`)
//  - Plain-text paste only (never pollutes dark theme with web/rich formatting)
//  - Full Chinese Pinyin IME (`hasMarkedText()`) & Cmd+C/V/X/A/Z/Shift+Cmd+Z support
//  - Clean per-date undo stack isolation (switching dates resets text undo history)
//  - Cursor-aware snippet/timestamp insertion & comfortable reading line spacing
//

import AppKit
import SwiftUI

struct DiaryTextInsertionRequest: Equatable {
    let id: UUID
    let text: String

    init(id: UUID = UUID(), text: String) {
        self.id = id
        self.text = text
    }
}

/// Custom NSTextView subclass so TodoKeyboardUndoCoordinator & NSPanel key handling
/// recognize diary editing cleanly and never leak Cmd+Z into TodoStore.
final class DiaryNSTextView: NSTextView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        if let win = window, (!NSApp.isActive || !win.isKeyWindow) {
            NSApp.activate(ignoringOtherApps: true)
            win.makeKey()
        }
        super.mouseDown(with: event)
    }

    override func paste(_ sender: Any?) {
        // Always paste plain text so copied rich text never breaks dark-mode styling
        pasteAsPlainText(sender)
    }
}

struct DiaryTextEditor: NSViewRepresentable {
    @Binding var text: String
    let dateKey: String
    var placeholder: String = "写下今天的所思所感、收获或复盘…"
    var focusRequestToken: Int = 0
    var insertionRequest: DiaryTextInsertionRequest? = nil
    var onFocusChange: ((Bool) -> Void)? = nil

    private static let editorFont = NSFont.systemFont(ofSize: 13.5, weight: .regular)
    private static let editorTextColor = NSColor(red: 0.945, green: 0.950, blue: 0.985, alpha: 0.94)
    private static let caretColor = NSColor(red: 0.686, green: 0.635, blue: 1.0, alpha: 1.0)

    private static var typingAttributes: [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 5.5
        paragraph.paragraphSpacing = 4.0
        return [
            .font: editorFont,
            .foregroundColor: editorTextColor,
            .paragraphStyle: paragraph
        ]
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        textStorage.addLayoutManager(layoutManager)

        let textContainer = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = true
        textContainer.lineFragmentPadding = 5
        layoutManager.addTextContainer(textContainer)

        let textView = DiaryNSTextView(frame: .zero, textContainer: textContainer)
        textView.delegate = context.coordinator
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindPanel = false
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 120)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainerInset = NSSize(width: 10, height: 11)

        textView.font = Self.editorFont
        textView.textColor = Self.editorTextColor
        textView.insertionPointColor = Self.caretColor
        textView.typingAttributes = Self.typingAttributes
        textView.selectedTextAttributes = [
            .backgroundColor: NSColor(red: 0.686, green: 0.635, blue: 1.0, alpha: 0.30),
            .foregroundColor: NSColor.white
        ]
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false

        applyFormattedString(text, to: textView)
        textView.undoManager?.removeAllActions()

        scrollView.documentView = textView
        context.coordinator.textView = textView
        context.coordinator.lastDateKey = dateKey
        context.coordinator.lastFocusToken = focusRequestToken
        context.coordinator.lastInsertionId = insertionRequest?.id

        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView else { return }

        let dateChanged = context.coordinator.lastDateKey != dateKey
        if dateChanged {
            context.coordinator.lastDateKey = dateKey
            context.coordinator.isProgrammaticUpdate = true
            applyFormattedString(text, to: textView)
            textView.undoManager?.removeAllActions()
            textView.scrollToBeginningOfDocument(nil)
            context.coordinator.isProgrammaticUpdate = false
        } else if !context.coordinator.isUpdatingFromTextView,
                  !textView.hasMarkedText(),
                  textView.string != text {
            context.coordinator.isProgrammaticUpdate = true
            let selectedRanges = textView.selectedRanges
            applyFormattedString(text, to: textView)
            // Restore valid caret range if still in bounds
            let newLength = (textView.string as NSString).length
            let clampedRanges = selectedRanges.compactMap { value -> NSValue? in
                let range = value.rangeValue
                let loc = min(range.location, newLength)
                let len = min(range.length, max(0, newLength - loc))
                return NSValue(range: NSRange(location: loc, length: len))
            }
            if !clampedRanges.isEmpty {
                textView.selectedRanges = clampedRanges
            }
            context.coordinator.isProgrammaticUpdate = false
        }

        // Programmatic focus request (e.g. pressing Return in title field)
        if focusRequestToken != context.coordinator.lastFocusToken {
            context.coordinator.lastFocusToken = focusRequestToken
            DispatchQueue.main.async {
                guard let win = textView.window else { return }
                if !NSApp.isActive || !win.isKeyWindow {
                    NSApp.activate(ignoringOtherApps: true)
                    win.makeKey()
                }
                win.makeFirstResponder(textView)
                let endLoc = (textView.string as NSString).length
                textView.setSelectedRange(NSRange(location: endLoc, length: 0))
                textView.scrollRangeToVisible(NSRange(location: endLoc, length: 0))
            }
        }

        // Programmatic snippet insertion (e.g. timestamp or completed-todos summary)
        if let req = insertionRequest, req.id != context.coordinator.lastInsertionId {
            context.coordinator.lastInsertionId = req.id
            DispatchQueue.main.async {
                guard let win = textView.window else { return }
                let isFocused = (win.firstResponder === textView)
                let insertRange: NSRange
                if isFocused {
                    insertRange = textView.selectedRange()
                } else {
                    let endLoc = (textView.string as NSString).length
                    insertRange = NSRange(location: endLoc, length: 0)
                }

                // Add a leading newline cleanly when appending onto a non-empty line
                var snippet = req.text
                let nsStr = textView.string as NSString
                if insertRange.location > 0 && insertRange.location <= nsStr.length {
                    let prevChar = nsStr.substring(with: NSRange(location: insertRange.location - 1, length: 1))
                    if prevChar != "\n" && !snippet.hasPrefix("\n") {
                        snippet = "\n" + snippet
                    }
                }

                if textView.shouldChangeText(in: insertRange, replacementString: snippet) {
                    textView.replaceCharacters(in: insertRange, with: snippet)
                    textView.didChangeText()
                    textView.typingAttributes = Self.typingAttributes
                    let newCaret = insertRange.location + (snippet as NSString).length
                    textView.setSelectedRange(NSRange(location: newCaret, length: 0))
                    textView.scrollRangeToVisible(NSRange(location: newCaret, length: 0))
                }
                if !NSApp.isActive || !win.isKeyWindow {
                    NSApp.activate(ignoringOtherApps: true)
                    win.makeKey()
                }
                win.makeFirstResponder(textView)
            }
        }
    }

    private func applyFormattedString(_ value: String, to textView: NSTextView) {
        let attributed = NSAttributedString(string: value, attributes: Self.typingAttributes)
        textView.textStorage?.setAttributedString(attributed)
        textView.typingAttributes = Self.typingAttributes
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: DiaryTextEditor
        weak var textView: DiaryNSTextView?
        var lastDateKey: String = ""
        var lastFocusToken: Int = 0
        var lastInsertionId: UUID? = nil
        var isUpdatingFromTextView: Bool = false
        var isProgrammaticUpdate: Bool = false

        init(parent: DiaryTextEditor) {
            self.parent = parent
        }

        func textDidBeginEditing(_ notification: Notification) {
            parent.onFocusChange?(true)
        }

        func textDidEndEditing(_ notification: Notification) {
            parent.onFocusChange?(false)
            if let tv = textView, !tv.hasMarkedText(), parent.text != tv.string {
                isUpdatingFromTextView = true
                parent.text = tv.string
                isUpdatingFromTextView = false
            }
        }

        func textDidChange(_ notification: Notification) {
            guard !isProgrammaticUpdate, let tv = textView else { return }
            tv.typingAttributes = DiaryTextEditor.typingAttributes
            // Keep IME marked text undisturbed; still propagate plain string safely
            guard !tv.hasMarkedText() else { return }
            isUpdatingFromTextView = true
            parent.text = tv.string
            isUpdatingFromTextView = false
        }
    }
}
