import SwiftUI

struct CropControls: View {
    @ObservedObject var model: ViewerModel
    @ObservedObject private var settings = ViewerSettings.shared
    @State private var width = ""
    @State private var height = ""
    @State private var drivingWidth = true
    @State private var dirtySize = false
    @State private var customWidth = "1"
    @State private var customHeight = "1"
    @State private var dirtyCustom = false
    @State private var padding = "0"
    private var waiting: Bool { model.cropPreparing || model.cropAnalyzing }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                Label("裁剪", systemImage: "crop").font(.headline)
                if waiting {
                    ProgressView().controlSize(.small)
                    Text(model.cropPreparing ? "准备原尺寸图片…" : "检测透明边缘…").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("\(Int(model.cropPixels.width)) × \(Int(model.cropPixels.height)) px").font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("显示网格", isOn: $settings.cropGrid).toggleStyle(.checkbox).fixedSize().help("显示裁剪框内的九宫格参考线；自动记住选择")
                Button("重置选区") { model.resetCropSelection() }.disabled(waiting)
                Button("取消") { model.cancelCrop() }.keyboardShortcut(.cancelAction)
                Button("应用裁剪") { commit() }.buttonStyle(.borderedProminent).disabled(waiting)
            }
            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 9) {
                        Text("比例").foregroundStyle(.secondary)
                        Picker("比例", selection: Binding(get: { model.cropAspect }, set: { model.setCropAspect($0) })) {
                            ForEach(CropAspect.allCases) { Text($0.rawValue).tag($0) }
                        }.labelsHidden().frame(width: 115)
                        Button { model.flipCropAspect() } label: { Image(systemName: "arrow.left.arrow.right") }.help("切换横竖比例").disabled(model.cropRatio == nil || model.cropRatio == 1)
                        Text("宽").foregroundStyle(.secondary)
                        TextField("宽", text: Binding(get: { width }, set: { width = $0; drivingWidth = true; dirtySize = true })).frame(width: 65).onSubmit { _ = applySize() }.accessibilityLabel("裁剪宽度，像素")
                        Image(systemName: model.cropRatio == nil ? "lock.open" : "lock").foregroundStyle(.secondary).help(model.cropRatio == nil ? "自由调整宽高" : "宽高按所选比例联动")
                        Text("高").foregroundStyle(.secondary)
                        TextField("高", text: Binding(get: { height }, set: { height = $0; drivingWidth = false; dirtySize = true })).frame(width: 65).onSubmit { _ = applySize() }.accessibilityLabel("裁剪高度，像素")
                        Text("px").foregroundStyle(.secondary)
                        Button("设置尺寸") { _ = applySize() }
                    }
                    if model.cropAspect == .custom {
                        HStack(spacing: 8) {
                            Text("自定义比例").foregroundStyle(.secondary)
                            TextField("宽比", text: Binding(get: { customWidth }, set: { customWidth = $0; dirtyCustom = true })).frame(width: 65).onSubmit { _ = applyCustom() }.accessibilityLabel("自定义比例宽")
                            Text(":")
                            TextField("高比", text: Binding(get: { customHeight }, set: { customHeight = $0; dirtyCustom = true })).frame(width: 65).onSubmit { _ = applyCustom() }.accessibilityLabel("自定义比例高")
                            Button("使用比例") { _ = applyCustom() }
                            Text("例如 5 : 4").foregroundStyle(.secondary)
                        }
                    }
                    HStack(spacing: 9) {
                        Button { model.trimTransparent(padding: padding) } label: { Label("去透明边", systemImage: "rectangle.dashed") }
                        Text("原图内留边").foregroundStyle(.secondary)
                        TextField("留边", text: $padding).frame(width: 56).onSubmit { model.trimTransparent(padding: padding) }.accessibilityLabel("透明边裁剪保留像素")
                        Text("px").foregroundStyle(.secondary)
                        Menu("预设") { ForEach([0, 8, 16, 32, 64], id: \.self) { value in Button("\(value) px") { padding = String(value) } } }.fixedSize()
                        Text("保留半透明阴影 · 检测后再应用").foregroundStyle(.secondary)
                    }
                }.textFieldStyle(.roundedBorder).font(.callout).disabled(waiting).padding(.bottom, 1)
            }.scrollIndicators(.hidden).fixedSize(horizontal: false, vertical: true)
            Text(model.cropNotice ?? "拖边角调整 · 框内拖动 · ⌥拖动重画 · 方向键微调，Shift 加速 · Enter 应用")
                .font(.caption).foregroundStyle(model.cropNotice == nil ? Color.secondary : Color.orange).fixedSize(horizontal: false, vertical: true)
        }.padding(.horizontal, 16).padding(.vertical, 11)
            .whiteseeGlass(cornerRadius: 0, bordered: false, behindWindow: true)
            .onAppear { syncSize(); padding = String(model.cropPadding) }
            .onChange(of: model.cropRect) { _, _ in syncSize() }
            .onChange(of: model.cropPixelSize) { _, _ in syncSize() }
    }
    private func syncSize() {
        width = String(Int(model.cropPixels.width)); height = String(Int(model.cropPixels.height)); dirtySize = false
    }
    private func applySize() -> Bool {
        guard dirtySize else { return true }
        let result = model.setCropDimensions(width: width, height: height, drivingWidth: drivingWidth)
        if result { syncSize() }
        return result
    }
    private func applyCustom() -> Bool {
        guard model.cropAspect == .custom, dirtyCustom else { return true }
        let result = model.setCustomCropRatio(width: customWidth, height: customHeight)
        if result { dirtyCustom = false }
        return result
    }
    private func commit() {
        let w = width, h = height, needsSize = dirtySize
        guard applyCustom() else { return }
        if needsSize && !model.setCropDimensions(width: w, height: h, drivingWidth: drivingWidth) { return }
        model.commitCrop()
    }
}
