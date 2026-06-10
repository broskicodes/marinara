//
//  NoteEntry.swift
//  marinara
//
//  Created by Braeden Hall on 2026-06-07.
//

import Foundation

nonisolated struct NoteEntry: Identifiable, Equatable, Sendable {
    let id: UUID
    let createdAt: Date
    var updatedAt: Date
    let fileName: String
    var fileSize: Int64
    var preview: String

    static let fileExtension = "txt"

    static func create(now: Date = Date()) -> NoteEntry {
        let id = UUID()
        return NoteEntry(
            id: id,
            createdAt: now,
            updatedAt: now,
            fileName: "\(fileStamp(for: now))_\(id.uuidString).\(fileExtension)",
            fileSize: 0,
            preview: ""
        )
    }

    static func fromFile(url: URL, content: String) -> NoteEntry? {
        guard let id = id(from: url.lastPathComponent) else {
            return nil
        }

        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .fileSizeKey])
        let createdAt = values?.creationDate ?? createdAt(from: url.lastPathComponent) ?? Date()
        let updatedAt = values?.contentModificationDate ?? createdAt
        let fileSize = values?.fileSize.map(Int64.init) ?? Int64(content.utf8.count)

        return NoteEntry(
            id: id,
            createdAt: createdAt,
            updatedAt: updatedAt,
            fileName: url.lastPathComponent,
            fileSize: fileSize,
            preview: preview(for: content)
        )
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
