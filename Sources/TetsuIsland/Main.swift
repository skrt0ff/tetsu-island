import AppKit

@MainActor private final class IslandAppDelegate: NSObject, NSApplicationDelegate {
    private let island = IslandController()
    func applicationDidFinishLaunching(_ notification: Notification) { island.start() }
    func applicationWillTerminate(_ notification: Notification) { island.stop() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        island.openFromMenu(); return true
    }
}

@main @MainActor struct IslandMain {
    static func main() {
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.accessory)
        // Standard first-responder editing only while the user is in a field in our panel.
        let menu = NSMenu(), edit = NSMenu(title: "Правка")
        let holder = menu.addItem(withTitle:"Правка", action:nil, keyEquivalent:"")
        menu.setSubmenu(edit, for:holder)
        for (title, action, key) in [("Вырезать","cut:","x"), ("Скопировать","copy:","c"),
                                     ("Вставить","paste:","v"), ("Выделить всё","selectAll:","a"),
                                     ("Отменить","undo:","z")] {
            edit.addItem(withTitle:title, action:NSSelectorFromString(action), keyEquivalent:key)
        }
        app.mainMenu = menu
        let delegate = IslandAppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
