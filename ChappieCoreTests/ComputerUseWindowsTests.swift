// ComputerUseWindowsTests.swift
// ChappieCoreTests
//
// Tests for the window list and for choosing one window out of it. All of it is pure: the live
// ScreenCaptureKit calls are deliberately not exercised here — capture needs a window-server
// connection and TCC grants, which a test bundle does not have.

import Testing
import Foundation
import CoreGraphics
import ImageIO
@testable import ChappieCore

private func window(
    id: CGWindowID = 1,
    pid: pid_t = 100,
    app: String = "Xcode",
    bundle: String = "com.apple.dt.Xcode",
    title: String = "Chappie — architecture-computer.md",
    width: CGFloat = 1200,
    height: CGFloat = 982,
    onScreen: Bool = true
) -> ComputerWindow {
    ComputerWindow(
        id: id, pid: pid, appName: app, bundleID: bundle, title: title,
        frame: CGRect(x: 0, y: 0, width: width, height: height), isOnScreen: onScreen
    )
}

// MARK: - Filtering

@Suite("Listable windows")
struct ComputerWindowsFilterTests {

    @Test("A full-width untitled 34 pt strip is dropped")
    func dropsBackdropStrip() {
        // Measured: Calculator, Xcode and others each report several of these.
        #expect(!ComputerWindows.isListable(window(title: "", width: 1710, height: 34)))
    }

    @Test("A real window with a title is kept")
    func keepsTitled() {
        #expect(ComputerWindows.isListable(window(title: "Калькулятор", width: 230, height: 408)))
    }

    @Test("An untitled window is kept when it is tall enough to hold content")
    func keepsTallUntitled() {
        #expect(ComputerWindows.isListable(window(title: "", width: 400, height: 300)))
    }

    @Test("A sliver is dropped whatever its title")
    func dropsSlivers() {
        #expect(!ComputerWindows.isListable(window(title: "x", width: 40, height: 400)))
        #expect(!ComputerWindows.isListable(window(title: "x", width: 400, height: 30)))
    }
}

// MARK: - Ordering

@Suite("Window ordering")
struct ComputerWindowsOrderTests {

    @Test("Windows of one app come together, on screen before hidden, larger before smaller")
    func groupsAndOrders() {
        let input = [
            window(id: 5, app: "Zebra", title: "z1"),
            window(id: 1, app: "Alpha", title: "a-small", width: 300, height: 200),
            window(id: 2, app: "Alpha", title: "a-big"),
            window(id: 3, app: "Alpha", title: "a-hidden", width: 2000, height: 1000, onScreen: false),
            window(id: 4, app: "Alpha", title: "a-medium", width: 900, height: 700)
        ]
        let ordered = ComputerWindows.ordered(input)
        #expect(ordered.map { $0.id } == [2, 4, 1, 3, 5])
    }
}

// MARK: - Choosing one

@Suite("Window resolution")
struct ComputerWindowsPickTests {

    @Test("An explicit window id wins over everything else")
    func byID() throws {
        let list = [window(id: 10), window(id: 11, title: "Other")]
        let picked = try ComputerWindows.pick(windowID: 11, app: "Xcode", from: list, frontmost: 100)
        #expect(picked.id == 11)
    }

    @Test("A window id that is gone is an error, not a fallback")
    func idGone() {
        #expect(throws: ComputerWindows.ResolutionError.windowGone(99)) {
            try ComputerWindows.pick(windowID: 99, app: nil, from: [window(id: 1)], frontmost: nil)
        }
    }

    @Test("An app name picks that app's on-screen window, not its hidden one")
    func byAppName() throws {
        let list = [
            window(id: 1, app: "Device Hub", bundle: "com.apple.DeviceHub", title: "dev", onScreen: false),
            window(id: 2, app: "Device Hub", bundle: "com.apple.DeviceHub", title: "release")
        ]
        let picked = try ComputerWindows.pick(windowID: nil, app: "device hub", from: list, frontmost: nil)
        #expect(picked.id == 2)
    }

    @Test("A bundle id resolves too")
    func byBundle() throws {
        let list = [window(id: 7, app: "ChappieAI", bundle: "tmf.Chappie", title: "ChappieAI")]
        let picked = try ComputerWindows.pick(windowID: nil, app: "tmf.Chappie", from: list, frontmost: nil)
        #expect(picked.id == 7)
    }

    @Test("An unknown app names itself in the error")
    func unknownApp() {
        #expect(throws: ComputerWindows.ResolutionError.noSuchApp("Safari")) {
            try ComputerWindows.pick(windowID: nil, app: "Safari", from: [window(id: 1)], frontmost: nil)
        }
    }

    @Test("Nothing asked: the frontmost app's window")
    func frontmost() throws {
        let list = [
            window(id: 1, pid: 100, app: "Xcode"),
            window(id: 2, pid: 200, app: "Chrome", bundle: "com.google.Chrome")
        ]
        let picked = try ComputerWindows.pick(windowID: nil, app: nil, from: list, frontmost: 200)
        #expect(picked.id == 2)
    }

    @Test("An empty list is reported as such")
    func empty() {
        #expect(throws: ComputerWindows.ResolutionError.noWindows) {
            try ComputerWindows.pick(windowID: nil, app: "Xcode", from: [], frontmost: nil)
        }
    }
}

// MARK: - Printing

@Suite("Window printing")
struct ComputerWindowsPrintTests {

    @Test("The line names the window by id, app, title and size")
    func lineText() {
        let line = ComputerWindows.line(window(id: 837, title: "Chappie — architecture-computer.md"))
        #expect(line.contains("id=837"))
        #expect(line.contains("Xcode"))
        #expect(line.contains("1200×982"))
        #expect(!line.contains("hidden"))
    }

    @Test("A hidden window says so")
    func hiddenMark() {
        #expect(ComputerWindows.line(window(onScreen: false)).contains("hidden"))
    }

    @Test("An untitled window says (untitled) instead of an empty pair of quotes")
    func untitled() {
        #expect(ComputerWindows.line(window(title: "")).contains("(untitled)"))
    }

    @Test("Siblings are listed only when the app has more than one window, and the captured one is marked")
    func siblings() {
        let alone = [window(id: 1)]
        #expect(ComputerWindows.siblings(of: alone[0], in: alone).isEmpty)

        let both = [window(id: 1), window(id: 2, title: "AdeptSK — NetWorker.swift")]
        let text = ComputerWindows.siblings(of: both[0], in: both)
        #expect(text.contains("has 2 windows"))
        #expect(text.contains("▶ id=1"))
        #expect(text.contains("  id=2"))
    }
}

// MARK: - Blank capture detection

@Suite("Blank capture")
struct ComputerCaptureBlankTests {

    private func transparent(_ side: Int) -> CGImage {
        let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return context.makeImage()!
    }

    private func opaque(_ side: Int, red: CGFloat, green: CGFloat, blue: CGFloat) -> CGImage {
        let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return context.makeImage()!
    }

    @Test("A fully transparent capture is blank")
    func transparentIsBlank() {
        #expect(ComputerCapture.isBlank(transparent(300)))
    }

    @Test("White content is not blank")
    func whiteIsNotBlank() {
        #expect(!ComputerCapture.isBlank(opaque(300, red: 1, green: 1, blue: 1)))
    }

    @Test("Black content is not blank")
    func blackIsNotBlank() {
        #expect(!ComputerCapture.isBlank(opaque(300, red: 0, green: 0, blue: 0)))
    }
}

// MARK: - One encoder for a decoded image

@Suite("ImageDownscaler — decoded image")
struct ImageDownscalerDecodedImageTests {

    private func flatImage(width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.4, green: 0.6, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    private func pixelSize(of data: Data) throws -> (Int, Int) {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return (image.width, image.height)
    }

    @Test("A capture is capped at the requested long side and becomes JPEG")
    func capsAtRequestedSide() throws {
        let output = try #require(ImageDownscaler.prepare(flatImage(width: 2400, height: 1964), longSide: 1440))
        #expect(output.mimeType == ImageDownscaler.jpegMimeType)
        #expect(output.reencoded)
        let (width, height) = try pixelSize(of: output.data)
        #expect(max(width, height) == 1440)
        #expect(abs(Double(width) / Double(height) - 2400.0 / 1964.0) < 0.01, "aspect ratio is kept")
    }

    @Test("A small capture is never upscaled")
    func neverUpscales() throws {
        let output = try #require(ImageDownscaler.prepare(flatImage(width: 230, height: 408), longSide: 1440))
        let (width, height) = try pixelSize(of: output.data)
        #expect(width == 230 && height == 408)
    }

    @Test("The default cap is the shared 2000 px")
    func defaultCap() throws {
        let output = try #require(ImageDownscaler.prepare(flatImage(width: 3000, height: 3000)))
        #expect(try pixelSize(of: output.data).0 == ImageDownscaler.maxLongSide)
    }
}
