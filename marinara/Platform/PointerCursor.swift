//
//  PointerCursor.swift
//  marinara
//
//  Created by Braeden Hall on 2026-06-07.
//

import SwiftUI

#if os(macOS)
import AppKit
#endif

enum PointerCursor {
    static func setPointingHand(_ active: Bool) {
        #if os(macOS)
        if active {
            NSCursor.pointingHand.push()
        } else {
            NSCursor.pop()
        }
        #endif
    }
}
