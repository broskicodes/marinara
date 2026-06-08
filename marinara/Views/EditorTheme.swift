//
//  EditorTheme.swift
//  marinara
//
//  Created by Braeden Hall on 2026-06-07.
//

import SwiftUI

struct EditorTheme {
    let colorScheme: ColorScheme

    var background: Color {
        colorScheme == .dark ? .black : .white
    }

    var primary: Color {
        colorScheme == .dark
            ? Color(.sRGB, white: 0.90, opacity: 1)
            : Color(.sRGB, white: 0.20, opacity: 1)
    }

    var secondary: Color {
        colorScheme == .dark
            ? Color.gray.opacity(0.78)
            : Color.gray.opacity(0.90)
    }

    var placeholder: Color {
        colorScheme == .dark
            ? Color.gray.opacity(0.58)
            : Color.gray.opacity(0.48)
    }

    var separator: Color {
        Color.gray.opacity(colorScheme == .dark ? 0.34 : 0.24)
    }
}
