//
//  BottomNav.swift
//  marinara
//
//  Created by Braeden Hall on 2026-06-07.
//

import SwiftUI

struct BottomNav: View {
    let theme: EditorTheme
    @Binding var hoveringNewEntry: Bool
    @Binding var hoveringMarinate: Bool
    @Binding var hoveringHistory: Bool
    @Binding var hoveringTheme: Bool
    let isDarkMode: Bool
    let canMarinateEntry: Bool
    let onNewEntry: () -> Void
    let onMarinateEntry: () -> Void
    let onHistory: () -> Void
    let onToggleTheme: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onNewEntry) {
                Text("New Entry")
                    .font(.system(size: 13))
            }
            .buttonStyle(.plain)
            .foregroundStyle(hoveringNewEntry ? theme.accent : theme.iconFaded)
            .onHover { hovering in
                hoveringNewEntry = hovering
                PointerCursor.setPointingHand(hovering)
            }

            Text("•")
                .font(.system(size: 13))
                .foregroundStyle(theme.separator)

            Button(action: onMarinateEntry) {
                Text("Marinate")
                    .font(.system(size: 13))
            }
            .buttonStyle(.plain)
            .foregroundStyle(hoveringMarinate && canMarinateEntry ? theme.accent : theme.iconFaded)
            .disabled(!canMarinateEntry)
            .opacity(canMarinateEntry ? 1 : 0.45)
            .help("Marinate Entry")
            .accessibilityLabel("Marinate Entry")
            .onHover { hovering in
                hoveringMarinate = hovering
                PointerCursor.setPointingHand(hovering && canMarinateEntry)
            }

            Text("•")
                .font(.system(size: 13))
                .foregroundStyle(theme.separator)

            Button(action: onHistory) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 13))
            }
            .buttonStyle(.plain)
            .foregroundStyle(hoveringHistory ? theme.accent : theme.iconFaded)
            .onHover { hovering in
                hoveringHistory = hovering
                PointerCursor.setPointingHand(hovering)
            }

            Text("•")
                .font(.system(size: 13))
                .foregroundStyle(theme.separator)

            Button(action: onToggleTheme) {
                Image(systemName: isDarkMode ? "sun.max.fill" : "moon.fill")
                    .font(.system(size: 13))
            }
            .buttonStyle(.plain)
            .foregroundStyle(hoveringTheme ? theme.accent : theme.iconFaded)
            .onHover { hovering in
                hoveringTheme = hovering
                PointerCursor.setPointingHand(hovering)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(theme.background.opacity(0.92))
    }
}
