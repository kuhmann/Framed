import CoreImage
import SwiftUI
import UIKit

struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

@MainActor
final class LabModel: ObservableObject {
    enum SaveState: Equatable {
        case idle
        case working
        case saved
        case failed(String)
    }

    @Published var stock: FilmStock = FilmStock.all[1]
    @Published var strength: Double = 1
    @Published var adjustments = Adjustments()
    @Published var border: Border = .white
    @Published var dateStamp = false
    @Published var useSuggestedCrop: Bool
    @Published var shareItem: ShareItem?
    @Published private(set) var preview: CGImage?
    @Published private(set) var original: CGImage?
    @Published private(set) var thumbnails: [String: CGImage] = [:]
    @Published private(set) var saveState: SaveState = .idle

    let source: LabSource
    private let previewBase: CIImage
    private var renderTask: Task<Void, Never>?
    private var preparedCrop: CGRect??

    init(source: LabSource) {
        self.source = source
        self.previewBase = Developer.downscaled(source.image, longEdge: 1600)
        self.useSuggestedCrop = source.suggestedCrop != nil
    }

    var hasSuggestedCrop: Bool { source.suggestedCrop != nil }

    var settings: DevelopSettings {
        DevelopSettings(stock: stock, strength: strength, adjustments: adjustments, border: border,
                        dateStamp: dateStamp, date: source.date,
                        crop: (useSuggestedCrop ? source.suggestedCrop : nil) ?? source.crop)
    }

    var failureMessage: String? {
        if case .failed(let message) = saveState { return message }
        return nil
    }

    /// Called whenever any setting changes, and once on appear.
    func update() {
        let current = settings
        if saveState != .working { saveState = .idle }
        render(current)
        let cropChanged: Bool
        if let prepared = preparedCrop { cropChanged = prepared != current.crop } else { cropChanged = true }
        if cropChanged {
            preparedCrop = .some(current.crop)
            prepareStrip(crop: current.crop)
        }
    }

    /// Renders the original (for compare) and a small preview of every look.
    private func prepareStrip(crop: CGRect?) {
        let base = previewBase
        Task.detached(priority: .userInitiated) { [weak self] in
            let original = Developer.cgImage(Developer.develop(base, DevelopSettings(stock: .plain, crop: crop)))
            await self?.setOriginal(original)

            let small = Developer.downscaled(base, longEdge: 260)
            var thumbs: [String: CGImage] = [:]
            for stock in FilmStock.all {
                thumbs[stock.id] = Developer.cgImage(Developer.develop(small, DevelopSettings(stock: stock, crop: crop)))
            }
            await self?.setThumbnails(thumbs)
        }
    }

    private func render(_ settings: DevelopSettings) {
        renderTask?.cancel()
        let base = previewBase
        renderTask = Task.detached(priority: .userInitiated) { [weak self] in
            let image = Developer.cgImage(Developer.develop(base, settings))
            guard !Task.isCancelled else { return }
            await self?.setPreview(image)
        }
    }

    func save() {
        guard saveState != .working else { return }
        saveState = .working
        let full = source.image
        let settings = self.settings
        Task.detached(priority: .userInitiated) { [weak self] in
            let result: SaveState
            do {
                try await Developer.saveToPhotos(Developer.develop(full, settings))
                result = .saved
            } catch {
                result = .failed(error.localizedDescription)
            }
            await self?.setSaveState(result)
        }
    }

    func share() {
        guard saveState != .working else { return }
        saveState = .working
        let full = source.image
        let settings = self.settings
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let url = try Developer.exportFile(Developer.develop(full, settings))
                await self?.setShare(url)
            } catch {
                await self?.setSaveState(.failed(error.localizedDescription))
            }
        }
    }

    private func setOriginal(_ image: CGImage?) { original = image }
    private func setThumbnails(_ images: [String: CGImage]) { thumbnails = images }
    private func setPreview(_ image: CGImage?) { preview = image }
    private func setSaveState(_ state: SaveState) { saveState = state }
    private func setShare(_ url: URL) {
        saveState = .idle
        shareItem = ShareItem(url: url)
    }
}

struct LabView: View {
    enum Panel: String, CaseIterable, Identifiable {
        case looks = "Looks"
        case adjust = "Adjust"
        case effects = "Effects"
        case frames = "Frames"
        var id: String { rawValue }
    }

    @StateObject private var model: LabModel
    @State private var panel: Panel = .looks
    @State private var adjustTool: Adjustments.Tool = .exposure
    @State private var effectTool: Adjustments.Tool = .grain
    @State private var showStrength = false
    @State private var showOriginal = false
    @State private var confirmDiscard = false
    private let close: () -> Void

    init(source: LabSource, close: @escaping () -> Void) {
        _model = StateObject(wrappedValue: LabModel(source: source))
        self.close = close
    }

    var body: some View {
        VStack(spacing: 0) {
            photo
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 24)
                .padding(.top, 12)
            tabs
                .padding(.top, 16)
            Group {
                switch panel {
                case .looks: looksPanel
                case .adjust: toolPanel(group: .adjust, selection: $adjustTool)
                case .effects: toolPanel(group: .effects, selection: $effectTool)
                case .frames: framesPanel
                }
            }
            .frame(height: 150)
            .padding(.top, 14)
            bottomBar
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
        }
        .background(Theme.background.ignoresSafeArea())
        .foregroundStyle(Theme.paper)
        .onAppear { model.update() }
        .onChange(of: model.settings) { _, _ in model.update() }
        .sheet(item: $model.shareItem) { item in
            ShareSheet(url: item.url)
        }
        .confirmationDialog("Discard this shot?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard shot", role: .destructive, action: close)
            Button("Keep editing", role: .cancel) {}
        } message: {
            Text("It hasn't been saved to Photos yet.")
        }
    }

    // MARK: Photo

    private var photo: some View {
        ZStack {
            if let image = showOriginal ? model.original : model.preview {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
            } else {
                ProgressView().tint(Theme.mist)
            }
        }
        .overlay(alignment: .top) {
            if showOriginal {
                Text("Original")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.black.opacity(0.6)))
                    .padding(10)
            }
        }
        .overlay(alignment: .bottom) {
            if let message = model.failureMessage {
                Text(message)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.raised))
                    .padding(12)
            }
        }
        .contentShape(Rectangle())
        .onLongPressGesture(minimumDuration: 0.05, maximumDistance: 60, perform: {}, onPressingChanged: { pressing in
            showOriginal = pressing
        })
        .accessibilityHint("Touch and hold to compare with the original")
    }

    // MARK: Tabs

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(Panel.allCases) { item in
                let selected = item == panel
                Button { panel = item } label: {
                    Text(item.rawValue)
                        .font(.system(size: 15, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Theme.paper : Theme.mist)
                        .padding(.horizontal, 16)
                        .frame(height: 34)
                        .background(Capsule().fill(selected ? Color(white: 0.26) : Color.clear))
                        .overlay(alignment: .topTrailing) {
                            if isChanged(item) {
                                Circle().fill(Theme.accent).frame(width: 5, height: 5).offset(x: -6, y: 6)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(Theme.raised))
    }

    private func isChanged(_ item: Panel) -> Bool {
        switch item {
        case .looks: return false
        case .adjust: return model.adjustments.isChanged(in: .adjust)
        case .effects: return model.adjustments.isChanged(in: .effects)
        case .frames: return model.border != .none || model.dateStamp
        }
    }

    // MARK: Looks

    private var looksPanel: some View {
        VStack(spacing: 10) {
            if showStrength && model.stock != FilmStock.plain {
                slider(value: $model.strength, range: 0...1,
                       readout: "\(Int((model.strength * 100).rounded()))")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(FilmStock.all) { stock in
                        let selected = stock == model.stock
                        Button {
                            if selected {
                                withAnimation(.easeOut(duration: 0.2)) { showStrength.toggle() }
                            } else {
                                model.stock = stock
                                showStrength = false
                            }
                        } label: {
                            VStack(spacing: 8) {
                                thumbnail(for: stock)
                                    .frame(width: 70, height: 90)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    .overlay {
                                        if selected && stock != FilmStock.plain {
                                            Image(systemName: "slider.horizontal.3")
                                                .font(.system(size: 18, weight: .medium))
                                                .shadow(color: .black.opacity(0.6), radius: 3)
                                        }
                                    }
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .stroke(selected ? Theme.accent : Color.clear, lineWidth: 2)
                                    )
                                Text(stock.name.uppercased())
                                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                    .tracking(0.6)
                                    .foregroundStyle(selected ? Theme.accent : Theme.mist)
                                    .lineLimit(1)
                            }
                            .frame(width: 80)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(stock.name)
                        .accessibilityHint(selected ? "Tap again to set strength" : "")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    @ViewBuilder
    private func thumbnail(for stock: FilmStock) -> some View {
        if let image = model.thumbnails[stock.id] {
            Image(decorative: image, scale: 1)
                .resizable()
                .scaledToFill()
        } else {
            Theme.raised
        }
    }

    // MARK: Adjust and effects

    private func toolPanel(group: Adjustments.Group, selection: Binding<Adjustments.Tool>) -> some View {
        let tool = selection.wrappedValue
        return VStack(spacing: 16) {
            slider(value: Binding(get: { model.adjustments[tool] }, set: { model.adjustments[tool] = $0 }),
                   range: tool.range,
                   readout: tool.range.lowerBound < 0
                    ? String(format: "%+d", Int((model.adjustments[tool] * 100).rounded()))
                    : "\(Int((model.adjustments[tool] * 100).rounded()))")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Adjustments.Tool.tools(in: group)) { item in
                        let selected = item == tool
                        let changed = model.adjustments[item] != 0
                        Button { selection.wrappedValue = item } label: {
                            VStack(spacing: 7) {
                                Image(systemName: item.symbol)
                                    .font(.system(size: 18))
                                    .frame(width: 46, height: 46)
                                    .background(Circle().fill(selected ? Theme.accentFill : Theme.control))
                                    .foregroundStyle(selected || changed ? Theme.accent : Theme.paper)
                                Text(item.rawValue)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(selected ? Theme.accent : Theme.mist)
                                    .lineLimit(1)
                            }
                            .frame(width: 72)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    // MARK: Frames

    private var framesPanel: some View {
        VStack(spacing: 16) {
            HStack(spacing: 14) {
                ForEach(Border.allCases) { border in
                    let selected = border == model.border
                    Button { model.border = border } label: {
                        VStack(spacing: 7) {
                            borderSwatch(border)
                                .frame(width: 48, height: 58)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4)
                                        .stroke(selected ? Theme.accent : Color.white.opacity(0.15), lineWidth: selected ? 2 : 1)
                                )
                            Text(border.rawValue.uppercased())
                                .font(.system(size: 11, weight: .medium))
                                .tracking(0.6)
                                .foregroundStyle(selected ? Theme.accent : Theme.mist)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(border.rawValue) border")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }

            HStack(spacing: 10) {
                toggleChip("Date stamp", systemImage: "calendar", isOn: $model.dateStamp)
                if model.hasSuggestedCrop {
                    toggleChip("Suggested crop", systemImage: "crop", isOn: $model.useSuggestedCrop)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func borderSwatch(_ border: Border) -> some View {
        let backing: Color
        switch border {
        case .none: backing = Theme.raised
        case .white: backing = .white
        case .paper: backing = Color(red: 0.96, green: 0.95, blue: 0.92)
        case .black: backing = Color(white: 0.04)
        }
        let side: CGFloat = border == .none ? 0 : (border == .paper ? 5 : 3)
        let bottom: CGFloat = border == .paper ? 14 : side
        return ZStack {
            RoundedRectangle(cornerRadius: 4).fill(backing)
            RoundedRectangle(cornerRadius: 1)
                .fill(Theme.mist)
                .padding(.top, side)
                .padding(.horizontal, side)
                .padding(.bottom, bottom)
        }
    }

    private func toggleChip(_ title: String, systemImage: String, isOn: Binding<Bool>) -> some View {
        Button { isOn.wrappedValue.toggle() } label: {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(isOn.wrappedValue ? Theme.accent : Theme.paper)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(Capsule().fill(isOn.wrappedValue ? Theme.accentFill : Theme.control))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn.wrappedValue ? .isSelected : [])
    }

    // MARK: Shared

    private func slider(value: Binding<Double>, range: ClosedRange<Double>, readout: String) -> some View {
        HStack(spacing: 14) {
            Slider(value: value, in: range)
                .tint(Theme.accent)
            Text(readout)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(Theme.mist)
                .frame(width: 40, alignment: .trailing)
        }
        .padding(.horizontal, 24)
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            Button {
                if model.source.fromCamera && model.saveState != .saved {
                    confirmDiscard = true
                } else {
                    close()
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(Theme.control))
            }
            .accessibilityLabel(model.source.fromCamera ? "Retake" : "Close")

            Button(action: model.share) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(Theme.control))
            }
            .disabled(model.saveState == .working)
            .accessibilityLabel("Share")

            Spacer()

            Button(action: model.save) {
                HStack(spacing: 7) {
                    switch model.saveState {
                    case .working:
                        ProgressView().tint(Color.black)
                    case .saved:
                        Image(systemName: "checkmark")
                        Text("Saved")
                    default:
                        Image(systemName: "checkmark")
                        Text("Save")
                    }
                }
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.black)
                .padding(.horizontal, 26)
                .frame(height: 48)
                .background(Capsule().fill(model.saveState == .saved ? Theme.paper : Theme.accent))
            }
            .disabled(model.saveState == .working || model.saveState == .saved)
            .accessibilityIdentifier("save")
        }
    }
}

/// The system share sheet for a finished photo.
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
