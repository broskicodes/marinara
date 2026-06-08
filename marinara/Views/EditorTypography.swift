//
//  EditorTypography.swift
//  marinara
//
//  Created by Braeden Hall on 2026-06-07.
//

import SwiftUI

enum EditorTypography {
    static let bodyFontSize: CGFloat = 18

    static func titleFontSize(for bodyFontSize: CGFloat) -> CGFloat {
        bodyFontSize + 4
    }
}
