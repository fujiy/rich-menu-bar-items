import AppKit
import SwiftUI

enum Chart: String, CaseIterable { case value = "数値", pie = "内訳円グラフ", line = "履歴グラフ" }

private extension NSScreen {
    var profileKey: String {
        let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber
        let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value).takeRetainedValue()
        return CFUUIDCreateString(nil, uuid) as String
    }
}

struct DisplayLayout: Codable, Equatable {
    var enabled: Set<Widget>
    var widthPercent = 100
    var widgets: [Widget] { Widget.allCases.filter(enabled.contains) }
    func width(of widget: Widget) -> CGFloat { (widget.width * CGFloat(widthPercent) / 100).rounded() }
    var width: CGFloat { max(24, widgets.reduce(0) { $0 + width(of:$1) }) }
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
    func layout(for key: String) -> DisplayLayout { layouts[key] ?? DisplayLayout(enabled: enabled) }
    var changed: (() -> Void)?
    private let defaults: UserDefaults
    init(_ defaults: UserDefaults) {
        self.defaults = defaults
        let saved = defaults.dictionary(forKey: "widgetPreferences") ?? [:]
        layouts = (saved["layouts"] as? Data).flatMap { try? PropertyListDecoder().decode([String:DisplayLayout].self, from:$0) } ?? [:]
        enabled = (saved["enabled"] as? [String]).map { Set($0.compactMap(Widget.init(rawValue:))) } ?? Set(Widget.allCases)
        charts = saved["charts"] as? [String:String] ?? [:]
        seconds = saved["seconds"] as? Bool ?? false
        utc = saved["utc"] as? Bool ?? false
        interval = max(1, min(10,saved["interval"] as? Int ?? 2))
        minutes = max(1, min(10,saved["minutes"] as? Int ?? 1))
        fullHeight = saved["fullHeight"] as? Bool ?? true
    }
    func chart(_ w: Widget) -> Chart { charts[w.rawValue].flatMap(Chart.init(rawValue:)) ?? .value }
    private func save() {
        defaults.set(["layouts": (try? PropertyListEncoder().encode(layouts)) ?? Data(), "enabled":enabled.map(\.rawValue),"charts":charts,"seconds":seconds,"utc":utc,"interval":interval,"minutes":minutes,"fullHeight":fullHeight], forKey: "widgetPreferences")
        changed?()
    }
}

struct SettingsView: View {
    @ObservedObject var prefs: Preferences
    @State private var screenKey = ""
    @State private var screens = NSScreen.screens
    private var layout: DisplayLayout { prefs.layout(for:screenKey) }
    var body: some View {
        Form {
            Section("ディスプレイ") {
                Picker("設定対象", selection:$screenKey) {
                    Text("共通設定").tag("")
                    ForEach(screens, id: \.profileKey) { screen in
                        Text(screen.localizedName).tag(screen.profileKey)
                    }
                }
                if !screenKey.isEmpty {
                    Stepper("項目の横幅　\(layout.widthPercent)%（合計 \(Int(layout.width)) pt）", value: Binding(
                        get: { layout.widthPercent },
                        set: { var edited = layout; edited.widthPercent = $0; prefs.layouts[screenKey] = edited }
                    ), in: 85...150, step: 5)
                    if prefs.layouts[screenKey] != nil {
                        Button("項目と横幅を共通設定に戻す") { prefs.layouts.removeValue(forKey:screenKey) }
                    }
                }
            }
            Section("標準項目") {
                ForEach(Widget.allCases.filter { !$0.isMetric }) { w in enabledToggle(w) }
                if screenKey.isEmpty {
                    Toggle("秒を表示", isOn: $prefs.seconds)
                    Toggle("時計をUTCで表示", isOn: $prefs.utc)
                }
            }
            Section("システム状況") {
                ForEach(Widget.allCases.filter(\.isMetric)) { w in
                    HStack {
                        enabledToggle(w)
                        Spacer()
                        if screenKey.isEmpty {
                            Picker(w.rawValue + "の表示形式", selection: Binding(get: { prefs.chart(w) }, set: { prefs.charts[w.rawValue] = $0.rawValue })) {
                                ForEach(Chart.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }.labelsHidden().frame(width: 146).disabled(!prefs.enabled.contains(w))
                        }
                    }
                }
                if screenKey.isEmpty {
                    Picker("更新間隔", selection: $prefs.interval) {
                        ForEach([1,2,5,10], id: \.self) { Text("\($0) 秒").tag($0) }
                    }
                    Picker("履歴の長さ", selection: $prefs.minutes) {
                        ForEach([1,5,10], id: \.self) { Text("\($0) 分").tag($0) }
                    }
                }
            }
            if screenKey.isEmpty {
                Section("表示") {
                    Picker("高さ", selection: $prefs.fullHeight) {
                        Text("45 pt（メニューバー全高）").tag(true)
                        Text("45 物理ピクセル").tag(false)
                    }
                }
            }
        }.onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            screens = NSScreen.screens
            if !screens.contains(where:{ $0.profileKey == screenKey }) { screenKey = "" }
        }.formStyle(.grouped).frame(width: 440, height: 595)
    }
    private func enabledToggle(_ w: Widget) -> some View {
        Toggle(w.rawValue, isOn: Binding(get: { layout.enabled.contains(w) }, set: { on in
            var edited = layout
            if on { edited.enabled.insert(w) } else { edited.enabled.remove(w) }
            if screenKey.isEmpty { prefs.enabled = edited.enabled } else { prefs.layouts[screenKey] = edited }
        }))
    }
}

private struct SamplePoint {
    var time: Double
    var value: Double?
}

final class Strip: NSView {
    unowned let dashboard: Dashboard
    let profileKey: String
    var layout: DisplayLayout { dashboard.prefs.layout(for:profileKey) }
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
        let x = convert(event.locationInWindow, from: nil).x
        var left: CGFloat = 0
        for w in layout.widgets {
            if x < left + layout.width(of:w) {
                dashboard.menu(for: w).popUp(positioning: nil, at: NSPoint(x: left,y: -1), in: self)
                return
            }
            left += layout.width(of:w)
        }
        dashboard.showSettings()
    }
    override func rightMouseDown(with event: NSEvent) { dashboard.showSettings() }
    private func text(_ string: String, _ size: CGFloat, _ rect: CGRect, _ weight: NSFont.Weight = .regular) {
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        let h = ceil(font.ascender - font.descender)
        let box = CGRect(x:rect.minX,y:floor(rect.midY-h/2),width:rect.width,height:h+1)
        (string as NSString).draw(in: box, withAttributes: [.font:font,.foregroundColor:NSColor.labelColor,.paragraphStyle:style])
    }
    private func symbol(_ name: String, in rect: CGRect) {
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: rect.height * 0.83, weight: .medium)) else { return }
        let size = image.size
        let scale = min(rect.width/size.width, rect.height/size.height, 1)
        let dest = NSRect(x:rect.midX-size.width*scale/2,y:rect.midY-size.height*scale/2,width:size.width*scale,height:size.height*scale)
        let tinted = image.copy() as! NSImage
        tinted.lockFocus()
        NSColor.labelColor.setFill()
        NSRect(origin:.zero,size:size).fill(using:.sourceAtop)
        tinted.unlockFocus()
        tinted.draw(in:dest)
    }
    override func draw(_ dirtyRect: NSRect) {
        let scale = min(1,bounds.height/40)
        var x: CGFloat = 0
        if layout.widgets.isEmpty {
            symbol("gearshape", in: bounds.insetBy(dx:4,dy:4))
        }
        for w in layout.widgets {
            let width = layout.width(of:w)
            let top = CGRect(x:x,y:bounds.midY+1*scale,width:width,height:18*scale)
            let lower = CGRect(x:x,y:bounds.midY-17*scale,width:width,height:16*scale)
            let r = dashboard.readings[w]
            switch w {
            case .clock:
                let strings = dashboard.timeStrings()
                text(strings.0, 15*scale, top, .medium)
                text(strings.1, 11*scale, lower)
            case .battery, .sound:
                var iconRect = top
                if let accessory = r?.accessorySymbol {
                    iconRect.size.width -= 11
                    symbol(accessory, in: CGRect(x: iconRect.maxX, y: top.midY-5, width: 9, height: 10))
                }
                symbol(r?.symbol ?? (w == .sound ? "speaker" : "battery.0percent"), in: iconRect)
                if w == .sound, let v = r?.level {
                    let track = CGRect(x:lower.midX-13,y:lower.midY-2,width:26,height:4)
                    NSColor.labelColor.withAlphaComponent(0.23).setFill()
                    NSBezierPath(roundedRect:track,xRadius:2,yRadius:2).fill()
                    NSColor.labelColor.setFill()
                    NSBezierPath(roundedRect:CGRect(x:track.minX,y:track.minY,width:track.width*v,height:4),xRadius:2,yRadius:2).fill()
                } else { text(r?.value ?? "—", 11*scale, lower) }
            default:
                text(w.rawValue, 11*scale, top, .semibold)
                switch dashboard.prefs.chart(w) {
                case .value: text(r?.value ?? "—", 11*scale, lower)
                case .pie:
                    if let r { pie(r.parts, in:lower) } else { text("—",11*scale,lower) }
                case .line: history(w,in:lower.insetBy(dx:4,dy:1))
                }
            }
            x += width
        }
    }
    private func pie(_ parts: [Double], in rect: CGRect) {
        let total = parts.reduce(0,+)
        let center = CGPoint(x:rect.midX,y:rect.midY)
        let radius = min(rect.height/2,8)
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

final class Dashboard: NSObject {
    let prefs: Preferences
    private let sampler = Sampler()
    private let queue = DispatchQueue(label:"DynamicSea.metrics",qos:.utility)
    private var busy = false
    private var nextSample = 0.0
    private var selected: Set<Widget> = []
    private let formatter = DateFormatter()
    fileprivate var history: [Widget:[SamplePoint]] = [:]
    var readings: [Widget:Reading] = [:]
    private struct Anchor {
        let rightInset: CGFloat
        let barHeight: CGFloat
        let appearance: NSAppearance
    }
    private var panels: [CGDirectDisplayID:TopPanel] = [:]
    private var anchors: [CGDirectDisplayID:Anchor] = [:]
    private(set) var spacer: NSStatusItem!
    private var dragTimer: Timer?
    private var dragStart: (panel: TopPanel, mouseX: CGFloat, originX: CGFloat)?
    private var mouseWasDown = false
    private var settings: NSWindow?
    private var displayKeys: [CGDirectDisplayID:String] = [:]

    init(defaults: UserDefaults = UserDefaults(suiteName:"local.dynamicsea.widgets")!) {
        prefs = Preferences(defaults)
        super.init()
        UserDefaults.standard.register(defaults:["NSStatusItem Preferred Position DynamicSeaSpacer":180.0])
        spacer = NSStatusBar.system.statusItem(withLength:24)
        spacer.autosaveName = "DynamicSeaSpacer"
        spacer.button?.setAccessibilityLabel("Dynamic Sea")
        spacer.menu = menu(for:nil)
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
        let layouts = displayKeys.values.map(prefs.layout(for:))
        selected = layouts.reduce(into: Set<Widget>()) { $0.formUnion($1.enabled) }
        history = history.filter { selected.contains($0.key) }
        readings = readings.filter { selected.contains($0.key) }
        let width = layouts.map(\.width).max() ?? 24
        if spacer.length != width { spacer.length = width }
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
        strip.toolTip = "クリックで詳細、右クリックで設定"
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
        for id in panels.keys where !connected.contains(id) {
            if dragStart?.panel === panels[id] { dragStart = nil }
            panels.removeValue(forKey:id)?.orderOut(nil)
            anchors.removeValue(forKey:id)
        }
        guard let button = spacer.button else { return }
        // Let Command-drag reach the native spacer while keeping the strip visible.
        let passMouseToSpacer = NSEvent.modifierFlags.contains(.command)
        // AppKit reports the status item's rectangle on just one display at a time.
        // Remember its trailing edge independently of item width and display origin.
        var current: Anchor?
        if let host = button.window {
            let slot = host.convertToScreen(button.convert(button.bounds,to:nil))
            if abs(slot.width - spacer.length) < 1,
               let screen = screens.first(where: { s in
                   s.frame.contains(NSPoint(x:slot.midX,y:slot.midY)) &&
                   abs(s.frame.maxY-slot.maxY) < 48
               }), let id = screen.deviceDescription[number] as? CGDirectDisplayID {
                let height = screen.safeAreaInsets.top > 0 ? CGFloat(45) : externalHeight(screen)
                let anchor = Anchor(rightInset:screen.frame.maxX-slot.maxX,barHeight:height,appearance:button.effectiveAppearance)
                anchors[id] = anchor
                current = anchor
            }
        }
        for screen in screens {
            guard let id = screen.deviceDescription[number] as? CGDirectDisplayID else { continue }
            guard let key = displayKeys[id] else { continue }
            let panel = panels[id] ?? makePanel(profileKey:key)
            panels[id] = panel
            if panel.ignoresMouseEvents != passMouseToSpacer { panel.ignoresMouseEvents = passMouseToSpacer }
            if panel === dragStart?.panel { continue }
            guard let anchor = anchors[id] ?? current else { continue }
            let builtInBand = screen.safeAreaInsets.top > 0
            let bar = anchors[id]?.barHeight ?? (builtInBand ? 45 : externalHeight(screen))
            let height = prefs.fullHeight ? bar : min(bar,45/screen.backingScaleFactor)
            let width = prefs.layout(for:key).width
            let frame = NSRect(x:screen.frame.maxX-anchor.rightInset-width,
                               y:screen.frame.maxY-(bar+height)/2,width:width,height:height)
            let permitted = screen.auxiliaryTopRightArea ?? screen.frame
            guard frame.minX >= permitted.minX, frame.maxX <= permitted.maxX else {
                if panel.isVisible { panel.orderOut(nil) }
                continue
            }
            if panel.frame != frame { panel.setFrame(frame,display:true) }
            if panel.appearance?.name != anchor.appearance.name { panel.appearance = anchor.appearance }
            if !panel.isVisible { panel.orderFrontRegardless() }
            if frame.contains(NSEvent.mouseLocation) { watchDrag() }
        }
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
    func menu(for w: Widget?) -> NSMenu {
        let menu = NSMenu()
        if let w {
            let r = readings[w]
            let info = w == .clock ? timeStrings().1 : [r?.value,r?.detail].compactMap{$0}.joined(separator:"　")
            menu.addItem(withTitle:"\(w.rawValue)　\(info.isEmpty ? "—" : info)",action:nil,keyEquivalent:"")
            if w == .clock {
                let item = menu.addItem(withTitle:"UTCで表示",action:#selector(toggleUTC),keyEquivalent:"")
                item.target = self
                item.state = prefs.utc ? .on : .off
            }
            menu.addItem(.separator())
        }
        menu.addItem(withTitle:"設定…",action:#selector(showSettings),keyEquivalent:",").target = self
        menu.addItem(withTitle:"Dynamic Seaを終了",action:#selector(quit),keyEquivalent:"q").target = self
        return menu
    }
    @objc private func toggleUTC() { prefs.utc.toggle() }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc func showSettings() {
        if settings == nil {
            let w = NSWindow(contentRect:.zero,styleMask:[.titled,.closable],backing:.buffered,defer:false)
            w.title = "Dynamic Sea 設定"
            w.contentView = NSHostingView(rootView: SettingsView(prefs:prefs))
            w.setContentSize(NSSize(width:440,height:595))
            w.isReleasedWhenClosed = false
            w.center()
            settings = w
        }
        NSApp.activate(ignoringOtherApps:true)
        settings?.makeKeyAndOrderFront(nil)
    }
    func report() {
        print("spacer",spacer.button?.window?.frame as Any)
        for (id,panel) in panels { print("display",id,"panel",panel.frame,"visible",panel.isVisible) }
        for w in Widget.allCases where selected.contains(w) { print(w.rawValue,readings[w]?.value ?? (w == .clock ? timeStrings().0 : "—"),readings[w]?.detail ?? "",history[w]?.count ?? 0) }
    }
}
