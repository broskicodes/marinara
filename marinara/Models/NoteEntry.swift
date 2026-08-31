//
//  NoteEntry.swift
//  marinara
//
//  Created by Braeden Hall on 2026-06-07.
//

import Foundation
import CryptoKit

nonisolated struct EntryOrigin: Codable, Equatable, Sendable {
    enum Scope: String, Codable, Sendable {
        case excerpt
        case fullEntry
    }

    let scope: Scope
    let sourceEntryID: UUID
    let sourceTitleSnapshot: String
    let excerpt: String?
    let utf16Location: Int?
    let utf16Length: Int?
    let prefix: String?
    let suffix: String?
    let sourceContentHash: String
    let capturedAt: Date

    static func excerpt(
        sourceEntryID: UUID,
        sourceText: String,
        selectedRange: NSRange,
        capturedAt: Date = Date()
    ) -> EntryOrigin? {
        guard selectedRange.length > 0,
              let range = Range(selectedRange, in: sourceText) else {
            return nil
        }

        let excerpt = String(sourceText[range])
        guard excerpt.contains(where: { !$0.isWhitespace }) else {
            return nil
        }

        return EntryOrigin(
            scope: .excerpt,
            sourceEntryID: sourceEntryID,
            sourceTitleSnapshot: NoteEntry.title(for: sourceText),
            excerpt: excerpt,
            utf16Location: selectedRange.location,
            utf16Length: selectedRange.length,
            prefix: String(sourceText[..<range.lowerBound].suffix(64)),
            suffix: String(sourceText[range.upperBound...].prefix(64)),
            sourceContentHash: contentHash(for: sourceText),
            capturedAt: capturedAt
        )
    }

    static func fullEntry(
        sourceEntryID: UUID,
        sourceText: String,
        capturedAt: Date = Date()
    ) -> EntryOrigin {
        EntryOrigin(
            scope: .fullEntry,
            sourceEntryID: sourceEntryID,
            sourceTitleSnapshot: NoteEntry.title(for: sourceText),
            excerpt: nil,
            utf16Location: nil,
            utf16Length: nil,
            prefix: nil,
            suffix: nil,
            sourceContentHash: contentHash(for: sourceText),
            capturedAt: capturedAt
        )
    }

    func selectionRange(in sourceText: String) -> NSRange {
        guard scope == .excerpt,
              let excerpt,
              !excerpt.isEmpty else {
            return NSRange(location: 0, length: 0)
        }

        let nsText = sourceText as NSString
        if let utf16Location,
           let utf16Length,
           utf16Location >= 0,
           utf16Length >= 0,
           utf16Location <= nsText.length,
           utf16Length <= nsText.length - utf16Location {
            let savedRange = NSRange(location: utf16Location, length: utf16Length)
            if nsText.substring(with: savedRange) == excerpt {
                return savedRange
            }
        }

        var searchRange = NSRange(location: 0, length: nsText.length)
        var bestMatch: NSRange?
        var bestContextScore = -1
        var bestDistance = Int.max
        let expectedLocation = utf16Location ?? 0

        while searchRange.length > 0 {
            let match = nsText.range(of: excerpt, options: [], range: searchRange)
            guard match.location != NSNotFound else {
                break
            }

            let prefixLength = min(((prefix ?? "") as NSString).length, match.location)
            let actualPrefix = nsText.substring(with: NSRange(
                location: match.location - prefixLength,
                length: prefixLength
            ))
            let matchEnd = match.location + match.length
            let suffixLength = min(((suffix ?? "") as NSString).length, nsText.length - matchEnd)
            let actualSuffix = nsText.substring(with: NSRange(
                location: matchEnd,
                length: suffixLength
            ))
            let contextScore = (prefix.map(actualPrefix.hasSuffix) == true ? 1 : 0) +
                (suffix.map(actualSuffix.hasPrefix) == true ? 1 : 0)
            let distance = abs(match.location - expectedLocation)

            if contextScore > bestContextScore ||
                (contextScore == bestContextScore && distance < bestDistance) {
                bestMatch = match
                bestContextScore = contextScore
                bestDistance = distance
            }

            let nextLocation = match.location + max(match.length, 1)
            guard nextLocation <= nsText.length else {
                break
            }
            searchRange = NSRange(location: nextLocation, length: nsText.length - nextLocation)
        }

        return bestMatch ?? NSRange(location: 0, length: 0)
    }

    private static func contentHash(for text: String) -> String {
        SHA256.hash(data: Data(text.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

nonisolated struct EditorSelectionRequest: Equatable, Sendable {
    let id: UUID
    let range: NSRange

    init(range: NSRange) {
        self.id = UUID()
        self.range = range
    }
}

nonisolated struct NoteEntry: Identifiable, Equatable, Sendable {
    let id: UUID
    let createdAt: Date
    var updatedAt: Date
    let fileName: String
    var fileSize: Int64
    var preview: String
    var origin: EntryOrigin?

    static let fileExtension = "txt"

    static func create(now: Date = Date(), origin: EntryOrigin? = nil) -> NoteEntry {
        let id = UUID()
        return NoteEntry(
            id: id,
            createdAt: now,
            updatedAt: now,
            fileName: "\(fileStamp(for: now))_\(id.uuidString).\(fileExtension)",
            fileSize: 0,
            preview: "",
            origin: origin
        )
    }

    static func fromFile(url: URL, content: String, origin: EntryOrigin?) -> NoteEntry? {
        guard let id = id(from: url.lastPathComponent) else {
            return nil
        }

        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .fileSizeKey])
        // The filename is stamped once when the entry is created. Filesystem
        // birth dates can be reset when iCloud recreates or migrates a file.
        let createdAt = createdAt(from: url.lastPathComponent) ?? values?.creationDate ?? Date()
        let updatedAt = values?.contentModificationDate ?? createdAt
        let fileSize = values?.fileSize.map(Int64.init) ?? Int64(content.utf8.count)

        return NoteEntry(
            id: id,
            createdAt: createdAt,
            updatedAt: updatedAt,
            fileName: url.lastPathComponent,
            fileSize: fileSize,
            preview: preview(for: content),
            origin: origin
        )
    }

    static func title(for text: String) -> String {
        let title = String(text.prefix { $0 != "\n" && $0 != "\r" })
            .trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? "Untitled" : title
    }

    static func preview(for text: String) -> String {
        let maxPreviewLength = 80
        var preview = ""
        var hasStartedPreview = false
        var isTruncated = false

        for character in text {
            if character == "\n" || character == "\r" {
                break
            }

            if !hasStartedPreview {
                guard !character.isWhitespace else {
                    continue
                }

                hasStartedPreview = true
            }

            preview.append(character)

            if preview.count > maxPreviewLength {
                preview.removeLast()
                isTruncated = true
                break
            }
        }

        preview = preview.trimmingCharacters(in: .whitespaces)
        return isTruncated ? preview + "..." : preview
    }

    var displayDate: String {
        updatedDisplayDate
    }

    var updatedDisplayDate: String {
        Self.displayFormatter.string(from: updatedAt)
    }

    var createdDisplayDate: String {
        Self.displayFormatter.string(from: createdAt)
    }

    private static func id(from fileName: String) -> UUID? {
        let name = (fileName as NSString).deletingPathExtension
        guard let uuidPart = name.split(separator: "_").last else {
            return nil
        }

        return UUID(uuidString: String(uuidPart))
    }

    private static func createdAt(from fileName: String) -> Date? {
        let name = (fileName as NSString).deletingPathExtension
        guard let stamp = name.split(separator: "_").first else {
            return nil
        }

        return fileFormatter.date(from: String(stamp))
    }

    private static func fileStamp(for date: Date) -> String {
        fileFormatter.string(from: date)
    }

    private static var fileFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HH-mm-ss"
        return formatter
    }

    private static var displayFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, h:mm a"
        return formatter
    }
}
