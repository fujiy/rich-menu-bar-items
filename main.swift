import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

let mainMenu = NSMenu()
let appMenuItem = NSMenuItem()
let appMenu = NSMenu()
appMenu.addItem(withTitle:localized("終了"),action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q").target = app
appMenuItem.submenu = appMenu
mainMenu.addItem(appMenuItem)
app.mainMenu = mainMenu

let dashboard = Dashboard()
if CommandLine.arguments.contains("--settings") { dashboard.showSettings() }
if CommandLine.arguments.contains("--probe") {
    Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { _ in
        dashboard.report()
        app.terminate(nil)
    }
}
withExtendedLifetime(dashboard) { app.run() }
