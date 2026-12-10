import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var prefs: Preferences
    @State private var selection = "共通設定"
    @State private var screens = NSScreen.screens

    var body: some View {
        HStack(spacing: 0) {
            List(selection: $selection) {
                Label("共通設定", systemImage:"gearshape").tag("共通設定")
                Section("ウィジェット") {
                    ForEach(prefs.orderedWidgets) { w in
                        HStack {
                            Text(w.rawValue)
                            Spacer()
                            Toggle(w.rawValue, isOn: Binding(get: { prefs.enabled.contains(w) }, set: { on in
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
                Text(selection).font(.title2.bold()).padding(.horizontal,20).padding(.top,18)
                Form {
                    if let w = Widget(rawValue:selection) {
                        if w == .clock {
                            Section {
                                Toggle("秒を表示",isOn:$prefs.seconds)
                                Toggle("UTCで表示",isOn:$prefs.utc)
                            }
                        }
                        ForEach(DisplayGroup.allCases,id:\.self) { group in
                            DisplayControls(prefs:prefs,widget:w,group:group,
                                screenKey:screens.first(where:{ DisplayGroup($0) == group })?.profileKey)
                        }
                    } else {
                        Section("システム状況") {
                            Picker("更新間隔",selection:$prefs.interval) {
                                ForEach([1,2,5,10],id:\.self) { Text("\($0) 秒").tag($0) }
                            }
                            Picker("履歴の長さ",selection:$prefs.minutes) {
                                ForEach([1,5,10],id:\.self) { Text("\($0) 分").tag($0) }
                            }
                        }
                        Section("メニューバー") {
                            Picker("高さ",selection:$prefs.fullHeight) {
                                Text("メニューバー全高").tag(true)
                                Text("45 物理ピクセル").tag(false)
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
        Section(group.rawValue) {
            Toggle("この画面に表示",isOn:binding(\.visible,fallback:true))
            Toggle("下段の補助情報",isOn:binding(\.auxiliary,fallback:group == .builtin))
            if widget == .clock {
                let size = binding(\.clockSize,fallback:15)
                Stepper("時刻の文字サイズ　\(size.wrappedValue) pt",value:size,in:10...20)
            }
            if widget.isMetric {
                Picker("メイン表示",selection:binding(\.chart,fallback:.value)) {
                    ForEach(Chart.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
            }
            Stepper("横幅　\(width.wrappedValue)%",value:width,in:85...150,step:5)
        }
    }
}
