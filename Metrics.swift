import AppKit
import AudioToolbox
import CoreAudio
import IOKit.ps
import SystemConfiguration

enum Widget: String, CaseIterable, Identifiable, Codable {
    case clock = "時計", battery = "バッテリー", sound = "サウンド"
    case cpu = "CPU", gpu = "GPU", ram = "RAM", disk = "Disk", network = "Network"
    var id: String { rawValue }
    var isMetric: Bool { [.cpu, .gpu, .ram, .disk, .network].contains(self) }
    var width: CGFloat {
        switch self {
        case .clock: return 72
        case .network, .disk: return 58
        default: return 37
        }
    }
}

struct Reading {
    var value: String
    var detail: String
    var parts: [Double] = []
    var level: Double? = nil
    var symbol: String? = nil
    var accessorySymbol: String? = nil
}
private func percent(_ x: Double) -> String { "\(Int((x * 100).rounded()))%" }
private func rate(_ bytes: Double) -> String {
    if bytes >= 1e6 { return String(format: "%.1fM/s", bytes / 1e6) }
    return String(format: "%.0fK/s", bytes / 1e3)
}

final class Sampler {
    private let host = mach_host_self()
    deinit { mach_port_deallocate(mach_task_self_, host) }
    private var cpuTicks: [UInt32]?
    private var transfers: [Widget: (UInt64, UInt64, Double, String)] = [:]

    func sample(_ enabled: Set<Widget>) -> [Widget: Reading] {
        var result: [Widget: Reading] = [:]
        for w in enabled {
            switch w {
            case .clock: break
            case .cpu: result[w] = cpu()
            case .gpu: result[w] = gpu()
            case .ram: result[w] = memory()
            case .disk: result[w] = disk()
            case .network: result[w] = network()
            case .battery: result[w] = battery()
            case .sound: result[w] = sound()
            }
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
        return transfer(.disk, read, write, source: localized("全ディスク"), labels: (localized("読込"),localized("書込")))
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
            return transfer(.network, UInt64(d.ifi_ibytes), UInt64(d.ifi_obytes), source: name, labels: (localized("受信"),localized("送信")))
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
            let step = Int((fraction*4).rounded())*25
            return Reading(value: percent(fraction), detail: charging ? localized("充電中") : ac ? localized("電源接続・充電停止中") : localized("バッテリー駆動"), level: fraction, symbol: charging ? "battery.100percent.bolt" : "battery.\(step)percent", accessorySymbol: ac && !charging ? "powerplug.fill" : nil)
        }
        return nil
    }

    private func sound() -> Reading? {
        func get<T>(_ device: AudioObjectID, _ key: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope, _ element: UInt32, _ initial: T) -> T? {
            var addr = AudioObjectPropertyAddress(mSelector: key,mScope: scope,mElement:element)
            var value = initial, size = UInt32(MemoryLayout<T>.size)
            let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(device, &addr, 0, nil, &size, $0) }
            return status == noErr ? value : nil
        }
        guard let device = get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, 0, AudioObjectID(0)), device != 0 else { return nil }
        let scope = kAudioDevicePropertyScopeOutput
        let muted = get(device,kAudioDevicePropertyMute,scope,0,UInt32(0)) == 1
        var volume = get(device,kAudioHardwareServiceDeviceProperty_VirtualMainVolume,scope,0,Float32(0))
        if volume == nil {
            let channels = [UInt32(1),2].compactMap { get(device,kAudioDevicePropertyVolumeScalar,scope,$0,Float32(0)) }
            if !channels.isEmpty { volume = channels.reduce(0,+)/Float(channels.count) }
        }
        let v = muted ? 0 : volume.map(Double.init)
        return Reading(value: v.map(percent) ?? "—", detail: muted ? localized("消音") : v.map { localized("volume.detail",percent($0)) } ?? localized("出力機器側で音量調整"), level: v, symbol: muted || v == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
    }
}
