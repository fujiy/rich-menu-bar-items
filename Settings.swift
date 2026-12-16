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
        var value = options
        update(&value)
        prefs.options[group.rawValue,default:[:]][widget.rawValue] = value
    }

    private var options: WidgetOptions { prefs.options(for:widget,group:group) }

    var body: some View {
        if options.elements != nil {
            Section(localized("メイン表示")) {
                elements(\.elements)
            }
            Section(localized("補助表示")) {
                elements(\.secondaryElements)
            }
            if widget.showsUtilization || hasTwoRows {
                Section {
                    if widget.showsUtilization {
                        Toggle(isOn:binding(\.showsBar,fallback:false)) {
                            HStack(spacing:8) {
                                Text(localized(Chart.bar.rawValue))
                                elementPreview(WidgetOptions(elements:[.label, .value],secondaryElements:[],showsBar:true))
                            }
                        }.toggleStyle(.checkbox)
                    }
                    if hasTwoRows { rowOrder }
                }
            }
        } else {
            Section(localized(group.rawValue)) {
                Toggle(localized("補助表示"),isOn:binding(\.auxiliary,fallback:group == .builtin))
                if options.auxiliary == true { rowOrder }
                if widget == .clock {
                    let size = binding(\.clockSize,fallback:15)
                    Stepper(localized("時刻の文字サイズ　%d pt",size.wrappedValue),value:size,in:10...20)
                }
            }
        }
    }

    private var hasTwoRows: Bool {
        options.elements?.isEmpty == false && options.secondaryElements?.isEmpty == false
    }

    private var rowOrder: some View {
        Picker(localized("上下の順序"),selection:binding(\.secondaryAbove,fallback:false)) {
            Text(localized("メインが上")).tag(false)
            Text(localized("補助が上")).tag(true)
        }.pickerStyle(.segmented)
    }

    private func elements(_ key: WritableKeyPath<WidgetOptions,Set<Chart>?>) -> some View {
        LazyVGrid(columns:Array(repeating:GridItem(.flexible(),alignment:.leading),count:3),spacing:10) {
            ForEach(Chart.available(for:widget).filter { $0 != .bar },id:\.self) { element in
                Toggle(isOn:Binding(get: {
                    options[keyPath:key]?.contains(element) == true
                }, set: { enabled in
                    edit { value in
                        var selected = value[keyPath:key] ?? []
                        if enabled { selected.insert(element) }
                        else { selected.remove(element) }
                        value[keyPath:key] = selected
                    }
                })) {
                    VStack(alignment:.leading,spacing:2) {
                        elementPreview(WidgetOptions(elements:[element],secondaryElements:[]))
                        Text(localized(element.rawValue))
                    }
                }.toggleStyle(.checkbox)
            }
        }.padding(.vertical,3)
    }

    private func elementPreview(_ sample: WidgetOptions) -> some View {
        StripPreview(dashboard:dashboard,widget:widget,options:sample)
            .frame(width:sample.contentWidth(for:widget),height:30)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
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
