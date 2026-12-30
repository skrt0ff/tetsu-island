import CoreGraphics
import Foundation
import Testing
@testable import TetsuIsland

struct MotionTests {
    private let g = IslandGeometry(screen: CGRect(x:0,y:0,width:1512,height:982),safeTop:32,
        left:CGRect(x:0,y:950,width:665,height:32),right:CGRect(x:847,y:950,width:665,height:32))
    @Test func interpolatedNativeSurfaceStaysAttachedToTop() {
        let start = g.frame(for:.dormant), end = g.frame(for:.expanded)
        for i in 0...30 {
            let frame = IslandMotion.frame(from:start,to:end,at:CGFloat(i)/30)
            #expect(frame.maxY == 982)
            #expect(abs(frame.midX-756) <= 0.5)
            #expect(frame.width >= start.width && frame.width <= end.width)
            #expect(frame.height >= start.height && frame.height <= end.height)
        }
        #expect(IslandMotion.frame(from:start,to:end,at:0) == start)
        #expect(IslandMotion.frame(from:start,to:end,at:1) == end)
    }
    @Test func reversalUsesCurrentFrameWithoutJump() {
        let start = g.frame(for:.dormant), end = g.frame(for:.expanded)
        let intermediate = IslandMotion.frame(from:start,to:end,at:0.43)
        #expect(IslandMotion.frame(from:intermediate,to:start,at:0) == intermediate)
        for i in 0...20 {
            let frame = IslandMotion.frame(from:intermediate,to:start,at:CGFloat(i)/20)
            #expect(frame.maxY == start.maxY)
            #expect(frame.width <= intermediate.width)
        }
        #expect(IslandMotion.frame(from:intermediate,to:start,at:1) == start)
    }
    @Test func virtualTopInsetIsConstant() {
        let d = CGRect(x:-1920,y:120,width:1920,height:1080)
        let geo = IslandGeometry(screen:d,safeTop:0,left:nil,right:nil)
        let start = geo.frame(for:.compact), end = geo.frame(for:.expanded)
        #expect(start.maxY == end.maxY)
        #expect(start.maxY == d.maxY-7)
        for i in 0...20 {
            let f = IslandMotion.frame(from:start,to:end,at:CGFloat(i)/20)
            #expect(f.maxY == d.maxY-7)
            #expect(d.contains(f))
        }
    }
}

struct IslandInputTests {
    private let g = IslandGeometry(screen:CGRect(x:0,y:0,width:1512,height:982),safeTop:32,
        left:CGRect(x:0,y:950,width:665,height:32),right:CGRect(x:847,y:950,width:665,height:32))
    @Test func bothRestingModesHaveClickableAreaBelowPhysicalCamera() {
        for mode: SurfaceMode in [.dormant,.compact] {
            let frame = g.frame(for:mode)
            #expect(frame.maxY == 982)
            #expect(frame.minY == 950-IslandGeometry.reachableLip)
            let point = CGPoint(x:756,y:944)
            #expect(IslandInputPolicy.canOpenFromSurface(at:point,restingTarget:frame,hidden:false))
            #expect(!IslandInputPolicy.canOpenFromSurface(at:point,restingTarget:frame,hidden:true))
        }
    }
    @Test func disappearingControlsAndVirtualIdleCannotReopen() {
        let oldExpanded = g.frame(for:.expanded), resting = g.frame(for:.dormant)
        let oldControl = CGPoint(x:oldExpanded.maxX-40,y:oldExpanded.minY+30)
        #expect(oldExpanded.contains(oldControl))
        #expect(!IslandInputPolicy.canOpenFromSurface(at:oldControl,restingTarget:resting,hidden:false))
        #expect(!IslandInputPolicy.canOpenFromSurface(at:oldControl,restingTarget:nil,hidden:false))
    }
    @Test func staleResignNotificationsAndOwnedPickersCannotCollapseNewInteraction() {
        #expect(!IslandInputPolicy.canFinishInteraction(epoch:2,capturedEpoch:1,expanded:true,focused:false,hasOwnedInteraction:false))
        #expect(!IslandInputPolicy.canFinishInteraction(epoch:2,capturedEpoch:2,expanded:true,focused:false,hasOwnedInteraction:true))
        #expect(!IslandInputPolicy.canFinishInteraction(epoch:2,capturedEpoch:2,expanded:true,focused:true,hasOwnedInteraction:false))
        #expect(IslandInputPolicy.canFinishInteraction(epoch:2,capturedEpoch:2,expanded:true,focused:false,hasOwnedInteraction:false))
    }
}

struct HoverBehaviorTests {
    private let g = IslandGeometry(screen:CGRect(x:0,y:0,width:1512,height:982),safeTop:32,
        left:CGRect(x:0,y:950,width:665,height:32),right:CGRect(x:847,y:950,width:665,height:32))
    @Test func invisibleIdleAndCompactVisualHeight() {
        #expect(g.restingVisualHeight(for:.dormant) == 31)
        #expect(g.restingVisualHeight(for:.dormant,hovered:true) == 35)
        #expect(g.restingVisualHeight(for:.compact) == 32)
        #expect(g.frame(for:.dormant).height == 44)
        #expect(g.frame(for:.compact).height == 44)
    }
    @Test func compactHitRegionsPreserveWingsAndCenterNotLowerDesktopSides() {
        let compact = g.restingHitRegions(for:.compact)
        #expect(IslandInputPolicy.contains(CGPoint(x:756,y:939),in:compact))
        #expect(IslandInputPolicy.contains(CGPoint(x:620,y:965),in:compact))
        #expect(!IslandInputPolicy.contains(CGPoint(x:620,y:943),in:compact))
        #expect(!IslandInputPolicy.contains(CGPoint(x:880,y:943),in:compact))
        #expect(IslandInputPolicy.contains(CGPoint(x:756,y:982),in:compact))
        #expect(!IslandInputPolicy.contains(CGPoint(x:756,y:937),in:compact))
        let dormant = g.restingHitRegions(for:.dormant)
        #expect(IslandInputPolicy.contains(CGPoint(x:756,y:939),in:dormant))
        #expect(!IslandInputPolicy.contains(CGPoint(x:620,y:965),in:dormant))
    }
    @Test func noImmediateHoverReopenUntilRealExit() {
        var policy = IslandHoverPolicy()
        #expect(policy.mayOpen(inside:true,busy:false,hidden:false))
        policy.suppressUntilExit()
        #expect(!policy.mayOpen(inside:true,busy:false,hidden:false))
        policy.pointerLeft()
        #expect(!policy.mayOpen(inside:false,busy:false,hidden:false))
        #expect(policy.mayOpen(inside:true,busy:false,hidden:false))
        #expect(!policy.mayOpen(inside:true,busy:true,hidden:false))
        #expect(!policy.mayOpen(inside:true,busy:false,hidden:true))
    }
    @Test func hoverLeaveProtectsEditorDragMenuAndPicker() {
        #expect(IslandHoverPolicy.mayDismiss(inside:false,busy:false,editing:false,protected:false))
        #expect(!IslandHoverPolicy.mayDismiss(inside:true,busy:false,editing:false,protected:false))
        #expect(!IslandHoverPolicy.mayDismiss(inside:false,busy:true,editing:false,protected:false))
        #expect(!IslandHoverPolicy.mayDismiss(inside:false,busy:false,editing:true,protected:false))
        #expect(!IslandHoverPolicy.mayDismiss(inside:false,busy:false,editing:false,protected:true))
    }
    @Test func notchlessIdleNeitherHoverNorIntercepts() {
        let virtual = IslandGeometry(screen:CGRect(x:-1440,y:0,width:1440,height:900),safeTop:0,left:nil,right:nil)
        #expect(virtual.restingHitRegions(for:.dormant).isEmpty)
        #expect(virtual.restingHitRegions(for:.compact) == [virtual.frame(for:.compact)])
        #expect(virtual.restingVisualHeight(for:.compact) == 29)
    }
}
