import CoreText
import Foundation

for (bytes,expected) in [(0.0,"0 B/s"),(999,"999 B/s"),(1000,"1.0 KB/s"),
                         (128000,"128 KB/s"),(999999,"1.0 MB/s"),(1.5e9,"1.5 GB/s")] {
    precondition(rate(bytes) == expected)
}

precondition(transferRates([1000, 2500000]) == ["0.0 MB/s", "2.5 MB/s"])
precondition(transferRates([10, 999]) == ["10 B/s", "999 B/s"])

precondition(Chart.available(for:.network).contains(.connection))
precondition(!Chart.available(for:.disk).contains(.connection))
precondition(Widget.allCases.filter { Chart.available(for:$0).contains(.temperature) } == [.battery, .cpu, .gpu])
for style in [Chart.batteryTime, .systemPower, .inputPower, .systemPowerHistory] {
    precondition(Widget.allCases.filter { Chart.available(for:$0).contains(style) } == [.battery])
}
precondition(Chart.systemPowerHistory.showsHistory)
precondition(BatteryPowerState(onAC:true,charging:true) == .charging)
precondition(BatteryPowerState(onAC:true,charging:false) == .pluggedIn)
precondition(BatteryPowerState(onAC:false,charging:false) == .onBattery)

var batteryEstimate = Reading(value:"90%", detail:"", batteryMinutes:45, batteryOnAC:true, batteryCharging:true)
precondition(batteryEstimate.batteryTimeText == "45m")
precondition(batteryEstimate.batteryTimeDetail == localized("充電完了まで約%@","45m"))
batteryEstimate = Reading(value:"90%", detail:"", batteryMinutes:120, batteryOnAC:false)
precondition(batteryEstimate.batteryTimeText == "2h")
precondition(batteryEstimate.batteryTimeDetail == localized("バッテリー駆動で残り約%@","2h"))
batteryEstimate.batteryMinutes = -1
precondition(batteryEstimate.batteryTimeText == nil)
batteryEstimate = Reading(value:"90%", detail:"", batteryOnAC:true, batteryChargingPaused:true, sensors:[.inputPower:17])
precondition(batteryEstimate.batteryTimeText == Chart.inputPower.sensorText(batteryEstimate))
precondition(batteryEstimate.batteryTimeDetail == localized("入力電力：%@",Chart.inputPower.sensorText(batteryEstimate)))
precondition(Reading(value:"100%", detail:"", batteryOnAC:true).batteryTimeText == nil)

let importedBattery = BatteryHistoryStore.logPoints("""
2026-12-15 12:00:03 +0900 Sleep Using AC (Charge:55%)
2026-12-15 12:00:20 +0900 Wake Using AC (Charge:60%)
2026-12-15 12:04:00 +0900 Wake Using BATT (Charge:80%)
2026-12-15 12:15:00 +0900 Wake Using AC (Charge:90%)
""")
precondition(importedBattery.count == 3 && importedBattery.allSatisfy { $0.state == nil })
let historyStart = importedBattery[2].time - 15*60
let historyNow = historyStart + 25*60
let quarterHours = BatteryHistorySnapshot(points:importedBattery,now:historyNow)
precondition(quarterHours.buckets.count == 2 && quarterHours.buckets[0].start == historyStart)
precondition(abs(quarterHours.buckets[0].average - 0.7) < 0.0001 && quarterHours.states.isEmpty)
let testFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at:testFile) }
let store = BatteryHistoryStore(file:testFile,readLog:{ "" })
_ = store.record(level:0.8,state:.charging,at:historyStart)
precondition(store.record(level:0.81,state:.charging,at:historyStart+25) == nil)
_ = store.record(level:0.82,state:.pluggedIn,at:historyStart+35)
_ = store.record(level:0.81,state:.onBattery,at:historyStart+600)
let reloaded = BatteryHistoryStore(file:testFile,readLog:{ fatalError("Log was already imported") })
let persisted = reloaded.snapshot(at:historyNow)
precondition(persisted.states.count == 1 && persisted.states[0].state == .charging && persisted.states[0].end == historyStart+35)
precondition(abs(persisted.buckets[0].average - 0.815) < 0.0001)

var scale = TransferScale()
precondition(scale.update(peak:100,now:0) == 100)
precondition(scale.update(peak:1,now:5) == 50)
precondition(scale.update(peak:200,now:6) == 200)

var warning = SustainedWarning()
for time in stride(from:0,to:10,by:2) {
    precondition(warning.update(.orange,now:Double(time),interval:2) == nil)
}
precondition(warning.update(.orange,now:10,interval:2) == .orange)
precondition(warning.update(nil,now:12,interval:2) == nil)
precondition(warning.update(.yellow,now:14,interval:2) == nil)
precondition(warning.update(.yellow,now:30,interval:2) == nil)

let suite = "local.dynamicsea.tests." + UUID().uuidString
let defaults = UserDefaults(suiteName:suite)!
defer { defaults.removePersistentDomain(forName:suite) }
let preferences = Preferences(defaults)
precondition(!preferences.enabled.contains(.codex))
preferences.enabled.insert(.codex)
precondition(Preferences(defaults).enabled.contains(.codex))
precondition(!preferences.warnings)
let battery = preferences.options(for:.battery,group:.builtin)
precondition(battery.elements == [.batteryIcon] && battery.secondaryElements == [.batteryPercent])
precondition(preferences.options(for:.battery,group:.external).elements == [.batteryIcon])
let sound = preferences.options(for:.sound,group:.builtin)
precondition(sound.elements == [.soundIcon] && sound.secondaryElements == [.volumeBar])
precondition(preferences.options(for:.sound,group:.external).secondaryElements == [])
for widget in [Widget.battery, .sound] {
    precondition(Chart.rowChoices(for:widget,secondary:false).contains(.ring))
    precondition(!Chart.rowChoices(for:widget,secondary:true).contains(.ring))
}
preferences.warnings = true
preferences.options[DisplayGroup.builtin.rawValue] = [
    Widget.battery.rawValue: WidgetOptions(chart:.systemPowerHistory, secondaryChart:.inputPower),
    Widget.cpu.rawValue: WidgetOptions(chart:.filledValue, secondaryChart:.temperature, secondaryAbove:true),
    Widget.sound.rawValue: WidgetOptions(auxiliary:false, secondaryAbove:true)
]
precondition(Preferences(defaults).warnings)
let restored = Preferences(defaults)
let restoredBattery = restored.options(for:.battery,group:.builtin)
precondition(restoredBattery.elements == [.systemPowerHistory] && restoredBattery.secondaryElements == [.inputPower])
let restoredCPU = restored.options(for:.cpu,group:.builtin)
precondition(restoredCPU.elements == [.value] && restoredCPU.secondaryElements == [.temperature])
precondition(restoredCPU.secondaryAbove == true && restoredCPU.showsBar == true)
let restoredSound = restored.options(for:.sound,group:.builtin)
precondition(restoredSound.elements == [.soundIcon] && restoredSound.secondaryElements == [])
precondition(restoredSound.secondaryAbove == true)
restored.options[DisplayGroup.external.rawValue,default:[:]][Widget.sound.rawValue] =
    WidgetOptions(elements:[.ring],secondaryElements:[.volume])
let ringSound = Preferences(defaults).options(for:.sound,group:.external)
precondition(ringSound.rowElements(for:.sound,secondary:true) == [.volume])
precondition(ringSound.metricRows(for:.sound,height:45).rows[0].elements.map(\.chart) == [.ring])
precondition(restored.options(for:.battery,group:.external).elements == [.batteryIcon])
restored.options[DisplayGroup.builtin.rawValue]?[Widget.cpu.rawValue]?.elements = [.label, .temperature, .line]
let migrated = restored.options(for:.cpu,group:.builtin)
precondition(migrated.elements == [.label, .line] && migrated.secondaryElements == [.temperature])
precondition(migrated.showsBar == false)

let cpu = WidgetOptions(elements:[.label, .value, .temperature, .line], secondaryElements:[.value, .pie], showsBar:true)
restored.options[DisplayGroup.builtin.rawValue]?[Widget.cpu.rawValue] = cpu
restored.options[DisplayGroup.external.rawValue] = [Widget.cpu.rawValue: WidgetOptions(elements:[],secondaryElements:[])]
let updated = Preferences(defaults)
let builtinCPU = updated.options(for:.cpu,group:.builtin)
precondition(builtinCPU.elements == cpu.elements)
precondition(builtinCPU.rowElements(for:.cpu) == [.label, .value, .temperature, .line])
precondition(builtinCPU.rowElements(for:.cpu,secondary:true) == [.value, .pie])
precondition(builtinCPU.showsBar == true)
precondition(updated.options(for:.cpu,group:.external).contentWidth(for:.cpu) == 0)
precondition(updated.slotWidth(for:.cpu) == builtinCPU.contentWidth(for:.cpu,height:DisplayGroup.builtin.menuBarHeight))

let graphOnly = WidgetOptions(elements:[.line],secondaryElements:[])
let minimumGraph = graphOnly.metricRows(for:.cpu,height:45,availableWidth:1).rows[0]
precondition(minimumGraph.width == Widget.cpu.width)
let graphAndText = WidgetOptions(elements:[.label, .line],secondaryElements:[.label, .value, .temperature, .pie])
let naturalRows = graphAndText.metricRows(for:.cpu,height:45).rows
precondition(abs(naturalRows[0].width - naturalRows[1].width) < 0.01)
let widerDisplay = naturalRows[0].width + 24
let expandedRows = graphAndText.metricRows(for:.cpu,height:45,availableWidth:widerDisplay).rows
precondition(abs(expandedRows[0].width - widerDisplay) < 0.01)
precondition(expandedRows[0].elements[0].width == naturalRows[0].elements[0].width)
precondition(expandedRows[1].width == naturalRows[1].width)

let ring = WidgetOptions(elements:[.pie, .ring],secondaryElements:[.value, .line, .ring])
precondition(ring.rowElements(for:.cpu,secondary:true) == [.value])
precondition(ring.metricRows(for:.cpu,height:45).rows.count == 1)
precondition(ring.metricRows(for:.cpu,height:45).rows[0].elements.map(\.chart) == [.pie, .ring])
precondition(!Chart.rowChoices(for:.battery,secondary:true).contains(.systemPowerHistory))
restored.options[DisplayGroup.builtin.rawValue]?[Widget.cpu.rawValue] = ring
restored.options[DisplayGroup.builtin.rawValue]?[Widget.battery.rawValue] =
    WidgetOptions(chart:.batteryIcon,secondaryChart:.systemPowerHistory)
let chartPreferences = Preferences(defaults)
precondition(chartPreferences.options(for:.cpu,group:.builtin).elements == [.pie, .ring])
precondition(chartPreferences.options(for:.cpu,group:.builtin).secondaryElements == [.value])
precondition(chartPreferences.options(for:.battery,group:.builtin).secondaryElements == [])

let network = WidgetOptions(elements:[.label, .value],secondaryElements:[]).metricRows(for:.network,height:45).rows[0]
precondition(network.fontSize == 16 && network.valueFontSize == 10)

for (chart, normal, overflow) in [(Chart.value, "99%", "100%"), (.temperature, "99℃", "125℃")] {
    let width = chart.width(for:.cpu,size:16)
    let normalLine = metricValueLine(normal,size:16,width:width)
    let fullWidthLine = metricValueLine(normal,size:16,width:100)
    let reducedLine = metricValueLine(overflow,size:16,width:width)
    let normalBounds = CTLineGetBoundsWithOptions(normalLine,.useGlyphPathBounds)
    let reducedBounds = CTLineGetBoundsWithOptions(reducedLine,.useGlyphPathBounds)
    precondition(normalBounds == CTLineGetBoundsWithOptions(fullWidthLine,.useGlyphPathBounds))
    precondition(reducedBounds.width <= width + 0.01 && reducedBounds.height < normalBounds.height)
}

let weekly = CodexLimits.Window(usedPercent:25,windowDurationMins:10080,resetsAt:90000)
let short = CodexLimits.Window(usedPercent:100,windowDurationMins:300,resetsAt:3601)
let limits = CodexLimits(primary:short,secondary:weekly)
precondition(limits.reading(at:0)?.level == 0)
precondition(limits.reading(at:0)?.resetTime == "1h 1m")
precondition(limits.reading(at:3601)?.value == "75%")
precondition(weekly.countdown(at:0) == "1d 1h")
precondition(limits.reading(at:90000) == nil)
let paced = CodexLimits.Window(usedPercent:25,windowDurationMins:300,resetsAt:13500)
precondition(paced.arc(at:0).start == 0 && paced.arc(at:0).end == -270)
precondition(paced.arc(at:1800).end < -270)
precondition(paced.arc(at:-1800).end > -270)
let full = CodexLimits.Window(usedPercent:0,windowDurationMins:300,resetsAt:9000)
precondition(full.arc(at:0).start == -90 && full.arc(at:0).end == -443)
precondition(short.arc(at:0).start == short.arc(at:0).end)

for countdown in ["6d 23h", "2h 35m"] {
    let line = metricValueLine(countdown,size:16,width:120)
    let runs = CTLineGetGlyphRuns(line) as! [CTRun]
    func size(at index: Int) -> CGFloat {
        let run = runs.first {
            let range = CTRunGetStringRange($0)
            return (range.location..<(range.location + range.length)).contains(index)
        }!
        let attributes = CTRunGetAttributes(run) as NSDictionary
        return CTFontGetSize(attributes[kCTFontAttributeName] as! CTFont)
    }
    precondition(size(at:0) == 16 && size(at:1) == 12 && size(at:3) == 16 && size(at:5) == 12)
}
precondition(Chart.rowChoices(for:.codex,secondary:false).contains(.codexGauge))
precondition(!Chart.rowChoices(for:.codex,secondary:true).contains(.codexGauge))
precondition(Chart.rowChoices(for:.codex,secondary:true).contains(.codexIcon))
print("Checks passed")
