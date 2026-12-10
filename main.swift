import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

let dashboard = Dashboard()
if CommandLine.arguments.contains("--settings") { dashboard.showSettings() }
if CommandLine.arguments.contains("--probe") {
    Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { _ in
        dashboard.report()
        app.terminate(nil)
    }
}
withExtendedLifetime(dashboard) { app.run() }
