// ComputerUseCapture.swift
// ChappieCore
//
// The only place that turns a screen into pixels. Two subjects, one machinery: a whole display
// (computer_screen) and a single window (computer_window, and the picture computer_window_act
// returns). Compression is NOT done here — the caller hands the image to ImageDownscaler, so every
// picture the model sees still has exactly one encoder.
//
// Why a window can be captured without being in front: ScreenCaptureKit draws a window from its own
// surface by id. Measured on this machine — a covered Xcode window captures in 26 ms, and a minimised
// Calculator window (isOnScreen=false) still captures real content rather than an empty frame. So the
// model never has to raise a window to look at it, which is the whole point of addressing elements.

import Foundation
import CoreGraphics
import ScreenCaptureKit

struct Captured: Sendable {
    let image: CGImage
    /// The system returned a picture with no visible content at all — a window that has no surface.
    /// Measured case: a 1710×34 untitled backdrop strip captures as fully transparent, silently.
    let isBlank: Bool
}

enum ComputerCaptureError: LocalizedError, Equatable {
    case captureFailed(String)
    case windowGone(CGWindowID)
    case displayGone(CGDirectDisplayID)

    var errorDescription: String? {
        switch self {
        case .captureFailed(let what):
            return "Screen capture failed for \(what). If System Settings → Privacy & Security → "
                + "Screen & System Audio Recording does not list Chappie, grant it and try again."
        case .windowGone(let id):
            return "Window \(id) is not open any more, so there is nothing to capture. "
                + "Ask computer_window for the current window list."
        case .displayGone(let id):
            return "Display \(id) is not attached any more."
        }
    }
}

enum ComputerCapture {

    /// Grid used to decide whether a capture holds any visible content. Sampling a 23×23 grid costs
    /// nothing and cannot miss a blank window: a transparent capture is transparent everywhere.
    static let blankSampleSide = 23

    // MARK: - Window

    /// Captures one window in native pixels. The window does not need to be frontmost or uncovered.
    static func window(_ id: CGWindowID) async throws -> Captured {
        let content = try await SCShareableContent.excludingDesktopWindows(
            false, onScreenWindowsOnly: false
        )
        guard let target = content.windows.first(where: { $0.windowID == id }) else {
            throw ComputerCaptureError.windowGone(id)
        }
        // Capture at native pixels: the model reads UI text, and downscaling is ImageDownscaler's job,
        // so it must not happen twice with two different caps.
        return try await capture(filter: SCContentFilter(desktopIndependentWindow: target))
    }

    // MARK: - Display

    /// Captures a whole display, optionally with the real system cursor drawn in.
    /// The cursor is only for the model's own orientation on the overview; nothing is ever aimed by it.
    static func display(_ displayID: CGDirectDisplayID, includeCursor: Bool) async throws -> Captured {
        let content = try await SCShareableContent.excludingDesktopWindows(
            false, onScreenWindowsOnly: false
        )
        guard let target = content.displays.first(where: { $0.displayID == displayID }) else {
            throw ComputerCaptureError.displayGone(displayID)
        }
        return try await capture(
            filter: SCContentFilter(display: target, excludingWindows: []),
            includeCursor: includeCursor
        )
    }

    // MARK: - Shared

    private static func capture(filter: SCContentFilter, includeCursor: Bool = false) async throws -> Captured {
        let config = SCStreamConfiguration()
        // The filter's own pixel scale is the display's; leaving width/height unset makes SCKit choose
        // a default size and distort the aspect ratio.
        let scale = CGFloat(filter.pointPixelScale)
        config.width = Int((filter.contentRect.width * scale).rounded())
        config.height = Int((filter.contentRect.height * scale).rounded())
        config.showsCursor = includeCursor
        config.capturesShadowsOnly = false
        config.colorSpaceName = CGColorSpace.sRGB as CFString
        config.pixelFormat = kCVPixelFormatType_32BGRA
        do {
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: filter, configuration: config
            )
            return Captured(image: image, isBlank: isBlank(image))
        } catch {
            throw ComputerCaptureError.captureFailed("\(config.width)×\(config.height) pixels")
        }
    }

    // MARK: - Blank detection

    /// True when every sampled pixel is fully transparent — a window with no surface. A window that is
    /// uniformly white or black is NOT blank: that is content the model should see.
    static func isBlank(_ image: CGImage) -> Bool {
        let side = blankSampleSide
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: &pixels, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: side * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return false }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        for index in stride(from: 3, to: pixels.count, by: 4) where pixels[index] != 0 {
            return false
        }
        return true
    }
}
