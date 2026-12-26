import AppKit
import CoreText
import SwiftUI

private func textLine(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular,
                      color: NSColor = .labelColor, smallerUnit: Bool = false) -> CTLine {
    let font = NSFont.monospacedDigitSystemFont(ofSize:size,weight:weight)
    let string = NSMutableAttributedString(string:text,attributes:[.font:font,.foregroundColor:color])
    if smallerUnit, let lastDigit = text.lastIndex(where: \.isNumber) {
        let suffix = text.index(after:lastDigit)..<text.endIndex
        let unitFont = NSFont.monospacedDigitSystemFont(ofSize:size * 0.75,weight:weight)
        string.addAttribute(.font,value:unitFont,range:NSRange(suffix,in:text))
        // Compound countdowns also have a unit before the last number.
        for index in text[..<lastDigit].indices where text[index] == "d" || text[index] == "h" {
            string.addAttribute(.font,value:unitFont,range:NSRange(index...index,in:text))
        }
    }
    return CTLineCreateWithAttributedString(string)
}

func metricValueLine(_ value: String, size: CGFloat, width: CGFloat, color: NSColor = .labelColor) -> CTLine {
    var fontSize = size
    var line = textLine(value,size:fontSize,color:color,smallerUnit:true)
    // Recheck the shaped line after resizing because glyph advances can round at smaller sizes.
    for _ in 0..<3 {
        let inkWidth = CTLineGetBoundsWithOptions(line,.useGlyphPathBounds).width
        guard width > 0, inkWidth > width else { break }
        fontSize *= 0.995 * width / inkWidth
        line = textLine(value,size:fontSize,color:color,smallerUnit:true)
    }
    return line
}

enum Chart: String, CaseIterable, Codable {
    case value = "数値", pie = "内訳円グラフ", line = "履歴グラフ", label = "名前"
    case capacity = "使用量 / 総容量"
    case ring = "リンググラフ"
    case bar = "使用率バー"
    // Retained for decoding older preferences.
    case filledLabel = "名前と使用率バー", filledValue = "数値と使用率バー"
    case connection = "接続状態アイコン"
    case batteryIcon = "バッテリーアイコン", batteryPercent = "バッテリー残量"
    case codexGauge = "残量付きコードアイコン"
    case codexIcon = "コードアイコン", resetTime = "リセットまでの時間"
    case batteryTime = "バッテリー残り時間"
    case soundIcon = "出力先アイコン", volume = "音量", volumeBar = "音量バー"
    case temperature = "温度", systemPower = "システム電力", inputPower = "入力電力"
    case systemPowerHistory = "消費電力グラフ"

    static func available(for widget: Widget) -> [Self] {
        if widget == .codex { return [.codexIcon, .codexGauge, .ring, .label, .value, .resetTime] }
        if widget == .battery { return [.batteryIcon, .batteryPercent, .batteryTime, .temperature, .systemPower, .inputPower, .ring, .systemPowerHistory] }
        if widget == .sound { return [.soundIcon, .volume, .volumeBar, .ring] }
        guard widget.isMetric else { return [] }
        var styles: [Self] = [.label, .value]
        if widget == .cpu || widget == .gpu { styles.append(.temperature) }
        if widget == .disk { styles.append(.capacity) }
        if widget != .network { styles += [.pie, .ring] }
        styles.append(.line)
        if widget == .network { styles.append(.connection) }
        if widget.showsUtilization { styles.append(.bar) }
        return styles
    }

    var displayElements: [Self] {
        switch self {
        case .filledLabel: return [.label, .bar]
        case .filledValue: return [.value, .bar]
        default: return [self]
        }
    }

    var showsHistory: Bool {
        self == .line || self == .systemPowerHistory
    }

    var allowsSecondary: Bool {
        self != .codexGauge && self != .ring && self != .bar && !showsHistory
    }

    static func rowChoices(for widget: Widget, secondary: Bool) -> [Self] {
        available(for:widget).filter { secondary ? $0.allowsSecondary : $0 != .bar }
    }

    static func transferPrefixWidth(size: CGFloat) -> CGFloat {
        let width = ["↑", "W"].map { CTLineGetTypographicBounds(textLine($0,size:size),nil,nil,nil) }.max() ?? 0
        return width + 2
    }

    func width(for widget: Widget, size: CGFloat, secondary: Bool = false) -> CGFloat {
        let examples: [String]
        switch self {
        case .label:
            return CTLineGetBoundsWithOptions(textLine(localized(widget.rawValue),size:size),
                                              .useGlyphPathBounds).width
        case .resetTime: examples = ["23h 59m","7d 23h"]
        case .codexGauge, .codexIcon, .pie, .batteryIcon, .connection, .soundIcon, .volumeBar: return 30
        case .ring: return 40
        case .value where widget.isTransfer:
            examples = ["999 B/s", "99.9 KB/s", "99.9 MB/s", "99.9 GB/s"]
        case .capacity: examples = ["999.99 GB / 999.99 GB"]
        case .value, .batteryPercent, .volume: examples = ["99%"]
        case .temperature: examples = ["99℃"]
        case .batteryTime: examples = ["59m", "99.9h", "999 W"]
        case .systemPower, .inputPower: examples = ["999 W"]
        default: return widget.width
        }
        let valueWidth = examples.map {
            CTLineGetTypographicBounds(textLine($0,size:size,smallerUnit:true),nil,nil,nil)
        }.max() ?? 0
        return valueWidth + (self == .value && widget.isTransfer && !secondary ? Self.transferPrefixWidth(size:size) : 0)
    }

    func sensorText(_ reading: Reading?) -> String {
        let format = self == .temperature ? "%.0f℃" : "%.0f W"
        return reading?.sensors[self].map { localized(format,$0) } ?? "—"
    }
}

private struct LegacyDisplayLayout: Decodable {
    var enabled: Set<Widget>
}

enum DisplayGroup: String, CaseIterable, Codable {
    case builtin = "内蔵ディスプレイ"
    case external = "外部ディスプレイ"

    init(_ screen: NSScreen) {
        let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value
        self = CGDisplayIsBuiltin(id) != 0 ? .builtin : .external
    }

    var menuBarHeight: CGFloat {
        NSScreen.screens.filter { Self($0) == self }.map(\.widgetMenuBarHeight).max()
            ?? (self == .builtin ? 45 : NSStatusBar.system.thickness)
    }
}

private extension NSScreen {
    var widgetMenuBarHeight: CGFloat {
        if safeAreaInsets.top > 0 { return 45 }
        let reserved = frame.maxY - visibleFrame.maxY
        return reserved >= 20 && reserved <= 40 ? reserved : NSStatusBar.system.thickness
    }
}

struct MetricRow {
    var elements: [(chart: Chart, width: CGFloat)]
    var width: CGFloat {
        elements.reduce(0) { $0 + $1.width } + CGFloat(max(0,elements.count-1)) * spacing
    }
    let y: CGFloat
    let height: CGFloat
    let fontSize: CGFloat
    let valueFontSize: CGFloat
    let spacing: CGFloat

    let secondary: Bool
    init(_ charts: [Chart], widget: Widget, y: CGFloat, height: CGFloat, size: CGFloat, secondary: Bool = false) {
        self.y = y
        self.secondary = secondary
        self.height = height
        let fontSize = min(size,height)
        let valueFontSize = widget.isTransfer && !secondary ? min(fontSize,height/2,10) : fontSize
        self.fontSize = fontSize
        self.valueFontSize = valueFontSize
        spacing = CTLineGetTypographicBounds(textLine(" ",size:fontSize),nil,nil,nil)
        elements = charts.map { ($0, $0.width(for:widget,size:$0 == .value ? valueFontSize : fontSize,secondary:secondary)) }
    }

    mutating func expandHistory(to availableWidth: CGFloat) {
        guard let index = elements.firstIndex(where: { $0.chart.showsHistory }) else { return }
        let extraWidth = max(0,availableWidth-width)
        elements[index].width += extraWidth
    }
}

struct WidgetOptions: Codable {
    var auxiliary: Bool?
    var clockSize: Int?
    var chart: Chart?
    var secondaryChart: Chart?
    var secondaryAbove: Bool?
    var elements: Set<Chart>?
    var secondaryElements: Set<Chart>?
    var showsBar: Bool?

    var activeElements: Set<Chart> {
        (elements ?? []).union((secondaryElements ?? []).filter(\.allowsSecondary))
    }

    var hasContent: Bool {
        elements == nil || showsBar == true || !activeElements.isEmpty
    }

    func rowElements(for widget: Widget, secondary: Bool = false) -> [Chart] {
        let selection = secondary ? secondaryElements : elements
        return Chart.rowChoices(for:widget,secondary:secondary).filter { selection?.contains($0) == true }
    }

    func metricRows(for widget: Widget, height: CGFloat, availableWidth: CGFloat = 0) -> (rows: [MetricRow], content: CGRect) {
        let primary = rowElements(for:widget)
        let secondary = primary.contains(.ring) ? [] : rowElements(for:widget,secondary:true)
        let twoRows = !primary.isEmpty && !secondary.isEmpty
        let primaryTransfer = widget.isTransfer && primary.contains(.value)
        let scale = min(1,height/40)
        let topPadding: CGFloat = primaryTransfer ? 2 : 6
        let bottomPadding = twoRows && !primaryTransfer ? 3 * scale : topPadding
        let contentHeight = max(0,height-topPadding-bottomPadding)
        var rows: [MetricRow]
        if twoRows {
            let rowHeight = max(0,contentHeight-scale)
            let secondaryShare = primaryTransfer ? 0.30 : 1 / 2.6
            let secondaryHeight = rowHeight * secondaryShare
            let primaryHeight = rowHeight - secondaryHeight
            let primaryY = bottomPadding + (secondaryAbove == true ? 0 : secondaryHeight+scale)
            let secondaryY = bottomPadding + (secondaryAbove == true ? primaryHeight+scale : 0)
            rows = [MetricRow(primary,widget:widget,y:primaryY,height:primaryHeight,size:16*scale),
                    MetricRow(secondary,widget:widget,y:secondaryY,height:secondaryHeight,size:11*scale,secondary:true)]
        } else {
            let elements = primary.isEmpty ? secondary : primary
            rows = [MetricRow(elements,widget:widget,y:bottomPadding,height:contentHeight,size:16*scale,secondary:primary.isEmpty)]
        }
        let targetWidth = max(availableWidth,rows.map(\.width).max() ?? 0)
        for index in rows.indices { rows[index].expandHistory(to:targetWidth) }
        let width = rows.map(\.width).max() ?? 0
        return (rows, CGRect(x:0,y:bottomPadding,width:width,height:contentHeight))
    }

    var horizontalPadding: CGFloat {
        showsBar == true || activeElements.contains(where: \.showsHistory) ? 4 : 1
    }

    func contentWidth(for widget: Widget, height: CGFloat = 45) -> CGFloat {
        if elements == nil { return widget.width }
        let width = metricRows(for:widget,height:height).content.width
        if width == 0 { return showsBar == true ? widget.width + 6 : 0 }
        return ceil(width + 2 * horizontalPadding)
    }
}

final class Preferences: ObservableObject {
    static let iconSpacingRange = 0...20
    @Published var enabled: Set<Widget> { didSet { save() } }
    @Published var charts: [String:String] { didSet { save() } }
    @Published var warnings: Bool { didSet { save() } }
    @Published var seconds: Bool { didSet { save() } }
    @Published var showWeekday: Bool { didSet { save() } }
    @Published var utc: Bool { didSet { save() } }
    @Published var interval: Int { didSet { save() } }
    @Published var minutes: Int { didSet { save() } }
    @Published var iconSpacing: Int { didSet { save() } }
    @Published var options: [String:[String:WidgetOptions]] { didSet { save() } }

    func options(for w: Widget, group: DisplayGroup) -> WidgetOptions {
        let override = options[group.rawValue]?[w.rawValue] ?? WidgetOptions()
        var resolved = override
        resolved.auxiliary = override.auxiliary ?? (group == .builtin)
        let available = Chart.available(for:w)
        if w == .codex && override.elements == nil && override.secondaryElements == nil {
            resolved.elements = [.ring, .resetTime]
            resolved.secondaryElements = [.codexIcon]
        } else if override.secondaryElements == nil, !available.isEmpty {
            let defaults: (primary: Chart, secondary: Chart)
            switch w {
            case .battery: defaults = (.batteryIcon, .batteryPercent)
            case .sound: defaults = (.soundIcon, .volumeBar)
            default: defaults = (chart(w), .label)
            }
            let primary = override.chart ?? defaults.primary
            let secondary = override.secondaryChart ?? defaults.secondary
            let legacyPrimary = Set(primary.displayElements)
            let legacySecondary = Set(resolved.auxiliary == true ? secondary.displayElements : [])
            let enabled = (override.elements ?? legacyPrimary.union(legacySecondary)).intersection(available)
            // Restore the old row assignments for items kept in the single-row settings.
            resolved.secondaryElements = enabled.intersection(legacySecondary).subtracting([.bar])
            resolved.elements = enabled.subtracting(legacySecondary.subtracting(legacyPrimary)).subtracting([.bar])
            resolved.showsBar = enabled.contains(.bar)
        }
        resolved.secondaryElements = resolved.secondaryElements?.filter(\.allowsSecondary)
        return resolved
    }
    func slotWidth(for widget: Widget) -> CGFloat {
        // AppKit shares a status item length across screens.
        let width = DisplayGroup.allCases.map { group in
            options(for:widget,group:group).contentWidth(for:widget,height:group.menuBarHeight)
        }.max() ?? widget.width
        return width + CGFloat(iconSpacing)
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
        var mapping = (saved["assignments"] as? [String] ?? []).compactMap(Widget.init(rawValue:))
        if !mapping.contains(.codex) { mapping.append(.codex) }
        let initialMapping = mapping.count == Widget.allCases.count && Set(mapping) == Set(Widget.allCases) ? mapping : Widget.allCases
        assignments = initialMapping
        let original = (saved["enabled"] as? [String]).map { Set($0.compactMap(Widget.init(rawValue:))) } ?? Set(Widget.allCases).subtracting([.codex])
        if saved["legacyEnabled"] == nil {
            let layouts = (saved["layouts"] as? Data).flatMap {
                try? PropertyListDecoder().decode([String:LegacyDisplayLayout].self, from: $0)
            } ?? [:]
            enabled = layouts.values.reduce(original) { $0.union($1.enabled) }
        } else {
            enabled = original
        }
        options = (saved["options"] as? Data).flatMap { try? PropertyListDecoder().decode([String:[String:WidgetOptions]].self,from:$0) } ?? [:]
        var order = (defaults.stringArray(forKey:"sidebarOrder") ?? []).compactMap(Widget.init(rawValue:))
        if !order.contains(.codex) { order.append(.codex) }
        orderedWidgets = order.count == Widget.allCases.count && Set(order) == Set(Widget.allCases) ? order : initialMapping
        charts = saved["charts"] as? [String:String] ?? [:]
        warnings = saved["warnings"] as? Bool ?? false
        seconds = saved["seconds"] as? Bool ?? false
        showWeekday = saved["showWeekday"] as? Bool ?? true
        utc = saved["utc"] as? Bool ?? false
        interval = max(1, min(10,saved["interval"] as? Int ?? 2))
        minutes = max(1, min(10,saved["minutes"] as? Int ?? 1))
        iconSpacing = max(Self.iconSpacingRange.lowerBound, min(Self.iconSpacingRange.upperBound, saved["iconSpacing"] as? Int ?? 0))
    }
    func chart(_ w: Widget) -> Chart { charts[w.rawValue].flatMap(Chart.init(rawValue:)) ?? .value }
    private func save() {
        defaults.set(["warnings":warnings,"options":(try? PropertyListEncoder().encode(options)) ?? Data(),"assignments":assignments.map(\.rawValue), "enabled":enabled.map(\.rawValue),"charts":charts,"seconds":seconds,"showWeekday":showWeekday,"utc":utc,"interval":interval,"minutes":minutes,"iconSpacing":iconSpacing], forKey: "widgetPreferences")
        changed?()
    }
}

private struct SamplePoint {
    var time: Double
    var value: Double?
    var upper: Double? = nil
    var lower: Double? = nil
    var parts: [Double]? = nil
    var systemPower: Double? = nil
}

final class Strip: NSView {
    unowned let dashboard: Dashboard
    private var transferScale = TransferScale()
    var widget: Widget? {
        didSet { if oldValue != widget { transferScale = TransferScale() } }
    }
    var detailChart = false
    var powerHistory = false
    var previewOptions: WidgetOptions?
    var previewUsesSlotSpacing = true
    var nativeContentHeight: CGFloat? {
        didSet { if nativeContentHeight != oldValue { invalidateIntrinsicContentSize() } }
    }
    override var intrinsicContentSize: NSSize {
        NSSize(width:NSView.noIntrinsicMetric,height:nativeContentHeight ?? NSView.noIntrinsicMetric)
    }
    init(_ dashboard: Dashboard) {
        self.dashboard = dashboard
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
    override func hitTest(_ point: NSPoint) -> NSView? { detailChart || previewOptions != nil ? nil : super.hitTest(point) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if let widget {
            dashboard.openMenu(for: widget, sender: self)
            return
        }
        dashboard.showSettings()
    }
    override func rightMouseDown(with event: NSEvent) { dashboard.openSettingsPage(for:widget) }
    private var inkColor: NSColor {
        guard !detailChart, dashboard.prefs.warnings, let widget,
              let warning = dashboard.readings[widget]?.warning else { return .labelColor }
        return warning.color
    }
    private func text(_ string: String, _ size: CGFloat, _ rect: CGRect, _ weight: NSFont.Weight = .regular) {
        drawText(textLine(string,size:size,weight:weight,color:inkColor),in:rect)
    }

    private func metricText(_ string: String, size: CGFloat, in rect: CGRect, centered: Bool = false, name: Bool = false) {
        let line = name ? textLine(string,size:size,color:inkColor)
            : metricValueLine(string,size:size,width:rect.width,color:inkColor)
        drawText(line,in:rect,alignment:centered ? .center : (name ? .left : .right))
    }

    private func drawText(_ line: CTLine, in rect: CGRect, alignment: NSTextAlignment = .center) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let ink = CTLineGetBoundsWithOptions(line,.useGlyphPathBounds)
        let backingScale = window?.backingScaleFactor ?? 1
        func align(_ point: CGFloat) -> CGFloat { (point * backingScale).rounded() / backingScale }
        context.saveGState()
        context.clip(to:rect)
        context.textMatrix = .identity
        let fit = min(1,rect.width / max(1,ink.width))
        let x: CGFloat
        switch alignment {
        case .left: x = rect.minX-ink.minX*fit
        case .right: x = rect.maxX-ink.maxX*fit
        default: x = align(rect.midX-ink.midX*fit)
        }
        context.translateBy(x:x,y:align(rect.midY-ink.midY))
        context.scaleBy(x:fit,y:1)
        context.textPosition = .zero
        CTLineDraw(line,context)
        context.restoreGState()
    }
    private func tintedSymbol(_ image: NSImage) -> NSImage {
        let tinted = image.copy() as! NSImage
        tinted.lockFocus()
        inkColor.setFill()
        NSRect(origin:.zero,size:image.size).fill(using:.sourceAtop)
        tinted.unlockFocus()
        return tinted
    }
    static func drawCodexGauge(level: Double, in rect: CGRect, color: NSColor) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let scale = 0.92 * min(1,rect.width/26,rect.height/19)
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x:rect.midX,y:rect.midY)
        context.scaleBy(x:scale,y:scale)
        let frame = CGRect(x:-12.25,y:-8.75,width:24.5,height:17.5)
        let outline = NSBezierPath(roundedRect:frame,xRadius:3,yRadius:3)
        color.set()
        outline.lineWidth = 1.5
        outline.stroke()

        let prompt = NSBezierPath()
        prompt.lineWidth = 1.8
        prompt.lineCapStyle = .round
        prompt.lineJoinStyle = .round
        prompt.move(to:CGPoint(x:-7,y:4))
        prompt.line(to:CGPoint(x:-3,y:0))
        prompt.line(to:CGPoint(x:-7,y:-4))
        prompt.move(to:CGPoint(x:0,y:-4))
        prompt.line(to:CGPoint(x:6,y:-4))
        let interior = frame.insetBy(dx:1.75,dy:1.75)
        let width = interior.width*min(1,max(0,level))
        context.saveGState()
        context.clip(to:CGRect(x:interior.minX+width,y:interior.minY,
                               width:interior.width-width,height:interior.height))
        prompt.stroke()
        context.restoreGState()

        // Knock the prompt out of the filled area so it follows the menu bar background.
        NSBezierPath(roundedRect:interior,xRadius:1.5,yRadius:1.5).addClip()
        context.clip(to:CGRect(x:interior.minX,y:interior.minY,
                               width:width,height:interior.height))
        context.beginTransparencyLayer(auxiliaryInfo:nil)
        interior.fill()
        context.setBlendMode(.clear)
        prompt.stroke()
        context.endTransparencyLayer()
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

    private func symbol(_ name: String, in rect: CGRect, overlay: String? = nil, batteryLevel: Double? = nil, signalLevel: Double? = nil) {
        let pointSize = min(16, rect.height * 0.83)
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        let image = batteryLevel.flatMap { Self.batteryImage(level: $0, configuration: configuration) }
            ?? signalLevel.flatMap { NSImage(systemSymbolName:name, variableValue:$0, accessibilityDescription:nil)?.withSymbolConfiguration(configuration) }
            ?? NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        guard let image else { return }
        let size = image.size
        let scale = min(rect.width/size.width, rect.height/size.height, 1)
        let dest = NSRect(x:rect.midX-size.width*scale/2,y:rect.midY-size.height*scale/2,width:size.width*scale,height:size.height*scale)
        let tinted = tintedSymbol(image)
        guard let overlay,
              let context = NSGraphicsContext.current?.cgContext else {
            tinted.draw(in: dest)
            return
        }

        let isPlug = overlay == "powerplug.fill"
        let badgeScale: CGFloat = isPlug ? 0.50 : 0.88
        guard
              let badge = NSImage(systemSymbolName: overlay, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: pointSize * scale * badgeScale, weight: .medium)) else {
            tinted.draw(in: dest)
            return
        }

        let badgeRect = CGRect(x: -badge.size.width / 2, y: -badge.size.height / 2,
                               width: badge.size.width, height: badge.size.height)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        tinted.draw(in: dest)
        context.saveGState()
        context.translateBy(x: dest.midX - scale, y: dest.midY)
        // The system menu bar uses an upright plug with its prongs at the top.
        if isPlug { context.rotate(by: .pi / 2) }
        // Cut a transparent keyline so the mark stays legible across the charge fill.
        for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
            badge.draw(in: badgeRect.offsetBy(dx: CGFloat(dx), dy: CGFloat(dy)),
                       from: .zero, operation: .destinationOut, fraction: 1)
        }
        tintedSymbol(badge).draw(in: badgeRect)
        context.restoreGState()
        context.endTransparencyLayer()
    }
    private func nativeDrawingScreen() -> NSScreen? {
        if let colorSpace = NSGraphicsContext.current?.cgContext.colorSpace {
            let matches = NSScreen.screens.filter { screen in
                guard let displayColorSpace = screen.colorSpace?.cgColorSpace else { return false }
                return CFEqual(colorSpace,displayColorSpace)
            }
            if matches.count == 1 { return matches[0] }
        }
        return window?.screen ?? NSScreen.main
    }
    override func draw(_ dirtyRect: NSRect) {
        let nativeScreen = nativeContentHeight == nil ? nil : nativeDrawingScreen()
        var bounds = self.bounds
        if let screen = nativeScreen {
            let height = min(bounds.height,screen.widgetMenuBarHeight)
            bounds = CGRect(x:bounds.minX,y:bounds.midY-height/2,width:bounds.width,height:height)
        }
        let scale = min(1,bounds.height/40)
        guard let w = widget else {
            symbol("gearshape", in:bounds.insetBy(dx:4,dy:4))
            return
        }
        if detailChart {
            if w == .battery && !powerHistory {
                batteryLevelHistory(in:bounds.insetBy(dx:1,dy:2))
            } else {
                history(w,in:bounds.insetBy(dx:1,dy:2), systemPower:powerHistory)
            }
            return
        }
        guard let options = nativeScreen.map({ dashboard.prefs.options(for:w,group:DisplayGroup($0)) }) ?? previewOptions ?? window?.screen.map({
            dashboard.prefs.options(for:w,group:DisplayGroup($0))
        }), options.hasContent else { return }
        let reading = dashboard.readings[w]
        if options.elements != nil {
            drawMetricRows(w, options:options, reading:reading, in:bounds)
            return
        }
        let secondary = options.auxiliary == true
        let secondaryAbove = secondary && options.secondaryAbove == true
        let bottomPadding: CGFloat = secondary ? 3 * scale : 6
        let contentWidth = min(w.width, bounds.width)
        let content = CGRect(x:bounds.midX-contentWidth/2+1,y:bounds.minY+bottomPadding,width:contentWidth-2,height:bounds.height-6-bottomPadding)
        let gap: CGFloat = secondary ? scale : 0
        let availableHeight = content.height-gap
        let auxiliaryHeight = secondary ? availableHeight / 2.6 : 0
        let primary = CGRect(x:content.minX, y:content.minY + (secondaryAbove ? 0 : auxiliaryHeight+gap),
                             width:content.width,height:availableHeight-auxiliaryHeight)
        let auxiliary = CGRect(x:content.minX,y:secondaryAbove ? primary.maxY+gap : content.minY,
                               width:content.width,height:auxiliaryHeight)
        if w == .clock {
            let strings = dashboard.timeStrings()
            text(strings.0, min(CGFloat(options.clockSize ?? 15),primary.height), primary, .medium)
            if secondary { text(strings.1, 11*scale, auxiliary) }
        }
    }

    private func drawMetricRows(_ widget: Widget, options: WidgetOptions, reading: Reading?, in bounds: CGRect) {
        let spacing = previewOptions == nil || previewUsesSlotSpacing ? CGFloat(dashboard.prefs.iconSpacing) : 0
        let layout = options.metricRows(for:widget,height:bounds.height,availableWidth:bounds.width-spacing-2 * options.horizontalPadding)
        if options.showsBar == true {
            let width = layout.content.width > 0 ? layout.content.width + 6 : widget.width-2
            let rect = CGRect(x:bounds.midX-width/2,y:bounds.minY+layout.content.minY,width:width,height:layout.content.height)
            inkColor.withAlphaComponent(0.08).setFill()
            rect.fill()
            if let level = reading?.level {
                inkColor.withAlphaComponent(0.22).setFill()
                CGRect(x:rect.minX,y:rect.minY,width:rect.width,height:rect.height * min(1,max(0,level))).fill()
            }
        }
        let ringContents = options.rowElements(for:widget,secondary:true)
        for row in layout.rows where row.height > 0 {
            drawMetricRow(row, widget:widget, reading:reading, in:bounds, ringContents:ringContents)
        }
    }

    private func drawMetricRow(_ row: MetricRow, widget: Widget, reading: Reading?, in bounds: CGRect,
                               ringContents: [Chart] = []) {
        var x = bounds.midX-row.width/2
        for element in row.elements {
            let rect = CGRect(x:x,y:bounds.minY+row.y,width:element.width,height:row.height)
            if element.chart == .ring {
                drawRing(widget, reading:reading, contents:ringContents, in:rect.insetBy(dx:2,dy:-2))
            } else {
                let size = element.chart == .value ? row.valueFontSize : row.fontSize
                drawMetric(element.chart, widget:widget, reading:reading, in:rect, size:size, centered:row.elements.count == 1,secondary:row.secondary)
            }
            x += element.width + row.spacing
        }
    }

    private func drawMetric(_ style: Chart, widget: Widget, reading: Reading?, in rect: CGRect, size: CGFloat, centered: Bool, secondary: Bool) {
        switch style {
        case .codexGauge:
            if let level = reading?.level {
                Self.drawCodexGauge(level:level,in:rect,color:inkColor)
            } else {
                metricText("—",size:size,in:rect,centered:true)
            }
        case .codexIcon:
            symbol("terminal", in:rect)
        case .resetTime:
            metricText(reading?.resetTime ?? "—",size:size,in:rect,centered:centered)
        case .batteryIcon:
            symbol("battery.0percent", in:rect, overlay:reading?.accessorySymbol, batteryLevel:reading?.level)
        case .soundIcon:
            symbol(reading?.symbol ?? "speaker", in:rect)
        case .volumeBar:
            guard let level = reading?.level else {
                metricText(reading?.value ?? "—",size:size,in:rect,centered:centered)
                return
            }
            let width = min(26,rect.width)
            let height = min(4,rect.height)
            let track = CGRect(x:rect.midX-width/2,y:rect.midY-height/2,width:width,height:height)
            inkColor.withAlphaComponent(0.23).setFill()
            NSBezierPath(roundedRect:track,xRadius:height/2,yRadius:height/2).fill()
            let fill = CGRect(x:track.minX,y:track.minY,width:width*min(1,max(0,level)),height:height)
            inkColor.setFill()
            NSBezierPath(roundedRect:fill,xRadius:min(height,fill.width)/2,yRadius:height/2).fill()
        case .batteryTime:
            metricText(reading?.batteryTimeText ?? "—",size:size,in:rect,centered:centered)
        case .temperature, .systemPower, .inputPower:
            metricText(style.sensorText(reading),size:size,in:rect,centered:centered)
        case .connection:
            symbol(reading?.symbol ?? "wifi.slash", in:rect, signalLevel:reading?.signalLevel)
        case .pie:
            if let reading { pie(widget == .disk ? reading.capacityParts : reading.parts,in:rect) } else { text("—",size,rect) }
        case .line, .systemPowerHistory:
            history(widget,in:rect.insetBy(dx:1,dy:min(2,rect.height/4)), systemPower:style == .systemPowerHistory)
        case .capacity:
            metricText(reading?.capacity ?? "—",size:size,in:rect,centered:centered)
        case .value where widget.isTransfer && !secondary:
            let rows = widget == .network ? [("↑", 1), ("↓", 0)] : [("R", 0), ("W", 1)]
            let speeds = reading.map { Array($0.parts.prefix(2)) } ?? []
            let values = speeds.count == 2 ? transferRates(speeds) : ["—", "—"]
            let prefixWidth = Chart.transferPrefixWidth(size:size)
            let height = rect.height/2
            for (row, entry) in rows.enumerated() {
                let (label, index) = entry
                let y = rect.maxY-CGFloat(row+1)*height
                let labelRect = CGRect(x:rect.minX,y:y,width:prefixWidth-2,height:height)
                let valueRect = CGRect(x:rect.minX+prefixWidth,y:y,width:rect.width-prefixWidth,height:height)
                metricText(label,size:size,in:labelRect,name:true)
                metricText(values[index],size:size,in:valueRect)
            }
        case .value, .batteryPercent, .volume:
            metricText(reading?.value ?? "—",size:size,in:rect,centered:centered)
        case .label:
            metricText(localized(widget.rawValue),size:size,in:rect,centered:centered,name:true)
        case .ring, .bar, .filledLabel, .filledValue: break
        }
    }

    private func drawRing(_ widget: Widget, reading: Reading?, contents: [Chart], in rect: CGRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let center = CGPoint(x:rect.midX,y:rect.midY)
        let radius = min(rect.height,rect.width) * 0.45
        let innerRadius = radius * 0.88
        let outer = CGRect(x:center.x-radius,y:center.y-radius,width:radius*2,height:radius*2)
        let inner = outer.insetBy(dx:radius-innerRadius,dy:radius-innerRadius)
        let ring = NSBezierPath(ovalIn:outer)
        ring.append(NSBezierPath(ovalIn:inner))
        ring.windingRule = .evenOdd
        let usesLevel = widget == .codex || widget == .battery || widget == .sound
        let parts: [Double]
        if usesLevel, let level = reading?.level, level.isFinite {
            let fraction = min(1,max(0,level))
            parts = [fraction, 1-fraction]
        } else {
            parts = (widget == .disk ? reading?.capacityParts : reading?.parts) ?? []
        }
        context.saveGState()
        ring.addClip()
        if widget == .codex, let window = reading?.codex?.windows.first {
            let arc = window.arc(at:Date().timeIntervalSince1970)
            if arc.start > arc.end {
                let path = NSBezierPath()
                path.move(to:center)
                path.appendArc(withCenter:center,radius:radius,startAngle:arc.start,endAngle:arc.end,clockwise:true)
                path.close()
                inkColor.setFill()
                path.fill()
            } else {
                inkColor.withAlphaComponent(0.2).setFill()
                outer.fill()
            }
        }
        let endAngle = widget == .codex ? 90 : drawPieSegments(parts, center:center, radius:radius,
                                       omitLast:usesLevel || widget.showsUtilization || widget == .disk)
        context.restoreGState()
        if endAngle < 90 {
            let outline = NSBezierPath()
            outline.appendArc(withCenter:center,radius:radius,startAngle:90,endAngle:endAngle,clockwise:true)
            inkColor.withAlphaComponent(0.5).setStroke()
            outline.lineWidth = 0.5
            outline.stroke()
        }

        guard !contents.isEmpty else { return }
        let row = MetricRow(contents,widget:widget,y:0,height:22,size:14,secondary:true)
        let scale = min(1,(inner.width-1)/hypot(row.width,row.height))
        guard scale > 0 else { return }
        context.saveGState()
        context.translateBy(x:center.x,y:center.y)
        context.scaleBy(x:scale,y:scale)
        drawMetricRow(row, widget:widget, reading:reading,
                      in:CGRect(x:0,y:-row.height/2,width:0,height:row.height))
        context.restoreGState()
    }

    private func pie(_ parts: [Double], in rect: CGRect) {
        let center = CGPoint(x:rect.midX,y:rect.midY)
        let radius = min(rect.height,rect.width) * 0.44
        let outline = NSBezierPath(ovalIn: CGRect(x:center.x-radius,y:center.y-radius,width:radius*2,height:radius*2))
        inkColor.withAlphaComponent(0.5).setStroke()
        outline.stroke()
        _ = drawPieSegments(parts, center:center, radius:radius)
    }

    private func drawPieSegments(_ parts: [Double], center: CGPoint, radius: CGFloat,
                                 omitLast: Bool = false) -> CGFloat {
        let total = parts.reduce(0,+)
        var start: CGFloat = 90
        guard total > 0 else { return start }
        // The unused share still contributes to the total angle.
        let visibleParts = omitLast ? parts.dropLast() : parts[...]
        for (i,value) in visibleParts.enumerated() where value > 0 {
            let end = start - 360 * value / total
            let wedge = NSBezierPath()
            wedge.move(to:center)
            wedge.appendArc(withCenter:center,radius:radius,startAngle:start,endAngle:end,clockwise:true)
            wedge.close()
            let alpha = 1 - 0.82 * Double(i) / Double(max(1,parts.count-1))
            inkColor.withAlphaComponent(alpha).setFill()
            wedge.fill()
            start = end
        }
        return start
    }

    private func batteryLevelHistory(in bounds: CGRect) {
        let plot = CGRect(x:bounds.minX,y:bounds.minY+13,width:bounds.width-43,height:bounds.height-13)
        if let history = dashboard.batteryHistory {
            let duration = BatteryHistorySnapshot.duration
            func x(_ time: Date) -> CGFloat {
                plot.minX + plot.width * min(1,max(0,time.timeIntervalSince(history.start)/duration))
            }
            NSColor.labelColor.withAlphaComponent(0.18).setFill()
            for interval in history.states where interval.state != .onBattery {
                CGRect(x:x(interval.start),y:plot.minY,width:x(interval.end)-x(interval.start),height:plot.height).fill()
            }
            for bucket in history.buckets {
                let bucketEnd = min(history.end, bucket.start + BatteryHistorySnapshot.bucketDuration)
                let start = x(bucket.start), end = x(bucketEnd)
                guard end > start else { continue }
                let spacing = min(0.7,(end-start)*0.3)
                // Use the midpoint of the visible bin when power changes within it.
                let bucketStart = max(history.start, bucket.start)
                let time = bucketStart + bucketEnd.timeIntervalSince(bucketStart) / 2
                let state = history.states.first { $0.start <= time && time < $0.end }?.state
                (state?.historyColor ?? .labelColor).setFill()
                CGRect(x:start+spacing/2,y:plot.minY,width:end-start-spacing,height:max(1,plot.height*bucket.average)).fill()
            }
            let calendar = Calendar.current
            var tick = calendar.dateInterval(of:.hour, for:history.end)?.start ?? history.end
            while tick >= history.start {
                let hour = calendar.component(.hour, from:tick)
                if hour.isMultiple(of:3) {
                    let position = x(tick)
                    inkColor.withAlphaComponent(0.35).setStroke()
                    NSBezierPath.strokeLine(from:CGPoint(x:position,y:plot.minY-3),to:CGPoint(x:position,y:plot.minY))
                    let left = min(plot.maxX-24,max(plot.minX,position-12))
                    text(String(format:"%02d",hour),10,CGRect(x:left,y:bounds.minY,width:24,height:11))
                }
                tick.addTimeInterval(-3600)
            }
        } else {
            text("—",12,plot)
        }
        drawPercentageAxis(in:plot)
    }

    private func drawPercentageAxis(in plot: CGRect) {
        for fraction in [0.0, 0.5, 1.0] {
            let y = plot.minY + fraction * plot.height
            inkColor.withAlphaComponent(0.2).setStroke()
            NSBezierPath.strokeLine(from:CGPoint(x:plot.minX,y:y),to:CGPoint(x:plot.maxX,y:y))
            let labelY = min(plot.maxY-10,max(plot.minY,y-5))
            text(localized("%.0f%%",fraction*100),10,CGRect(x:plot.maxX,y:labelY,width:43,height:10))
        }
    }

    private func history(_ w: Widget, in bounds: CGRect, systemPower: Bool = false) {
        let points = dashboard.history[w] ?? []
        let duration = detailChart ? 600 : Double(dashboard.prefs.minutes * 60)
        let now = ProcessInfo.processInfo.systemUptime
        let samples = points.filter { now-$0.time <= duration }
        let gap = Double(dashboard.prefs.interval) * 2.5
        var rect = bounds
        let powerPeak = systemPower ? samples.compactMap(\.systemPower).max() : nil
        let powerCeiling = max(5, ceil((powerPeak ?? 0) / 5) * 5)
        if detailChart && systemPower {
            guard powerPeak != nil else {
                text("—",12,bounds)
                return
            }
            rect.size.width -= 43
            text(localized("%.0f W",powerCeiling),10,CGRect(x:rect.maxX,y:rect.maxY-10,width:43,height:10))
            text("0 W",10,CGRect(x:rect.maxX,y:rect.minY,width:43,height:10))
        }
        if detailChart && (w == .cpu || w == .gpu || w == .ram) {
            rect.size.width -= 43
            drawPercentageAxis(in:rect)
        }
        if detailChart && w == .ram {
            stackedHistory(samples, widget:w, in:rect, now:now, duration:duration)
            return
        }
        let bidirectional = w.isTransfer
        let baseline = bidirectional ? rect.midY : rect.minY
        let peak = bidirectional ? samples.reduce(1.0) { max($0, $1.upper ?? 0, $1.lower ?? 0) } : 1
        let ceiling = systemPower ? powerCeiling : bidirectional ? transferScale.update(peak:peak,now:now) : 1
        let height = bidirectional ? rect.height / 2 : rect.height
        if w != .ram {
            inkColor.withAlphaComponent(0.23).setStroke()
            NSBezierPath.strokeLine(from: CGPoint(x: rect.minX, y: baseline), to: CGPoint(x: rect.maxX, y: baseline))
        }
        func drawSeries(direction: CGFloat, color: NSColor? = nil, valueFor: (SamplePoint) -> Double?) {
            var segment: [CGPoint] = []
            var previousTime: Double?
            for sample in samples {
                if let value = valueFor(sample) {
                    if let previousTime, sample.time - previousTime > gap {
                        drawHistorySegment(segment, baseline: baseline, color: color)
                        segment.removeAll(keepingCapacity: true)
                    }
                    segment.append(CGPoint(x: rect.maxX - (now - sample.time) / duration * rect.width,
                                           y: baseline + direction * min(1, value / ceiling) * height))
                    previousTime = sample.time
                } else {
                    drawHistorySegment(segment, baseline: baseline, color: color)
                    segment.removeAll(keepingCapacity: true)
                    previousTime = nil
                }
            }
            drawHistorySegment(segment, baseline: baseline, color: color)
        }
        if detailChart && w == .cpu {
            let colors = detailSeriesColors(for: w)
            // The two translucent fills overlap below the System line.
            drawSeries(direction: 1, color: colors[0]) { $0.value }
            drawSeries(direction: 1, color: colors[1]) { $0.parts?.last }
        } else if bidirectional {
            drawSeries(direction: 1) { $0.upper }
            drawSeries(direction: -1) { $0.lower }
        } else {
            drawSeries(direction: 1) { systemPower ? $0.systemPower : $0.value }
        }
    }

    private func stackedHistory(_ samples: [SamplePoint], widget: Widget, in rect: CGRect, now: Double, duration: Double) {
        let colors = detailSeriesColors(for: widget)
        var segment: [SamplePoint] = []
        func drawSegment() {
            guard !segment.isEmpty else { return }
            for (index, color) in colors.enumerated() {
                let path = NSBezierPath()
                func point(_ sample: SamplePoint, _ count: Int) -> CGPoint {
                    let sum = (sample.parts ?? []).prefix(count).reduce(0,+)
                    return CGPoint(x:rect.maxX-(now-sample.time)/duration*rect.width, y:rect.minY+min(1,max(0,sum))*rect.height)
                }
                path.move(to:point(segment[0],index))
                for sample in segment { path.line(to:point(sample,index+1)) }
                for sample in segment.reversed() { path.line(to:point(sample,index)) }
                path.close()
                color.setFill()
                path.fill()
            }
        }
        for sample in samples {
            if sample.parts == nil || (segment.last.map { sample.time-$0.time > Double(dashboard.prefs.interval)*2.5 } ?? false) {
                drawSegment()
                segment.removeAll(keepingCapacity:true)
            }
            if sample.parts != nil { segment.append(sample) }
        }
        drawSegment()
    }

    private func drawHistorySegment(_ points: [CGPoint], baseline: CGFloat, color: NSColor?) {
        guard let first = points.first, let last = points.last else { return }
        let path = NSBezierPath()
        path.move(to: points.count == 1 ? CGPoint(x: first.x - 0.5, y: first.y) : first)
        if points.count == 1 { path.line(to: first) }
        else { for point in points.dropFirst() { path.line(to: point) } }
        let area = path.copy() as! NSBezierPath
        area.line(to: CGPoint(x: last.x, y: baseline))
        area.line(to: CGPoint(x: first.x, y: baseline))
        area.close()
        if widget == .ram {
            inkColor.withAlphaComponent(0.85).setFill()
            area.fill()
            return
        }
        (color ?? inkColor).withAlphaComponent(color == nil ? 0.16 : 0.1).setFill()
        area.fill()
        (color ?? inkColor).setStroke()
        path.lineWidth = 1.25
        path.stroke()
    }
}

final class Dashboard: NSObject, NSMenuDelegate {
    let prefs: Preferences
    private var soundRevision = 0
    private let audio: AudioControls
    private let wifi = WiFiControls()
    private let sampler = Sampler()
    private let queue = DispatchQueue(label:"RichMenuBarItems.metrics",qos:.utility)
    private let batteryHistoryQueue = DispatchQueue(label:"RichMenuBarItems.batteryHistory",qos:.utility)
    private lazy var batteryHistoryStore = BatteryHistoryStore()
    private var publishedBatteryHistory = false
    fileprivate var batteryHistory: BatteryHistorySnapshot?
    private var warnings = [Widget:SustainedWarning]()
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
    private var nativeItems: Bool {
        if CommandLine.arguments.contains("--overlay-items") { return false }
        // AppKit can reuse the built-in status view bitmap on a second external display.
        return NSScreen.screens.filter { DisplayGroup($0) == .external }.count < 2
    }
    private var nativeStrips: [Int:Strip] = [:]
    private var anchors: [PanelKey:Anchor] = [:]
    private var items: [Int:NSStatusItem] = [:]
    private var hiddenItems: [Int:NSStatusItem] = [:]
    private var slotOrder: [Int] = []
    private var fallback: NSStatusItem?
    private var dragTimer: Timer?
    private var dragStart: (panel: TopPanel, mouseX: CGFloat, originX: CGFloat)?
    private var mouseWasDown = false
    private let navigation = SettingsNavigation()
    private var settings: NSWindow?
    private let previewStrips = NSHashTable<Strip>.weakObjects()
    var previewWidget: Widget? { didSet { nextSample = 0 } }
    private var alignAfterVisibilityChange = false

    init(defaults: UserDefaults = UserDefaults(suiteName:"local.dynamicsea.widgets")!) {
        prefs = Preferences(defaults)
        audio = AudioControls(bluetooth: BluetoothControls(defaults: defaults))
        super.init()
        prefs.reorder = { [weak self] order in self?.applyOrder(order) }
        audio.outputChanged = { [weak self] in
            guard let self, self.sampledWidgets.contains(.sound) else { return }
            self.soundRevision &+= 1
            let reading = Sampler.sound()
            guard self.readings[.sound] != reading else { return }
            self.readings[.sound] = reading
            self.redraw([.sound])
        }
        audio.startObserving()
        prefs.changed = { [weak self] in self?.configure() }
        NotificationCenter.default.addObserver(self, selector:#selector(configure), name:NSApplication.didChangeScreenParametersNotification, object:nil)
        configure()
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification] {
            NotificationCenter.default.addObserver(self,selector:#selector(hostChanged),name:name,object:nil)
        }
        let start = Date(timeIntervalSince1970:floor(Date().timeIntervalSince1970)+1.01)
        let timer = Timer(fire:start,interval:1,repeats:true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer,forMode:.common)
    }
    private var pendingLayout = false
    @objc private func hostChanged(_ note: Notification) {
        guard !pendingLayout, let host = note.object as? NSWindow,
              items.values.contains(where:{ $0.button?.window === host || (nativeItems && $0.view?.window === host) }) else { return }
        pendingLayout = true
        DispatchQueue.main.async { [weak self] in
            self?.pendingLayout = false
            self?.position()
        }
    }
    @objc private func configure() {
        let oldSelected = selected
        selected = prefs.enabled.filter { widget in
            DisplayGroup.allCases.contains { prefs.options(for:widget,group:$0).hasContent }
        }
        if (!items.isEmpty || fallback != nil) && oldSelected != selected { alignAfterVisibilityChange = true }
        for slot in prefs.assignments.indices.reversed() {
            let widget = prefs.assignments[slot]
            guard selected.contains(widget) else {
                if let item = items.removeValue(forKey:slot) {
                    // AppKit can leave a recreated item without a status bar window.
                    item.isVisible = false
                    hiddenItems[slot] = item
                }
                continue
            }
            let item: NSStatusItem
            if let existing = items[slot] {
                item = existing
            } else if let hidden = hiddenItems.removeValue(forKey:slot) {
                item = hidden
                items[slot] = item
                item.isVisible = true
            } else {
                let name = "DynamicSeaSlot\(slot)"
                // A default for new installations. User moves are saved by AppKit.
                UserDefaults.standard.register(defaults:["NSStatusItem Preferred Position " + name:180 + (Widget.allCases.count-slot)*5])
                item = NSStatusBar.system.statusItem(withLength:prefs.slotWidth(for: widget))
                item.autosaveName = name
                items[slot] = item
            }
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
        position()
        redraw()
        tick()
    }
    private var lastClockUnit = -1
    private var nextLayoutCheck = 0.0
    private var sampledWidgets: Set<Widget> {
        if settings?.isVisible == true, let previewWidget, previewWidget != .clock, previewWidget != .codex {
            return selected.union([previewWidget])
        }
        return selected
    }

    private func sensorStyles(for widgets: Set<Widget>) -> [Widget:Set<Chart>] {
        var result: [Widget:Set<Chart>] = [:]
        for widget in [Widget.cpu,.gpu] where widgets.contains(widget) { result[widget] = [.temperature] }
        if widgets.contains(.battery) {
            result[.battery] = [.temperature, .systemPower]
            let showInput = DisplayGroup.allCases.contains { group in
                prefs.options(for:.battery,group:group).activeElements.contains(.inputPower)
            }
            if showInput || (settings?.isVisible == true && previewWidget == .battery) {
                result[.battery]?.insert(.inputPower)
            }
        }
        return result
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        // AppKit can replace status windows silently, especially when switching displays.
        if now >= nextLayoutCheck {
            position()
            nextLayoutCheck = now + 2
        }
        let unit = Int(Date().timeIntervalSince1970) / (prefs.seconds ? 1 : 60)
        if unit != lastClockUnit {
            lastClockUnit = unit
            redraw([.clock])
        }
        guard !busy, now >= nextSample - 0.1 else { return }
        busy = true
        nextSample = now + Double(prefs.interval)
        let revision = soundRevision
        let enabled = sampledWidgets
        let sensors = sensorStyles(for:enabled)
        let showWarnings = prefs.warnings
        queue.async { [self] in
            var samples = sampler.sample(enabled.union([.battery]), sensors:sensors)
            if let battery = samples[.battery], let level = battery.level, let ac = battery.batteryOnAC {
                let state = BatteryPowerState(onAC:ac,charging:battery.batteryCharging)
                recordBatteryHistory(level:level,state:state,time:Date())
            }
            if !enabled.contains(.battery) { samples.removeValue(forKey:.battery) }
            let pressure = showWarnings && enabled.contains(.ram) ? WarningColor.memoryPressure() : nil
            DispatchQueue.main.async { [self] in
                busy = false
                guard enabled == sampledWidgets, showWarnings == prefs.warnings,
                      sensors == sensorStyles(for:enabled) else { nextSample = 0; return }
                if showWarnings {
                    for w in [Widget.cpu,.ram,.battery] {
                        guard let reading = samples[w], let level = reading.level else { warnings[w] = nil; continue }
                        let candidate: WarningColor?
                        switch w {
                        case .cpu: candidate = level >= 0.9 ? .orange : nil
                        case .ram: candidate = pressure
                        default: candidate = reading.batteryOnAC == false && level <= 0.2 ? .red : nil
                        }
                        samples[w]?.warning = warnings[w,default:SustainedWarning()].update(candidate,now:now,interval:prefs.interval)
                    }
                } else { warnings.removeAll() }
                if enabled.contains(.sound) {
                    audio.observeOutput()
                    if revision != soundRevision { samples[.sound] = readings[.sound] }
                }
                let changed = enabled.filter { samples[$0] != readings[$0] }
                readings = samples
                history = history.filter { enabled.contains($0.key) }
                for w in enabled where w.isMetric || w == .battery {
                    let sample = samples[w]
                    let first = sample?.parts.first
                    let second = sample?.parts.dropFirst().first
                    history[w,default:[]].append(SamplePoint(time: now, value: sample?.level,
                                                             upper: w == .network ? second : first,
                                                             lower: w == .network ? first : second,
                                                             parts: sample.map { Array($0.parts.prefix(w == .cpu ? 2 : w == .ram ? 3 : 0)) },
                                                             systemPower:sample?.sensors[.systemPower]))
                    history[w]?.removeAll { now - $0.time > 600 }
                }
                refreshDetails()
                redraw(changed,advanceHistory:true)
            }
        }
    }
    private func recordBatteryHistory(level: Double, state: BatteryPowerState, time: Date) {
        batteryHistoryQueue.async { [weak self] in
            guard let self else { return }
            let updated = batteryHistoryStore.record(level:level,state:state,at:time)
            guard let snapshot = updated ?? (publishedBatteryHistory ? nil : batteryHistoryStore.snapshot(at:time)) else { return }
            publishedBatteryHistory = true
            DispatchQueue.main.async { [weak self] in
                self?.batteryHistory = snapshot
                self?.refreshDetails()
            }
        }
    }
    private func redraw(_ changed: Set<Widget>? = nil, advanceHistory: Bool = false) {
        func invalidate(_ strip: Strip) {
            guard let widget = strip.widget else { return }
            if changed?.contains(widget) != false {
                strip.needsDisplay = true
            } else if advanceHistory {
                let style = strip.previewOptions ?? strip.window?.screen.map { prefs.options(for:widget,group:DisplayGroup($0)) }
                if style?.activeElements.contains(where: \.showsHistory) == true ||
                    (strip.nativeContentHeight != nil && DisplayGroup.allCases.contains {
                        prefs.options(for:widget,group:$0).activeElements.contains(where: \.showsHistory)
                    }) {
                    strip.needsDisplay = true
                }
            }
        }
        for panel in panels.values {
            if let strip = panel.contentView as? Strip { invalidate(strip) }
        }
        nativeStrips.values.forEach(invalidate)
        if settings?.isVisible == true { previewStrips.allObjects.forEach(invalidate) }
    }

    func makePreviewStrip() -> Strip {
        let strip = Strip(self)
        previewStrips.add(strip)
        return strip
    }
    func previewHeight(for group: DisplayGroup) -> CGFloat {
        group.menuBarHeight
    }
    private func makePanel() -> TopPanel {
        let panel = TopPanel(contentRect:.zero,styleMask:[.nonactivatingPanel,.borderless],backing:.buffered,defer:false)
        panel.level = NSWindow.Level(rawValue:NSWindow.Level.statusBar.rawValue+1)
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenNone,.stationary]
        panel.isOpaque = false
        // WindowServer passes clicks through pixels with zero alpha. Keep the
        // whole widget strip interactive with one 8-bit step of coverage.
        panel.backgroundColor = NSColor(white: 0, alpha: 1.0 / 255)
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        let strip = Strip(self)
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
        if nativeItems {
            for panel in panels.values { panel.orderOut(nil) }
            panels.removeAll()
            anchors.removeAll()
            positionNativeItems()
            return
        }
        if !nativeStrips.isEmpty {
            for slot in nativeStrips.keys { items[slot]?.view = nil }
            nativeStrips.removeAll()
        }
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
            let width = prefs.slotWidth(for: widget)
            var current: Anchor?
            if let button = item.button, let host = button.window {
                let rect = host.convertToScreen(button.convert(button.bounds,to:nil))
                if abs(rect.width-item.length)<1, let screen = screens.first(where:{ $0.frame.contains(NSPoint(x:rect.midX,y:rect.midY)) && abs($0.frame.maxY-rect.maxY)<48 }),
                   let id = screen.deviceDescription[number] as? CGDirectDisplayID {
                    // AppKit adds margins outside the button. Count them towards the
                    // widget width and center the overlay inside the full native slot.
                    let margin = max(0, host.frame.width - rect.width)
                    let length = max(1, width - margin)
                    if abs(length - item.length) >= 1 {
                        item.length = length
                        continue
                    }
                    let key = PanelKey(screen:id,slot:slot)
                    let height = screen.widgetMenuBarHeight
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
                guard let id = screen.deviceDescription[number] as? CGDirectDisplayID else { continue }
                let key = PanelKey(screen:id,slot:slot)
                guard prefs.options(for:widget,group:DisplayGroup(screen)).hasContent,
                      let anchor = anchors[key] ?? current else {
                    panels[key]?.orderOut(nil)
                    continue
                }
                let panel = panels[key] ?? makePanel()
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
                let height = anchors[key]?.barHeight ?? screen.widgetMenuBarHeight
                let frame = NSRect(x:screen.frame.maxX-anchor.centerInset-width/2, y:screen.frame.maxY-height,width:width,height:height)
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

    private func positionNativeItems() {
        let canvasHeight = NSScreen.screens.map(\.widgetMenuBarHeight).max() ?? NSStatusBar.system.thickness
        for slot in Array(nativeStrips.keys) where items[slot] == nil {
            nativeStrips.removeValue(forKey:slot)?.removeFromSuperview()
        }
        var coordinates: [(slot:Int,x:CGFloat)] = []
        for (slot,item) in items {
            let widget = prefs.assignments[slot]
            let width = prefs.slotWidth(for:widget)
            let strip = nativeStrips[slot] ?? Strip(self)
            nativeStrips[slot] = strip
            strip.widget = widget
            if item.view !== strip {
                guard let screen = NSScreen.main else { continue }
                strip.frame = NSRect(x:0,y:0,width:width,height:canvasHeight)
                strip.nativeContentHeight = canvasHeight
                strip.previewOptions = prefs.options(for:widget,group:DisplayGroup(screen))
                item.view = strip
            }
            guard let host = strip.window, let content = host.contentView,
                  let wrapper = strip.superview, content.bounds.height > 0 else { continue }
            // The inactive menu bars rasterize only the registered custom view.
            // Use the entire slot for that view by removing the outer padding.
            if let margin = content.constraints.first(where: {
                $0.firstItem as? NSView === content && $0.secondItem as? NSView === wrapper &&
                $0.firstAttribute == .width && $0.secondAttribute == .width &&
                $0.relation == .equal && $0.multiplier == 1
            }), margin.constant > 0 {
                margin.constant = 0
                content.layoutSubtreeIfNeeded()
            }
            let length = max(1,width)
            if abs(length-item.length) >= 1 { item.length = length; continue }
            let screen = host.screen ?? NSScreen.screens.first { screen in
                host.frame.midX >= screen.frame.minX && host.frame.midX < screen.frame.maxX &&
                abs(host.frame.minY-screen.frame.maxY) <= 60
            } ?? NSScreen.main
            guard let screen else { continue }
            let options = prefs.options(for:widget,group:DisplayGroup(screen))
            strip.previewOptions = options
            strip.nativeContentHeight = canvasHeight
            strip.needsDisplay = true
            coordinates.append((slot,host.frame.midX))
        }
        if coordinates.count == items.count {
            slotOrder = coordinates.sorted { $0.x < $1.x }.map(\.slot)
        }
    }

    private func applyOrder(_ order: [Widget]) {
        guard Set(order) == Set(Widget.allCases), order.count == Widget.allCases.count else { return }
        prefs.updateOrder(order)
        var mapping = prefs.assignments
        for (slot,widget) in zip(slotOrder,order.filter(selected.contains)) { mapping[slot] = widget }
        if Set(mapping) == Set(Widget.allCases), mapping != prefs.assignments { prefs.assignments = mapping }
    }
    func timeStrings() -> (String,String) {
        let date = Date()
        formatter.timeZone = prefs.utc ? TimeZone(secondsFromGMT:0) : .current
        formatter.dateFormat = prefs.seconds ? "HH:mm:ss" : "HH:mm"
        let time = formatter.string(from:date)
        if formatter.locale.language.languageCode?.identifier == "en" {
            formatter.dateFormat = prefs.showWeekday ? "EEE MMM d" : "MMM d"
        } else {
            formatter.setLocalizedDateFormatFromTemplate(prefs.showWeekday ? "MMMdEEE" : "MMMd")
        }
        return (time,formatter.string(from:date).replacingOccurrences(of: ",", with: ""))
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
    private weak var activeMenu: NSMenu?
    private func refreshDetails() {
        guard let menu = activeMenu, let slot = items.first(where:{ $0.value.menu === menu })?.key else { return }
        let widget = prefs.assignments[slot]
        if let view = menu.items.first?.view as? CodexMenu {
            view.update(readings[widget])
        } else if let view = menu.items.first?.view as? MetricMenu {
            let cutoff = ProcessInfo.processInfo.systemUptime - 600
            view.update(readings[widget],values:(history[widget] ?? []).compactMap { $0.time >= cutoff ? $0.value : nil })
        } else if let view = menu.items.first?.view as? BatteryMenu {
            view.update(readings[widget])
        }
    }
    func menuWillOpen(_ menu: NSMenu) {
        activeMenu = menu
        refreshDetails()
    }
    func menuDidClose(_ menu: NSMenu) {
        if activeMenu === menu { activeMenu = nil }
    }
    @objc private func refreshCodex() {
        sampler.refreshCodex()
        nextSample = 0
        tick()
    }
    @objc private func openActivityMonitor() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.apple.ActivityMonitor") {
            NSWorkspace.shared.openApplication(at:url,configuration:.init())
        }
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        let slot = items.first(where: { $0.value.menu === menu })?.key
        populate(menu, for:slot.map { prefs.assignments[$0] }, opening:true)
        if activeMenu === menu { refreshDetails() }
    }
    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        for case let row as SoundDeviceMenuRow in menu.items.compactMap(\.view) {
            row.needsDisplay = true
        }
    }
    private func populate(_ menu: NSMenu, for w: Widget?, opening: Bool = false) {
        menu.removeAllItems()
        if w == .sound {
            audio.populate(menu)
            menu.addItem(.separator())
        } else if w == .codex {
            let header = NSMenuItem()
            let view = CodexMenu(frame:.zero)
            view.update(readings[.codex])
            header.view = view
            menu.addItem(header)
            menu.addItem(.separator())
            menu.addItem(withTitle:localized("今すぐ更新"),action:#selector(refreshCodex),keyEquivalent:"r").target = self
            menu.addItem(.separator())
        } else if w == .network {
            wifi.populate(menu)
            if let reading = readings[.network] {
                menu.addItem(.separator())
                menu.detail(reading.detail)
            }
            menu.addItem(.separator())
        } else if w == .battery {
            let r = readings[.battery]
            let view = BatteryMenu(dashboard:self)
            view.update(r)
            let headerItem = NSMenuItem()
            headerItem.view = view
            menu.addItem(headerItem)
            if let r {
                if let ac = r.batteryOnAC {
                    menu.detail(localized("電源：%@", localized(ac ? "電源アダプタ" : "バッテリー")))
                }
                if r.batteryOnAC == true { menu.detail(r.detail) }
                if let detail = r.batteryTimeDetail { menu.detail(detail) }
                if opening, let ac = r.batteryOnAC {
                    let item = menu.addItem(withTitle:localized("電力モード：%@", "…"),action:nil,keyEquivalent:"")
                    queue.async { [sampler, weak item] in
                        let mode = sampler.readEnergyMode(onAC:ac)
                        DispatchQueue.main.async { [weak item] in
                            item?.title = localized("電力モード：%@",mode?.title ?? "—")
                        }
                    }
                }
            }
            menu.addItem(.separator())
            audio.addSystemSettings(to: menu, title: "バッテリー設定…", pane: "com.apple.Battery-Settings.extension")
            menu.addItem(.separator())
        } else if let w, w.showsUtilization {
            let header = NSMenuItem()
            header.view = MetricMenu(w,dashboard:self)
            menu.addItem(header)
            menu.addItem(.separator())
            menu.addItem(withTitle:localized("アクティビティモニタを開く"),action:#selector(openActivityMonitor),keyEquivalent:"").target = self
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
        menu.addItem(withTitle:localized("終了"),action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q").target = NSApp
    }
    @objc private func toggleUTC() { prefs.utc.toggle() }
    @objc func showSettings() { openSettingsPage(for:nil) }
    func openSettingsPage(for widget: Widget?) {
        if let widget {
            navigation.selection = widget.rawValue
            previewWidget = widget
        }
        if settings == nil {
            let w = NSWindow(contentRect:.zero,styleMask:[.titled,.closable],backing:.buffered,defer:false)
            w.title = localized("設定")
            w.contentView = NSHostingView(rootView: SettingsView(prefs:prefs, bluetooth:audio.bluetooth, dashboard:self, navigation:navigation))
            w.setContentSize(NSSize(width:780,height:645))
            w.isReleasedWhenClosed = false
            w.center()
            settings = w
        }
        NSApp.activate(ignoringOtherApps:true)
        settings?.makeKeyAndOrderFront(nil)
        nextSample = 0
    }
    func report() {
        print("items",items.count,"order",prefs.orderedWidgets.map(\.rawValue))
        for (id,panel) in panels { print("display",id,"panel",panel.frame,"visible",panel.isVisible) }
        for (slot,strip) in nativeStrips {
            print("native",slot,"bounds",strip.bounds,"parent",strip.superview?.bounds as Any,"button",items[slot]?.button?.bounds as Any,"window",strip.window?.frame as Any)
            if let parent = strip.window?.contentView, let bitmap = parent.bitmapImageRepForCachingDisplay(in:parent.bounds) {
                parent.cacheDisplay(in:parent.bounds,to:bitmap)
                try? bitmap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:"/tmp/rich-native-item-\(slot).png"))
            }
        }
        for w in Widget.allCases where selected.contains(w) { print(w.rawValue,readings[w]?.value ?? (w == .clock ? timeStrings().0 : "—"),readings[w]?.detail ?? "",history[w]?.count ?? 0) }
    }
}
