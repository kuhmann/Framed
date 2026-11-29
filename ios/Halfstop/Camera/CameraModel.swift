import AVFoundation
import Combine
import CoreImage
import UIKit

enum PhotoAspect: String, CaseIterable, Identifiable {
    case threeFour = "3:4"
    case fourFive = "4:5"
    case square = "1:1"
    case nineSixteen = "9:16"

    var id: String { rawValue }

    /// Width over height of the finished photo.
    var ratio: CGFloat {
        switch self {
        case .threeFour: return 3.0 / 4.0
        case .fourFive: return 4.0 / 5.0
        case .square: return 1
        case .nineSixteen: return 9.0 / 16.0
        }
    }

    /// The part of a 3:4 sensor frame that this aspect keeps, normalized with a top-left origin.
    var home: CGRect {
        let sensor: CGFloat = 3.0 / 4.0
        if ratio >= sensor {
            let height = sensor / ratio
            return CGRect(x: 0, y: (1 - height) / 2, width: 1, height: height)
        }
        let width = ratio / sensor
        return CGRect(x: (1 - width) / 2, y: 0, width: width, height: 1)
    }
}

/// Owns the capture session. Session work runs on `sessionQueue`, frame analysis on
/// `frameQueue`, and every published property is changed on the main queue.
final class CameraModel: NSObject, ObservableObject {
    enum Status: Equatable {
        case idle
        case running
        case unauthorized
        case unavailable
    }

    struct Lens: Identifiable, Hashable {
        let id: Int
        let label: String
        let zoom: CGFloat
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var reading = CompositionCoach.Reading.idle
    /// Size of the upright analysis frames, used to map normalized boxes onto the preview.
    @Published private(set) var frameSize = CGSize(width: 3, height: 4)
    @Published private(set) var lenses: [Lens] = []
    @Published private(set) var zoomText = "1×"
    @Published private(set) var activeLens: Lens?
    @Published private(set) var isCapturing = false
    @Published private(set) var isScouting = false
    @Published private(set) var exposureBias: Float = 0
    @Published private(set) var aspect: PhotoAspect = .threeFour
    @Published var flashMode: AVCaptureDevice.FlashMode = .off
    /// Live shutter speed and ISO, such as "1/125 · ISO 400".
    @Published private(set) var exposureReadout = ""
    /// A small copy of the latest shot, for the button that opens the library.
    @Published private(set) var lastShot: CGImage?
    /// Self-timer length in seconds: 0, 3 or 10.
    @Published private(set) var timerSeconds = 0
    @Published private(set) var countdown: Int?
    #if DEBUG
    /// The latest stand-in frame when running with `-demoCamera`.
    @Published private(set) var demoFrame: CGImage?
    private var demo: DemoFeed?
    #endif

    let exposureRange: ClosedRange<Float> = -2...2

    /// Emits each finished photo, ready for the lab.
    let captures = PassthroughSubject<LabSource, Never>()

    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "halfstop.session")
    private let frameQueue = DispatchQueue(label: "halfstop.frames")
    private let videoOutput = AVCaptureVideoDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private var device: AVCaptureDevice?
    private var mainZoom: CGFloat = 1
    private var isConfigured = false

    // Touched only on frameQueue.
    private let coach = CompositionCoach()
    private var frameCount = 0

    // Guarded by `lock`.
    private let lock = NSLock()
    private var commands: [(command: CompositionCoach.Command, wait: Int)] = []
    private var pendingCrops: (home: CGRect?, suggested: CGRect?) = (nil, nil)

    // MARK: Lifecycle

    func start() {
        #if DEBUG
        if DemoFeed.isRequested {
            startDemo()
            return
        }
        #endif
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            run()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let self = self else { return }
                if granted {
                    self.run()
                } else {
                    DispatchQueue.main.async { self.status = .unauthorized }
                }
            }
        default:
            status = .unauthorized
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            #if DEBUG
            self.demo?.stop()
            #endif
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    #if DEBUG
    /// Runs the viewfinder from a photo instead of the camera, for simulator tests.
    private func startDemo() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if self.demo == nil {
                guard let feed = DemoFeed() else {
                    DispatchQueue.main.async { self.status = .unavailable }
                    return
                }
                self.demo = feed
                self.mainZoom = feed.mainZoom
                feed.setZoom(feed.mainZoom)
                let lensList = [1, 2, 4].enumerated().map { index, zoom in
                    Lens(id: index, label: Self.label(CGFloat(zoom) / feed.mainZoom), zoom: CGFloat(zoom))
                }
                DispatchQueue.main.async {
                    self.lenses = lensList
                    self.activeLens = lensList[1]
                    self.exposureReadout = "1/120 · ISO 100"
                }
            }
            self.demo?.start(on: self.frameQueue) { [weak self] buffer, image in
                guard let self = self else { return }
                self.process(buffer)
                DispatchQueue.main.async { self.demoFrame = image }
            }
            self.publishZoom()
            DispatchQueue.main.async { self.status = .running }
        }
    }
    #endif

    private func run() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if !self.isConfigured { self.configure() }
            guard self.isConfigured else {
                DispatchQueue.main.async { self.status = .unavailable }
                return
            }
            if !self.session.isRunning { self.session.startRunning() }
            DispatchQueue.main.async { self.status = .running }
        }
    }

    private func configure() {
        let preferred: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera
        ]
        guard let camera = preferred.lazy.compactMap({
            AVCaptureDevice.default($0, for: .video, position: .back)
        }).first,
              let input = try? AVCaptureDeviceInput(device: camera) else { return }

        session.beginConfiguration()
        session.sessionPreset = .photo
        guard session.canAddInput(input), session.canAddOutput(photoOutput), session.canAddOutput(videoOutput) else {
            session.commitConfiguration()
            return
        }
        session.addInput(input)
        session.addOutput(photoOutput)
        photoOutput.maxPhotoQualityPrioritization = .quality

        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: frameQueue)
        session.addOutput(videoOutput)

        // The app is portrait only. Rotating the analysis frames upright means Vision,
        // the preview, and the guidance all share one coordinate space.
        for connection in [videoOutput.connection(with: .video), photoOutput.connection(with: .video)] {
            if let connection = connection, connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
        }
        session.commitConfiguration()

        device = camera
        let (lensList, standard, main) = Self.lenses(for: camera)
        mainZoom = main
        setZoom(main, on: camera)
        isConfigured = true
        DispatchQueue.main.async {
            self.lenses = lensList
            self.activeLens = standard
        }
        publishZoom()
    }

    // MARK: Zoom

    func choose(_ lens: Lens) {
        activeLens = lens
        send(.zooming)
        sessionQueue.async { [weak self] in
            guard let self = self, let before = self.currentZoom else { return }
            self.applyZoom(lens.zoom)
            self.publishZoom()
            // Keep any suggested frame: the coach rescales it, or finds a new one for this lens.
            self.send(.lensChanged((self.currentZoom ?? before) / before), afterFrames: 8)
        }
    }

    private func zoom(by factor: CGFloat) {
        sessionQueue.async { [weak self] in
            guard let self = self, let before = self.currentZoom else { return }
            self.applyZoom(before * factor)
            self.publishZoom()
            let actual = (self.currentZoom ?? before) / before
            // A lens switch inside the virtual camera can stall a few frames past the zoom.
            self.send(.zoomed(actual), afterFrames: abs(actual - 1) < 0.01 ? 0 : 8)
        }
    }

    /// The zoom factor right now, from the camera or the stand-in feed. Session queue only.
    private var currentZoom: CGFloat? {
        #if DEBUG
        if let demo = demo { return demo.zoom }
        #endif
        return device?.videoZoomFactor
    }

    /// The widest zoom available. Session queue only.
    private var widestZoom: CGFloat {
        #if DEBUG
        if demo != nil { return 1 }
        #endif
        return device?.minAvailableVideoZoomFactor ?? 1
    }

    private func applyZoom(_ zoom: CGFloat) {
        #if DEBUG
        if let demo = demo {
            demo.setZoom(min(zoom, mainZoom * 6))
            return
        }
        #endif
        if let device = device { setZoom(zoom, on: device) }
    }

    private func setZoom(_ zoom: CGFloat, on device: AVCaptureDevice) {
        guard (try? device.lockForConfiguration()) != nil else { return }
        // Past about 6× the main camera, digital zoom gets too soft to be worth it.
        let ceiling = min(device.maxAvailableVideoZoomFactor, mainZoom * 6)
        device.videoZoomFactor = min(max(zoom, device.minAvailableVideoZoomFactor), ceiling)
        device.unlockForConfiguration()
    }

    private func publishZoom() {
        guard let zoom = currentZoom else { return }
        let text = Self.label(zoom / mainZoom)
        DispatchQueue.main.async {
            self.zoomText = text
            self.activeLens = self.lenses.first(where: { abs($0.zoom - zoom) < 0.05 })
        }
    }

    /// Builds the lens buttons. On multi-camera devices a zoom factor of 1 is the widest
    /// lens, and the first switch-over factor is the main camera.
    private static func lenses(for device: AVCaptureDevice) -> ([Lens], Lens?, CGFloat) {
        let switches = device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) }
        let hasUltraWide = device.deviceType == .builtInTripleCamera || device.deviceType == .builtInDualWideCamera
        let main: CGFloat = hasUltraWide ? (switches.first ?? 2) : 1
        var telephoto: CGFloat?
        if device.deviceType == .builtInTripleCamera, switches.count > 1 { telephoto = switches[1] }
        if device.deviceType == .builtInDualCamera { telephoto = switches.first }

        var zooms: [CGFloat] = []
        if hasUltraWide { zooms.append(1) }
        zooms.append(main)
        if let telephoto = telephoto, telephoto / main > 2.2 { zooms.append(main * 2) }
        zooms.append(telephoto ?? main * 2)

        let usable = zooms.filter { $0 <= device.maxAvailableVideoZoomFactor }
        var seen = Set<String>()
        var result: [Lens] = []
        for zoom in usable {
            let label = Self.label(zoom / main)
            guard seen.insert(label).inserted else { continue }
            result.append(Lens(id: result.count, label: label, zoom: zoom))
        }
        return (result, result.first(where: { $0.zoom == main }), main)
    }

    private static func label(_ relative: CGFloat) -> String {
        let rounded = (relative * 10).rounded() / 10
        if rounded == rounded.rounded() { return "\(Int(rounded))×" }
        return String(format: "%.1f×", Double(rounded))
    }

    // MARK: Framing

    /// Widens to the ultra-wide lens so more of the scene is considered, then scouts.
    func scout() {
        guard status == .running else { return }
        isScouting = true
        sessionQueue.async { [weak self] in
            guard let self = self, let before = self.currentZoom else { return }
            let widest = self.widestZoom
            self.send(.notice("Looking for a frame"))
            if before > widest + 0.01 {
                self.applyZoom(widest)
                self.publishZoom()
                // Your framing now covers widest/before of the wider view.
                self.send(.scout(baseline: widest / before), afterFrames: 8)  // let the wider lens settle
            } else {
                self.send(.scout(baseline: 1), afterFrames: 1)
            }
        }
    }

    func clearFrame() { send(.notice(CompositionCoach.startMessage)) }

    /// Tap: focus and meter there, and build a frame around what was tapped.
    func select(at point: CGPoint) {
        focus(at: point)
        send(.tap(point))
    }

    /// The photographer drew their own frame.
    func useFrame(_ frame: CGRect) {
        focus(at: CGPoint(x: frame.midX, y: frame.midY))
        send(.custom(frame))
    }

    func setAspect(_ newAspect: PhotoAspect) {
        aspect = newAspect
        send(.home(newAspect.home))
    }

    private func focus(at point: CGPoint) {
        sessionQueue.async { [weak self] in
            guard let self = self, let device = self.device,
                  (try? device.lockForConfiguration()) != nil else { return }
            // Device points use the sensor's landscape orientation.
            let devicePoint = CGPoint(x: point.y, y: 1 - point.x)
            if device.isFocusPointOfInterestSupported, device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusPointOfInterest = devicePoint
                device.focusMode = .continuousAutoFocus
            }
            if device.isExposurePointOfInterestSupported, device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposurePointOfInterest = devicePoint
                device.exposureMode = .continuousAutoExposure
            }
            device.unlockForConfiguration()
        }
    }

    func setExposureBias(_ bias: Float) {
        exposureBias = bias
        sessionQueue.async { [weak self] in
            guard let self = self, let device = self.device,
                  (try? device.lockForConfiguration()) != nil else { return }
            let clamped = min(max(bias, device.minExposureTargetBias), device.maxExposureTargetBias)
            device.setExposureTargetBias(clamped, completionHandler: nil)
            device.unlockForConfiguration()
        }
    }

    private func send(_ command: CompositionCoach.Command, afterFrames wait: Int = 0) {
        lock.lock()
        commands.append((command, wait))
        lock.unlock()
    }

    /// Returns the next command whose wait is over. Called once per frame.
    private func takeCommand() -> CompositionCoach.Command? {
        lock.lock()
        defer { lock.unlock() }
        for index in commands.indices { commands[index].wait -= 1 }
        guard let index = commands.firstIndex(where: { $0.wait < 0 }) else { return nil }
        return commands.remove(at: index).command
    }

    // MARK: Capture

    func cycleFlash() {
        switch flashMode {
        case .off: flashMode = .auto
        case .auto: flashMode = .on
        default: flashMode = .off
        }
    }

    func cycleTimer() {
        timerSeconds = timerSeconds == 0 ? 3 : (timerSeconds == 3 ? 10 : 0)
    }

    /// The shutter button: counts down first when the self-timer is on.
    func shutter() {
        guard status == .running, !isCapturing else { return }
        if countdown != nil {
            countdown = nil  // a second press cancels the timer
            return
        }
        guard timerSeconds > 0 else {
            capture()
            return
        }
        countdown = timerSeconds
        tick()
    }

    private func tick() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self = self, let remaining = self.countdown else { return }
            if remaining <= 1 {
                self.countdown = nil
                self.capture()
            } else {
                self.countdown = remaining - 1
                self.tick()
            }
        }
    }

    func capture() {
        guard status == .running, !isCapturing else { return }
        isCapturing = true
        let flash = flashMode
        // The photo keeps the chosen aspect. If a suggested frame is showing but not yet
        // lined up, the lab also offers it as a crop.
        let home = aspect == .threeFour ? nil : aspect.home
        var suggested: CGRect?
        if let frame = reading.frame, !reading.aligned {
            let visible = frame.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            if !visible.isNull, visible.width * visible.height >= frame.width * frame.height * 0.8 {
                suggested = visible
            }
        }
        lock.lock()
        pendingCrops = (home, suggested)
        lock.unlock()

        #if DEBUG
        if let demo = demo {
            let suggestedCrop = suggested
            sessionQueue.async { [weak self] in
                let source = demo.snapshot().map {
                    LabSource(image: CIImage(cgImage: $0), fromCamera: true, crop: home, suggestedCrop: suggestedCrop)
                }
                self?.finishCapture(source)
            }
            return
        }
        #endif

        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            let settings = AVCapturePhotoSettings()
            if self.photoOutput.supportedFlashModes.contains(flash) { settings.flashMode = flash }
            settings.photoQualityPrioritization = .quality
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }
}

extension CameraModel: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        process(pixelBuffer)
    }

    /// Runs one camera frame through the coach. Frame queue only.
    fileprivate func process(_ pixelBuffer: CVPixelBuffer) {
        frameCount += 1
        let command = takeCommand()
        // Every other frame is enough for steady guidance and keeps the phone cool.
        guard command != nil || frameCount % 2 == 0 else { return }
        var reading = coach.analyze(pixelBuffer, command: command)
        if let factor = reading.zoomRequest {
            zoom(by: factor)
            reading.zoomRequest = nil
        }
        let finishedScout: Bool
        if case .some(.scout) = command { finishedScout = true } else { finishedScout = false }
        // Auto framing also meters and focuses on what it found.
        if finishedScout, let focus = reading.focus { self.focus(at: focus) }
        let size = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        var readout: String?
        if frameCount % 16 == 0, let device = device {
            readout = Self.readout(duration: device.exposureDuration, iso: device.iso)
        }
        DispatchQueue.main.async {
            if self.reading != reading { self.reading = reading }
            if self.frameSize != size { self.frameSize = size }
            if finishedScout { self.isScouting = false }
            if let readout = readout, readout != self.exposureReadout { self.exposureReadout = readout }
        }
    }

    private static func readout(duration: CMTime, iso: Float) -> String {
        let seconds = CMTimeGetSeconds(duration)
        guard seconds.isFinite, seconds > 0 else { return "" }
        let shutter = seconds < 1 ? "1/\(Int((1 / seconds).rounded()))" : String(format: "%.1fs", seconds)
        return "\(shutter) · ISO \(Int(iso.rounded()))"
    }
}

extension CameraModel: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        lock.lock()
        let crops = pendingCrops
        lock.unlock()
        var source: LabSource?
        if error == nil, let data = photo.fileDataRepresentation() {
            source = LabSource(data: data, fromCamera: true, crop: crops.home, suggestedCrop: crops.suggested)
        }
        finishCapture(source)
    }

    /// Hands a finished photo to the lab and updates the library thumbnail.
    fileprivate func finishCapture(_ source: LabSource?) {
        let thumbnail = source.flatMap { Developer.cgImage(Developer.downscaled($0.image, longEdge: 160)) }
        DispatchQueue.main.async {
            self.isCapturing = false
            if let thumbnail = thumbnail { self.lastShot = thumbnail }
            if let source = source { self.captures.send(source) }
        }
    }
}
