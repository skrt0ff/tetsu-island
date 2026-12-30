import AppKit
import Testing
@testable import TetsuIsland

/// Exercise the real status-menu action without creating a controller/window.
@MainActor struct GlassOptionTests {
    @Test func explicitMenuActionIsSessionOnlyAndShowsCheckmark() throws {
        let state = SurfaceState()
        let option = IslandGlassOption(state:state,supported:true)
        let menu = NSMenu()
        let item = option.makeMenuItem(); menu.addItem(item)
        #expect(item.title == "Настоящий Liquid Glass (забирает фокус)")
        #expect(item.isEnabled)
        #expect(state.useNativeGlass == IslandGlassPolicy.supported)
        #expect(item.state == (IslandGlassPolicy.supported ? .on : .off))
        // Exercise in a simulated supported session independent of host OS.
        state.useNativeGlass = true; option.sync(item)
        // The installed NSMenuItem targets the actual action used at runtime.
        let action = try #require(item.action)
        let target = try #require(item.target as? IslandGlassOption)
        _ = target.perform(action,with:item)
        #expect(!state.useNativeGlass && item.state == .off)
        #expect(SurfaceState().useNativeGlass == IslandGlassPolicy.supported)
        _ = target.perform(action,with:item)
        #expect(state.useNativeGlass && item.state == .on)
    }
    @Test func olderMacDisablesOptionAndDirectInvocationCannotEnable() {
        let state = SurfaceState()
        state.useNativeGlass = false
        let option = IslandGlassOption(state:state,supported:false)
        let item = option.makeMenuItem()
        #expect(!item.isEnabled && item.state == .off)
        option.toggle(item)
        #expect(!state.useNativeGlass && item.state == .off)
    }
    @Test func passiveHoverNeverNeedsFocusWithoutEffectiveNativeOptIn() {
        let native = IslandGlassPolicy.effectiveNative(requested:true,supported:true,reduceTransparency:false)
        #expect(native)
        #expect(IslandGlassPolicy.needsKey(fromHover:true,nativeEffective:native))
        for inactive in [IslandGlassPolicy.effectiveNative(requested:false,supported:true,reduceTransparency:false),
                         IslandGlassPolicy.effectiveNative(requested:true,supported:false,reduceTransparency:false),
                         IslandGlassPolicy.effectiveNative(requested:true,supported:true,reduceTransparency:true)] {
            #expect(!inactive)
            #expect(!IslandGlassPolicy.needsKey(fromHover:true,nativeEffective:inactive))
            #expect(IslandGlassPolicy.needsKey(fromHover:false,nativeEffective:inactive))
        }
    }
}
