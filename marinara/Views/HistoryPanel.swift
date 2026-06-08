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

    @State private var hoveredEntryID: NoteEntry.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("History")
                .font(.system(size: 13))
                .foregroundStyle(theme.secondary)
                .padding(.horizontal, 16)
                .padding(.top, 18)
                .padding(.bottom, 12)

            Rectangle()
                .fill(theme.separator)
                .frame(height: 1)

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(store.entries) { entry in
                        row(for: entry)
                    }
                }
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
    }

    private func row(for entry: NoteEntry) -> some View {
        Button {
            store.selectEntry(entry)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.preview.isEmpty ? "Untitled" : entry.preview)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .foregroundStyle(theme.primary)

                Text(entry.displayDate)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(rowBackground(for: entry))
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .onHover { hovering in
            hoveredEntryID = hovering ? entry.id : nil
        }
    }

    private func rowBackground(for entry: NoteEntry) -> Color {
        if store.selectedEntryID == entry.id {
            return theme.primary.opacity(0.08)
        }

        if hoveredEntryID == entry.id {
            return theme.primary.opacity(0.05)
        }

        return .clear
    }
}
