//
//  EditorTheme.swift
//  marinara
//
//  Created by Braeden Hall on 2026-06-07.
//

import SwiftUI

#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

struct EditorTheme {
    let colorScheme: ColorScheme

    var background: Color {
        colorScheme == .dark ? Self.darkRed.color : Self.cream.color
    }

    var primary: Color {
        Self.textColor(for: colorScheme)
    }

    var secondary: Color {
        colorScheme == .dark
            ? Self.cream.color.opacity(0.72)
            : Self.deepRed.color.opacity(0.74)
    }

    var iconFaded: Color {
        colorScheme == .dark
            ? Self.peach.color.opacity(0.78)
            : Self.logoRed.color.opacity(0.78)
    }

    var accent: Color {
        Self.accentColor(for: colorScheme)
    }

    var placeholder: Color {
        colorScheme == .dark
            ? Self.cream.color.opacity(0.42)
            : Self.deepRed.color.opacity(0.36)
    }

    var separator: Color {
        colorScheme == .dark
            ? Self.cream.color.opacity(0.22)
            : Self.logoRed.color.opacity(0.22)
    }

    var controlFill: Color {
        accent.opacity(colorScheme == .dark ? 0.18 : 0.10)
    }

    var rowSelectedFill: Color {
        accent.opacity(colorScheme == .dark ? 0.22 : 0.14)
    }

    var rowHoveredFill: Color {
        accent.opacity(colorScheme == .dark ? 0.14 : 0.08)
    }

    var rowLockedFill: Color {
        primary.opacity(colorScheme == .dark ? 0.07 : 0.05)
    }

    var dialogBackground: Color {
        colorScheme == .dark ? Self.dialogRed.color : Self.lightDialog.color
    }

    var scrim: Color {
        Color.black.opacity(colorScheme == .dark ? 0.34 : 0.20)
    }

    var shadow: Color {
        Color.black.opacity(colorScheme == .dark ? 0.34 : 0.14)
    }

    static func textColor(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? cream.color : darkRed.color
    }

    static func accentColor(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark ? peach.color : logoRed.color
    }

    #if os(macOS)
    static func textNSColor(for colorScheme: ColorScheme) -> NSColor {
        colorScheme == .dark ? cream.nsColor : darkRed.nsColor
    }

    static func accentNSColor(for colorScheme: ColorScheme) -> NSColor {
        colorScheme == .dark ? peach.nsColor : logoRed.nsColor
    }

    static func selectionBackgroundNSColor(for colorScheme: ColorScheme) -> NSColor {
        colorScheme == .dark
            ? cream.nsColor.withAlphaComponent(0.24)
            : logoRed.nsColor.withAlphaComponent(0.22)
    }

    static func selectionTextNSColor(for colorScheme: ColorScheme) -> NSColor {
        textNSColor(for: colorScheme)
    }
    #elseif canImport(UIKit)
    static func textUIColor(for colorScheme: ColorScheme) -> UIColor {
        colorScheme == .dark ? cream.uiColor : darkRed.uiColor
    }

    static func accentUIColor(for colorScheme: ColorScheme) -> UIColor {
        colorScheme == .dark ? peach.uiColor : logoRed.uiColor
    }
    #endif

    private static let logoRed = ThemeRGB(red: 0.725, green: 0.137, blue: 0.082)
    private static let darkRed = ThemeRGB(red: 0.353, green: 0.071, blue: 0.047)
    private static let deepRed = ThemeRGB(red: 0.184, green: 0.043, blue: 0.027)
    private static let dialogRed = ThemeRGB(red: 0.427, green: 0.096, blue: 0.063)
    private static let cream = ThemeRGB(red: 0.984, green: 0.914, blue: 0.820)
    private static let peach = ThemeRGB(red: 0.945, green: 0.798, blue: 0.710)
    private static let lightDialog = ThemeRGB(red: 1.000, green: 0.953, blue: 0.882)
}

private struct ThemeRGB {
    let red: Double
    let green: Double
    let blue: Double

    var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: 1)
    }

    #if os(macOS)
    var nsColor: NSColor {
        NSColor(srgbRed: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: 1)
    }
    #elseif canImport(UIKit)
    var uiColor: UIColor {
        UIColor(red: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: 1)
    }
    #endif
}
