import AppKit
import AudioToolbox
import CoreAudio
import CoreWLAN
import IOKit.ps
import SystemConfiguration

enum Widget: String, CaseIterable, Identifiable, Codable {
    case clock = "時計", battery = "バッテリー", sound = "サウンド"
    case cpu = "CPU", gpu = "GPU", ram = "RAM", disk = "Disk", network = "Network"
    case codex = "Codex"
    var id: String { rawValue }
    var isMetric: Bool { [.cpu, .gpu, .ram, .disk, .network].contains(self) }
    var isTransfer: Bool { self == .disk || self == .network }
    var showsUtilization: Bool { self == .cpu || self == .gpu || self == .ram }
    var width: CGFloat {
        switch self {
        case .clock: return 72
        case .network: return 64
        case .disk: return 64
        default: return 37
        }
    }
}

enum WarningColor {
    case orange, yellow, red

    var color: NSColor {
        switch self {
        case .orange: return .systemOrange
        case .yellow: return .systemYellow
        case .red: return .systemRed
        }
    }

    static func memoryPressure() -> WarningColor? {
        var level: Int32 = 0
        var size = MemoryLayout.size(ofValue:level)
        guard sysctlbyname("kern.memorystatus_vm_pressure_level",&level,&size,nil,0) == 0 else { return nil }
        switch level {
        case 2: return .yellow
        case 4: return .red
        default: return nil
        }
    }
}

struct SustainedWarning {
    private var start: Double?
    private var last: Double?
    mutating func update(_ candidate: WarningColor?, now:Double, interval:Int) -> WarningColor? {
        guard let candidate else { start = nil; return nil }
        if let last, now - last > Double(interval) * 2.5 { start = nil }
        last = now
        let since = start ?? now
        start = since
        return now - since >= 10 ? candidate : nil
    }
}

struct Reading: Equatable {
    var warning: WarningColor? = nil
    var value: String
    var detail: String
    var capacity: String? = nil
    var capacityParts: [Double] = []
    var parts: [Double] = []
    var level: Double? = nil
    var resetTime: String? = nil
    var codex: CodexLimits.Snapshot? = nil
    var symbol: String? = nil
    var signalLevel: Double? = nil
    var accessorySymbol: String? = nil
    var batteryMinutes: Int? = nil
    var batteryOnAC: Bool? = nil
    var batteryCharging = false
    var batteryChargingPaused = false
    var sensors: [Chart:Double] = [:]

    var batteryTimeText: String? {
        if batteryChargingPaused {
            return sensors[.inputPower].map { localized("%.0f W",$0) }
        }
        guard let batteryMinutes, batteryMinutes > 0 else { return nil }
        if batteryMinutes < 60 { return "\(batteryMinutes)m" }
        let hours = (Double(batteryMinutes) / 60).formatted(.number.precision(.fractionLength(0...1)))
        return "\(hours)h"
    }

    var batteryTimeDetail: String? {
        guard let value = batteryTimeText else { return nil }
        let title = batteryChargingPaused ? "入力電力：%@" : batteryCharging ? "充電完了まで約%@" : "バッテリー駆動で残り約%@"
        return localized(title,value)
    }
}

enum BatteryPowerState: String, Codable {
    case charging, pluggedIn, onBattery

    init(onAC: Bool, charging: Bool) {
        self = charging ? .charging : onAC ? .pluggedIn : .onBattery
    }

    var label: String {
        switch self {
        case .charging: return localized("充電中")
        case .pluggedIn: return localized("電源接続・充電なし")
        case .onBattery: return localized("バッテリー駆動")
        }
    }

    var historyColor: NSColor {
        NSColor.labelColor.withAlphaComponent(self == .pluggedIn ? 0.65 : 1)
    }
}

enum EnergyMode: Int {
    case automatic, low, high

    var title: String {
        switch self {
        case .automatic: return localized("自動")
        case .low: return localized("低電力")
        case .high: return localized("高出力")
        }
    }

    init?(settings: String) {
        var legacyMode: EnergyMode?
        for line in settings.split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 2, let value = Int(fields[1]), let mode = EnergyMode(rawValue: value) else { continue }
            if fields[0] == "powermode" {
                self = mode
                return
            }
            if fields[0] == "lowpowermode", mode != .high { legacyMode = mode }
        }
        guard let legacyMode else { return nil }
        self = legacyMode
    }
}
private func percent(_ x: Double) -> String { "\(Int((x * 100).rounded()))%" }
func rate(_ bytes: Double) -> String {
    if bytes < 999.5 { return String(format:"%.0f B/s",bytes) }
    let (unit,scale) = bytes >= 999.5e6 ? ("GB/s",1e9) : bytes >= 999.5e3 ? ("MB/s",1e6) : ("KB/s",1e3)
    let value = bytes / scale
    return String(format:value < 99.95 ? "%.1f " : "%.0f ",value) + unit
}

func transferRates(_ values: [Double]) -> [String] {
    let peak = values.max() ?? 0
    let (unit, scale): (String, Double) = peak >= 999.5e6 ? ("GB/s", 1e9) : peak >= 999.5e3 ? ("MB/s", 1e6) : peak >= 999.5 ? ("KB/s", 1e3) : ("B/s", 1)
    return values.map { String(format: scale == 1 || peak / scale >= 99.95 ? "%.0f %@" : "%.1f %@", $0 / scale, unit) }
}

struct TransferScale {
    private var last = 0.0
    private var ceiling = 0.0

    mutating func update(peak:Double, now:Double) -> Double {
        // Follow new peaks immediately. Halve the old scale every five seconds.
        ceiling = max(peak,ceiling * exp2(-max(0,now-last)/5))
        last = now
        return ceiling
    }
}

final class Sampler {
    private let codex = CodexUsage()
    func refreshCodex() { codex.requestRefresh() }
    private let host = mach_host_self()
    private let smc = SMCSensors()
    deinit { mach_port_deallocate(mach_task_self_, host) }
    private var cpuTicks: [UInt32]?
    private var transfers: [Widget: (UInt64, UInt64, Double, String)] = [:]
    private var energyMode: EnergyMode?
    private var energyModeOnAC: Bool?
    private var nextEnergyModeRead: TimeInterval = 0

    func sample(_ enabled: Set<Widget>, sensors: [Widget:Set<Chart>]) -> [Widget: Reading] {
        var result: [Widget: Reading] = [:]
        for w in enabled {
            switch w {
            case .codex: result[w] = codex.sample()
            case .clock: break
            case .cpu: result[w] = cpu()
            case .gpu: result[w] = gpu()
            case .ram: result[w] = memory()
            case .disk: result[w] = disk()
            case .network: result[w] = network()
            case .battery: result[w] = battery()
            case .sound: result[w] = Self.sound()
            }
            guard var styles = sensors[w] else { continue }
            var reading = result[w] ?? Reading(value:"—", detail:"")
            if reading.batteryChargingPaused { styles.insert(.inputPower) }
            for style in styles {
                switch style {
                case .temperature: reading.sensors[style] = smc.temperature(for:w)
                case .systemPower: reading.sensors[style] = smc.power("PSTR")
                case .inputPower where reading.batteryOnAC != false: reading.sensors[style] = smc.power("PDTR")
                default: break
                }
            }
            if !reading.sensors.isEmpty { result[w] = reading }
        }
        if !enabled.contains(.cpu) { cpuTicks = nil }
        transfers = transfers.filter { enabled.contains($0.key) }
        return result
    }

    private func cpu() -> Reading? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks
        let ticks = [t.0,t.1,t.2,t.3]
        defer { cpuTicks = ticks }
        guard let prev = cpuTicks else { return nil }
        let d = zip(ticks,prev).map { Double($0 &- $1) }
        let total = d.reduce(0,+)
        guard total > 0 else { return nil }
        let parts = [(d[0]+d[3])/total,d[1]/total,d[2]/total]
        let used = 1 - parts[2]
        return Reading(value: percent(used), detail: localized("cpu.detail",percent(parts[0]),percent(parts[1]),percent(parts[2])), parts: parts, level: used)
    }

    private func registry(_ service: String, property: String) -> [[String: NSNumber]] {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(service), &iter) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iter) }
        var values: [[String: NSNumber]] = []
        while true {
            let entry = IOIteratorNext(iter)
            guard entry != 0 else { break }
            defer { IOObjectRelease(entry) }
            if let dict = IORegistryEntryCreateCFProperty(entry, property as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSDictionary {
                var numbers: [String:NSNumber] = [:]
                for (key,value) in dict { if let k = key as? String, let v = value as? NSNumber { numbers[k] = v } }
                values.append(numbers)
            }
        }
        return values
    }

    private func gpu() -> Reading? {
        guard let n = registry("IOAccelerator", property: "PerformanceStatistics").compactMap({ $0["Device Utilization %"]?.doubleValue }).max() else { return nil }
        let use = min(1,max(0,n / 100))
        return Reading(value: percent(use), detail: localized("gpu.detail",percent(use),percent(1-use)), parts: [use,1-use], level: use)
    }

    private func memory() -> Reading? {
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / 4)
        let status = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        let capacity = Double(ProcessInfo.processInfo.physicalMemory)
        let scale = Double(vm_kernel_page_size) / capacity
        let parts = [vm.internal_page_count,vm.wire_count,vm.compressor_page_count].map { Double($0) * scale }
        let use = min(1,parts.reduce(0,+))
        return Reading(value: percent(use), detail: localized("ram.detail", use * capacity / 1e9, capacity / 1e9), parts: parts + [1-use], level: use)
    }

    private func transfer(_ w: Widget, _ a: UInt64, _ b: UInt64, source: String, labels: (String,String)) -> Reading? {
        let now = ProcessInfo.processInfo.systemUptime
        defer { transfers[w] = (a,b,now,source) }
        guard let (pa,pb,time,old) = transfers[w], old == source, a >= pa, b >= pb, now > time else { return nil }
        let ra = Double(a-pa)/(now-time), rb = Double(b-pb)/(now-time)
        return Reading(value: rate(ra+rb), detail: "\(source)　\(labels.0) \(rate(ra))　\(labels.1) \(rate(rb))", parts: [ra,rb], level: ra+rb)
    }

    private func disk() -> Reading? {
        let entries = registry("IOBlockStorageDriver", property: "Statistics").filter { $0["Bytes (Read)"] != nil && $0["Bytes (Write)"] != nil }
        guard !entries.isEmpty else { return nil }
        let read = entries.reduce(UInt64(0)) { $0 + $1["Bytes (Read)"]!.uint64Value }
        let write = entries.reduce(UInt64(0)) { $0 + $1["Bytes (Write)"]!.uint64Value }
        var reading = transfer(.disk, read, write, source: localized("全ディスク"), labels: (localized("読込"),localized("書込")))
        if let volume = try? URL(fileURLWithPath:"/System/Volumes/Data").resourceValues(forKeys:[.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
           let total = volume.volumeTotalCapacity, let free = volume.volumeAvailableCapacity,
           total > 0, (0...total).contains(free) {
            let used = total - free
            reading?.capacityParts = [Double(used), Double(free)]
            reading?.capacity = ByteCountFormatter.string(fromByteCount:Int64(used), countStyle:.decimal)
                + " / " + ByteCountFormatter.string(fromByteCount:Int64(total), countStyle:.decimal)
        }
        return reading
    }

    private let store = SCDynamicStoreCreate(nil, "RichMenuBarItems" as CFString, nil, nil)
    private func network() -> Reading? {
        guard let store else { return nil }
        let name = ["IPv4","IPv6"].compactMap { family in
            (SCDynamicStoreCopyValue(store, "State:/Network/Global/\(family)" as CFString) as? [String:Any])?["PrimaryInterface"] as? String
        }.first
        var list: UnsafeMutablePointer<ifaddrs>?
        guard let name, getifaddrs(&list) == 0, let list else { transfers[.network] = nil; return nil }
        defer { freeifaddrs(list) }
        for p in sequence(first: list, next: { $0.pointee.ifa_next }) {
            let i = p.pointee
            guard String(cString: i.ifa_name) == name, i.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), let data = i.ifa_data else { continue }
            let d = data.assumingMemoryBound(to: if_data.self).pointee
            var reading = transfer(.network, UInt64(d.ifi_ibytes), UInt64(d.ifi_obytes), source: name, labels: (localized("受信"),localized("送信")))
                ?? Reading(value:"—", detail:name)
            if let wifi = CWWiFiClient.shared().interface(), wifi.interfaceName == name {
                let rssi = wifi.rssiValue()
                reading.symbol = "wifi"
                reading.signalLevel = rssi >= -55 ? 1 : rssi >= -67 ? 0.66 : 0.33
            } else { reading.symbol = "cable.connector" }
            return reading
        }
        return nil
    }

    private func battery() -> Reading? {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let sources = IOPSCopyPowerSourcesList(info).takeRetainedValue() as NSArray
        for source in sources {
            guard let d = IOPSGetPowerSourceDescription(info, source as CFTypeRef)?.takeUnretainedValue() as? [String:Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = d[kIOPSCurrentCapacityKey] as? Double, let max = d[kIOPSMaxCapacityKey] as? Double, max > 0 else { continue }
            let fraction = current/max
            let ac = d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            let charging = d[kIOPSIsChargingKey] as? Bool == true
            let charged = d[kIOPSIsChargedKey] as? Bool == true
            let state = charging ? "充電中" : ac ? (charged ? "充電完了" : "電源接続・充電停止中") : "バッテリー駆動"
            let minutes = charging ? d[kIOPSTimeToFullChargeKey] as? Int : ac ? nil : d[kIOPSTimeToEmptyKey] as? Int
            return Reading(value: percent(fraction), detail: localized(state), level: fraction,
                           accessorySymbol: charging ? "bolt.fill" : ac ? "powerplug.fill" : nil,
                           batteryMinutes: minutes, batteryOnAC: ac, batteryCharging: charging,
                           batteryChargingPaused: ac && !charging && !charged)
        }
        return nil
    }

    func readEnergyMode(onAC: Bool) -> EnergyMode? {
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= nextEnergyModeRead || energyModeOnAC != onAC else { return energyMode }
        nextEnergyModeRead = now + 10
        energyModeOnAC = onAC
        energyMode = nil
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus == 0 {
            energyMode = EnergyMode(settings: String(decoding: data, as: UTF8.self))
        }
        return energyMode
    }

    static func sound() -> Reading? {
        let device = AudioRouting.current(AudioRouting.output)
        guard device != 0 else { return nil }
        let state = AudioRouting.Volume(device)
        let muted = state.muted, volume = state.level
        let v = muted ? 0 : volume.map(Double.init)
        return Reading(value: v.map(percent) ?? "—", detail: muted ? localized("消音") : v.map { localized("volume.detail",percent($0)) } ?? localized("出力機器側で音量調整"), level: v, symbol: muted || v == 0 ? "speaker.slash.fill" : AudioRouting.deviceSymbol(device, scope: AudioRouting.output))
    }
}
