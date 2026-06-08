//
//  FullscreenShortcutView.swift
//  marinara
//
//  Created by Braeden Hall on 2026-06-07.
//

import SwiftUI

#if os(macOS)
import AppKit

struct FullscreenShortcutView: NSViewRepresentable {
    let onToggleFullscreen: () -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.modifierFlags.contains(.command),
               event.modifierFlags.contains(.shift),
               event.charactersIgnoringModifiers == " " {
                onToggleFullscreen()
                return nil
            }

            return event
        }

        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        guard let monitor = coordinator.monitor else {
            return
        }

        NSEvent.removeMonitor(monitor)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator {
        var monitor: Any?
    }
}

#else

struct FullscreenShortcutView: View {
    let onToggleFullscreen: () -> Void

    var body: some View {
        EmptyView()
    }
}

#endif
