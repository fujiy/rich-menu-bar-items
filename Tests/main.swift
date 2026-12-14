import Foundation

for (bytes,expected) in [(0.0,"0 B/s"),(999,"999 B/s"),(1000,"1.0 KB/s"),
                         (128000,"128 KB/s"),(999999,"1.0 MB/s"),(1.5e9,"1.5 GB/s")] {
    precondition(rate(bytes) == expected)
}

precondition(transferRates([1000, 2500000]) == ["0.0 MB/s", "2.5 MB/s"])
precondition(transferRates([10, 999]) == ["10 B/s", "999 B/s"])

precondition(Chart.available(for:.network).contains(.connection))
precondition(!Chart.available(for:.disk).contains(.connection))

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
precondition(!preferences.warnings)
preferences.warnings = true
precondition(Preferences(defaults).warnings)
print("Checks passed")
