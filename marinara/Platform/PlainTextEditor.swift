//
//  PlainTextEditor.swift
//  marinara
//
//  Created by Braeden Hall on 2026-06-07.
//

import SwiftUI

#if os(macOS)
import AppKit

struct PlainTextEditor: NSViewRepresentable {
    @Binding var text: String
    let fontSize: CGFloat
    let colorScheme: ColorScheme
    let isEditable: Bool
    let selectionRequest: EditorSelectionRequest?
    let onSelectionRequestHandled: (UUID) -> Void
    let onMarinateSelection: (NSRange) -> Void
    let onSwipeLeft: () -> Void

    func makeNSView(context: Context) -> NSScrollView {
        _ = context.coordinator.updateStyle(fontSize: fontSize, colorScheme: colorScheme)

        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true

        let textView = BulletNSTextView()
        textView.onMarinateSelection = onMarinateSelection
        textView.delegate = context.coordinator
        textView.string = text
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.heightTracksTextView = false
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainerInset = .zero
        textView.isEditable = isEditable
        textView.allowsUndo = true
        textView.undoManager?.levelsOfUndo = 100
        textView.importsGraphics = false
        configure(textView)

        scrollView.documentView = textView
        context.coordinator.textView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = context.coordinator.textView else {
            return
        }

        let didStyleChange = context.coordinator.updateStyle(fontSize: fontSize, colorScheme: colorScheme)
        context.coordinator.updateSelectionHandler(onSelectionRequestHandled)
        (textView as? BulletNSTextView)?.onMarinateSelection = onMarinateSelection
        textView.isEditable = isEditable
        var shouldApplyDisplayStyle = didStyleChange

        if textView.string != text {
            let selectedRange = textView.selectedRange()
            textView.string = text
            textView.setSelectedRange(NSRange(location: min(selectedRange.location, (text as NSString).length), length: 0))
            context.coordinator.noteCurrentText(text)
            shouldApplyDisplayStyle = true
        }

        if shouldApplyDisplayStyle {
            configure(textView, applyDisplayStyle: true)
        }

        context.coordinator.applySelectionRequest(selectionRequest, to: textView)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            text: $text,
            fontSize: fontSize,
            colorScheme: colorScheme,
            onSelectionRequestHandled: onSelectionRequestHandled
        )
    }

    private func configure(_ textView: NSTextView, applyDisplayStyle: Bool = true) {
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.enabledTextCheckingTypes = 0
        textView.smartInsertDeleteEnabled = false
        textView.usesFontPanel = false
        textView.backgroundColor = .clear
        textView.selectedTextAttributes = [
            .backgroundColor: EditorTheme.selectionBackgroundNSColor(for: colorScheme),
            .foregroundColor: EditorTheme.selectionTextNSColor(for: colorScheme)
        ]

        if applyDisplayStyle {
            EditorTextStyler.apply(to: textView, fontSize: fontSize, colorScheme: colorScheme)
        } else {
            EditorTextStyler.updateTypingAttributes(in: textView, fontSize: fontSize, colorScheme: colorScheme)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding var text: String
        weak var textView: NSTextView?
        private var fontSize: CGFloat
        private var colorScheme: ColorScheme
        private var previousTitleBoundary: Int?
        private var lastHandledSelectionRequestID: UUID?
        private var onSelectionRequestHandled: (UUID) -> Void

        init(
            text: Binding<String>,
            fontSize: CGFloat,
            colorScheme: ColorScheme,
            onSelectionRequestHandled: @escaping (UUID) -> Void
        ) {
            _text = text
            self.fontSize = fontSize
            self.colorScheme = colorScheme
            self.onSelectionRequestHandled = onSelectionRequestHandled
            self.previousTitleBoundary = EditorTextStyler.firstNewlineLocation(in: text.wrappedValue)
        }

        func updateStyle(fontSize: CGFloat, colorScheme: ColorScheme) -> Bool {
            let didChange = self.fontSize != fontSize || self.colorScheme != colorScheme
            self.fontSize = fontSize
            self.colorScheme = colorScheme
            return didChange
        }

        func noteCurrentText(_ text: String) {
            previousTitleBoundary = EditorTextStyler.firstNewlineLocation(in: text)
        }

        func updateSelectionHandler(_ handler: @escaping (UUID) -> Void) {
            onSelectionRequestHandled = handler
        }

        func applySelectionRequest(_ request: EditorSelectionRequest?, to textView: NSTextView) {
            guard let request, request.id != lastHandledSelectionRequestID else {
                return
            }

            let textLength = (textView.string as NSString).length
            let location = min(max(request.range.location, 0), textLength)
            let length = min(max(request.range.length, 0), textLength - location)
            let range = NSRange(location: location, length: length)
            textView.setSelectedRange(range)
            textView.scrollRangeToVisible(range)
            textView.window?.makeFirstResponder(textView)
            lastHandledSelectionRequestID = request.id

            Task { @MainActor [onSelectionRequestHandled] in
                onSelectionRequestHandled(request.id)
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else {
                return
            }

            let newText = textView.string
            let newTitleBoundary = EditorTextStyler.firstNewlineLocation(in: newText)
            let restyleRange = EditorTextStyler.titleRestyleRange(
                from: previousTitleBoundary,
                to: newTitleBoundary,
                textLength: newText.utf16.count
            )
            previousTitleBoundary = newTitleBoundary
            text = newText

            if let restyleRange {
                EditorTextStyler.applyDisplayAttributes(
                    to: textView,
                    fontSize: fontSize,
                    colorScheme: colorScheme,
                    range: restyleRange
                )
            } else {
                EditorTextStyler.updateTypingAttributes(in: textView, fontSize: fontSize, colorScheme: colorScheme)
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else {
                return
            }

            EditorTextStyler.updateTypingAttributes(in: textView, fontSize: fontSize, colorScheme: colorScheme)
        }
    }
}

private enum EditorTextStyler {
    static func apply(to textView: NSTextView, fontSize: CGFloat, colorScheme: ColorScheme) {
        let bodyFont = NSFont.systemFont(ofSize: fontSize)
        let color = textColor(for: colorScheme)
        textView.font = bodyFont
        textView.textColor = color
        textView.insertionPointColor = EditorTheme.accentNSColor(for: colorScheme)

        applyDisplayAttributes(to: textView, fontSize: fontSize, color: color)
        updateTypingAttributes(in: textView, fontSize: fontSize, colorScheme: colorScheme)
    }

    static func applyDisplayAttributes(
        to textView: NSTextView,
        fontSize: CGFloat,
        colorScheme: ColorScheme,
        range: NSRange
    ) {
        let color = textColor(for: colorScheme)
        applyDisplayAttributes(
            to: textView,
            fontSize: fontSize,
            color: color,
            targetRange: range
        )
        updateTypingAttributes(in: textView, fontSize: fontSize, colorScheme: colorScheme)
    }

    static func updateTypingAttributes(in textView: NSTextView, fontSize: CGFloat, colorScheme: ColorScheme) {
        let color = textColor(for: colorScheme)
        let isTitle = isTitleInsertionPoint(textView.selectedRange(), in: textView.string)
        textView.typingAttributes = attributes(
            font: font(forTitle: isTitle, bodySize: fontSize),
            color: color,
            paragraphStyle: paragraphStyle(for: fontSize)
        )
    }

    private static func applyDisplayAttributes(
        to textView: NSTextView,
        fontSize: CGFloat,
        color: NSColor,
        targetRange: NSRange? = nil
    ) {
        guard let textStorage = textView.textStorage else {
            return
        }

        let nsText = textView.string as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        guard fullRange.length > 0 else {
            return
        }

        let displayRange = targetRange.map { NSIntersectionRange($0, fullRange) } ?? fullRange
        guard displayRange.length > 0 else {
            return
        }

        let undoManager = textView.undoManager
        let shouldRestoreUndo = undoManager?.isUndoRegistrationEnabled == true
        if shouldRestoreUndo {
            undoManager?.disableUndoRegistration()
        }
        defer {
            if shouldRestoreUndo {
                undoManager?.enableUndoRegistration()
            }
        }

        let paragraphStyle = paragraphStyle(for: fontSize)
        textStorage.beginEditing()
        textStorage.setAttributes(
            attributes(font: font(forTitle: false, bodySize: fontSize), color: color, paragraphStyle: paragraphStyle),
            range: displayRange
        )

        let titleRange = NSIntersectionRange(displayRange, titleRange(in: nsText))
        if titleRange.length > 0 {
            textStorage.addAttributes(
                attributes(font: font(forTitle: true, bodySize: fontSize), color: color, paragraphStyle: paragraphStyle),
                range: titleRange
            )
        }
        textStorage.endEditing()
    }

    private static func attributes(
        font: NSFont,
        color: NSColor,
        paragraphStyle: NSParagraphStyle
    ) -> [NSAttributedString.Key: Any] {
        [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraphStyle
        ]
    }

    private static func font(forTitle isTitle: Bool, bodySize: CGFloat) -> NSFont {
        if isTitle {
            return NSFont.systemFont(
                ofSize: EditorTypography.titleFontSize(for: bodySize),
                weight: .semibold
            )
        }

        return NSFont.systemFont(ofSize: bodySize)
    }

    private static func paragraphStyle(for fontSize: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = fontSize * 0.48
        return style
    }

    private static func textColor(for colorScheme: ColorScheme) -> NSColor {
        EditorTheme.textNSColor(for: colorScheme)
    }

    private static func titleRange(in text: NSString) -> NSRange {
        let newlineRange = text.range(of: "\n")
        let titleLength = newlineRange.location == NSNotFound ? text.length : newlineRange.location
        return NSRange(location: 0, length: titleLength)
    }

    private static func isTitleInsertionPoint(_ range: NSRange, in text: String) -> Bool {
        let textLength = text.utf16.count
        guard textLength > 0 else {
            return true
        }

        let location = min(max(range.location, 0), textLength)
        guard let newlineLocation = firstNewlineLocation(in: text) else {
            return true
        }

        return location <= newlineLocation
    }

    static func titleRestyleRange(
        from oldBoundary: Int?,
        to newBoundary: Int?,
        textLength: Int
    ) -> NSRange? {
        guard oldBoundary != newBoundary else {
            return nil
        }

        guard let oldBoundary, let newBoundary else {
            return NSRange(location: 0, length: textLength)
        }

        return NSRange(location: 0, length: min(max(oldBoundary, newBoundary), textLength))
    }

    static func firstNewlineLocation(in text: String) -> Int? {
        let utf16 = text.utf16
        guard let index = utf16.firstIndex(of: 10) else {
            return nil
        }

        return utf16.distance(from: utf16.startIndex, to: index)
    }
}

private final class BulletNSTextView: NSTextView {
    var onMarinateSelection: ((NSRange) -> Void)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let range = selectedRange()
        guard range.length > 0,
              Range(range, in: string).map({ String(string[$0]) })?.contains(where: { !$0.isWhitespace }) == true else {
            return menu
        }

        if !menu.items.contains(where: { $0.action == #selector(marinateSelectedText(_:)) }) {
            if !menu.items.isEmpty {
                menu.addItem(.separator())
            }
            let item = NSMenuItem(
                title: "Marinate",
                action: #selector(marinateSelectedText(_:)),
                keyEquivalent: ""
            )
            item.target = self
            menu.addItem(item)
        }
        return menu
    }

    @objc private func marinateSelectedText(_ sender: Any?) {
        let range = selectedRange()
        guard range.length > 0 else {
            return
        }

        onMarinateSelection?(range)
    }

    override func insertNewline(_ sender: Any?) {
        let prefix = TextEditingRules.bulletContinuationPrefix(in: string, selectedRange: selectedRange())
        super.insertNewline(sender)

        guard let prefix, !prefix.isEmpty else {
            return
        }

        insertText(prefix, replacementRange: selectedRange())
    }
}

#elseif canImport(UIKit)
import UIKit

struct PlainTextEditor: UIViewRepresentable {
    @Binding var text: String
    let fontSize: CGFloat
    let colorScheme: ColorScheme
    let isEditable: Bool
    let selectionRequest: EditorSelectionRequest?
    let onSelectionRequestHandled: (UUID) -> Void
    let onMarinateSelection: (NSRange) -> Void
    let onSwipeLeft: () -> Void

    func makeUIView(context: Context) -> UITextView {
        _ = context.coordinator.updateStyle(fontSize: fontSize, colorScheme: colorScheme)
        context.coordinator.updateHandlers(
            onSwipeLeft: onSwipeLeft,
            onSelectionRequestHandled: onSelectionRequestHandled,
            onMarinateSelection: onMarinateSelection
        )

        let textView = UITextView()
        textView.delegate = context.coordinator
        context.coordinator.textView = textView
        textView.text = text
        textView.backgroundColor = .clear
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainerInset = .zero
        textView.isEditable = isEditable
        textView.alwaysBounceVertical = true
        textView.showsVerticalScrollIndicator = false
        textView.keyboardDismissMode = .interactive
        textView.allowsEditingTextAttributes = false
        textView.adjustsFontForContentSizeCategory = false
        configureSwipeGestures(in: textView, context: context)
        configure(textView)
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        let didStyleChange = context.coordinator.updateStyle(fontSize: fontSize, colorScheme: colorScheme)
        context.coordinator.updateHandlers(
            onSwipeLeft: onSwipeLeft,
            onSelectionRequestHandled: onSelectionRequestHandled,
            onMarinateSelection: onMarinateSelection
        )
        context.coordinator.textView = textView
        textView.isEditable = isEditable
        var shouldApplyDisplayStyle = didStyleChange

        if textView.text != text {
            let selectedRange = textView.selectedRange
            textView.text = text
            textView.selectedRange = NSRange(location: min(selectedRange.location, (text as NSString).length), length: 0)
            context.coordinator.noteCurrentText(text)
            shouldApplyDisplayStyle = true
        }

        if shouldApplyDisplayStyle {
            configure(textView, applyDisplayStyle: true)
        }

        context.coordinator.applySelectionRequest(selectionRequest, to: textView)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            text: $text,
            fontSize: fontSize,
            colorScheme: colorScheme,
            onSwipeLeft: onSwipeLeft,
            onSelectionRequestHandled: onSelectionRequestHandled,
            onMarinateSelection: onMarinateSelection
        )
    }

    private func configure(_ textView: UITextView, applyDisplayStyle: Bool = true) {
        textView.autocorrectionType = .no
        textView.autocapitalizationType = .none
        textView.spellCheckingType = .no
        textView.smartDashesType = .no
        textView.smartQuotesType = .no
        textView.smartInsertDeleteType = .no
        textView.undoManager?.levelsOfUndo = 100
        textView.tintColor = EditorTheme.accentUIColor(for: colorScheme)

        if applyDisplayStyle {
            EditorTextStyler.apply(to: textView, fontSize: fontSize, colorScheme: colorScheme)
        } else {
            EditorTextStyler.updateTypingAttributes(in: textView, fontSize: fontSize, colorScheme: colorScheme)
        }
    }

    private func configureSwipeGestures(in textView: UITextView, context: Context) {
        let leftSwipeGesture = UISwipeGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleSwipeLeft(_:))
        )
        leftSwipeGesture.direction = .left
        leftSwipeGesture.cancelsTouchesInView = false
        leftSwipeGesture.delegate = context.coordinator
        textView.addGestureRecognizer(leftSwipeGesture)

        let downSwipeGesture = UISwipeGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleSwipeDown(_:))
        )
        downSwipeGesture.direction = .down
        downSwipeGesture.cancelsTouchesInView = false
        downSwipeGesture.delegate = context.coordinator
        textView.addGestureRecognizer(downSwipeGesture)
    }

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        @Binding var text: String
        weak var textView: UITextView?
        private var fontSize: CGFloat
        private var colorScheme: ColorScheme
        private var onSwipeLeft: () -> Void
        private var onSelectionRequestHandled: (UUID) -> Void
        private var onMarinateSelection: (NSRange) -> Void
        private var previousTitleBoundary: Int?
        private var lastHandledSelectionRequestID: UUID?

        init(
            text: Binding<String>,
            fontSize: CGFloat,
            colorScheme: ColorScheme,
            onSwipeLeft: @escaping () -> Void,
            onSelectionRequestHandled: @escaping (UUID) -> Void,
            onMarinateSelection: @escaping (NSRange) -> Void
        ) {
            _text = text
            self.fontSize = fontSize
            self.colorScheme = colorScheme
            self.onSwipeLeft = onSwipeLeft
            self.onSelectionRequestHandled = onSelectionRequestHandled
            self.onMarinateSelection = onMarinateSelection
            self.previousTitleBoundary = EditorTextStyler.firstNewlineLocation(in: text.wrappedValue)
        }

        func updateStyle(fontSize: CGFloat, colorScheme: ColorScheme) -> Bool {
            let didChange = self.fontSize != fontSize || self.colorScheme != colorScheme
            self.fontSize = fontSize
            self.colorScheme = colorScheme
            return didChange
        }

        func noteCurrentText(_ text: String) {
            previousTitleBoundary = EditorTextStyler.firstNewlineLocation(in: text)
        }

        func updateHandlers(
            onSwipeLeft: @escaping () -> Void,
            onSelectionRequestHandled: @escaping (UUID) -> Void,
            onMarinateSelection: @escaping (NSRange) -> Void
        ) {
            self.onSwipeLeft = onSwipeLeft
            self.onSelectionRequestHandled = onSelectionRequestHandled
            self.onMarinateSelection = onMarinateSelection
        }

        func applySelectionRequest(_ request: EditorSelectionRequest?, to textView: UITextView) {
            guard let request, request.id != lastHandledSelectionRequestID else {
                return
            }

            let textLength = (textView.text as NSString).length
            let location = min(max(request.range.location, 0), textLength)
            let length = min(max(request.range.length, 0), textLength - location)
            let range = NSRange(location: location, length: length)
            textView.selectedRange = range
            textView.scrollRangeToVisible(range)
            textView.becomeFirstResponder()
            lastHandledSelectionRequestID = request.id

            Task { @MainActor [onSelectionRequestHandled] in
                onSelectionRequestHandled(request.id)
            }
        }

        func textViewDidChange(_ textView: UITextView) {
            handleLocalTextChange(in: textView)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            EditorTextStyler.updateTypingAttributes(in: textView, fontSize: fontSize, colorScheme: colorScheme)
        }

        func textView(
            _ textView: UITextView,
            editMenuForTextIn range: NSRange,
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            guard range.length > 0,
                  Range(range, in: textView.text).map({ String(textView.text[$0]) })?
                    .contains(where: { !$0.isWhitespace }) == true else {
                return UIMenu(children: suggestedActions)
            }

            let marinate = UIAction(title: "Marinate", image: UIImage(systemName: "drop.fill")) { [weak self] _ in
                self?.onMarinateSelection(range)
            }
            return UIMenu(children: suggestedActions + [marinate])
        }

        func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText: String
        ) -> Bool {
            guard replacementText == "\n",
                  let prefix = TextEditingRules.bulletContinuationPrefix(in: textView.text, selectedRange: range),
                  !prefix.isEmpty,
                  Range(range, in: textView.text) != nil else {
                return true
            }

            let insertion = "\n" + prefix
            textView.textStorage.replaceCharacters(in: range, with: insertion)

            let cursor = range.location + 1 + (prefix as NSString).length
            textView.selectedRange = NSRange(location: cursor, length: 0)
            handleLocalTextChange(
                in: textView,
                editedRange: NSRange(location: range.location, length: (insertion as NSString).length)
            )
            return false
        }

        private func handleLocalTextChange(in textView: UITextView, editedRange: NSRange? = nil) {
            let newText = textView.text ?? ""
            let newTitleBoundary = EditorTextStyler.firstNewlineLocation(in: newText)
            let restyleRange = EditorTextStyler.titleRestyleRange(
                from: previousTitleBoundary,
                to: newTitleBoundary,
                textLength: newText.utf16.count
            )
            previousTitleBoundary = newTitleBoundary
            text = newText

            if let restyleRange {
                EditorTextStyler.applyDisplayAttributes(
                    to: textView,
                    fontSize: fontSize,
                    colorScheme: colorScheme,
                    range: restyleRange
                )
            } else if let editedRange {
                EditorTextStyler.applyDisplayAttributes(
                    to: textView,
                    fontSize: fontSize,
                    colorScheme: colorScheme,
                    range: editedRange
                )
            } else {
                EditorTextStyler.updateTypingAttributes(in: textView, fontSize: fontSize, colorScheme: colorScheme)
            }
        }

        @objc func handleSwipeLeft(_ gesture: UISwipeGestureRecognizer) {
            guard gesture.state == .ended else {
                return
            }

            textView?.resignFirstResponder()
            onSwipeLeft()
        }

        @objc func handleSwipeDown(_ gesture: UISwipeGestureRecognizer) {
            guard gesture.state == .ended else {
                return
            }

            textView?.resignFirstResponder()
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}

private enum EditorTextStyler {
    static func apply(to textView: UITextView, fontSize: CGFloat, colorScheme: ColorScheme) {
        let bodyFont = UIFont.systemFont(ofSize: fontSize)
        let color = textColor(for: colorScheme)
        textView.font = bodyFont
        textView.textColor = color
        textView.tintColor = EditorTheme.accentUIColor(for: colorScheme)

        applyDisplayAttributes(to: textView, fontSize: fontSize, color: color)
        updateTypingAttributes(in: textView, fontSize: fontSize, colorScheme: colorScheme)
    }

    static func applyDisplayAttributes(
        to textView: UITextView,
        fontSize: CGFloat,
        colorScheme: ColorScheme,
        range: NSRange
    ) {
        let bodyFont = UIFont.systemFont(ofSize: fontSize)
        let color = textColor(for: colorScheme)
        textView.font = bodyFont
        textView.textColor = color
        textView.tintColor = EditorTheme.accentUIColor(for: colorScheme)

        applyDisplayAttributes(to: textView, fontSize: fontSize, color: color, targetRange: range)
        updateTypingAttributes(in: textView, fontSize: fontSize, colorScheme: colorScheme)
    }

    static func updateTypingAttributes(in textView: UITextView, fontSize: CGFloat, colorScheme: ColorScheme) {
        let color = textColor(for: colorScheme)
        let isTitle = isTitleInsertionPoint(textView.selectedRange, in: textView.text)
        textView.typingAttributes = attributes(
            font: font(forTitle: isTitle, bodySize: fontSize),
            color: color,
            paragraphStyle: paragraphStyle(for: fontSize)
        )
    }

    private static func applyDisplayAttributes(
        to textView: UITextView,
        fontSize: CGFloat,
        color: UIColor,
        targetRange: NSRange? = nil
    ) {
        let nsText = textView.text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        guard fullRange.length > 0 else {
            return
        }

        let displayRange = targetRange.map { NSIntersectionRange($0, fullRange) } ?? fullRange
        guard displayRange.length > 0 else {
            return
        }

        let paragraphStyle = paragraphStyle(for: fontSize)
        textView.textStorage.beginEditing()
        textView.textStorage.setAttributes(
            attributes(font: font(forTitle: false, bodySize: fontSize), color: color, paragraphStyle: paragraphStyle),
            range: displayRange
        )

        let titleRange = NSIntersectionRange(displayRange, titleRange(in: nsText))
        if titleRange.length > 0 {
            textView.textStorage.addAttributes(
                attributes(font: font(forTitle: true, bodySize: fontSize), color: color, paragraphStyle: paragraphStyle),
                range: titleRange
            )
        }
        textView.textStorage.endEditing()
    }

    private static func attributes(
        font: UIFont,
        color: UIColor,
        paragraphStyle: NSParagraphStyle
    ) -> [NSAttributedString.Key: Any] {
        [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraphStyle
        ]
    }

    private static func font(forTitle isTitle: Bool, bodySize: CGFloat) -> UIFont {
        if isTitle {
            return UIFont.systemFont(
                ofSize: EditorTypography.titleFontSize(for: bodySize),
                weight: .semibold
            )
        }

        return UIFont.systemFont(ofSize: bodySize)
    }

    private static func paragraphStyle(for fontSize: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = fontSize * 0.48
        return style
    }

    private static func textColor(for colorScheme: ColorScheme) -> UIColor {
        EditorTheme.textUIColor(for: colorScheme)
    }

    private static func titleRange(in text: NSString) -> NSRange {
        let newlineRange = text.range(of: "\n")
        let titleLength = newlineRange.location == NSNotFound ? text.length : newlineRange.location
        return NSRange(location: 0, length: titleLength)
    }

    private static func isTitleInsertionPoint(_ range: NSRange, in text: String) -> Bool {
        let textLength = text.utf16.count
        guard textLength > 0 else {
            return true
        }

        let location = min(max(range.location, 0), textLength)
        guard let newlineLocation = firstNewlineLocation(in: text) else {
            return true
        }

        return location <= newlineLocation
    }

    static func titleRestyleRange(
        from oldBoundary: Int?,
        to newBoundary: Int?,
        textLength: Int
    ) -> NSRange? {
        guard oldBoundary != newBoundary else {
            return nil
        }

        guard let oldBoundary, let newBoundary else {
            return NSRange(location: 0, length: textLength)
        }

        return NSRange(location: 0, length: min(max(oldBoundary, newBoundary), textLength))
    }

    static func firstNewlineLocation(in text: String) -> Int? {
        let utf16 = text.utf16
        guard let index = utf16.firstIndex(of: 10) else {
            return nil
        }

        return utf16.distance(from: utf16.startIndex, to: index)
    }
}
#endif
