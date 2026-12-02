// ComputerUseDisplays.swift
// ChappieCore
//
// WHY THIS FILE:
// One question the screen tools ask of AppKit: which CoreGraphics display id belongs to an NSScreen.
// Kept on its own so the capture code does not depend on a file full of unrelated geometry.

import Foundation
import AppKit

extension ToolExecutionService {

    @MainActor
    static func displayID(of screen: NSScreen) -> CGDirectDisplayID {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
            as? CGDirectDisplayID ?? CGMainDisplayID()
    }
}
