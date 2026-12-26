import ServiceManagement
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
                        LoginItemSection()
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
                elements()
            }
            Section(localized("補助表示")) {
                elements(secondary:true)
            }
            if widget.showsUtilization || hasTwoRows {
                Section {
                    if widget.showsUtilization {
                        LazyVGrid(columns:cardColumns,spacing:6) {
                            elementCard(.bar, sample:WidgetOptions(elements:[.label, .value],secondaryElements:[],showsBar:true),
                                        enabled:options.showsBar == true) {
                                edit { $0.showsBar = $0.showsBar != true }
                            }
                        }.padding(.vertical,3)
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
        options.elements?.isEmpty == false && options.elements?.contains(.ring) == false &&
            options.secondaryElements?.isEmpty == false
    }

    private var rowOrder: some View {
        Picker(localized("上下の順序"),selection:binding(\.secondaryAbove,fallback:false)) {
            Text(localized("メインが上")).tag(false)
            Text(localized("補助が上")).tag(true)
        }.pickerStyle(.segmented)
    }

    private var cardColumns: [GridItem] {
        Array(repeating:GridItem(.flexible(),spacing:6),count:4)
    }

    private func elements(secondary: Bool = false) -> some View {
        let key: WritableKeyPath<WidgetOptions,Set<Chart>?> = secondary ? \.secondaryElements : \.elements
        return LazyVGrid(columns:cardColumns,spacing:6) {
            ForEach(Chart.rowChoices(for:widget,secondary:secondary),id:\.self) { element in
                let ringContents = element == .ring ? options.secondaryElements ?? [] : []
                let sample = secondary ? WidgetOptions(elements:[], secondaryElements:[element])
                                       : WidgetOptions(elements:[element], secondaryElements:ringContents)
                elementCard(element, sample:sample,
                            enabled:options[keyPath:key]?.contains(element) == true) {
                    edit { value in
                        var selected = value[keyPath:key] ?? []
                        if selected.contains(element) { selected.remove(element) }
                        else { selected.insert(element) }
                        value[keyPath:key] = selected
                    }
                }
            }
        }.padding(.vertical,3)
    }

    private func caption(_ element: Chart, sample: WidgetOptions) -> String {
        switch element {
        case .value where widget.isTransfer:
            let combined = sample.elements?.isEmpty == true
            if widget == .network { return combined ? "送受信の合計速度" : "送信・受信速度" }
            return combined ? "読み書きの合計速度" : "読み込み・書き込み速度"
        case .line where widget == .network: return "送信・受信速度"
        case .line where widget == .disk: return "読み込み・書き込み速度"
        case .ring where widget == .codex, .value where widget == .codex: return "Codex 残量"
        case .pie, .ring:
            switch widget {
            case .disk: return "ディスク使用率"
            case .battery: return "バッテリー残量"
            case .sound: return "音量"
            case .cpu: return "CPU使用率の内訳"
            case .ram: return "メモリ使用量の内訳"
            default: return "GPU使用率"
            }
        case .value, .line, .bar:
            switch widget {
            case .cpu: return "CPU使用率"
            case .gpu: return "GPU使用率"
            default: return "メモリ使用率"
            }
        case .systemPowerHistory: return "システム電力"
        default: return element.rawValue
        }
    }

    private func elementCard(_ element: Chart, sample: WidgetOptions, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action:action) {
            VStack(spacing:3) {
                StripPreview(dashboard:dashboard,widget:widget,options:sample,usesSlotSpacing:false)
                    .frame(width:sample.contentWidth(for:widget,height:30),height:30)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                Text(localized(caption(element, sample:sample))).font(.caption).multilineTextAlignment(.center)
            }
            .frame(maxWidth:.infinity)
            .padding(.vertical,5)
            .background(enabled ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.05),
                        in:RoundedRectangle(cornerRadius:7))
            .overlay {
                RoundedRectangle(cornerRadius:7).strokeBorder(enabled ? Color.accentColor : .clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(enabled ? .isSelected : [])
    }
}

private struct StripPreview: NSViewRepresentable {
    unowned let dashboard: Dashboard
    let widget: Widget
    let options: WidgetOptions
    var usesSlotSpacing = true

    func makeNSView(context: Context) -> Strip { dashboard.makePreviewStrip() }

    func updateNSView(_ view: Strip, context: Context) {
        view.widget = widget
        view.previewOptions = options
        view.previewUsesSlotSpacing = usesSlotSpacing
        view.needsDisplay = true
    }
}

private struct LoginItemSection: View {
    @State private var status = SMAppService.mainApp.status
    @State private var failure: String?

    var body: some View {
        Section {
            Toggle(localized("ログイン時に起動"), isOn: Binding(
                get: { status == .enabled || status == .requiresApproval },
                set: update))
            if status == .requiresApproval {
                Button(localized("システム設定でログイン項目を許可…")) {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
            if let failure {
                Text(failure).font(.caption).foregroundStyle(.red)
            }
        }
        .onAppear { status = SMAppService.mainApp.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = SMAppService.mainApp.status
        }
    }

    private func update(_ enabled: Bool) {
        let service = SMAppService.mainApp
        failure = nil
        do {
            if enabled { try service.register() }
            else { try service.unregister() }
        } catch {
            failure = error.localizedDescription
        }
        status = service.status
    }
}
