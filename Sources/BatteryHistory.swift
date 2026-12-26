import Foundation

struct BatteryHistoryPoint: Codable {
    let time: Date
    let level: Double
    let state: BatteryPowerState?
}

struct BatteryHistorySnapshot {
    static let bucketDuration: TimeInterval = 15 * 60
    static let duration: TimeInterval = 24 * 60 * 60
    static let sampleInterval: TimeInterval = 3 * 60

    let start: Date
    let end: Date
    let buckets: [(start: Date, average: Double)]
    let states: [(start: Date, end: Date, state: BatteryPowerState)]

    init(points: [BatteryHistoryPoint], now: Date) {
        start = now - Self.duration
        end = now
        var byMinute: [Int:BatteryHistoryPoint] = [:]
        var stateIntervals: [(start: Date, end: Date, state: BatteryPowerState)] = []
        var previous: BatteryHistoryPoint?
        func addState(_ state: BatteryPowerState, from start: Date, to end: Date) {
            guard start < end else { return }
            if let last = stateIntervals.indices.last, stateIntervals[last].state == state, stateIntervals[last].end == start {
                stateIntervals[last].end = end
            } else {
                stateIntervals.append((start,end,state))
            }
        }
        for point in points where point.time <= now {
            if point.time >= start {
                let minute = Int(floor(point.time.timeIntervalSince1970 / 60))
                // A local reading wins over any power-log events in the same minute.
                if point.state != nil || byMinute[minute]?.state == nil { byMinute[minute] = point }
            }
            guard point.state != nil else { continue }
            if let previous, let previousState = previous.state,
               point.time.timeIntervalSince(previous.time) <= Self.sampleInterval * 1.5, point.time > start {
                addState(previousState,from:max(start,previous.time),to:point.time)
            }
            previous = point
        }
        if let previous, let state = previous.state, now.timeIntervalSince(previous.time) <= Self.sampleInterval * 1.5 {
            addState(state,from:max(start,previous.time),to:now)
        }
        states = stateIntervals

        let groups = Dictionary(grouping:byMinute.values) { point in
            floor(point.time.timeIntervalSince1970 / Self.bucketDuration) * Self.bucketDuration
        }
        buckets = groups.keys.sorted().compactMap { time in
            guard let points = groups[time] else { return nil }
            return (Date(timeIntervalSince1970:time), points.reduce(0) { $0 + $1.level } / Double(points.count))
        }
    }
}

// Owned by the battery history queue. Sensor sampling can continue during the one-time import.
final class BatteryHistoryStore {
    private struct Archive: Codable {
        var imported = false
        var points: [BatteryHistoryPoint] = []
    }

    private static let retention: TimeInterval = 10 * BatteryHistorySnapshot.duration
    private let file: URL
    private var archive: Archive
    private var lastLocal: BatteryHistoryPoint?

    init(file: URL = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        .appendingPathComponent("Rich Menu Bar Items",isDirectory:true).appendingPathComponent("BatteryHistory.json"),
         readLog: () -> String? = BatteryHistoryStore.powerLog) {
        self.file = file
        let saved = (try? Data(contentsOf:file)).flatMap { try? JSONDecoder().decode(Archive.self,from:$0) }
        var loaded = saved ?? Archive()
        if !loaded.imported, let log = readLog() {
            loaded.points += Self.logPoints(log)
            loaded.points.sort { $0.time < $1.time }
            loaded.imported = true
        }
        archive = loaded
        lastLocal = loaded.points.last { $0.state != nil }
    }

    func record(level: Double, state: BatteryPowerState, at time: Date) -> BatteryHistorySnapshot? {
        guard level.isFinite, (0...1).contains(level) else { return nil }
        if let previous = lastLocal, previous.state == state,
           (0..<BatteryHistorySnapshot.sampleInterval).contains(time.timeIntervalSince(previous.time)) { return nil }
        let point = BatteryHistoryPoint(time:time,level:level,state:state)
        lastLocal = point
        archive.points.removeAll { $0.time < time - Self.retention }
        if let index = archive.points.lastIndex(where:{ $0.time <= time }) {
            archive.points.insert(point,at:index+1)
        } else {
            archive.points.insert(point,at:0)
        }
        do {
            try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
            try JSONEncoder().encode(archive).write(to:file,options:.atomic)
        } catch {
            NSLog("Unable to save battery history: %@",error.localizedDescription)
        }
        return BatteryHistorySnapshot(points:archive.points, now:time)
    }

    func snapshot(at time: Date) -> BatteryHistorySnapshot {
        BatteryHistorySnapshot(points:archive.points, now:time)
    }

    static func logPoints(_ text: String) -> [BatteryHistoryPoint] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        var minutes: [Int:BatteryHistoryPoint] = [:]
        for line in text.split(separator:"\n") {
            guard let match = line.firstMatch(of:#/^(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2} [+-]\d{4}).*\bCharge:(\d{1,3})%/#),
                  let time = formatter.date(from:String(match.1)),
                  let percent = Double(match.2), percent <= 100 else { continue }
            let minute = Int(floor(time.timeIntervalSince1970 / 60))
            if let previous = minutes[minute], previous.time > time { continue }
            minutes[minute] = BatteryHistoryPoint(time:time,level:percent/100,state:nil)
        }
        return minutes.values.sorted { $0.time < $1.time }
    }

    private static func powerLog() -> String? {
        let task = Process()
        let output = Pipe()
        task.executableURL = URL(fileURLWithPath:"/usr/bin/pmset")
        task.arguments = ["-g","log"]
        task.environment = ["LC_ALL":"C"]
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return task.terminationStatus == 0 ? String(decoding:data,as:UTF8.self) : nil
    }
}
