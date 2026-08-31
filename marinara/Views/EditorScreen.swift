//
//  EditorScreen.swift
//  marinara
//
//  Created by Braeden Hall on 2026-06-07.
//

import SwiftUI

#if os(macOS)
import AppKit
#endif

struct EditorScreen: View {
    @StateObject private var store = EntryStore()
    @StateObject private var themePreferenceStore = ThemePreferenceStore()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    @State private var showingHistory = false
    @State private var hoveringBottomZone = false
    @State private var touchNavVisible = false
    @State private var hoveringNewEntry = false
    @State private var hoveringMarinate = false
    @State private var hoveringHistory = false
    @State private var hoveringTheme = false

    private let editorFontSize = EditorTypography.bodyFontSize

    var body: some View {
        let effectiveColorScheme = effectiveColorScheme
        let theme = EditorTheme(colorScheme: effectiveColorScheme)

        GeometryReader { proxy in
            ZStack(alignment: .bottom) {
                theme.background
                    .ignoresSafeArea()

                FullscreenShortcutView {
                    toggleFullscreen()
                }

                editor(theme: theme, size: proxy.size)

                historyOverlay(theme: theme, size: proxy.size)

                bottomNavHotZone(theme: theme)
            }
        }
        .task {
            store.load()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                themePreferenceStore.refreshFromCloud()
                store.refreshFromDisk()
            case .inactive, .background:
                store.prepareForScenePause()
            @unknown default:
                store.prepareForScenePause()
            }
        }
        .focusedSceneValue(\.newEntryAction) {
            createNewEntry()
        }
        .tint(theme.accent)
        .accentColor(theme.accent)
        .preferredColorScheme(effectiveColorScheme)
    }

    private func editor(theme: EditorTheme, size: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            if let origin = store.selectedEntry?.origin {
                sourceCard(for: origin, theme: theme)
            }

            ZStack(alignment: .topLeading) {
                PlainTextEditor(
                    text: Binding(
                        get: { store.text },
                        set: { store.updateText($0) }
                    ),
                    fontSize: editorFontSize,
                    colorScheme: theme.colorScheme,
                    isEditable: !store.isLoadingSelectedEntry,
                    selectionRequest: store.selectionRequest,
                    onSelectionRequestHandled: { requestID in
                        store.consumeSelectionRequest(requestID)
                    },
                    onMarinateSelection: { range in
                        store.marinateSelection(range)
                    },
                    onSwipeLeft: {
                        openHistory()
                    }
                )

                if store.isLoadingSelectedEntry {
                    ProgressView()
                        .controlSize(.small)
                        .tint(theme.placeholder)
                        .allowsHitTesting(false)
                        .accessibilityLabel("Loading entry")
                } else if store.text.isEmpty {
                    Text("whats up?")
                        .font(.system(size: EditorTypography.titleFontSize(for: editorFontSize), weight: .semibold))
                        .foregroundStyle(theme.placeholder)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: editorWidth(for: size), maxHeight: .infinity)
        .padding(editorInsets(for: size))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.background)
    }

    private func sourceCard(for origin: EntryOrigin, theme: EditorTheme) -> some View {
        let sourceEntry = store.entries.first { $0.id == origin.sourceEntryID }
        let sourceIsLocked = sourceEntry.map(store.isEntryLocked) ?? false
        let canOpenSource = sourceEntry != nil && !sourceIsLocked

        return Button {
            store.openSource(for: origin)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: origin.scope == .excerpt ? "quote.opening" : "doc.text")
                        .font(.system(size: 11, weight: .semibold))

                    Text(origin.scope == .excerpt ? "MARINATED PASSAGE" : "MARINATED ENTRY")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.8)

                    Spacer(minLength: 8)

                    if canOpenSource {
                        Image(systemName: "arrow.up.left")
                            .font(.system(size: 10, weight: .semibold))
                    } else {
                        Text(sourceIsLocked ? "Source in use" : "Source deleted")
                            .font(.system(size: 10, weight: .medium))
                    }
                }
                .foregroundStyle(theme.accent)

                if let excerpt = origin.excerpt {
                    Text(excerpt)
                        .font(.system(size: 13))
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .foregroundStyle(theme.primary)
                }

                Text("From \(origin.sourceTitleSnapshot)")
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .foregroundStyle(theme.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 13)
            .padding(.vertical, 11)
            .background(theme.controlFill)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(theme.separator, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .disabled(!canOpenSource)
        .accessibilityLabel("From \(origin.sourceTitleSnapshot)")
        .help(canOpenSource ? "Open Source Entry" : "Source entry unavailable")
        .onHover { hovering in
            PointerCursor.setPointingHand(hovering && canOpenSource)
        }
    }

    private func historyOverlay(theme: EditorTheme, size: CGSize) -> some View {
        let width = historyWidth(for: size)

        return HStack(spacing: 0) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    closeHistory()
                }

            HistoryPanel(
                store: store,
                theme: theme,
                width: width
            )
            .offset(x: showingHistory ? 0 : width + 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .allowsHitTesting(showingHistory)
        .animation(historyPanelAnimation, value: showingHistory)
        #if !os(macOS)
        .simultaneousGesture(historyCloseGesture)
        #endif
    }

    private func bottomNavHotZone(theme: EditorTheme) -> some View {
        ZStack(alignment: .bottom) {
            Color.clear
                .contentShape(Rectangle())

            if bottomNavVisible {
                BottomNav(
                    theme: theme,
                    hoveringNewEntry: $hoveringNewEntry,
                    hoveringMarinate: $hoveringMarinate,
                    hoveringHistory: $hoveringHistory,
                    hoveringTheme: $hoveringTheme,
                    isDarkMode: theme.colorScheme == .dark,
                    canMarinateEntry: store.canMarinateCurrentEntry,
                    onNewEntry: {
                        createNewEntry()
                    },
                    onMarinateEntry: {
                        marinateCurrentEntry()
                    },
                    onHistory: {
                        withAnimation(historyPanelAnimation) {
                            showingHistory.toggle()
                        }
                    },
                    onToggleTheme: {
                        themePreferenceStore.toggle(from: theme.colorScheme)
                        closeHistory()
                    }
                )
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, bottomNavTrailingPadding)
                .padding(.bottom, bottomNavBottomPadding)
                .transition(.opacity)
            }
        }
        .frame(height: 92)
        .onHover { hovering in
            hoveringBottomZone = hovering
        }
        #if !os(macOS)
        .onTapGesture {
            withAnimation(historyPanelAnimation) {
                if showingHistory {
                    showingHistory = false
                } else {
                    touchNavVisible.toggle()
                }
            }
        }
        #endif
        .animation(.easeInOut(duration: 0.18), value: bottomNavVisible)
    }

    private var bottomNavVisible: Bool {
        #if os(macOS)
        hoveringBottomZone || hoveringNewEntry || hoveringMarinate || hoveringHistory || hoveringTheme
        #else
        touchNavVisible || showingHistory
        #endif
    }

    private var effectiveColorScheme: ColorScheme {
        themePreferenceStore.preference.effectiveColorScheme(systemColorScheme: colorScheme)
    }

    private var bottomNavBottomPadding: CGFloat {
        #if os(macOS)
        18
        #else
        12
        #endif
    }

    private var bottomNavTrailingPadding: CGFloat {
        #if os(macOS)
        28
        #else
        18
        #endif
    }

    private func editorInsets(for size: CGSize) -> EdgeInsets {
        #if os(macOS)
        return EdgeInsets(
            top: macEditorTopPadding,
            leading: 36,
            bottom: 68,
            trailing: showingHistory ? historyWidth(for: size) + 36 : 36
        )
        #else
        return EdgeInsets(
            top: min(max(size.height * 0.08, 34), 72),
            leading: iosEditorSideMargin,
            bottom: 106,
            trailing: iosEditorSideMargin
        )
        #endif
    }

    private var macEditorTopPadding: CGFloat {
        editorFontSize * 3.3
    }

    private var iosEditorSideMargin: CGFloat {
        36
    }

    private func editorWidth(for size: CGSize) -> CGFloat {
        #if os(macOS)
        return min(size.width - 72, 650)
        #else
        return min(size.width - 56, 760)
        #endif
    }

    private func historyWidth(for size: CGSize) -> CGFloat {
        #if os(macOS)
        return min(max(size.width * 0.22, 240), 300)
        #else
        return min(size.width * 0.86, 320)
        #endif
    }

    private var historyPanelAnimation: Animation {
        .smooth(duration: 0.24)
    }

    #if !os(macOS)
    private var historyCloseGesture: some Gesture {
        DragGesture(minimumDistance: 24)
            .onEnded { value in
                let horizontal = value.translation.width
                guard horizontal > 48,
                      abs(horizontal) > abs(value.translation.height) else {
                    return
                }

                closeHistory()
            }
    }
    #endif

    private func toggleFullscreen() {
        #if os(macOS)
        NSApplication.shared.keyWindow?.toggleFullScreen(nil)
        #endif
    }

    private func createNewEntry() {
        store.createNewEntry()
        showingHistory = false
    }

    private func marinateCurrentEntry() {
        store.marinateCurrentEntry()
        showingHistory = false
    }

    private func openHistory() {
        #if !os(macOS)
        guard !showingHistory else {
            return
        }

        withAnimation(historyPanelAnimation) {
            showingHistory = true
        }
        #endif
    }

    private func closeHistory() {
        guard showingHistory else {
            return
        }

        withAnimation(historyPanelAnimation) {
            showingHistory = false
        }
    }
}
