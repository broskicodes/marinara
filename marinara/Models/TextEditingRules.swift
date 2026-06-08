//
//  TextEditingRules.swift
//  marinara
//
//  Created by Braeden Hall on 2026-06-07.
//

import Foundation

enum TextEditingRules {
    static func bulletContinuationPrefix(in text: String, selectedRange: NSRange) -> String? {
        guard selectedRange.length == 0 else {
            return nil
        }

        let nsText = text as NSString
        let cursor = min(max(selectedRange.location, 0), nsText.length)
        let lineRange = nsText.lineRange(for: NSRange(location: cursor, length: 0))
        let lengthBeforeCursor = cursor - lineRange.location

        guard lengthBeforeCursor > 0 else {
            return nil
        }

        let lineBeforeCursor = nsText.substring(
            with: NSRange(location: lineRange.location, length: lengthBeforeCursor)
        )

        return bulletContinuationPrefix(inLinePrefix: lineBeforeCursor)
    }

    private static func bulletContinuationPrefix(inLinePrefix text: String) -> String? {
        let indentation = text.prefix { character in
            character == " " || character == "\t"
        }

        let body = text.dropFirst(indentation.count)
        let markers = ["- ", "• "]

        for marker in markers where body.hasPrefix(marker) {
            let content = body.dropFirst(marker.count)
            guard content.contains(where: { !$0.isWhitespace }) else {
                return nil
            }

            return String(indentation) + marker
        }

        return nil
    }
}
