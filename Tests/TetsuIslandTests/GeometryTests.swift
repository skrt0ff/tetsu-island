import Foundation
import CoreGraphics
import Testing
@testable import TetsuIsland

struct GeometryTests {
    private let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    private var physical: IslandGeometry {
        IslandGeometry(screen: screen, safeTop: 32, left: CGRect(x:0,y:950,width:665,height:32),
          right: CGRect(x:847,y:950,width:665,height:32))
    }
    @Test func physicalIdleHasReachableLip() {
        let g = physical
        #expect(g.housing?.width == 182)
        let f = g.frame(for: .dormant)
        #expect(f.width == 182)
        #expect(f.height == 44)
        #expect(f.minY < screen.maxY-32)
        #expect(f.midX == 756)
        #expect(f.maxY == 982)
    }
    @Test func physicalActivityExtendsSymmetrically() {
        let f = physical.frame(for: .compact)
        #expect(f.width > 182)
        #expect(f.height == 44)
        #expect(f.minY < screen.maxY-32)
        #expect(f.midX == 756)
        #expect(f.maxY == 982)
    }
    @Test func virtualIdleHasNoWindowAndActivityFloats() {
        let g = IslandGeometry(screen:screen,safeTop:0,left:nil,right:nil)
        #expect(g.housing == nil)
        #expect(g.frame(for:.dormant).isEmpty)
        let f = g.frame(for:.compact)
        #expect(f.width > 0)
        #expect(f.maxY < 982)
        #expect(f.midX == 756)
    }
    @Test func externalDisplayGlobalCoordinates() {
        let s = CGRect(x:-1920,y:120,width:1920,height:1080)
        let g = IslandGeometry(screen:s,safeTop:0,left:nil,right:nil)
        let f = g.frame(for:.expanded)
        #expect(s.contains(f))
        #expect(f.midX == s.midX)
    }
    @Test func incompleteSafeAreaFallsBackToVirtual() {
        let g = IslandGeometry(screen:screen,safeTop:32,left:nil,right:nil)
        #expect(g.housing == nil)
        #expect(g.frame(for:.dormant).isEmpty)
    }
}

struct InhibitorTests {
  @Test func overlappingSleepReasonsDoNotResumeEarly() {
    var i = IslandInhibitors()
    #expect(!i.active)
    i.set(.session, true)
    i.set(.displays, true)
    i.set(.system, true)
    i.set(.displays, false)
    #expect(i.active)
    i.set(.system, false)
    #expect(i.active)
    i.set(.session, false)
    #expect(!i.active)
  }
}
