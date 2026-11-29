import AVFoundation
import PhotosUI
import SwiftUI
import UIKit

struct ViewfinderView: View {
    @ObservedObject var camera: CameraModel
    let openLab: (LabSource) -> Void

    @State private var pickerItem: PhotosPickerItem?
    @State private var showGrid = true
    @State private var showLevel = true
    @State private var showExposure = false
    /// The frame being drawn, normalized. Nil when not drawing.
    @State private var drawing: CGRect?

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, 18)
                .frame(height: 52)
            viewfinder
            guidance
                .frame(height: 44)
            zoomRow
            Spacer(minLength: 6)
            timerButton
            bottomRow
                .padding(.horizontal, 40)
                .padding(.top, 8)
                .padding(.bottom, 12)
        }
        .background(Theme.background.ignoresSafeArea())
        .foregroundStyle(Theme.paper)
        .onChange(of: camera.reading.aligned) { _, aligned in
            if aligned { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        }
        .onChange(of: pickerItem) { _, item in
            importPhoto(item)
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 22) {
            Menu {
                Picker("Aspect ratio", selection: Binding(get: { camera.aspect }, set: { camera.setAspect($0) })) {
                    ForEach(PhotoAspect.allCases) { aspect in
                        Text(aspect.rawValue).tag(aspect)
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "iphone")
                        .font(.system(size: 18, weight: .light))
                    Text(camera.aspect.rawValue)
                        .font(.system(size: 15, weight: .semibold))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.mist)
                }
                .foregroundStyle(Theme.paper)
            }
            .accessibilityLabel("Aspect ratio \(camera.aspect.rawValue)")

            Spacer()

            Button(action: camera.cycleFlash) {
                Image(systemName: flashSymbol)
                    .foregroundStyle(camera.flashMode == .off ? Theme.paper : Theme.accent)
            }
            .accessibilityLabel(flashLabel)

            Button { withAnimation(.easeOut(duration: 0.2)) { showExposure.toggle() } } label: {
                HStack(spacing: 4) {
                    Image(systemName: "camera.aperture")
                    Image(systemName: showExposure ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.mist)
                }
                .foregroundStyle(showExposure || camera.exposureBias != 0 ? Theme.accent : Theme.paper)
            }
            .accessibilityLabel(showExposure ? "Hide exposure" : "Show exposure")

            Menu {
                Toggle("Grid", isOn: $showGrid)
                Toggle("Level", isOn: $showLevel)
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 28, height: 28)
                    .foregroundStyle(Theme.paper)
            }
            .accessibilityLabel("More options")
        }
        .font(.system(size: 19))
    }

    private var flashSymbol: String {
        switch camera.flashMode {
        case .auto: return "bolt.badge.automatic"
        case .on: return "bolt.fill"
        default: return "bolt.slash"
        }
    }

    private var flashLabel: String {
        switch camera.flashMode {
        case .auto: return "Flash auto"
        case .on: return "Flash on"
        default: return "Flash off"
        }
    }

    // MARK: Viewfinder

    private var viewfinder: some View {
        GeometryReader { geo in
            let mapping = FillMapping(view: geo.size, frame: camera.frameSize)
            let home = camera.aspect.home
            let homeRect = mapping.rect(home)
            ZStack {
                preview(size: geo.size)
                if camera.status == .running {
                    AspectMask(home: homeRect, size: geo.size)
                    if showGrid { ThirdsGrid(area: homeRect) }
                    if showLevel { HorizonGuide() }
                    CompositionOverlay(reading: camera.reading, mapping: mapping, home: homeRect)
                    if let drawing = drawing {
                        let rect = mapping.rect(drawing)
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Theme.accent, lineWidth: 3)
                            .frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX, y: rect.midY)
                    }
                    if !camera.exposureReadout.isEmpty {
                        Text(camera.exposureReadout)
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(Color.white.opacity(0.75))
                            .shadow(color: .black.opacity(0.5), radius: 2)
                            .position(x: geo.size.width / 2, y: homeRect.minY + 18)
                    }
                    if let countdown = camera.countdown {
                        Text("\(countdown)")
                            .font(.system(size: 96, weight: .thin).monospacedDigit())
                            .foregroundStyle(Color.white)
                            .shadow(color: .black.opacity(0.4), radius: 8)
                            .contentTransition(.numericText())
                    }
                    if showExposure {
                        VStack {
                            Spacer()
                            exposurePanel
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                } else {
                    statusMessage
                }
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("viewfinder")
            .gesture(drawGesture(mapping: mapping, home: home))
            .onTapGesture(coordinateSpace: .local) { location in
                guard camera.status == .running else { return }
                let point = mapping.normalized(location)
                guard (0...1).contains(point.x), (0...1).contains(point.y) else { return }
                camera.select(at: point)
            }
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .clipped()
    }

    @ViewBuilder
    private func preview(size: CGSize) -> some View {
        #if DEBUG
        if let frame = camera.demoFrame {
            Image(decorative: frame, scale: 1)
                .resizable()
                .scaledToFill()
                .frame(width: size.width, height: size.height)
                .clipped()
        } else {
            CameraPreview(session: camera.session, isRunning: camera.status == .running)
        }
        #else
        CameraPreview(session: camera.session, isRunning: camera.status == .running)
        #endif
    }

    /// Drag across the viewfinder to draw your own frame at the current aspect ratio.
    private func drawGesture(mapping: FillMapping, home: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 16, coordinateSpace: .local)
            .onChanged { value in
                guard camera.status == .running, !showExposure else { return }
                let start = mapping.normalized(value.startLocation)
                let end = mapping.normalized(value.location)
                let shape = home.height / home.width
                let width = max(abs(end.x - start.x), abs(end.y - start.y) / shape)
                let height = width * shape
                drawing = CGRect(x: end.x < start.x ? start.x - width : start.x,
                                 y: end.y < start.y ? start.y - height : start.y,
                                 width: width, height: height)
            }
            .onEnded { _ in
                if let frame = drawing, frame.width >= 0.15 * home.width {
                    camera.useFrame(frame)
                }
                drawing = nil
            }
    }

    private var exposurePanel: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Text("EV")
                    .foregroundStyle(Theme.mist)
                Text(String(format: "%+.1f", camera.exposureBias))
                    .foregroundStyle(Theme.accent)
            }
            .font(.system(size: 14, weight: .semibold).monospacedDigit())
            RulerSlider(value: Binding(get: { camera.exposureBias }, set: { camera.setExposureBias($0) }),
                        range: camera.exposureRange, step: 0.1)
                .padding(.horizontal, 16)
        }
        .padding(.top, 14)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
        .background(
            LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .top, endPoint: .bottom)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Exposure compensation")
        .accessibilityValue(String(format: "%+.1f", camera.exposureBias))
        .accessibilityAdjustableAction { direction in
            let delta: Float = direction == .increment ? 0.1 : -0.1
            camera.setExposureBias(min(camera.exposureRange.upperBound,
                                       max(camera.exposureRange.lowerBound, camera.exposureBias + delta)))
        }
    }

    @ViewBuilder
    private var statusMessage: some View {
        VStack(spacing: 14) {
            switch camera.status {
            case .unauthorized:
                Text("Halfstop needs the camera to frame your shots.")
                    .multilineTextAlignment(.center)
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.bordered)
                .tint(Theme.accent)
            case .unavailable:
                Text("No camera found. You can still edit photos from your library or try the sample.")
                    .multilineTextAlignment(.center)
                Button("Edit the sample") {
                    if let sample = LabSource.sample() { openLab(sample) }
                }
                .buttonStyle(.bordered)
                .tint(Theme.accent)
            default:
                ProgressView().tint(Theme.mist)
            }
        }
        .font(.callout)
        .foregroundStyle(Theme.paper)
        .padding(32)
    }

    // MARK: Below the viewfinder

    private var guidance: some View {
        let active = camera.reading.frame != nil
        return Text(camera.reading.instruction)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(active ? Theme.accent : Theme.mist)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .padding(.horizontal, 24)
            // No cross-fade: two instructions fading over each other read as garbled text.
            .accessibilityAddTraits(.updatesFrequently)
            .accessibilityIdentifier("guidance")
    }

    private var zoomRow: some View {
        HStack(spacing: 8) {
            ForEach(camera.lenses) { lens in
                let showsLiveZoom = camera.activeLens == nil && isNearest(lens)
                let active = lens == camera.activeLens || showsLiveZoom
                Button { camera.choose(lens) } label: {
                    Text(showsLiveZoom ? camera.zoomText : lens.label.replacingOccurrences(of: "0.5", with: ".5"))
                        .font(.system(size: 14, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? Theme.accent : Theme.mist)
                        .frame(width: 46, height: 46)
                        .background(Circle().fill(active ? Theme.accentFill : Theme.control))
                }
                .accessibilityLabel("Lens \(lens.label)")
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .frame(height: 46)
    }

    /// When zoom sits between lenses, the closest lens button shows the live zoom.
    private func isNearest(_ lens: CameraModel.Lens) -> Bool {
        let current = Double(camera.zoomText.dropLast()) ?? 1
        let labels = camera.lenses.map { Double($0.label.dropLast()) ?? 1 }
        guard let nearest = labels.enumerated().min(by: { abs($0.element - current) < abs($1.element - current) }) else { return false }
        return camera.lenses[nearest.offset] == lens
    }

    private var timerButton: some View {
        Button(action: camera.cycleTimer) {
            HStack(spacing: 4) {
                Image(systemName: "timer")
                if camera.timerSeconds > 0 {
                    Text("\(camera.timerSeconds)s")
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                }
            }
            .font(.system(size: 17))
            .foregroundStyle(camera.timerSeconds > 0 ? Theme.accent : Theme.paper)
            .frame(minWidth: 40, minHeight: 40)
        }
        .accessibilityLabel(camera.timerSeconds > 0 ? "Self-timer \(camera.timerSeconds) seconds" : "Self-timer off")
    }

    private var bottomRow: some View {
        HStack {
            PhotosPicker(selection: $pickerItem, matching: .images) {
                Group {
                    if let shot = camera.lastShot {
                        Image(decorative: shot, scale: 1)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Image(systemName: "photo")
                            .font(.system(size: 18))
                            .foregroundStyle(Theme.paper)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Theme.control)
                    }
                }
                .frame(width: 50, height: 50)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.white.opacity(0.25), lineWidth: 1))
            }
            .accessibilityLabel("Edit a photo from your library")

            Spacer()

            Button(action: camera.shutter) {
                ZStack {
                    Circle()
                        .stroke(camera.reading.aligned ? Theme.accent : Color.white, lineWidth: 5)
                        .frame(width: 80, height: 80)
                    Circle()
                        .fill(camera.isCapturing ? Color.white.opacity(0.5) : Color.clear)
                        .frame(width: 64, height: 64)
                }
                .contentShape(Circle())
                .animation(.easeOut(duration: 0.12), value: camera.isCapturing)
                .animation(.easeOut(duration: 0.2), value: camera.reading.aligned)
            }
            .disabled(camera.status != .running)
            .accessibilityLabel(camera.countdown == nil ? "Take photo" : "Cancel timer")

            Spacer()

            Group {
                if camera.reading.frame != nil {
                    Button(action: camera.clearFrame) {
                        Image(systemName: "xmark")
                            .font(.system(size: 19, weight: .medium))
                            .foregroundStyle(Theme.paper)
                            .frame(width: 60, height: 60)
                            .background(Circle().fill(Theme.control))
                    }
                    .accessibilityLabel("Clear frame")
                } else {
                    Button(action: camera.scout) {
                        ZStack {
                            Circle().fill(Theme.accentFill)
                            if camera.isScouting {
                                ProgressView().tint(Theme.accent)
                            } else {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 22, weight: .medium))
                                    .foregroundStyle(Theme.accent)
                            }
                        }
                        .frame(width: 60, height: 60)
                    }
                    .disabled(camera.status != .running || camera.isScouting)
                    .accessibilityLabel("Find a frame")
                }
            }
            .animation(.easeOut(duration: 0.2), value: camera.reading.frame == nil)
        }
    }

    private func importPhoto(_ item: PhotosPickerItem?) {
        guard let item = item else { return }
        Task {
            let data = try? await item.loadTransferable(type: Data.self)
            pickerItem = nil
            if let data = data, let source = LabSource(data: data, fromCamera: false) {
                openLab(source)
            }
        }
    }
}

// MARK: Overlays

/// Blacks out the parts of the sensor that fall outside the chosen aspect ratio.
struct AspectMask: View {
    let home: CGRect
    let size: CGSize

    var body: some View {
        Path { path in
            path.addRect(CGRect(origin: .zero, size: size))
            path.addRect(home)
        }
        .fill(Color.black.opacity(0.85), style: FillStyle(eoFill: true))
        .allowsHitTesting(false)
    }
}

struct ThirdsGrid: View {
    let area: CGRect

    var body: some View {
        Path { path in
            for i in 1...2 {
                let x = area.minX + area.width * CGFloat(i) / 3
                path.move(to: CGPoint(x: x, y: area.minY))
                path.addLine(to: CGPoint(x: x, y: area.maxY))
                let y = area.minY + area.height * CGFloat(i) / 3
                path.move(to: CGPoint(x: area.minX, y: y))
                path.addLine(to: CGPoint(x: area.maxX, y: y))
            }
        }
        .stroke(Color.white.opacity(0.35), lineWidth: 0.6)
        .allowsHitTesting(false)
    }
}

/// The suggested frame as a rounded yellow outline, with a dot at its center and a dashed line
/// to a crosshair at the center of the photo. Moving the phone the way the guidance says brings
/// the dot onto the crosshair. Once lined up, the outline settles on the photo's edges and glows.
struct CompositionOverlay: View {
    let reading: CompositionCoach.Reading
    let mapping: FillMapping
    let home: CGRect

    var body: some View {
        ZStack {
            if let frame = reading.frame {
                let rect = reading.aligned ? home.insetBy(dx: 10, dy: 10) : mapping.rect(frame)
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(reading.aligned ? Theme.accent : Theme.accentPale, lineWidth: 3)
                    .shadow(color: reading.aligned ? Theme.accent.opacity(0.8) : .clear, radius: 8)
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                if !reading.aligned {
                    let from = CGPoint(x: rect.midX, y: rect.midY)
                    let to = CGPoint(x: home.midX, y: home.midY)
                    Path { path in
                        path.move(to: from)
                        path.addLine(to: to)
                    }
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [5, 6]))
                    Circle()
                        .fill(Theme.accent)
                        .frame(width: 10, height: 10)
                        .position(from)
                    Crosshair()
                        .stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .frame(width: 22, height: 22)
                        .position(to)
                }
            }
        }
        .animation(.easeOut(duration: 0.25), value: reading.aligned)
        // While the view zooms the frame's position is stale, so fade it out instead of letting it jump.
        .opacity(reading.zooming ? 0 : 1)
        .animation(.easeOut(duration: 0.15), value: reading.zooming)
        .allowsHitTesting(false)
    }
}

struct Crosshair: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

/// A short line through the center that stays parallel to the real horizon and turns yellow
/// when the phone is level. It owns its motion updates so they do not redraw the viewfinder.
struct HorizonGuide: View {
    @StateObject private var level = LevelMeter()

    var body: some View {
        GeometryReader { geo in
            Capsule()
                .fill(level.isLevel ? Theme.accent : Color.white.opacity(0.7))
                .frame(width: geo.size.width * 0.4, height: 2)
                .rotationEffect(.radians(level.isLevel ? 0 : -level.roll))
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
                .opacity(level.isUpright ? 1 : 0)
        }
        .allowsHitTesting(false)
        .onAppear { level.start() }
        .onDisappear { level.stop() }
        .onChange(of: level.isLevel) { _, isLevel in
            if isLevel && level.isUpright { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        }
    }
}

/// A tick ruler that slides under a fixed center mark, like a camera dial.
struct RulerSlider: View {
    @Binding var value: Float
    let range: ClosedRange<Float>
    let step: Float
    @State private var dragStart: Float?

    private let spacing: CGFloat = 10

    var body: some View {
        Canvas { context, size in
            let mid = size.width / 2
            let steps = Int(((range.upperBound - range.lowerBound) / step).rounded())
            for index in 0...steps {
                let tickValue = range.lowerBound + Float(index) * step
                let x = mid + CGFloat((tickValue - value) / step) * spacing
                guard x >= 0, x <= size.width else { continue }
                let major = index % 10 == 0
                var tick = Path()
                tick.move(to: CGPoint(x: x, y: major ? 4 : 11))
                tick.addLine(to: CGPoint(x: x, y: size.height - 4))
                context.stroke(tick, with: .color(Color.white.opacity(major ? 0.85 : 0.35)), lineWidth: 1)
            }
            var center = Path()
            center.move(to: CGPoint(x: mid, y: 0))
            center.addLine(to: CGPoint(x: mid, y: size.height))
            context.stroke(center, with: .color(Theme.accent), lineWidth: 2)
        }
        .frame(height: 30)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { gesture in
                    if dragStart == nil { dragStart = value }
                    let moved = Float(-gesture.translation.width / spacing) * step
                    let raw = (dragStart ?? value) + moved
                    let snapped = (raw / step).rounded() * step
                    let clamped = min(range.upperBound, max(range.lowerBound, snapped))
                    if clamped != value {
                        value = clamped
                        UISelectionFeedbackGenerator().selectionChanged()
                    }
                }
                .onEnded { _ in dragStart = nil }
        )
    }
}
