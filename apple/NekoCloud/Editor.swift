import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import UniformTypeIdentifiers

/** Brightness, contrast, saturation and warmth, each -1…1 (0 leaves the photo as it is). */
struct Adjust: Equatable {
    var brightness = 0.0, contrast = 0.0, saturation = 0.0, warmth = 0.0
    static let tools: [(String, WritableKeyPath<Adjust, Double>)] = [("亮度", \.brightness), ("對比", \.contrast), ("飽和度", \.saturation), ("色溫", \.warmth)]
}

private let presets = ["原始", "鮮豔", "黑白", "復古", "冷調", "暖調", "褪色"]
private let ratios: [(String, Double?)] = [("自由", nil), ("原始", -1), ("1:1", 1), ("4:3", 4.0 / 3), ("3:4", 3.0 / 4), ("16:9", 16.0 / 9)]
// The save renders off the main actor; CIContext is Sendable.
nonisolated private let ciContext = CIContext()

/** The edit as a recipe, applied the same way to the preview and to the saved copy. */
struct Edit: Equatable {
    var turns = 0          // quarter turns to the left
    var flipped = false
    var adjust = Adjust()
    var preset = 0
    /** In the turned photo, 0…1 with the origin top-left. */
    var crop = CGRect(x: 0, y: 0, width: 1, height: 1)

    var isEmpty: Bool { self == Edit() }

    /** Turned and flipped, at the origin. */
    func oriented(_ img: CIImage) -> CIImage {
        var out = flipped ? img.oriented(.upMirrored) : img
        for _ in 0..<(turns % 4) { out = out.oriented(.left) }
        return out.transformed(by: CGAffineTransform(translationX: -out.extent.minX, y: -out.extent.minY))
    }

    func colored(_ img: CIImage) -> CIImage {
        var out = img
        let a = adjust
        if a.brightness != 0 || a.contrast != 0 || a.saturation != 0 {
            let f = CIFilter.colorControls()
            f.inputImage = out
            f.brightness = Float(a.brightness * 0.25)
            f.contrast = Float(1 + a.contrast * 0.5)
            f.saturation = Float(1 + a.saturation)
            out = f.outputImage ?? out
        }
        if a.warmth != 0 { out = warm(out, a.warmth * 2000) }
        switch presets[preset] {
        case "鮮豔": let f = CIFilter.colorControls(); f.inputImage = out; f.saturation = 1.45; f.contrast = 1.05; out = f.outputImage ?? out
        case "黑白": let f = CIFilter.photoEffectMono(); f.inputImage = out; out = f.outputImage ?? out
        case "復古": let f = CIFilter.sepiaTone(); f.inputImage = out; f.intensity = 0.7; out = f.outputImage ?? out
        case "冷調": out = warm(out, -1600)
        case "暖調": out = warm(out, 1600)
        case "褪色": let f = CIFilter.photoEffectFade(); f.inputImage = out; out = f.outputImage ?? out
        default: break
        }
        return out.cropped(to: img.extent)
    }

    /** Positive shifts towards amber, negative towards blue. */
    private func warm(_ img: CIImage, _ by: Double) -> CIImage {
        let f = CIFilter.temperatureAndTint()
        f.inputImage = img
        f.neutral = CIVector(x: 6500 + by, y: 0)
        f.targetNeutral = CIVector(x: 6500, y: 0)
        return f.outputImage ?? img
    }

    func cropped(_ img: CIImage) -> CIImage {
        let e = img.extent
        // Core Image counts y from the bottom.
        let r = CGRect(x: e.minX + crop.minX * e.width, y: e.minY + (1 - crop.maxY) * e.height, width: crop.width * e.width, height: crop.height * e.height).integral
        return img.cropped(to: r).transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
    }

    func render(_ img: CIImage, cropping: Bool = true) -> CIImage {
        let o = colored(oriented(img))
        return cropping ? cropped(o) : o
    }
}

/**
 * Crop (free or a fixed ratio), turn, flip, four sliders and a few looks; saved as a new JPEG beside the original,
 * which is never touched. The copy keeps the capture date and place.
 */
struct EditorScreen: View {
    let asset: Asset
    @Environment(\.dismiss) private var dismiss
    @State private var source: URL?
    @State private var full: CIImage?
    @State private var small: CIImage?
    @State private var preview: CGImage?
    @State private var looks: [CGImage] = []
    @State private var edit = Edit()
    @State private var tab = 0
    @State private var tool = 0
    @State private var ratio = 0
    @State private var saving = false
    @State private var leaving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ZStack {
                    if let preview {
                        if tab == 0, let small {
                            CropView(image: preview, crop: $edit.crop, aspect: aspect(small), ratio: ratioValue(small))
                        } else {
                            Image(decorative: preview, scale: 1).resizable().aspectRatio(contentMode: .fit)
                        }
                    } else if let error {
                        ContentUnavailableView("無法開啟這張相片", systemImage: "exclamationmark.triangle", description: Text(error))
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(16)

                controls.frame(height: 110)
                Picker("工具", selection: $tab) {
                    Text("裁切").tag(0); Text("調整").tag(1); Text("濾鏡").tag(2)
                }
                .pickerStyle(.segmented).labelsHidden()
                .padding(.horizontal, 16).padding(.bottom, 12)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("編輯")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { if edit.isEmpty { dismiss() } else { leaving = true } } label: { Image(systemName: "xmark") }.accessibilityLabel("取消")
                }
                if !edit.isEmpty {
                    ToolbarItem(placement: .principal) { Button("重設") { edit = Edit(); ratio = 0 } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "正在儲存…" : "儲存副本") { Task { await save() } }
                        .disabled(full == nil || saving || edit.isEmpty)
                }
            }
            .confirmationDialog("要捨棄編輯內容嗎？", isPresented: $leaving, titleVisibility: .visible) {
                Button("捨棄", role: .destructive) { dismiss() }
                Button("繼續編輯", role: .cancel) {}
            } message: { Text("尚未儲存的變更將會遺失。") }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(!edit.isEmpty)
        .task { await open() }
        .onChange(of: edit) { refresh() }
        .onChange(of: tab) { refresh() }
    }

    @ViewBuilder private var controls: some View {
        switch tab {
        case 0:
            VStack(spacing: 14) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(ratios.indices, id: \.self) { i in
                            chip(ratios[i].0, on: ratio == i) { ratio = i; applyRatio() }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                HStack(spacing: 36) {
                    Button { edit.turns = (edit.turns + 1) % 4; edit.crop = CGRect(x: 0, y: 0, width: 1, height: 1); applyRatio() } label: { Image(systemName: "rotate.left") }
                        .accessibilityLabel("向左旋轉")
                    Button { edit.flipped.toggle(); edit.crop = CGRect(x: 1 - edit.crop.maxX, y: edit.crop.minY, width: edit.crop.width, height: edit.crop.height) } label: { Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right") }
                        .accessibilityLabel("水平翻轉")
                }
                .font(.title2).foregroundStyle(.white).buttonStyle(.plain)
            }
        case 1:
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    ForEach(Adjust.tools.indices, id: \.self) { i in
                        let v = edit.adjust[keyPath: Adjust.tools[i].1]
                        chip(Adjust.tools[i].0 + (v == 0 ? "" : " \(Int((v * 100).rounded()))"), on: tool == i) { tool = i }
                    }
                }
                HStack {
                    Slider(value: $edit.adjust[dynamicMember: Adjust.tools[tool].1], in: -1...1)
                    Text(String(format: "%+d", Int((edit.adjust[keyPath: Adjust.tools[tool].1] * 100).rounded())))
                        .monospacedDigit().foregroundStyle(.white).frame(width: 48, alignment: .trailing)
                }
                .padding(.horizontal, 20)
            }
        default:
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(presets.indices, id: \.self) { i in
                        Button { edit.preset = i } label: {
                            VStack(spacing: 4) {
                                Group {
                                    if let img = looks[safe: i] { Image(decorative: img, scale: 1).resizable().aspectRatio(contentMode: .fill) }
                                    else { Color.placeholder }
                                }
                                .frame(width: 64, height: 64).clipShape(.rect(cornerRadius: 10))
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.accent, lineWidth: edit.preset == i ? 3 : 0))
                                Text(presets[i]).font(.caption).foregroundStyle(edit.preset == i ? Color.accent : .white)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(edit.preset == i ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func chip(_ label: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(label).font(.subheadline) }
            .buttonStyle(.bordered).buttonBorderShape(.capsule)
            .tint(on ? Color.accent : .white)
            .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func aspect(_ img: CIImage) -> Double {
        let e = edit.oriented(img).extent
        return e.width / max(e.height, 1)
    }

    /** The chosen ratio as width / height, or nil for free cropping. */
    private func ratioValue(_ img: CIImage) -> Double? {
        guard let r = ratios[ratio].1 else { return nil }
        return r < 0 ? aspect(img) : r
    }

    /** The largest centred crop with the chosen ratio. */
    private func applyRatio() {
        guard let small, let r = ratioValue(small) else { return }
        let a = aspect(small)
        var w = 1.0, h = a / r
        if h > 1 { w = r / a; h = 1 }
        edit.crop = CGRect(x: (1 - w) / 2, y: (1 - h) / 2, width: w, height: h)
    }

    private func open() async {
        do {
            guard let url = Api.originalURL(asset.id) else { return }
            let file = try await Api.download(url, name: asset.name)
            guard let img = CIImage(contentsOf: file, options: [.applyOrientationProperty: true]) else { throw ApiError(message: "不支援這種相片格式。") }
            source = file; full = img
            let scale = min(1, 1600 / max(img.extent.width, img.extent.height))
            small = img.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            refresh()
            let thumbScale = min(1, 160 / max(img.extent.width, img.extent.height))
            let thumb = img.transformed(by: CGAffineTransform(scaleX: thumbScale, y: thumbScale))
            looks = presets.indices.compactMap { i in
                var e = Edit(); e.preset = i
                let out = e.render(thumb)
                return ciContext.createCGImage(out, from: out.extent)
            }
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }

    private func refresh() {
        guard let small else { return }
        // While cropping the whole photo shows, with the frame on top.
        let out = edit.render(small, cropping: tab != 0)
        preview = ciContext.createCGImage(out, from: out.extent)
    }

    private func save() async {
        guard let full, let source else { return }
        saving = true; defer { saving = false }
        await attempt {
            let file = try await Self.writeJPEG(edit.render(full), metadataFrom: source, taken: asset.date)
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            let stem = (asset.name as NSString).deletingPathExtension
            for n in 1...50 {
                let name = n == 1 ? "\(stem)-edited.jpg" : "\(stem)-edited-\(n).jpg"
                let path = asset.folder.isEmpty ? name : "\(asset.folder)/\(name)"
                if try await Api.upload(asset.libraryId, path, file: file) {
                    Toast.shared.show("已另存為 \(name)")
                    dismiss()
                    // The NAS indexes the new file in a moment.
                    Task { try? await Task.sleep(for: .seconds(2)); await Home.shared.feed.reload() }
                    return
                }
            }
            throw ApiError(message: "無法儲存副本，因為這個資料夾已有太多編輯副本。請刪除或搬移一些副本後再試一次。")
        }
    }

    /** A JPEG of [img] with the original's EXIF and GPS (upright), dated [taken] on disk so the upload keeps it. */
    @concurrent nonisolated private static func writeJPEG(_ img: CIImage, metadataFrom src: URL, taken: Date?) async throws -> URL {
        guard let cg = ciContext.createCGImage(img, from: img.extent) else { throw ApiError(message: "無法產生編輯後的相片。請再試一次。") }
        let dir = FileManager.default.temporaryDirectory.appending(path: "edit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appending(path: "edited.jpg")
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { throw ApiError(message: "無法產生編輯後的相片。請再試一次。") }
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.92, kCGImagePropertyOrientation: 1]
        if let s = CGImageSourceCreateWithURL(src as CFURL, nil), let meta = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any] {
            for k in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary] { if let v = meta[k] { props[k] = v } }
            if var tiff = meta[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff[kCGImagePropertyTIFFOrientation] = 1 // the pixels are upright now
                tiff[kCGImagePropertyTIFFSoftware] = "Neko Cloud"
                props[kCGImagePropertyTIFFDictionary] = tiff
            }
        }
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ApiError(message: "無法產生編輯後的相片。請再試一次。") }
        if let taken { try FileManager.default.setAttributes([.modificationDate: taken], ofItemAtPath: out.path) }
        return out
    }
}

/** The whole photo with a crop frame: drag a corner to resize (keeping the ratio if one is set), drag inside to move. */
private struct CropView: View {
    let image: CGImage
    @Binding var crop: CGRect
    let aspect: Double
    let ratio: Double?
    @State private var start: CGRect?

    var body: some View {
        GeometryReader { g in
            let fit = min(g.size.width / aspect, g.size.height)
            let size = CGSize(width: fit * aspect, height: fit)
            let origin = CGPoint(x: (g.size.width - size.width) / 2, y: (g.size.height - size.height) / 2)
            let r = CGRect(x: origin.x + crop.minX * size.width, y: origin.y + crop.minY * size.height, width: crop.width * size.width, height: crop.height * size.height)
            ZStack(alignment: .topLeading) {
                Image(decorative: image, scale: 1).resizable().frame(width: size.width, height: size.height).offset(x: origin.x, y: origin.y)
                // Dim what will be cut away.
                Path { p in p.addRect(CGRect(origin: origin, size: size)); p.addRect(r) }
                    .fill(.black.opacity(0.55), style: FillStyle(eoFill: true))
                    .allowsHitTesting(false)
                Rectangle().stroke(.white, lineWidth: 1.5)
                    .frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
                    .contentShape(.rect)
                    .gesture(DragGesture().onChanged { v in
                        let s = start ?? crop; start = s
                        crop.origin = CGPoint(x: min(max(s.minX + v.translation.width / size.width, 0), 1 - s.width),
                                              y: min(max(s.minY + v.translation.height / size.height, 0), 1 - s.height))
                    }.onEnded { _ in start = nil })
                ForEach(0..<4, id: \.self) { corner in
                    let p = CGPoint(x: corner % 2 == 0 ? r.minX : r.maxX, y: corner < 2 ? r.minY : r.maxY)
                    Circle().fill(.white).frame(width: 22, height: 22).padding(11).contentShape(.circle)
                        .offset(x: p.x - 22, y: p.y - 22)
                        .gesture(DragGesture().onChanged { v in
                            let s = start ?? crop; start = s
                            crop = resize(s, corner, CGSize(width: v.translation.width / size.width, height: v.translation.height / size.height))
                        }.onEnded { _ in start = nil })
                        .accessibilityHidden(true)
                }
            }
        }
    }

    /** Moves one corner; the opposite one stays put. */
    private func resize(_ s: CGRect, _ corner: Int, _ d: CGSize) -> CGRect {
        let left = corner % 2 == 0, top = corner < 2
        let fx = left ? s.maxX : s.minX, fy = top ? s.maxY : s.minY
        var x = min(max((left ? s.minX : s.maxX) + d.width, 0), 1)
        var y = min(max((top ? s.minY : s.maxY) + d.height, 0), 1)
        var w = max(abs(x - fx), 0.08), h = max(abs(y - fy), 0.08)
        if let ratio {
            // Normalised height for this width at the ratio, shrunk to fit inside the photo.
            h = w * aspect / ratio
            let maxH = top ? fy : 1 - fy, maxW = left ? fx : 1 - fx
            if h > maxH { h = maxH; w = h * ratio / aspect }
            if w > maxW { w = maxW; h = w * aspect / ratio }
        }
        x = left ? fx - w : fx
        y = top ? fy - h : fy
        return CGRect(x: x, y: y, width: w, height: h)
    }
}

extension View {
    func editorCover(_ asset: Binding<Asset?>) -> some View {
        #if os(iOS)
        fullScreenCover(item: asset) { EditorScreen(asset: $0) }
        #else
        sheet(item: asset) { EditorScreen(asset: $0).frame(minWidth: 900, minHeight: 700) }
        #endif
    }
}
