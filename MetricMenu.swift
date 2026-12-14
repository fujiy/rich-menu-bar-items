import AppKit

struct ProcessUsage {
    let name: String
    let amount: Double

    static func top(for widget: Widget) -> [ProcessUsage] {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath:"/bin/ps")
        task.arguments = ["-A", "-ww", "-o", widget == .cpu ? "pcpu=,comm=" : "rss=,comm="]
        task.environment = ["LC_ALL":"C"]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return [] }
        let rows = String(decoding:data,as:UTF8.self).split(separator:"\n").compactMap { line -> ProcessUsage? in
            let fields = line.split(maxSplits:1,whereSeparator: \.isWhitespace)
            guard fields.count == 2, let amount = Double(fields[0]) else { return nil }
            let name = (String(fields[1]).trimmingCharacters(in:.whitespaces) as NSString).lastPathComponent
            return ProcessUsage(name:name,amount:amount)
        }
        return Array(rows.sorted { $0.amount > $1.amount }.prefix(5))
    }
}

final class MetricMenu: NSView {
    private let chart: Strip
    private let widget: Widget
    private var stats = [NSTextField]()
    private var rows = [(NSTextField,NSTextField)]()
    private var detail = NSTextField()
    private var nextRanking = 0.0
    private var loading = false
    override var isFlipped: Bool { true }

    init(_ widget: Widget, dashboard: Dashboard) {
        self.widget = widget
        chart = Strip(dashboard)
        super.init(frame:NSRect(x:0,y:0,width:332,height:widget == .gpu ? 198 : 362))
        label(widget.rawValue,14,6,130,bold:true)
        label(localized("直近10分"),148,6,170,align:.right)
        chart.widget = widget
        chart.detailChart = true
        chart.frame = NSRect(x:14,y:30,width:304,height:82)
        addSubview(chart)
        let offset: CGFloat = widget == .gpu ? 0 : 20
        if widget != .gpu {
            let names = widget == .cpu ? ["ユーザ", "システム"] : ["匿名", "固定", "圧縮"]
            let colors: [NSColor] = widget == .cpu ? [.systemBlue, .systemRed] : [.systemBlue, .systemOrange, .systemPurple]
            for (i, name) in names.enumerated() {
                let item = label("● " + localized(name), CGFloat(14 + i * 100), 114, 100)
                item.textColor = colors[i]
            }
        }
        for (i,key) in ["現在","平均","最大"].enumerated() {
            let x = CGFloat(14+i*102)
            label(localized(key),x,116+offset,98,align:.center)
            stats.append(label("—",x,136+offset,98,bold:true,align:.center))
        }
        detail = label("",14,166+offset,304,align:.center)
        if widget != .gpu {
            label(localized(widget == .cpu ? "CPU上位（1コア＝100%）" : "メモリ上位（常駐サイズ）"),14,198+offset,304,bold:true)
            for i in 0..<5 {
                let y = CGFloat(224+i*23)+offset
                rows.append((label("—",14,y,207),label("",225,y,93,align:.right)))
            }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    @discardableResult
    private func label(_ title:String,_ x:CGFloat,_ y:CGFloat,_ width:CGFloat,
                       bold:Bool = false,align:NSTextAlignment = .left) -> NSTextField {
        let field = NSTextField(labelWithString:title)
        field.frame = NSRect(x:x,y:y,width:width,height:20)
        field.font = .monospacedDigitSystemFont(ofSize:bold ? 13 : 12,weight:bold ? .semibold : .regular)
        field.textColor = bold ? .labelColor : .secondaryLabelColor
        field.alignment = align
        field.lineBreakMode = .byTruncatingTail
        addSubview(field)
        return field
    }

    func update(_ reading: Reading?, values: [Double]) {
        chart.needsDisplay = true
        detail.stringValue = reading?.detail ?? "—"
        let average = values.isEmpty ? nil : values.reduce(0,+) / Double(values.count)
        for (label,value) in zip(stats,[reading?.level,average,values.max()]) {
            label.stringValue = value.map { String(format:"%.0f%%",$0*100) } ?? "—"
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard !rows.isEmpty, !loading, now >= nextRanking else { return }
        loading = true
        nextRanking = now + 5
        DispatchQueue.global(qos:.utility).async { [weak self, widget] in
            let top = ProcessUsage.top(for:widget)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.loading = false
                for (index,row) in self.rows.enumerated() {
                    guard index < top.count else {
                        row.0.stringValue = index == 0 ? localized("取得できません") : ""
                        row.1.stringValue = ""
                        continue
                    }
                    let process = top[index]
                    row.0.stringValue = process.name
                    row.1.stringValue = widget == .cpu ? String(format:"%.1f%%",process.amount)
                        : ByteCountFormatter.string(fromByteCount:Int64(process.amount * 1024),countStyle:.memory)
                }
            }
        }
    }
}
