//
//  HistoryPanel.swift
//  marinara
//
//  Created by Braeden Hall on 2026-06-07.
//

import SwiftUI

struct HistoryPanel: View {
    @ObservedObject var store: EntryStore
    let theme: EditorTheme
    let width: CGFloat

    @AppStorage("historySortMode") private var historySortMode = HistorySortMode.updated.rawValue

    @State private var entryPendingDeletion: NoteEntry?

    private var sortMode: HistorySortMode {
        HistorySortMode(rawValue: historySortMode) ?? .updated
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header

            Rectangle()
                .fill(theme.separator)
                .frame(height: 1)

            ScrollView {
                VStack(spacing: 0) {
                    ForEach(displayedEntries) { entry in
                        HistoryEntryRow(
                            entry: entry,
                            theme: theme,
                            sortMode: sortMode,
                            isSelected: store.selectedEntryID == entry.id,
                            isLocked: store.isEntryLocked(entry),
                            onSelect: {
                                withAnimation(historyAnimation) {
                                    store.selectEntry(entry)
                                }
                            },
                            onRequestDelete: {
                                showDeleteConfirmation(for: entry)
                            }
                        )
                        .transition(rowTransition)
                    }
                }
                .animation(historyAnimation, value: displayedEntryIDs)
                .animation(historyAnimation, value: store.selectedEntryID)
                .animation(historyAnimation, value: store.lockedEntryIDs)
                .animation(historyAnimation, value: historySortMode)
            }
            .scrollIndicators(.never)
        }
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .background(theme.background)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(theme.separator)
                .frame(width: 1)
        }
        .overlay {
            if let entryPendingDeletion {
                deleteConfirmation(for: entryPendingDeletion)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }
        }
        .animation(.easeInOut(duration: 0.16), value: entryPendingDeletion?.id)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("History")
                .font(.system(size: 13))
                .foregroundStyle(theme.secondary)

            Spacer(minLength: 0)

            Button(action: toggleSortMode) {
                Image(systemName: sortMode.iconName)
                    .font(.system(size: 11))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.primary)
            .background(theme.primary.opacity(0.07))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .accessibilityLabel(sortMode.accessibilityLabel)
            .help(sortMode.accessibilityLabel)
            .onHover { hovering in
                PointerCursor.setPointingHand(hovering)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 14)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var displayedEntries: [NoteEntry] {
        let selectedID = store.selectedEntryID
        let selectedEntry = selectedID.flatMap { id in
            store.entries.first { $0.id == id }
        }

        let sortedEntries = store.entries
            .filter { $0.id != selectedID }
            .sorted { lhs, rhs in
                let lhsDate = sortMode.date(for: lhs)
                let rhsDate = sortMode.date(for: rhs)

                if lhsDate != rhsDate {
                    return lhsDate > rhsDate
                }

                return lhs.id.uuidString < rhs.id.uuidString
            }

        if let selectedEntry {
            return [selectedEntry] + sortedEntries
        }

        return sortedEntries
    }

    private var displayedEntryIDs: [NoteEntry.ID] {
        displayedEntries.map(\.id)
    }

    private var historyAnimation: Animation {
        .smooth(duration: 0.22)
    }

    private var rowTransition: AnyTransition {
        .asymmetric(
            insertion: .opacity.combined(with: .move(edge: .top)),
            removal: .opacity.combined(with: .scale(scale: 0.98))
        )
    }

    private func toggleSortMode() {
        withAnimation(historyAnimation) {
            historySortMode = sortMode.toggled.rawValue
        }
    }

    private func showDeleteConfirmation(for entry: NoteEntry) {
        withAnimation(.easeInOut(duration: 0.16)) {
            entryPendingDeletion = entry
        }
    }

    private func dismissDeleteConfirmation() {
        withAnimation(.easeInOut(duration: 0.16)) {
            entryPendingDeletion = nil
        }
    }

    private func confirmDelete(_ entry: NoteEntry) {
        withAnimation(historyAnimation) {
            entryPendingDeletion = nil
            store.deleteEntry(entry)
        }
    }

    private func deleteConfirmation(for entry: NoteEntry) -> some View {
        ZStack {
            Color.black.opacity(theme.colorScheme == .dark ? 0.42 : 0.18)
                .onTapGesture {
                    dismissDeleteConfirmation()
                }

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "trash")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.secondary)

                    Text("Delete entry?")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(theme.primary)
                }

                Text(entry.preview.isEmpty ? "Untitled" : entry.preview)
                    .font(.system(size: 13))
                    .lineLimit(2)
                    .foregroundStyle(theme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 8) {
                    Button(action: dismissDeleteConfirmation) {
                        Text("Cancel")
                            .font(.system(size: 13, weight: .medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.primary)
                    .background(theme.primary.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                    Button {
                        confirmDelete(entry)
                    } label: {
                        Label("Delete", systemImage: "trash")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.primary)
                    .background(theme.primary.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            .padding(16)
            .frame(width: max(width - 44, 210))
            .background(dialogBackground)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(theme.separator, lineWidth: 1)
            }
            .shadow(color: Color.black.opacity(theme.colorScheme == .dark ? 0.36 : 0.16), radius: 22, x: 0, y: 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var dialogBackground: Color {
        theme.colorScheme == .dark
            ? Color(.sRGB, white: 0.08, opacity: 1)
            : Color(.sRGB, white: 1, opacity: 1)
    }

}

private struct HistoryEntryRow: View {
    let entry: NoteEntry
    let theme: EditorTheme
    let sortMode: HistorySortMode
    let isSelected: Bool
    let isLocked: Bool
    let onSelect: () -> Void
    let onRequestDelete: () -> Void

    @State private var isHovered = false
    @State private var dragTranslation: CGFloat = 0

    private let actionWidth: CGFloat = 68

    var body: some View {
        #if os(macOS)
        rowContent(showInlineDelete: isHovered)
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.12)) {
                    isHovered = hovering
                }
                PointerCursor.setPointingHand(hovering && !isLocked)
            }
        #else
        ZStack(alignment: .trailing) {
            swipeDeleteCue

            rowContent(showInlineDelete: false)
                .offset(x: rowOffset)
        }
        .clipped()
        .simultaneousGesture(swipeGesture)
        #endif
    }

    private func rowContent(showInlineDelete: Bool) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.preview.isEmpty ? "Untitled" : entry.preview)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .foregroundStyle(isLocked ? theme.secondary.opacity(0.62) : theme.primary)

                Text(dateText)
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .foregroundStyle(theme.secondary.opacity(isLocked ? 0.58 : 1))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                guard !isLocked else {
                    return
                }

                onSelect()
            }

            if isLocked {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.secondary.opacity(0.62))
                    .accessibilityLabel("Locked")
            }

            #if os(macOS)
            Button(action: onRequestDelete) {
                Image(systemName: "trash")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.secondary)
            .opacity(showInlineDelete && !isLocked ? 1 : 0)
            .allowsHitTesting(showInlineDelete && !isLocked)
            .accessibilityHidden(!showInlineDelete || isLocked)
            .help("Delete")
            #endif
        }
        .padding(.leading, 16)
        .padding(.trailing, 14)
        .padding(.vertical, 10)
        .background {
            ZStack {
                theme.background
                rowTint
            }
        }
    }

    #if !os(macOS)
    private var swipeDeleteCue: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)

            Image(systemName: "trash")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(theme.secondary)
                .frame(width: actionWidth)
                .frame(maxHeight: .infinity)
                .accessibilityHidden(true)
                .background(theme.primary.opacity(0.08))
                .opacity(isLocked ? 0 : 1)
        }
    }

    private var swipeGesture: some Gesture {
        DragGesture(minimumDistance: 16)
            .onChanged { value in
                guard !isLocked else {
                    return
                }

                guard abs(value.translation.width) > abs(value.translation.height) else {
                    return
                }

                dragTranslation = value.translation.width
            }
            .onEnded { value in
                guard !isLocked else {
                    dragTranslation = 0
                    return
                }

                let horizontal = value.translation.width
                let shouldRequestDelete = horizontal < -36

                withAnimation(.easeOut(duration: 0.16)) {
                    dragTranslation = 0
                }

                if shouldRequestDelete {
                    onRequestDelete()
                }
            }
    }

    private var rowOffset: CGFloat {
        min(0, max(-actionWidth, dragTranslation))
    }
    #endif

    private var rowTint: Color {
        if isLocked {
            return theme.primary.opacity(0.03)
        }

        if isSelected {
            return theme.primary.opacity(0.10)
        }

        if isHovered {
            return theme.primary.opacity(0.05)
        }

        return .clear
    }

    private var dateText: String {
        switch sortMode {
        case .updated:
            return entry.updatedDisplayDate
        case .created:
            return entry.createdDisplayDate
        }
    }

}

private enum HistorySortMode: String {
    case updated
    case created

    var toggled: HistorySortMode {
        switch self {
        case .updated:
            return .created
        case .created:
            return .updated
        }
    }

    var iconName: String {
        switch self {
        case .updated:
            return "clock.arrow.circlepath"
        case .created:
            return "calendar"
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .updated:
            return "Sorted by Last Modified"
        case .created:
            return "Sorted by Created Date"
        }
    }

    func date(for entry: NoteEntry) -> Date {
        switch self {
        case .updated:
            return entry.updatedAt
        case .created:
            return entry.createdAt
        }
    }
}
