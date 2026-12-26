import Foundation

struct CodexLimits: Decodable {
    struct Window: Decodable, Equatable {
        func timeLeft(at now: TimeInterval) -> Double? {
            guard let reset = resetsAt, let minutes = windowDurationMins, minutes > 0 else { return nil }
            return min(1,max(0,(reset-now)/(Double(minutes)*60)))
        }

        // AppKit angles decrease clockwise. Equal time and quota left end at -270° (noon).
        func arc(at now: TimeInterval) -> (start: Double, end: Double) {
            let start = 90 - 360 * (1 - (timeLeft(at:now) ?? 1))
            return (start, start - (remaining == 100 ? 353 : 3.6 * remaining))
        }

        let usedPercent: Double
        let windowDurationMins: Int?
        let resetsAt: TimeInterval?

        var remaining: Double { min(100,max(0,100-usedPercent)) }
        func countdown(at now: TimeInterval) -> String {
            guard let reset = resetsAt, reset > now else { return "—" }
            let minutes = Int(ceil((reset-now)/60))
            if minutes >= 1440 { return "\(minutes/1440)d \(minutes%1440/60)h" }
            if minutes >= 60 { return "\(minutes/60)h \(minutes%60)m" }
            return "\(minutes)m"
        }

        var title: String {
            guard let minutes = windowDurationMins else { return "Codex" }
            if minutes % 1440 == 0 { return "\(minutes/1440)d" }
            if minutes % 60 == 0 { return "\(minutes/60)h" }
            return "\(minutes)m"
        }
    }
    let primary: Window?
    let secondary: Window?

    struct Credits: Decodable { let balance: String? }
    var planType: String? = nil
    var credits: Credits? = nil

    struct Snapshot: Equatable {
        let windows: [Window]
        let plan: String?
        let balance: Double?
        let updated: TimeInterval?
    }

    func reading(at now: TimeInterval, updated: TimeInterval? = nil) -> Reading? {
        let windows = [primary,secondary].compactMap { $0 }.filter { ($0.resetsAt ?? .infinity) > now }
        guard let first = windows.first else { return nil }
        let detail = windows.map { window in
            let reset = window.resetsAt.map {
                DateFormatter.localizedString(from:Date(timeIntervalSince1970:$0),dateStyle:.short,timeStyle:.short)
            } ?? "—"
            return "\(window.title)　\(Int(window.remaining))%　\(localized("リセット")) \(reset)"
        }.joined(separator:"\n")
        return Reading(value:"\(Int(first.remaining))%", detail:detail, level:first.remaining/100,
                       resetTime:first.countdown(at:now),
                       codex:Snapshot(windows:windows,plan:planType,
                                      balance:credits?.balance.flatMap(Double.init),updated:updated))
    }
}

// Only the CLI handles authentication. Keep the network request off the system sampler queue.
final class CodexUsage {
    private let lock = NSLock()
    private var limits: CodexLimits?
    private var nextPoll: TimeInterval = 0
    private var busy = false
    private var updated: TimeInterval?

    func requestRefresh() {
        lock.lock()
        nextPoll = 0
        lock.unlock()
    }

    func sample() -> Reading {
        lock.lock()
        defer { lock.unlock() }
        let now = Date().timeIntervalSince1970
        if !busy && now >= nextPoll {
            busy = true
            DispatchQueue.global(qos:.utility).async { [self] in
                let result = Self.fetch()
                let time = Date().timeIntervalSince1970
                lock.lock()
                limits = result
                updated = time
                let reset = [result?.primary?.resetsAt,result?.secondary?.resetsAt].compactMap { $0 }.filter { $0 > time }.min()
                nextPoll = min(time + 300, (reset ?? .infinity) + 1)
                busy = false
                lock.unlock()
            }
        }
        return limits?.reading(at:now,updated:updated) ?? Reading(value:"—",detail:localized(busy ? "取得中…" : "取得できません"))
    }

    private struct Reply: Decodable {
        struct Result: Decodable { let rateLimits: CodexLimits? }
        let id: Int
        let result: Result?
    }

    private static func fetch() -> CodexLimits? {
        let paths = [
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/Applications/Codex.app/Contents/Resources/codex",
            "/opt/homebrew/bin/codex", "/usr/local/bin/codex"
        ]
        guard let path = paths.first(where:FileManager.default.isExecutableFile) else { return nil }
        let process = Process()
        let input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath:path)
        process.arguments = ["app-server"]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            defer { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline:.now()+20) {
                if process.isRunning { process.terminate() }
            }
            func send(_ request: String) throws {
                try input.fileHandleForWriting.write(contentsOf:Data((request+"\n").utf8))
            }
            try send(#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"rich_menu_bar_items","version":"1"}}}"#)
            var buffer = Data()
            while true {
                let chunk = output.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let end = buffer.firstIndex(of:10) {
                    let line = buffer[..<end]
                    buffer.removeSubrange(...end)
                    guard let reply = try? JSONDecoder().decode(Reply.self,from:line) else { continue }
                    if reply.id == 1 {
                        try send(#"{"method":"initialized"}"#)
                        try send(#"{"id":2,"method":"account/rateLimits/read","params":{}}"#)
                    } else if reply.id == 2 { return reply.result?.rateLimits }
                }
            }
        } catch { return nil }
        return nil
    }
}
