import AppKit
import CoreText
import SwiftUI

enum Chart: String, CaseIterable, Codable { case value = "数値", pie = "内訳円グラフ", line = "履歴グラフ" }

extension NSScreen {
    var profileKey: String {
        let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber
        let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value).takeRetainedValue()
        return CFUUIDCreateString(nil, uuid) as String
    }
}

struct DisplayLayout: Codable, Equatable {
    var enabled: Set<Widget>
    var widthPercent = 100
}

enum DisplayGroup: String, CaseIterable, Codable {
    case builtin = "内蔵ディスプレイ"
    case external = "外部ディスプレイ"

    init(_ screen: NSScreen) {
        let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value
        self = CGDisplayIsBuiltin(id) != 0 ? .builtin : .external
    }
}

struct WidgetOptions: Codable {
    var visible: Bool?
    var widthPercent: Int?
    var auxiliary: Bool?
    var clockSize: Int?
    var chart: Chart?
}

final class Preferences: ObservableObject {
    @Published var enabled: Set<Widget> { didSet { save() } }
    @Published var charts: [String:String] { didSet { save() } }
    @Published var seconds: Bool { didSet { save() } }
    @Published var utc: Bool { didSet { save() } }
    @Published var interval: Int { didSet { save() } }
    @Published var minutes: Int { didSet { save() } }
    @Published var fullHeight: Bool { didSet { save() } }
    @Published var layouts: [String:DisplayLayout] { didSet { save() } }
    private var legacyEnabled: Set<Widget>
    @Published var options: [String:[String:WidgetOptions]] { didSet { save() } }

    func options(for w: Widget, group: DisplayGroup, screenKey: String?) -> WidgetOptions {
        let override = options[group.rawValue]?[w.rawValue] ?? WidgetOptions()
        let legacy = screenKey.flatMap { layouts[$0] }
        return WidgetOptions(visible: override.visible ?? legacy?.enabled.contains(w) ?? legacyEnabled.contains(w),
                             widthPercent: override.widthPercent ?? legacy?.widthPercent ?? 100,
                             auxiliary: override.auxiliary ?? (group == .builtin),
                             clockSize: override.clockSize,
                             chart: override.chart ?? chart(w))
    }
    func layout(for key: String, group: DisplayGroup) -> DisplayLayout {
        let widgets = enabled.filter { options(for:$0,group:group,screenKey:key).visible == true }
        return DisplayLayout(enabled:widgets)
    }
    func width(of widget: Widget, group: DisplayGroup, key: String) -> CGFloat {
        let percent = options(for:widget,group:group,screenKey:key).widthPercent ?? 100
        return (widget.width * CGFloat(percent) / 100).rounded()
    }
    // Index identifies a physical status item. Its assigned widget can move independently.
    @Published var assignments: [Widget] { didSet { save() } }
    @Published private(set) var orderedWidgets: [Widget]
    var reorder: (([Widget]) -> Void)?
    func updateOrder(_ widgets: [Widget]) {
        if orderedWidgets != widgets {
            orderedWidgets = widgets
            defaults.set(widgets.map(\.rawValue), forKey:"sidebarOrder")
        }
    }
    var changed: (() -> Void)?
    private let defaults: UserDefaults
    init(_ defaults: UserDefaults) {
        self.defaults = defaults
        let saved = defaults.dictionary(forKey: "widgetPreferences") ?? [:]
        let mapping = (saved["assignments"] as? [String] ?? []).compactMap(Widget.init(rawValue:))
        let initialMapping = mapping.count == Widget.allCases.count && Set(mapping) == Set(Widget.allCases) ? mapping : Widget.allCases
        assignments = initialMapping
        let initialLayouts = (saved["layouts"] as? Data).flatMap { try? PropertyListDecoder().decode([String:DisplayLayout].self, from:$0) } ?? [:]
        layouts = initialLayouts
        let original = (saved["enabled"] as? [String]).map { Set($0.compactMap(Widget.init(rawValue:))) } ?? Set(Widget.allCases)
        var master = original
        legacyEnabled = (saved["legacyEnabled"] as? [String]).map { Set($0.compactMap(Widget.init(rawValue:))) } ?? original
        if saved["legacyEnabled"] == nil {
            master = initialLayouts.values.reduce(original) { $0.union($1.enabled) }
            // A formerly disabled widget can be turned on with just its sidebar switch.
            legacyEnabled.formUnion(Set(Widget.allCases).subtracting(master))
        }
        enabled = master
        options = (saved["options"] as? Data).flatMap { try? PropertyListDecoder().decode([String:[String:WidgetOptions]].self,from:$0) } ?? [:]
        let order = (defaults.stringArray(forKey:"sidebarOrder") ?? []).compactMap(Widget.init(rawValue:))
        orderedWidgets = order.count == Widget.allCases.count && Set(order) == Set(Widget.allCases) ? order : initialMapping
        charts = saved["charts"] as? [String:String] ?? [:]
        seconds = saved["seconds"] as? Bool ?? false
        utc = saved["utc"] as? Bool ?? false
        interval = max(1, min(10,saved["interval"] as? Int ?? 2))
        minutes = max(1, min(10,saved["minutes"] as? Int ?? 1))
        fullHeight = saved["fullHeight"] as? Bool ?? true
    }
    func chart(_ w: Widget) -> Chart { charts[w.rawValue].flatMap(Chart.init(rawValue:)) ?? .value }
    private func save() {
        defaults.set(["legacyEnabled":legacyEnabled.map(\.rawValue),"options":(try? PropertyListEncoder().encode(options)) ?? Data(),"assignments":assignments.map(\.rawValue), "layouts": (try? PropertyListEncoder().encode(layouts)) ?? Data(), "enabled":enabled.map(\.rawValue),"charts":charts,"seconds":seconds,"utc":utc,"interval":interval,"minutes":minutes,"fullHeight":fullHeight], forKey: "widgetPreferences")
        changed?()
    }
}

private struct SamplePoint {
    var time: Double
    var value: Double?
}

final class Strip: NSView {
    unowned let dashboard: Dashboard
    let profileKey: String
    var widget: Widget?
    init(_ dashboard: Dashboard, profileKey: String) {
        self.dashboard = dashboard
        self.profileKey = profileKey
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if trackingAreas.isEmpty {
            addTrackingArea(NSTrackingArea(rect:.zero, options:[.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner:self, userInfo:nil))
        }
    }
    override func mouseEntered(with event: NSEvent) { dashboard.watchDrag() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if let widget {
            dashboard.openMenu(for: widget, sender: self)
            return
        }
        dashboard.showSettings()
    }
    override func rightMouseDown(with event: NSEvent) { dashboard.showSettings() }
    private func text(_ string: String, _ size: CGFloat, _ rect: CGRect, _ weight: NSFont.Weight = .regular) {
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        let attributes: [NSAttributedString.Key:Any] = [.font:font, .foregroundColor:NSColor.labelColor]
        let original = CTLineCreateWithAttributedString(NSAttributedString(string:string,attributes:attributes))
        let token = CTLineCreateWithAttributedString(NSAttributedString(string:"…",attributes:attributes))
        let line = CTLineCreateTruncatedLine(original,rect.width,.end,token) ?? original
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let ink = CTLineGetBoundsWithOptions(line,.useGlyphPathBounds)
        let backingScale = window?.backingScaleFactor ?? 1
        func align(_ point: CGFloat) -> CGFloat { (point * backingScale).rounded() / backingScale }
        context.saveGState()
        context.clip(to:rect)
        context.textMatrix = .identity
        context.textPosition = CGPoint(x:align(rect.midX-ink.midX), y:align(rect.midY-ink.midY))
        CTLineDraw(line,context)
        context.restoreGState()
    }
    private func tintedSymbol(_ image: NSImage) -> NSImage {
        let tinted = image.copy() as! NSImage
        tinted.lockFocus()
        NSColor.labelColor.setFill()
        NSRect(origin:.zero,size:image.size).fill(using:.sourceAtop)
        tinted.unlockFocus()
        return tinted
    }
    private static func batteryImage(level: Double, configuration: NSImage.SymbolConfiguration) -> NSImage? {
        let empty = NSImage(systemSymbolName: "battery.0percent", accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        guard level > 0, let empty,
              let full = NSImage(systemSymbolName: "battery.100percent", accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration) else { return empty }
        if level >= 1 { return full }

        return NSImage(size: empty.size, flipped: false) { bounds in
            // The SF Symbol includes space for the outline and terminal outside the charge fill.
            let split = bounds.minX + bounds.width * (0.125 + 0.64 * level)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: NSRect(x: bounds.minX, y: bounds.minY, width: split - bounds.minX, height: bounds.height)).addClip()
            full.draw(in: bounds)
            NSGraphicsContext.restoreGraphicsState()
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: NSRect(x: split, y: bounds.minY, width: bounds.maxX - split, height: bounds.height)).addClip()
            empty.draw(in: bounds)
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
    }

    private func symbol(_ name: String, in rect: CGRect, overlay: String? = nil, batteryLevel: Double? = nil) {
        let pointSize = min(16, rect.height * 0.83)
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        let image = batteryLevel.flatMap { Self.batteryImage(level: $0, configuration: configuration) }
            ?? NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        guard let image else { return }
        let size = image.size
        let scale = min(rect.width/size.width, rect.height/size.height, 1)
        let dest = NSRect(x:rect.midX-size.width*scale/2,y:rect.midY-size.height*scale/2,width:size.width*scale,height:size.height*scale)
        let tinted = tintedSymbol(image)
        let badgeScale: CGFloat = overlay == "powerplug.fill" ? 0.44 : 0.78
        guard let overlay,
              let badge = NSImage(systemSymbolName: overlay, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: pointSize * scale * badgeScale, weight: .bold)),
              let context = NSGraphicsContext.current?.cgContext else {
            tinted.draw(in: dest)
            return
        }

        let centerX = overlay == "powerplug.fill" ? dest.midX - 1 : dest.midX
        let badgeRect = CGRect(x: centerX - badge.size.width / 2, y: dest.midY - badge.size.height / 2,
                               width: badge.size.width, height: badge.size.height)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        tinted.draw(in: dest)
        // Cut a transparent keyline so the mark stays legible across the charge fill.
        for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
            badge.draw(in: badgeRect.offsetBy(dx: CGFloat(dx), dy: CGFloat(dy)),
                       from: .zero, operation: .destinationOut, fraction: 1)
        }
        tintedSymbol(badge).draw(in: badgeRect)
        context.endTransparencyLayer()
    }
    override func draw(_ dirtyRect: NSRect) {
        let scale = min(1,bounds.height/40)
        guard let w = widget else {
            symbol("gearshape", in:bounds.insetBy(dx:4,dy:4))
            return
        }
        guard let screen = window?.screen else { return }
        let options = dashboard.prefs.options(for:w,group:DisplayGroup(screen),screenKey:profileKey)
        let secondary = options.auxiliary == true
        // In single-row mode the equal insets keep the content on the menu bar centerline.
        let bottomPadding: CGFloat = secondary ? 3 * scale : 6
        let content = CGRect(x:1,y:bottomPadding,width:bounds.width-2,height:bounds.height-6-bottomPadding)
        let gap: CGFloat = secondary ? scale : 0
        let auxiliaryHeight = secondary ? (content.height-gap)/2.6 : 0
        let lower = CGRect(x:content.minX, y:content.minY, width:content.width, height:auxiliaryHeight)
        let top = CGRect(x:content.minX, y:lower.maxY+gap, width:content.width,
                         height:content.height-auxiliaryHeight-gap)
        let r = dashboard.readings[w]
        switch w {
        case .clock:
            let strings = dashboard.timeStrings()
            text(strings.0, min(CGFloat(options.clockSize ?? 15),top.height), top, .medium)
            if secondary { text(strings.1, 11*scale, lower) }
        case .battery, .sound:
            symbol(r?.symbol ?? (w == .sound ? "speaker" : "battery.0percent"), in: top,
                   overlay: r?.accessorySymbol, batteryLevel: w == .battery ? r?.level : nil)
            guard secondary else { return }
            if w == .sound, let v = r?.level {
                let track = CGRect(x:lower.midX-13,y:lower.midY-2,width:26,height:4)
                NSColor.labelColor.withAlphaComponent(0.23).setFill()
                NSBezierPath(roundedRect:track,xRadius:2,yRadius:2).fill()
                NSColor.labelColor.setFill()
                NSBezierPath(roundedRect:CGRect(x:track.minX,y:track.minY,width:track.width*v,height:4),xRadius:2,yRadius:2).fill()
            } else { text(r?.value ?? "—", 11*scale, lower) }
        default:
            switch options.chart ?? .value {
            case .value:
                let label = r?.value ?? "—"
                let size = min(16*scale, top.width / max(1,CGFloat(label.count)*0.63))
                text(label,size,top,.medium)
            case .pie:
                if let r { pie(r.parts,in:top) } else { text("—",12*scale,top) }
            case .line: history(w,in:top.insetBy(dx:3,dy:2))
            }
            if secondary { text(localized(w.rawValue),11*scale,lower) }
        }
    }
    private func pie(_ parts: [Double], in rect: CGRect) {
        let total = parts.reduce(0,+)
        let center = CGPoint(x:rect.midX,y:rect.midY)
        let radius = min(rect.height,rect.width) * 0.44
        let outline = NSBezierPath(ovalIn: CGRect(x:center.x-radius,y:center.y-radius,width:radius*2,height:radius*2))
        NSColor.labelColor.withAlphaComponent(0.5).setStroke()
        outline.stroke()
        guard total > 0 else { return }
        var start: CGFloat = 90
        for (i,value) in parts.enumerated() where value > 0 {
            let end = start - 360 * value / total
            let wedge = NSBezierPath()
            wedge.move(to:center)
            wedge.appendArc(withCenter:center,radius:radius,startAngle:start,endAngle:end,clockwise:true)
            wedge.close()
            let alpha = 1 - 0.82 * Double(i) / Double(max(1,parts.count-1))
            NSColor.labelColor.withAlphaComponent(alpha).setFill()
            wedge.fill()
            start = end
        }
    }
    private func history(_ w: Widget, in rect: CGRect) {
        let points = dashboard.history[w] ?? []
        let duration = Double(dashboard.prefs.minutes * 60)
        let now = ProcessInfo.processInfo.systemUptime
        let samples = points.filter { now-$0.time <= duration }
        let ceiling = [.disk,.network].contains(w) ? max(1,samples.compactMap(\.value).max() ?? 1) : 1
        let path = NSBezierPath()
        NSColor.labelColor.withAlphaComponent(0.23).setStroke()
        NSBezierPath.strokeLine(from:rect.origin,to:CGPoint(x:rect.maxX,y:rect.minY))
        var previous: Double?
        for s in samples {
            guard let v = s.value else { previous = nil; continue }
            let p = CGPoint(x:rect.maxX-(now-s.time)/duration*rect.width,y:rect.minY+min(1,v/ceiling)*rect.height)
            if let previous, s.time-previous <= Double(dashboard.prefs.interval)*2.5 { path.line(to:p) } else { path.move(to:p); path.line(to:CGPoint(x:p.x-0.5,y:p.y)) }
            previous = s.time
        }
        NSColor.labelColor.setStroke()
        path.lineWidth = 1.25
        path.stroke()
    }
}

final class Dashboard: NSObject, NSMenuDelegate {
    let prefs: Preferences
    private let audio: AudioControls
    private let sampler = Sampler()
    private let queue = DispatchQueue(label:"RichMenuBarItems.metrics",qos:.utility)
    private var busy = false
    private var nextSample = 0.0
    private var selected: Set<Widget> = []
    private let formatter = DateFormatter()
    fileprivate var history: [Widget:[SamplePoint]] = [:]
    var readings: [Widget:Reading] = [:]
    private struct Anchor {
        let centerInset: CGFloat
        let barHeight: CGFloat
        let appearance: NSAppearance
    }
    private struct PanelKey: Hashable {
        var screen: CGDirectDisplayID
        var slot: Int
    }
    private var panels: [PanelKey:TopPanel] = [:]
    private var anchors: [PanelKey:Anchor] = [:]
    private var items: [Int:NSStatusItem] = [:]
    private var requestedWidths: [Int:CGFloat] = [:]
    private var slotOrder: [Int] = []
    private var fallback: NSStatusItem?
    private var dragTimer: Timer?
    private var dragStart: (panel: TopPanel, mouseX: CGFloat, originX: CGFloat)?
    private var mouseWasDown = false
    private var settings: NSWindow?
    private var alignAfterVisibilityChange = false
    private var groups: [String:DisplayGroup] = [:]
    private var displayKeys: [CGDirectDisplayID:String] = [:]

    init(defaults: UserDefaults = UserDefaults(suiteName:"local.dynamicsea.widgets")!) {
        prefs = Preferences(defaults)
        audio = AudioControls(bluetooth: BluetoothControls(defaults: defaults))
        super.init()
        prefs.reorder = { [weak self] order in self?.applyOrder(order) }
        prefs.changed = { [weak self] in self?.configure() }
        NotificationCenter.default.addObserver(self, selector:#selector(configure), name:NSApplication.didChangeScreenParametersNotification, object:nil)
        configure()
        let timer = Timer(timeInterval:0.25,repeats:true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer,forMode:.common)
    }
    @objc private func configure() {
        displayKeys = Dictionary(uniqueKeysWithValues: NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
            return (id,screen.profileKey)
        })
        groups = Dictionary(uniqueKeysWithValues:NSScreen.screens.map { ($0.profileKey,DisplayGroup($0)) })
        let oldSelected = selected
        selected = groups.reduce(into:Set<Widget>()) { $0.formUnion(prefs.layout(for:$1.key,group:$1.value).enabled) }
        if (!items.isEmpty || fallback != nil) && oldSelected != selected { alignAfterVisibilityChange = true }
        history = history.filter { selected.contains($0.key) }
        readings = readings.filter { selected.contains($0.key) }
        for slot in prefs.assignments.indices.reversed() {
            let widget = prefs.assignments[slot]
            guard selected.contains(widget) else {
                if let item = items.removeValue(forKey:slot) { NSStatusBar.system.removeStatusItem(item) }
                continue
            }
            let width = groups.compactMap { key, group in
                prefs.layout(for:key,group:group).enabled.contains(widget) ? prefs.width(of:widget,group:group,key:key) : nil
            }.max() ?? widget.width
            let item: NSStatusItem
            if let existing = items[slot] {
                item = existing
            } else {
                let name = "DynamicSeaSlot\(slot)"
                // A default for new installations. User moves are saved by AppKit.
                UserDefaults.standard.register(defaults:["NSStatusItem Preferred Position " + name:180 + (Widget.allCases.count-slot)*5])
                item = NSStatusBar.system.statusItem(withLength:width)
                item.autosaveName = name
                items[slot] = item
            }
            requestedWidths[slot] = width
            item.button?.setAccessibilityLabel(localized(widget.rawValue))
            if item.menu?.title != localized(widget.rawValue) {
                let nativeMenu = menu(for:widget)
                nativeMenu.delegate = self
                item.menu = nativeMenu
            }
        }
        if items.isEmpty && fallback == nil {
            fallback = NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
            fallback?.button?.image = NSImage(systemSymbolName:"gearshape", accessibilityDescription:localized("設定"))
            fallback?.menu = menu(for:nil)
        } else if !items.isEmpty, let fallback {
            NSStatusBar.system.removeStatusItem(fallback)
            self.fallback = nil
        }
        nextSample = 0
        redraw()
        tick()
    }
    private var lastSecond = -1
    private func tick() {
        position()
        let second = Int(Date().timeIntervalSince1970)
        if second != lastSecond { lastSecond = second; redraw() }
        let now = ProcessInfo.processInfo.systemUptime
        guard !busy, now >= nextSample else { return }
        busy = true
        nextSample = now + Double(prefs.interval)
        let enabled = selected
        queue.async { [self] in
            let samples = sampler.sample(enabled)
            DispatchQueue.main.async { [self] in
                busy = false
                guard enabled == selected else { return }
                readings = samples
                for w in selected where w.isMetric {
                    history[w,default:[]].append(SamplePoint(time:now,value:samples[w]?.level))
                    history[w]?.removeAll { now - $0.time > 600 }
                }
                redraw()
            }
        }
    }
    private func redraw() {
        for panel in panels.values { panel.contentView?.needsDisplay = true }
    }
    private func makePanel(profileKey: String) -> TopPanel {
        let panel = TopPanel(contentRect:.zero,styleMask:[.nonactivatingPanel,.borderless],backing:.buffered,defer:false)
        panel.level = NSWindow.Level(rawValue:NSWindow.Level.statusBar.rawValue+1)
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.stationary]
        panel.isOpaque = false
        // WindowServer passes clicks through pixels with zero alpha. Keep the
        // whole widget strip interactive with one 8-bit step of coverage.
        panel.backgroundColor = NSColor(white: 0, alpha: 1.0 / 255)
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        let strip = Strip(self,profileKey:profileKey)
        panel.contentView = strip
        strip.toolTip = localized("クリックで詳細、右クリックで設定")
        return panel
    }

    // Poll the cursor only while it is over a strip or during a reorder.
    // WindowServer handles the native drop. Its slot frame can lag behind the cursor.
    func watchDrag() {
        guard dragTimer == nil else { return }
        mouseWasDown = NSEvent.pressedMouseButtons & 1 != 0
        let timer = Timer(timeInterval:1.0 / 60, repeats:true) { [weak self] _ in self?.updateDrag() }
        dragTimer = timer
        RunLoop.main.add(timer, forMode:.common)
    }

    private func updateDrag() {
        let point = NSEvent.mouseLocation
        let down = NSEvent.pressedMouseButtons & 1 != 0
        let command = NSEvent.modifierFlags.contains(.command)
        let hovered = panels.values.first { $0.isVisible && $0.frame.contains(point) }
        for panel in panels.values where panel.ignoresMouseEvents != command {
            panel.ignoresMouseEvents = command
        }
        if down && !mouseWasDown && command, let panel = hovered {
            dragStart = (panel, point.x, panel.frame.minX)
        }
        mouseWasDown = down
        if let drag = dragStart {
            if down && command && drag.panel.isVisible {
                drag.panel.setFrameOrigin(NSPoint(x:(drag.originX + point.x - drag.mouseX).rounded(),
                                                  y:drag.panel.frame.minY))
                return
            }
            dragStart = nil
            position()
        }
        if hovered == nil {
            dragTimer?.invalidate()
            dragTimer = nil
        }
    }

    private func position() {
        let screens = NSScreen.screens
        let number = NSDeviceDescriptionKey("NSScreenNumber")
        let connected = Set(screens.compactMap { $0.deviceDescription[number] as? CGDirectDisplayID })
        for key in panels.keys where !connected.contains(key.screen) || items[key.slot] == nil {
            if dragStart?.panel === panels[key] { dragStart = nil }
            panels.removeValue(forKey:key)?.orderOut(nil)
            anchors.removeValue(forKey:key)
        }
        let activeDisplay = NSScreen.main?.deviceDescription[number] as? CGDirectDisplayID
        let command = NSEvent.modifierFlags.contains(.command)
        var coordinates: [CGDirectDisplayID:[(slot:Int,x:CGFloat)]] = [:]
        for (slot,item) in items {
            let widget = prefs.assignments[slot]
            var current: Anchor?
            if let button = item.button, let host = button.window {
                let rect = host.convertToScreen(button.convert(button.bounds,to:nil))
                if abs(rect.width-item.length)<1, let screen = screens.first(where:{ $0.frame.contains(NSPoint(x:rect.midX,y:rect.midY)) && abs($0.frame.maxY-rect.maxY)<48 }),
                   let id = screen.deviceDescription[number] as? CGDirectDisplayID {
                    // AppKit adds margins outside the button. Count them towards the
                    // widget width and center the overlay inside the full native slot.
                    let margin = max(0, host.frame.width - rect.width)
                    if let width = requestedWidths[slot] {
                        let length = max(1, width - margin)
                        if abs(length - item.length) >= 1 {
                            item.length = length
                            continue
                        }
                    }
                    let key = PanelKey(screen:id,slot:slot)
                    let height = screen.safeAreaInsets.top > 0 ? CGFloat(45) : externalHeight(screen)
                    let anchor = Anchor(centerInset:screen.frame.maxX-host.frame.midX,barHeight:height,appearance:button.effectiveAppearance)
                    if let previous = anchors[key], abs(previous.centerInset-anchor.centerInset)>0.5 {
                        // Other menu bars mirror the rearrangement; remeasure them when focused.
                        for other in anchors.keys where other.slot == slot && other.screen != id { anchors.removeValue(forKey:other) }
                    }
                    anchors[key] = anchor
                    current = anchor
                    coordinates[id,default:[]].append((slot,rect.midX))
                }
            }
            for screen in screens {
                guard let id = screen.deviceDescription[number] as? CGDirectDisplayID, let profile = displayKeys[id] else { continue }
                let key = PanelKey(screen:id,slot:slot)
                guard let group = groups[profile] else { continue }
                guard prefs.options(for:widget,group:group,screenKey:profile).visible == true, let anchor = anchors[key] ?? current else {
                    panels[key]?.orderOut(nil)
                    continue
                }
                let panel = panels[key] ?? makePanel(profileKey:profile)
                panels[key] = panel
                let strip = panel.contentView as! Strip
                let opacity: CGFloat = activeDisplay == nil || activeDisplay == id ? 1 : 0.65
                if strip.alphaValue != opacity { strip.alphaValue = opacity }
                if strip.widget != widget {
                    strip.widget = widget
                    strip.toolTip = localized(widget.rawValue) + " · " + localized("クリックで詳細、右クリックで設定")
                    strip.needsDisplay = true
                }
                if panel.ignoresMouseEvents != command { panel.ignoresMouseEvents = command }
                if panel === dragStart?.panel { continue }
                let bar = anchors[key]?.barHeight ?? (screen.safeAreaInsets.top > 0 ? 45 : externalHeight(screen))
                let height = prefs.fullHeight ? bar : min(bar,45/screen.backingScaleFactor)
                let width = prefs.width(of:widget,group:group,key:profile)
                let frame = NSRect(x:screen.frame.maxX-anchor.centerInset-width/2, y:screen.frame.maxY-(bar+height)/2,width:width,height:height)
                let horizontalAreas = [screen.auxiliaryTopLeftArea,screen.auxiliaryTopRightArea].compactMap { $0 }
                let areas = horizontalAreas.isEmpty ? [screen.frame] : horizontalAreas
                guard areas.contains(where:{ frame.minX >= $0.minX && frame.maxX <= $0.maxX }) else {
                    if panel.isVisible { panel.orderOut(nil) }
                    continue
                }
                if panel.frame != frame { panel.setFrame(frame,display:true) }
                if panel.appearance?.name != anchor.appearance.name { panel.appearance = anchor.appearance }
                if !panel.isVisible { panel.orderFrontRegardless() }
                if frame.contains(NSEvent.mouseLocation) { watchDrag() }
            }
        }
        if dragStart == nil, NSEvent.pressedMouseButtons & 1 == 0,
           let measured = coordinates.values.first(where:{ $0.count == items.count && Set($0.map(\.x)).count == items.count }) {
            slotOrder = measured.sorted { $0.x < $1.x }.map(\.slot)
            if alignAfterVisibilityChange {
                alignAfterVisibilityChange = false
                applyOrder(prefs.orderedWidgets)
            } else {
                var visible = slotOrder.map { prefs.assignments[$0] }.makeIterator()
                prefs.updateOrder(prefs.orderedWidgets.map { selected.contains($0) ? visible.next()! : $0 })
            }
        } else {
            slotOrder.removeAll { items[$0] == nil }
            slotOrder += items.keys.sorted().filter { !slotOrder.contains($0) }
        }
    }

    private func applyOrder(_ order: [Widget]) {
        guard Set(order) == Set(Widget.allCases), order.count == Widget.allCases.count else { return }
        prefs.updateOrder(order)
        var mapping = prefs.assignments
        for (slot,widget) in zip(slotOrder,order.filter(selected.contains)) { mapping[slot] = widget }
        if Set(mapping) == Set(Widget.allCases), mapping != prefs.assignments { prefs.assignments = mapping }
    }
    private func externalHeight(_ screen: NSScreen) -> CGFloat {
        let reserved = screen.frame.maxY - screen.visibleFrame.maxY
        return reserved >= 20 && reserved <= 40 ? reserved : NSStatusBar.system.thickness
    }
    func timeStrings() -> (String,String) {
        let date = Date()
        formatter.timeZone = prefs.utc ? TimeZone(secondsFromGMT:0) : .current
        formatter.dateFormat = prefs.seconds ? "HH:mm:ss" : "HH:mm"
        let time = formatter.string(from:date)
        formatter.setLocalizedDateFormatFromTemplate("MMMdEEE")
        return (time,formatter.string(from:date))
    }
    func openMenu(for widget: Widget, sender: Strip) {
        guard let slot = prefs.assignments.firstIndex(of: widget) else { return }
        items[slot]?.button?.performClick(sender)
    }

    private func menu(for w: Widget?) -> NSMenu {
        let menu = NSMenu(title:w.map { localized($0.rawValue) } ?? localized("設定"))
        populate(menu, for:w)
        return menu
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        let slot = items.first(where: { $0.value.menu === menu })?.key
        populate(menu, for:slot.map { prefs.assignments[$0] })
    }
    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        for case let row as SoundDeviceMenuRow in menu.items.compactMap(\.view) {
            row.needsDisplay = true
        }
    }
    private func populate(_ menu: NSMenu, for w: Widget?) {
        menu.removeAllItems()
        if w == .sound {
            audio.populate(menu)
            menu.addItem(.separator())
        } else if w == .battery {
            let r = readings[.battery]
            let title = NSTextField(labelWithString: localized("バッテリー"))
            title.font = .boldSystemFont(ofSize: 14)
            let percent = NSTextField(labelWithString: r?.value ?? "—")
            percent.font = .monospacedDigitSystemFont(ofSize: 14, weight: .regular)
            percent.textColor = .secondaryLabelColor
            percent.setContentHuggingPriority(.required, for: .horizontal)
            let heading = NSStackView(views: [title, percent])
            heading.frame = NSRect(x: 0, y: 0, width: 286, height: 34)
            heading.autoresizingMask = [.width]
            heading.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
            heading.alignment = .centerY
            heading.distribution = .fill
            let headerItem = NSMenuItem()
            headerItem.view = heading
            menu.addItem(headerItem)
            if let r {
                if let ac = r.batteryOnAC {
                    menu.detail(localized("電源：%@", localized(ac ? "電源アダプタ" : "バッテリー")))
                }
                if r.batteryOnAC == true { menu.detail(r.detail) }
                if let minutes = r.chargeMinutes { menu.detail(localized("フル充電まで約%d分", minutes)) }
                if let energy = r.energyMode {
                    menu.addItem(.separator())
                    menu.addItem(.sectionHeader(title: localized("電力モード")))
                    for mode in (energy.supportsHigh ? [EnergyMode.Mode.automatic, .low, .high] : [.automatic, .low]) {
                        menu.deviceItem(mode.title, symbol: mode.symbol, selected: energy.current == mode)
                    }
                }
            }
            menu.addItem(.separator())
            audio.addSystemSettings(to: menu, title: "バッテリー設定…", pane: "com.apple.Battery-Settings.extension")
            menu.addItem(.separator())
        } else if let w {
            let r = readings[w]
            let info = w == .clock ? timeStrings().1 : [r?.value,r?.detail].compactMap{$0}.joined(separator:"　")
            menu.addItem(withTitle:"\(localized(w.rawValue))　\(info.isEmpty ? "—" : info)",action:nil,keyEquivalent:"")
            if w == .clock {
                let item = menu.addItem(withTitle:localized("UTCで表示"),action:#selector(toggleUTC),keyEquivalent:"")
                item.target = self
                item.state = prefs.utc ? .on : .off
            }
            menu.addItem(.separator())
        }
        menu.addItem(withTitle:localized("設定…"),action:#selector(showSettings),keyEquivalent:",").target = self
        menu.addItem(withTitle:localized("終了"),action:#selector(quit),keyEquivalent:"q").target = self
    }
    @objc private func toggleUTC() { prefs.utc.toggle() }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc func showSettings() {
        if settings == nil {
            let w = NSWindow(contentRect:.zero,styleMask:[.titled,.closable],backing:.buffered,defer:false)
            w.title = localized("設定")
            w.contentView = NSHostingView(rootView: SettingsView(prefs:prefs, bluetooth:audio.bluetooth))
            w.setContentSize(NSSize(width:700,height:535))
            w.isReleasedWhenClosed = false
            w.center()
            settings = w
        }
        NSApp.activate(ignoringOtherApps:true)
        settings?.makeKeyAndOrderFront(nil)
    }
    func report() {
        print("items",items.count,"order",prefs.orderedWidgets.map(\.rawValue))
        for (id,panel) in panels { print("display",id,"panel",panel.frame,"visible",panel.isVisible) }
        for w in Widget.allCases where selected.contains(w) { print(w.rawValue,readings[w]?.value ?? (w == .clock ? timeStrings().0 : "—"),readings[w]?.detail ?? "",history[w]?.count ?? 0) }
    }
}
