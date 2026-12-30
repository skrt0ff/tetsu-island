import AppKit
import SwiftUI
import Testing
@testable import TetsuIsland

/// Exercise the real backdrop view in memory, without showing or activating a
/// window or capturing the user's desktop. WindowServer's actual blur is not
/// measurable with these tests.
@MainActor
struct BackdropTests {
    @Test func backdropIsActiveIndependentOfWindowFocusAndDoesNotInterceptMouse() {
        let view = IslandVisualEffectView(frame: CGRect(x: 0, y: 0, width: 448, height: 259))
        #expect(view.window == nil)
        #expect(view.blendingMode == .behindWindow)
        #expect(view.material == .hudWindow)
        #expect(view.state == .active)
        #expect(view.hitTest(CGPoint(x: 220, y: 130)) == nil)
    }

    @Test func nativeMaskMatchesFlaredOutlineAndTracksResize() throws {
        let view = IslandVisualEffectView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        view.outline = IslandOutline(flared: true, radius: 27)
        view.layout()
        let original = try #require(view.maskImage)
        #expect(original.size == CGSize(width: 100, height: 100))
        let encoded = try #require(original.tiffRepresentation)
        let pixels = try #require(NSBitmapImageRep(data: encoded))
        func alpha(_ x: Double, _ y: Double) throws -> CGFloat {
            let px = Int(Double(pixels.pixelsWide) * x)
            let py = Int(Double(pixels.pixelsHigh) * y)
            return try #require(pixels.colorAt(x: px, y: py)).alphaComponent
        }

        #expect(try alpha(0.5, 0.1) > 0.98)
        #expect(try alpha(0.01, 0.5) < 0.02)
        #expect(try alpha(0.1, 0.02) > 0.98)
        #expect(try alpha(0.1, 0.97) < 0.02)

        view.setFrameSize(CGSize(width: 448, height: 259))
        view.layout()
        let resized = try #require(view.maskImage)
        #expect(resized.size == CGSize(width: 448, height: 259))
        #expect(resized !== original)

        view.layout()
        #expect(view.maskImage === resized)
        view.outline = IslandOutline(flared: false, radius: 27)
        #expect(view.maskImage !== resized)
    }
}
