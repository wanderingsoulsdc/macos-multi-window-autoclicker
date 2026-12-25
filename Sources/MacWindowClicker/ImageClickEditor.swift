import ClickerCore
import SwiftUI

struct ImageClickEditor: View {
    private enum Selection: String, CaseIterable {
        case sample = "样图"
        case search = "搜索范围"
    }

    let target: WindowTarget
    let initialPreview: WindowPreview?
    let forCondition: Bool
    let onSave: (ImageClick) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    private var palette: WorkbenchPalette { WorkbenchPalette(scheme: scheme) }
    @State private var preview: WindowPreview?
    @State private var config: ImageClick?
    @State private var selection = Selection.sample
    @State private var selectionRect: CGRect?
    @State private var drawnSample: CGRect?
    @State private var previewZoom: Double = 0
    @State private var matchRect: CGRect?
    @State private var similarity = 94.0
    @State private var timeout = 5.0
    @State private var onTimeout = ImageClickTimeout.stop
    @State private var working = false
    @State private var feedback = ""
    @State private var operation: Task<Void, Never>?

    init(target: WindowTarget, initialPreview: WindowPreview?, existing: ImageClick?, forCondition: Bool = false, onSave: @escaping (ImageClick) throws -> Void) {
        self.target = target
        self.initialPreview = initialPreview
        self.forCondition = forCondition
        self.onSave = onSave
        _config = State(initialValue: existing)
        _similarity = State(initialValue: (existing?.similarity ?? 0.94) * 100)
        _timeout = State(initialValue: existing?.timeout ?? 5)
        _onTimeout = State(initialValue: existing?.onTimeout ?? .stop)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(forCondition ? "找到图片条件" : "找图并点击").font(.headline)
                    Text(target.label).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("刷新截图", systemImage: "camera") { refresh(test: false) }.disabled(working)
            }
            HStack(alignment: .top, spacing: 16) {
                previewPanel
                VStack(alignment: .leading, spacing: 13) {
                    Picker("框选内容", selection: $selection) {
                        ForEach(Selection.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().disabled(working)
                    Text(selection == .sample ? "拖动截图框选按钮或图标，放大后可滚动查看。" : "拖动截图限定搜索范围，放大后可滚动查看。")
                        .font(.caption).foregroundStyle(.secondary)
                    sampleThumbnail
                    if config?.searchArea != nil {
                        Button("改为搜索整个窗口") {
                            config?.searchArea = nil
                            clearMatch()
                        }.disabled(working)
                    } else {
                        Text("搜索整个窗口").font(.caption).foregroundStyle(.secondary)
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        let range = ImageClick.similarityRange
                        Text("最低相似度 \(similarity.formatted(.number.precision(.fractionLength(0))))%").font(.caption)
                        Slider(value: $similarity, in: (range.lowerBound * 100)...(range.upperBound * 100), step: 1)
                            .accessibilityLabel("最低相似度")
                    }
                    HStack {
                        Text("最多等").font(.caption)
                        TextField("等待秒数", value: $timeout, format: .number).frame(width: 55)
                        Text("秒").font(.caption)
                    }
                    if !forCondition {
                        Picker("超时后", selection: $onTimeout) {
                            ForEach(ImageClickTimeout.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.font(.caption)
                    }
                    Spacer(minLength: 3)
                }.frame(width: 205)
            }
            Text(feedback.isEmpty ? "试找会刷新窗口截图，标出匹配位置。" : feedback)
                .font(.caption).foregroundStyle(.secondary).frame(minHeight: 25, alignment: .leading)
                .accessibilityIdentifier("imageMatchFeedback")
            HStack {
                Button("试找", systemImage: "viewfinder") { refresh(test: true) }.disabled(config == nil || working)
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(forCondition ? "使用样图" : "保存步骤") { save() }.keyboardShortcut(.defaultAction).disabled(config == nil || working)
            }
        }.padding(18).frame(width: 760, height: 560)
            .background(palette.paper)
            .tint(palette.accent)
            .onAppear {
                preview = initialPreview
                if preview == nil { refresh(test: false) }
            }
            .onDisappear { operation?.cancel() }
            .onChange(of: similarity) { _, _ in clearMatch() }
    }

    private var sampleThumbnail: some View {
        HStack(spacing: 8) {
            if let current = config,
               let provider = CGDataProvider(data: current.pixels as CFData),
               let image = CGImage(width: current.width, height: current.height, bitsPerComponent: 8,
                                   bitsPerPixel: 32, bytesPerRow: current.width * 4,
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)),
                                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
                Image(decorative: image, scale: 1).resizable().scaledToFit().frame(width: 59, height: 43)
                Text("样图 \(current.width) × \(current.height) 点").font(.caption)
            } else {
                Text("尚未框选样图").font(.caption).foregroundStyle(.secondary).frame(height: 43)
            }
        }
    }

    private var previewPanel: some View {
        Group {
            if let preview {
                GeometryReader { geometry in
                    let toolbarHeight: CGFloat = 22
                    let spacing: CGFloat = 7
                    let viewport = CGSize(width: geometry.size.width, height: max(0, geometry.size.height - toolbarHeight - spacing))
                    let bounds = CGRect(origin: .zero, size: preview.logicalSize)
                    let fit = CanvasTransform(bounds: bounds, viewport: viewport)
                    let transform = CanvasTransform(bounds: bounds, viewport: viewport, zoom: previewZoom)

                    VStack(spacing: spacing) {
                        zoomControls(fit: Double(fit.scale), scale: Double(transform.scale))
                            .frame(height: toolbarHeight)
                        ScrollView([.horizontal, .vertical]) {
                            selectionCanvas(preview, transform: transform)
                                .padding(12)
                                .frame(minWidth: viewport.width, minHeight: viewport.height)
                        }
                        .frame(width: viewport.width, height: viewport.height)
                        .background(palette.canvas, in: RoundedRectangle(cornerRadius: 8))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .accessibilityIdentifier("imageSelectionViewport")
                    }
                }
            } else {
                Text(working ? "正在截取窗口…" : "暂无窗口截图")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.canvas, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func zoomControls(fit: Double, scale: Double) -> some View {
        HStack(spacing: 8) {
            Button {
                let smaller = scale / 1.5
                previewZoom = smaller <= fit ? 0 : smaller
            } label: { Image(systemName: "minus.magnifyingglass") }
                .accessibilityLabel("缩小截图")
                .help("缩小截图")
                .disabled(scale <= fit)
            Text(scale.formatted(.percent.precision(.fractionLength(0))))
                .font(.caption.monospacedDigit())
                .frame(minWidth: 40)
                .accessibilityLabel("截图缩放比例")
            Button { previewZoom = min(8, scale * 1.5) } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .accessibilityLabel("放大截图")
            .help("放大截图")
            .disabled(scale >= 8)
            Spacer(minLength: 4)
            Button("100%") { previewZoom = 1 }
                .help("按窗口的原始点尺寸显示")
            Button("完整显示") { previewZoom = 0 }
                .help("显示整张截图")
        }
        .controlSize(.small)
        .buttonStyle(.borderless)
    }

    private func selectionCanvas(_ preview: WindowPreview, transform: CanvasTransform) -> some View {
        ZStack(alignment: .topLeading) {
            Image(decorative: preview.image, scale: 1).resizable()
                .interpolation(.high)
                .frame(width: transform.size.width, height: transform.size.height)
            if let search = config?.searchArea {
                outline(CGRect(x: search.minX * preview.logicalSize.width, y: search.minY * preview.logicalSize.height,
                               width: search.width * preview.logicalSize.width, height: search.height * preview.logicalSize.height),
                        transform: transform, color: .blue)
            }
            if let drawnSample { outline(drawnSample, transform: transform, color: .accentColor) }
            if let selectionRect { outline(selectionRect, transform: transform, color: .orange) }
            if let matchRect { outline(matchRect, transform: transform, color: .green) }
        }
        .frame(width: transform.size.width, height: transform.size.height)
        .contentShape(Rectangle())
        .clipped()
        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .local).onChanged { drag in
            guard !working else { return }
            selectionRect = rectangle(drag, transform: transform)
        }.onEnded { drag in
            selectionRect = nil
            guard !working else { return }
            applySelection(rectangle(drag, transform: transform), preview: preview)
        })
    }

    private func outline(_ rect: CGRect, transform: CanvasTransform, color: Color) -> some View {
        Rectangle().fill(color.opacity(0.14))
            .overlay(Rectangle().strokeBorder(color, lineWidth: 2))
            .frame(width: rect.width * transform.scale, height: rect.height * transform.scale)
            .position(transform.displayedPoint(CGPoint(x: rect.midX, y: rect.midY)))
            .allowsHitTesting(false)
    }

    private func rectangle(_ drag: DragGesture.Value, transform: CanvasTransform) -> CGRect {
        let start = transform.logicalPoint(drag.startLocation)
        let end = transform.logicalPoint(drag.location)
        return CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                      width: abs(start.x - end.x), height: abs(start.y - end.y)).intersection(transform.bounds)
    }

    private func applySelection(_ rect: CGRect, preview: WindowPreview) {
        guard !rect.isEmpty else { return }
        clearMatch()
        do {
            if selection == .sample {
                var sample = try ImageRaster(image: preview.image, logicalSize: preview.logicalSize).sample(in: rect)
                sample.searchArea = config?.searchArea
                _ = try ImageMatcher(sample)
                config = sample
                drawnSample = rect
            } else if config != nil {
                let size = preview.logicalSize
                config?.searchArea = CGRect(x: rect.minX / size.width, y: rect.minY / size.height,
                                            width: rect.width / size.width, height: rect.height / size.height)
            } else {
                feedback = "请先框选样图。"
            }
        } catch { feedback = error.localizedDescription }
    }

    private func configuredSample() throws -> ImageClick {
        guard var config else { throw PlanError.message("请先框选样图。") }
        config.similarity = similarity / 100
        config.timeout = timeout
        config.onTimeout = onTimeout
        try config.validate()
        return config
    }

    private func clearMatch() {
        matchRect = nil
        feedback = ""
    }

    private func refresh(test: Bool) {
        guard !working else { return }
        clearMatch()
        working = true
        operation = Task { @MainActor in
            defer { working = false }
            do {
                let captured = try await ImageRecognition.capture(target, requestPermission: true)
                try Task.checkCancellation()
                preview = captured
                drawnSample = nil
                if test {
                    let matcher = try ImageMatcher(configuredSample())
                    switch try await ImageRecognition.match(matcher, in: captured) {
                    case .found(let rect):
                        matchRect = rect
                        feedback = forCondition ? "找到图案，图片条件成立。" : "找到图案。绿色标记内的中心就是点击位置。"
                    case .missing:
                        feedback = "未找到匹配图案。请检查样图和搜索范围。"
                    case .ambiguous:
                        feedback = "找到多个相似位置。请缩小搜索范围，或换一张更容易区分的样图。"
                    }
                }
            } catch is CancellationError {
                return
            } catch { feedback = error.localizedDescription }
        }
    }

    private func save() {
        do {
            try onSave(configuredSample())
            dismiss()
        } catch { feedback = error.localizedDescription }
    }
}
