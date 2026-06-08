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
    let onSwipeLeft: () -> Void

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.updateStyle(fontSize: fontSize, colorScheme: colorScheme)

        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true

        let textView = BulletNSTextView()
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
        textView.allowsUndo = true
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

        context.coordinator.updateStyle(fontSize: fontSize, colorScheme: colorScheme)

        if textView.string != text {
            let selectedRange = textView.selectedRange()
            textView.string = text
            textView.setSelectedRange(NSRange(location: min(selectedRange.location, (text as NSString).length), length: 0))
        }

        configure(textView)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, fontSize: fontSize, colorScheme: colorScheme)
    }

    private func configure(_ textView: NSTextView) {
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
        EditorTextStyler.apply(to: textView, fontSize: fontSize, colorScheme: colorScheme)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding var text: String
        weak var textView: NSTextView?
        private var fontSize: CGFloat
        private var colorScheme: ColorScheme

        init(text: Binding<String>, fontSize: CGFloat, colorScheme: ColorScheme) {
            _text = text
            self.fontSize = fontSize
            self.colorScheme = colorScheme
        }

        func updateStyle(fontSize: CGFloat, colorScheme: ColorScheme) {
            self.fontSize = fontSize
            self.colorScheme = colorScheme
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else {
                return
            }

            text = textView.string
            EditorTextStyler.apply(to: textView, fontSize: fontSize, colorScheme: colorScheme)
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
        textView.insertionPointColor = color

        applyDisplayAttributes(to: textView, fontSize: fontSize, color: color)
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

    private static func applyDisplayAttributes(to textView: NSTextView, fontSize: CGFloat, color: NSColor) {
        guard let textStorage = textView.textStorage else {
            return
        }

        let nsText = textView.string as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        guard fullRange.length > 0 else {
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
            range: fullRange
        )

        let titleRange = titleRange(in: nsText)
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
        colorScheme == .dark
            ? NSColor(calibratedWhite: 0.90, alpha: 1)
            : NSColor(calibratedWhite: 0.20, alpha: 1)
    }

    private static func titleRange(in text: NSString) -> NSRange {
        let newlineRange = text.range(of: "\n")
        let titleLength = newlineRange.location == NSNotFound ? text.length : newlineRange.location
        return NSRange(location: 0, length: titleLength)
    }

    private static func isTitleInsertionPoint(_ range: NSRange, in text: String) -> Bool {
        let nsText = text as NSString
        guard nsText.length > 0 else {
            return true
        }

        let location = min(max(range.location, 0), nsText.length)
        let newlineRange = nsText.range(of: "\n")
        guard newlineRange.location != NSNotFound else {
            return true
        }

        return location <= newlineRange.location
    }
}

private final class BulletNSTextView: NSTextView {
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
    let onSwipeLeft: () -> Void

    func makeUIView(context: Context) -> UITextView {
        context.coordinator.updateStyle(fontSize: fontSize, colorScheme: colorScheme)
        context.coordinator.updateSwipeHandler(onSwipeLeft)

        let textView = UITextView()
        textView.delegate = context.coordinator
        context.coordinator.textView = textView
        textView.text = text
        textView.backgroundColor = .clear
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainerInset = .zero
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
        context.coordinator.updateStyle(fontSize: fontSize, colorScheme: colorScheme)
        context.coordinator.updateSwipeHandler(onSwipeLeft)
        context.coordinator.textView = textView

        if textView.text != text {
            let selectedRange = textView.selectedRange
            textView.text = text
            textView.selectedRange = NSRange(location: min(selectedRange.location, (text as NSString).length), length: 0)
        }

        configure(textView)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, fontSize: fontSize, colorScheme: colorScheme, onSwipeLeft: onSwipeLeft)
    }

    private func configure(_ textView: UITextView) {
        textView.autocorrectionType = .no
        textView.autocapitalizationType = .none
        textView.spellCheckingType = .no
        textView.smartDashesType = .no
        textView.smartQuotesType = .no
        textView.smartInsertDeleteType = .no
        EditorTextStyler.apply(to: textView, fontSize: fontSize, colorScheme: colorScheme)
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

        init(
            text: Binding<String>,
            fontSize: CGFloat,
            colorScheme: ColorScheme,
            onSwipeLeft: @escaping () -> Void
        ) {
            _text = text
            self.fontSize = fontSize
            self.colorScheme = colorScheme
            self.onSwipeLeft = onSwipeLeft
        }

        func updateStyle(fontSize: CGFloat, colorScheme: ColorScheme) {
            self.fontSize = fontSize
            self.colorScheme = colorScheme
        }

        func updateSwipeHandler(_ onSwipeLeft: @escaping () -> Void) {
            self.onSwipeLeft = onSwipeLeft
        }

        func textViewDidChange(_ textView: UITextView) {
            text = textView.text
            EditorTextStyler.apply(to: textView, fontSize: fontSize, colorScheme: colorScheme)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            EditorTextStyler.updateTypingAttributes(in: textView, fontSize: fontSize, colorScheme: colorScheme)
        }

        func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText: String
        ) -> Bool {
            guard replacementText == "\n",
                  let prefix = TextEditingRules.bulletContinuationPrefix(in: textView.text, selectedRange: range),
                  !prefix.isEmpty,
                  let textRange = Range(range, in: textView.text) else {
                return true
            }

            let nextText = textView.text.replacingCharacters(in: textRange, with: "\n" + prefix)
            textView.text = nextText
            text = nextText

            let cursor = range.location + 1 + (prefix as NSString).length
            textView.selectedRange = NSRange(location: cursor, length: 0)
            EditorTextStyler.apply(to: textView, fontSize: fontSize, colorScheme: colorScheme)
            return false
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
        textView.tintColor = color

        applyDisplayAttributes(to: textView, fontSize: fontSize, color: color)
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

    private static func applyDisplayAttributes(to textView: UITextView, fontSize: CGFloat, color: UIColor) {
        let nsText = textView.text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        guard fullRange.length > 0 else {
            return
        }

        let paragraphStyle = paragraphStyle(for: fontSize)
        textView.textStorage.beginEditing()
        textView.textStorage.setAttributes(
            attributes(font: font(forTitle: false, bodySize: fontSize), color: color, paragraphStyle: paragraphStyle),
            range: fullRange
        )

        let titleRange = titleRange(in: nsText)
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
        colorScheme == .dark
            ? UIColor(white: 0.90, alpha: 1)
            : UIColor(white: 0.20, alpha: 1)
    }

    private static func titleRange(in text: NSString) -> NSRange {
        let newlineRange = text.range(of: "\n")
        let titleLength = newlineRange.location == NSNotFound ? text.length : newlineRange.location
        return NSRange(location: 0, length: titleLength)
    }

    private static func isTitleInsertionPoint(_ range: NSRange, in text: String) -> Bool {
        let nsText = text as NSString
        guard nsText.length > 0 else {
            return true
        }

        let location = min(max(range.location, 0), nsText.length)
        let newlineRange = nsText.range(of: "\n")
        guard newlineRange.location != NSNotFound else {
            return true
        }

        return location <= newlineRange.location
    }
}
#endif
