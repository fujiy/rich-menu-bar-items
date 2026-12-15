import AppKit
import SwiftUI

final class SettingsNavigation: ObservableObject {
    @Published var group = DisplayGroup.builtin
    @Published var selection = "共通設定"
}

struct SettingsView: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var bluetooth: BluetoothControls
    unowned let dashboard: Dashboard
    @ObservedObject var navigation: SettingsNavigation

    var body: some View {
        HStack(spacing: 0) {
            List(selection: $navigation.selection) {
                Label(localized("共通設定"), systemImage:"gearshape").tag("共通設定")
                Section(localized("ウィジェット")) {
                    ForEach(Array(prefs.orderedWidgets.reversed())) { w in
                        HStack {
                            Text(localized(w.rawValue))
                            Spacer()
                            Toggle(localized(w.rawValue), isOn: Binding(get: { prefs.enabled.contains(w) }, set: { on in
                                if on { prefs.enabled.insert(w) } else { prefs.enabled.remove(w) }
                            })).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                        }.tag(w.rawValue)
                    }.onMove { indices, destination in
                        var order = Array(prefs.orderedWidgets.reversed())
                        order.move(fromOffsets:indices,toOffset:destination)
                        prefs.reorder?(Array(order.reversed()))
                    }
                }
            }.listStyle(.sidebar).frame(width:205)
            Divider()
            VStack(alignment:.leading, spacing:0) {
                VStack(spacing:8) {
                    Picker(localized("プレビュー"),selection:$navigation.group) {
                        ForEach(DisplayGroup.allCases,id:\.self) { Text(localized($0.rawValue)).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().frame(width:310)
                    ScrollView(.horizontal) {
                        HStack(spacing:0) {
                            ForEach(prefs.orderedWidgets.filter(prefs.enabled.contains)) { widget in
                                Button {
                                    navigation.selection = widget.rawValue
                                } label: {
                                    StripPreview(dashboard:dashboard, widget:widget, options:prefs.options(for:widget,group:navigation.group))
                                        .frame(width:prefs.slotWidth(for:widget),height:dashboard.previewHeight(for:navigation.group))
                                        .allowsHitTesting(false)
                                }.buttonStyle(.plain).accessibilityLabel(localized(widget.rawValue))
                            }
                            if prefs.enabled.isEmpty { Image(systemName:"gearshape") }
                        }.frame(minHeight:45)
                    }.defaultScrollAnchor(.center,for:.alignment)
                        .fixedSize(horizontal:false,vertical:true)
                        .background(.bar,in:RoundedRectangle(cornerRadius:8))
                }.padding(.horizontal,20).padding(.top,16)
                Text(localized(navigation.selection)).font(.title2.bold()).padding(.horizontal,20).padding(.top,18)
                Form {
                    if let w = Widget(rawValue:navigation.selection) {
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
                                Toggle(localized("曜日を表示"),isOn:$prefs.showWeekday)
                                Toggle(localized("UTCで表示"),isOn:$prefs.utc)
                            }
                        }
                        DisplayControls(prefs:prefs,widget:w,group:navigation.group,dashboard:dashboard)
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
                            Toggle(localized("警告を色で表示"),isOn:$prefs.warnings)
                            Text(localized("10秒以上続くと、CPU使用率90%以上はオレンジ、メモリプレッシャーは黄・赤、バッテリー駆動で残量20%以下は赤で表示します。"))
                                .font(.caption).foregroundStyle(.secondary)
                            Stepper(localized("アイコン間の余白　%d pt", prefs.iconSpacing),
                                    value: $prefs.iconSpacing, in: Preferences.iconSpacingRange)
                        }
                    }
                }.formStyle(.grouped)
            }
        }.frame(width:780,height:645)
            .onChange(of:navigation.selection) { _, value in dashboard.previewWidget = Widget(rawValue:value) }
    }
}

private struct DisplayControls: View {
    @ObservedObject var prefs: Preferences
    let widget: Widget
    let group: DisplayGroup
    unowned let dashboard: Dashboard

    private func binding<T>(_ key: WritableKeyPath<WidgetOptions,T?>, fallback: T) -> Binding<T> {
        Binding(get: {
            prefs.options(for:widget,group:group)[keyPath:key] ?? fallback
        }, set: { newValue in
            edit { $0[keyPath:key] = newValue }
        })
    }

    private func edit(_ update: (inout WidgetOptions) -> Void) {
        var value = prefs.options[group.rawValue]?[widget.rawValue] ?? WidgetOptions()
        update(&value)
        prefs.options[group.rawValue,default:[:]][widget.rawValue] = value
    }

    private var options: WidgetOptions { prefs.options(for:widget,group:group) }

    var body: some View {
        Section(localized(group.rawValue)) {
            if widget.isMetric || widget == .battery {
                styles(secondary:false)
                styles(secondary:true)
            } else {
                Toggle(localized("補助表示"),isOn:binding(\.auxiliary,fallback:group == .builtin))
            }
            if options.auxiliary == true {
                Picker(localized("上下の順序"),selection:binding(\.secondaryAbove,fallback:false)) {
                    Text(localized("メインが上")).tag(false)
                    Text(localized("補助が上")).tag(true)
                }.pickerStyle(.segmented)
            }
            if widget == .clock {
                let size = binding(\.clockSize,fallback:15)
                Stepper(localized("時刻の文字サイズ　%d pt",size.wrappedValue),value:size,in:10...20)
            }
        }
    }

    private func styles(secondary: Bool) -> some View {
        let choices = Chart.available(for:widget).map(Optional.some) + (secondary ? [nil] : [])
        let selected = secondary ? (options.auxiliary == true ? options.secondaryChart : nil) : options.chart
        return VStack(alignment:.leading,spacing:8) {
            Text(localized(secondary ? "補助表示" : "メイン表示"))
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:6),count:4),spacing:6) {
                ForEach(choices,id:\.self) { choice in
                    var sample: WidgetOptions {
                        var result = options
                        result.chart = choice ?? .label
                        result.auxiliary = false
                        return result
                    }
                    Button {
                        edit { $0 = applying(choice, secondary:secondary, to:$0) }
                    } label: {
                        VStack(spacing:3) {
                            Group {
                                if choice == nil { Text("—").foregroundStyle(.secondary) }
                                else { StripPreview(dashboard:dashboard,widget:widget,options:sample) }
                            }
                                .frame(width:sample.contentWidth(for:widget),height:dashboard.previewHeight(for:group))
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                            Text(localized(choice?.rawValue ?? "なし"))
                                .font(.caption).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth:.infinity)
                        .padding(.vertical,5)
                        .background(selected == choice ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.05),
                                    in:RoundedRectangle(cornerRadius:7))
                        .overlay {
                            RoundedRectangle(cornerRadius:7).strokeBorder(selected == choice ? Color.accentColor : .clear)
                        }
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityAddTraits(selected == choice ? .isSelected : [])
                }
            }
        }.padding(.vertical,3)
    }

    private func applying(_ chart: Chart?, secondary: Bool, to options: WidgetOptions) -> WidgetOptions {
        var result = options
        if secondary {
            result.auxiliary = chart != nil
            if let chart { result.secondaryChart = chart }
        } else {
            result.chart = chart
        }
        return result
    }
}

private struct StripPreview: NSViewRepresentable {
    unowned let dashboard: Dashboard
    let widget: Widget
    let options: WidgetOptions

    func makeNSView(context: Context) -> Strip { dashboard.makePreviewStrip() }

    func updateNSView(_ view: Strip, context: Context) {
        view.widget = widget
        view.previewOptions = options
        view.needsDisplay = true
    }
}
