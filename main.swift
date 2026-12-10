import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let legacy = ["--status","--overlay","--behind","--edge"].contains(where: CommandLine.arguments.contains)
if !legacy {
    let dashboard = Dashboard()
    if CommandLine.arguments.contains("--settings") { dashboard.showSettings() }
    if CommandLine.arguments.contains("--probe") {
        Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { _ in dashboard.report(); app.terminate(nil) }
    }
    withExtendedLifetime(dashboard) { app.run() }
    exit(0)
}
let statusMode = CommandLine.arguments.contains("--status")
let probe = CommandLine.arguments.contains("--probe")
let panel = TopPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
let overlay = CommandLine.arguments.contains("--overlay")
let behind = CommandLine.arguments.contains("--behind")
let yieldsAtEdge = !overlay && !behind && !statusMode
panel.level = NSWindow.Level(rawValue: behind ? NSWindow.Level.mainMenu.rawValue - 1 : NSWindow.Level.statusBar.rawValue + 1)
panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
panel.hidesOnDeactivate = false
panel.hasShadow = false
let clock = ClockView()
panel.contentView = clock
clock.toolTip = localized("Click for local time / UTC · Right-click to quit")

var targetScreen: NSScreen?
var yielding = false
var nextRestoreCheck = 0.0

func menuIsOpen(on screen: NSScreen) -> Bool {
    guard let primary = NSScreen.screens.first,
          let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
    let frame = screen.frame
    let display = CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
    return rows.contains { row in
        guard row[kCGWindowLayer as String] as? Int == NSWindow.Level.popUpMenu.rawValue,
              let bounds = row[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds) else { return false }
        return display.intersects(rect)
    }
}

func updateEdgeVisibility() {
    guard let screen = targetScreen else { return }
    let point = NSEvent.mouseLocation
    let frame = screen.frame
    let depth = frame.maxY - point.y
    let onDisplay = point.x >= frame.minX && point.x < frame.maxX && depth >= 0 && depth < frame.height
    if !yielding {
        if onDisplay && depth <= 2 {
            yielding = true
            panel.orderOut(nil)
        }
        return
    }
    let now = ProcessInfo.processInfo.systemUptime
    if onDisplay && depth <= screen.safeAreaInsets.top + 8 {
        nextRestoreCheck = now + 0.3
    } else if now >= nextRestoreCheck {
        nextRestoreCheck = now + 0.3
        if !menuIsOpen(on: screen) {
            yielding = false
            panel.orderFrontRegardless()
        }
    }
}

func position() {
    targetScreen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 && $0.auxiliaryTopRightArea != nil }
    guard let area = targetScreen?.auxiliaryTopRightArea else {
        yielding = false
        panel.orderOut(nil)
        return
    }
    let width = min(area.width, max(116, area.height * 3.1))
    panel.setFrame(NSRect(x: min(ceil(area.minX) + 48, area.maxX - width), y: area.minY, width: width, height: area.height), display: true)
    if yieldsAtEdge { updateEdgeVisibility() }
    if !yielding { panel.orderFrontRegardless() }
}
if yieldsAtEdge {
    let edgeTimer = Timer(timeInterval: 0.08, repeats: true) { _ in updateEdgeVisibility() }
    RunLoop.main.add(edgeTimer, forMode: .common)
}
if !statusMode { position() }
if probe {
    for s in NSScreen.screens {
        print("screen", s.localizedName, s.frame, "scale", s.backingScaleFactor, "visible", s.visibleFrame, "top", s.safeAreaInsets.top, "right", s.auxiliaryTopRightArea as Any)
    }
}
final class StatusActions: NSObject {
    @objc func toggleTimeZone() {
        clock.utc.toggle()
        clock.needsDisplay = true
        if statusMode { refreshStatusClock() }
    }
    @objc func quit() { NSApp.terminate(nil) }
}
let actions = StatusActions()
var item: NSStatusItem?
func refreshStatusClock() {
    guard let button = item?.button else { return }
    let height = max(20, button.bounds.height)
    let size = NSSize(width: max(82, height * 3.1), height: height)
    item?.length = size.width + 12
    clock.frame = NSRect(origin: .zero, size: size)
    let image = NSImage(size: size)
    image.lockFocus()
    clock.draw(clock.bounds)
    image.unlockFocus()
    button.image = image
}
if statusMode {
    let menu = NSMenu()
    menu.addItem(withTitle: localized("Local time / UTC"), action: #selector(StatusActions.toggleTimeZone), keyEquivalent: "").target = actions
    menu.addItem(.separator())
    menu.addItem(withTitle: localized("Dynamic Seaを終了"), action: #selector(StatusActions.quit), keyEquivalent: "").target = actions
    item = NSStatusBar.system.statusItem(withLength: 124)
    item?.menu = menu
    refreshStatusClock()
}
let observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
    if !statusMode { position() }
}
let timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
    if statusMode { refreshStatusClock() } else { clock.needsDisplay = true }
}
if probe {
    item = NSStatusBar.system.statusItem(withLength: 52)
    let side = panel.isVisible ? panel.frame.height : 40
    item?.button?.image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
        NSColor.systemPink.setFill()
        rect.fill()
        return true
    }
    Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { _ in
        if let b = item?.button {
            print("status thickness", NSStatusBar.system.thickness, "button", b.bounds, "window", b.window?.frame as Any, "image rect", b.cell?.imageRect(forBounds: b.bounds) as Any)
        }
        if panel.isVisible {
            let f = panel.frame
            print("panel", f, "id", panel.windowNumber)
            for y in [f.minY + 1, f.midY, f.maxY - 1] {
                let hit = NSWindow.windowNumber(at: NSPoint(x: f.midX, y: y), belowWindowWithWindowNumber: 0)
                print("hit y", y, "window", hit, "panel", hit == panel.windowNumber)
            }
        }
        app.terminate(nil)
    }
}
if targetScreen == nil && !probe && !statusMode {
    print(localized("Waiting for a display with an unobscured upper side area."))
}
app.run()
