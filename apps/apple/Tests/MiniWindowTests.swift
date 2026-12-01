import AppKit
import Testing
@testable import Couchjet

/// Picture in Picture shrinks the game's window into a floating 16:9 corner window and puts
/// back exactly what was there before.
@MainActor
struct MiniWindowTests {
    private func window() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1280, height: 720),
                              styleMask: [.titled, .resizable, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    @Test func shrinksToAFloatingCornerWindow() throws {
        let window = window()
        let mini = MiniWindow()
        mini.enter(window)
        #expect(mini.isOn)
        #expect(window.level == .floating)
        #expect(window.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(window.collectionBehavior.contains(.fullScreenAuxiliary))
        let content = window.contentRect(forFrameRect: window.frame)
        #expect(content.width < 1280)
        #expect(abs(content.width / content.height - 16 / 9) < 0.01)
        let visible = try #require(window.screen ?? NSScreen.main).visibleFrame
        #expect(window.frame.maxX <= visible.maxX)
        #expect(window.frame.minY >= visible.minY)
    }

    @Test func leavingPutsTheWindowBack() {
        let window = window()
        let before = (frame: window.frame, level: window.level, behavior: window.collectionBehavior,
                      aspect: window.contentAspectRatio)
        let mini = MiniWindow()
        mini.enter(window)
        mini.leave(window)
        #expect(!mini.isOn)
        #expect(window.frame == before.frame)
        #expect(window.level == before.level)
        #expect(window.collectionBehavior == before.behavior)
        #expect(window.contentAspectRatio == before.aspect)
    }

    @Test func enteringTwiceKeepsTheFirstFrame() {
        let window = window()
        let before = window.frame
        let mini = MiniWindow()
        mini.enter(window)
        mini.enter(window)
        mini.leave(window)
        #expect(window.frame == before)
    }
}
