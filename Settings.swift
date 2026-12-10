import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var bluetooth: BluetoothControls
    @State private var selection = "共通設定"
    @State private var screens = NSScreen.screens

    var body: some View {
        HStack(spacing: 0) {
            List(selection: $selection) {
                Label(localized("共通設定"), systemImage:"gearshape").tag("共通設定")
                Section(localized("ウィジェット")) {
                    ForEach(prefs.orderedWidgets) { w in
                        HStack {
                            Text(localized(w.rawValue))
                            Spacer()
                            Toggle(localized(w.rawValue), isOn: Binding(get: { prefs.enabled.contains(w) }, set: { on in
                                if on { prefs.enabled.insert(w) } else { prefs.enabled.remove(w) }
                            })).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                        }.tag(w.rawValue)
                    }.onMove { indices, destination in
                        var order = prefs.orderedWidgets
                        order.move(fromOffsets:indices,toOffset:destination)
                        prefs.reorder?(order)
                    }
                }
            }.listStyle(.sidebar).frame(width:205)
            Divider()
            VStack(alignment:.leading, spacing:0) {
                Text(localized(selection)).font(.title2.bold()).padding(.horizontal,20).padding(.top,18)
                Form {
                    if let w = Widget(rawValue:selection) {
                        if w == .sound {
                            Section("Bluetooth") {
                                Toggle(localized("Bluetooth機器の接続操作"), isOn: Binding(
                                    get: { bluetooth.enabled }, set: { bluetooth.setEnabled($0) }))
                                Text(localized("有効にするとBluetoothへのアクセスを求めます。"))
                                    .font(.caption).foregroundStyle(.secondary)
                                if bluetooth.enabled && !bluetooth.status.isEmpty {
                                    Text(bluetooth.status)
                                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") {
                                        Link(localized("プライバシー設定…"), destination: url)
                                    }
                                }
                            }
                        }
                        if w == .clock {
                            Section {
                                Toggle(localized("秒を表示"),isOn:$prefs.seconds)
                                Toggle(localized("UTCで表示"),isOn:$prefs.utc)
                            }
                        }
                        ForEach(DisplayGroup.allCases,id:\.self) { group in
                            DisplayControls(prefs:prefs,widget:w,group:group,
                                screenKey:screens.first(where:{ DisplayGroup($0) == group })?.profileKey)
                        }
                    } else {
                        Section(localized("システム状況")) {
                            Picker(localized("更新間隔"),selection:$prefs.interval) {
                                ForEach([1,2,5,10],id:\.self) { Text(localized("%d 秒",$0)).tag($0) }
                            }
                            Picker(localized("履歴の長さ"),selection:$prefs.minutes) {
                                ForEach([1,5,10],id:\.self) { Text(localized("%d 分",$0)).tag($0) }
                            }
                        }
                        Section(localized("メニューバー")) {
                            Picker(localized("高さ"),selection:$prefs.fullHeight) {
                                Text(localized("メニューバー全高")).tag(true)
                                Text(localized("45 物理ピクセル")).tag(false)
                            }
                        }
                    }
                }.formStyle(.grouped)
            }
        }.frame(width:700,height:535)
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didChangeScreenParametersNotification)) { _ in screens = NSScreen.screens }
    }
}

private struct DisplayControls: View {
    @ObservedObject var prefs: Preferences
    let widget: Widget
    let group: DisplayGroup
    let screenKey: String?

    private func binding<T>(_ key: WritableKeyPath<WidgetOptions,T?>, fallback: T) -> Binding<T> {
        Binding(get: {
            prefs.options(for:widget,group:group,screenKey:screenKey)[keyPath:key] ?? fallback
        }, set: { newValue in
            var value = prefs.options[group.rawValue]?[widget.rawValue] ?? WidgetOptions()
            value[keyPath:key] = newValue
            prefs.options[group.rawValue,default:[:]][widget.rawValue] = value
        })
    }
    var body: some View {
        let width = binding(\.widthPercent,fallback:100)
        Section(localized(group.rawValue)) {
            Toggle(localized("この画面に表示"),isOn:binding(\.visible,fallback:true))
            Toggle(localized("下段の補助情報"),isOn:binding(\.auxiliary,fallback:group == .builtin))
            if widget == .clock {
                let size = binding(\.clockSize,fallback:15)
                Stepper(localized("時刻の文字サイズ　%d pt",size.wrappedValue),value:size,in:10...20)
            }
            if widget.isMetric {
                Picker(localized("メイン表示"),selection:binding(\.chart,fallback:.value)) {
                    ForEach(Chart.allCases,id:\.self) { Text(localized($0.rawValue)).tag($0) }
                }
            }
            Stepper(localized("横幅　%d%%",width.wrappedValue),value:width,in:85...150,step:5)
        }
    }
}
