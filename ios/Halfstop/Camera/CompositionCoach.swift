import CoreGraphics
import CoreVideo
import Vision

/// Finds a well-composed frame in the scene and guides the photographer to it.
///
/// The coach tracks the subject and keeps the suggested frame pinned to it, so the frame
/// slides across the viewfinder as the camera moves. Guidance is pan first, then zoom,
/// then a fine pan. All rectangles and points are normalized with the origin at the top
/// left of the upright frame. Call this object from one serial queue.
final class CompositionCoach {
    enum Command {
        /// Look at the whole view and suggest the best frame. `baseline` is the scale of the
        /// photographer's own framing within this view (below 1 after widening to survey).
        case scout(baseline: CGFloat)
        /// Build the best frame around the subject under this point.
        case tap(CGPoint)
        /// The camera is about to zoom. Tracking pauses so the jump does not lose the subject.
        case zooming
        /// The camera zoomed by this factor around the center of the view, as the coach asked.
        case zoomed(CGFloat)
        /// The photographer picked another lens, zooming by this factor. The frame is kept when
        /// it still fits the new view, and found again around the same subject when it does not.
        case lensChanged(CGFloat)
        /// Use this frame, drawn by the photographer.
        case custom(CGRect)
        /// The photo now covers this part of the view (it changes with the aspect ratio).
        case home(CGRect)
        /// Drop any suggestion and show this message.
        case notice(String)
    }

    struct Reading: Equatable {
        /// The suggested photo in current view coordinates. Nil when there is no suggestion.
        var frame: CGRect?
        var subject: CGRect?
        /// The subject's focus point (eyes for people) in view coordinates.
        var focus: CGPoint?
        /// Where the focus point will sit once the frame fills the view.
        var target: CGPoint?
        var instruction: String
        var light: String
        var aligned: Bool
        /// Set on the one reading where the coach wants the camera to zoom by this factor.
        var zoomRequest: CGFloat?
        /// The view is mid-zoom, so the frame's position is stale until the zoom reports back.
        var zooming = false

        static let idle = Reading(frame: nil, subject: nil, focus: nil, target: nil,
                                  instruction: CompositionCoach.startMessage,
                                  light: "Reading light", aligned: false, zoomRequest: nil)
    }

    static let startMessage = "Tap the sparkle to find a frame, or tap a subject"

    /// The suggested frame stored relative to the subject, so it can follow the subject.
    private struct Plan {
        var subject: CGRect
        var focus: CGPoint          // relative to the subject box
        var frameOffset: CGPoint    // frame origin minus subject center, in subject sizes
        var frameScale: CGFloat     // frame width in subject sizes
        var shape: CGFloat          // frame height over width
        var placement: CGPoint      // focus position inside the frame
        var isPerson: Bool

        static func size(_ box: CGRect) -> CGFloat { sqrt(box.width * box.height) }

        var frame: CGRect {
            let unit = Plan.size(subject)
            return CGRect(x: subject.midX + frameOffset.x * unit, y: subject.midY + frameOffset.y * unit,
                          width: frameScale * unit, height: frameScale * unit * shape)
        }

        var focusPoint: CGPoint {
            CGPoint(x: subject.minX + focus.x * subject.width, y: subject.minY + focus.y * subject.height)
        }
    }

    // A tracker belongs to the handler that ran it. A fresh handler per subject releases
    // old trackers, which avoids Vision's limit on simultaneous trackers.
    private var sequence = VNSequenceRequestHandler()
    private var tracker: VNTrackObjectRequest?
    private var plan: Plan?
    private var home = CGRect(x: 0, y: 0, width: 1, height: 1)
    private var message = CompositionCoach.startMessage
    private var guidance = Guidance()
    /// Frames left to wait for a zoom to finish. Tracking pauses meanwhile.
    private var zoomPause = 0

    func analyze(_ pixelBuffer: CVPixelBuffer, command: Command?) -> Reading {
        let light = lightDescription(pixelBuffer)
        if let command = command {
            switch command {
            case .notice(let text):
                reset(message: text)
            case .scout(let baseline):
                scout(pixelBuffer, tap: nil, baseline: baseline)
            case .tap(let point):
                scout(pixelBuffer, tap: point, baseline: 1)
            case .zooming:
                if plan != nil { zoomPause = 45 }
            case .custom(let frame):
                custom(frame, in: pixelBuffer)
            case .home(let rect):
                home = rect
                reset(message: CompositionCoach.startMessage)
            case .zoomed(let factor):
                zoomed(by: factor)
            case .lensChanged(let factor):
                lensChanged(by: factor, in: pixelBuffer)
            }
            return reading(light: light, zoomRequest: nil)
        }

        guard let tracker = tracker, var current = plan else { return reading(light: light, zoomRequest: nil) }
        if zoomPause > 0 {
            // The view is mid-zoom. If the zoom never reports back, tracking resumes on timeout.
            zoomPause -= 1
            return reading(light: light, zoomRequest: nil)
        }
        do {
            try sequence.perform([tracker], on: pixelBuffer, orientation: .up)
            guard let observation = tracker.results?.first as? VNDetectedObjectObservation,
                  observation.confidence >= 0.3,
                  let box = validBox(SceneMap.flipped(observation.boundingBox)) else {
                reset(message: "Lost the subject. Tap the sparkle to look again")
                return reading(light: light, zoomRequest: nil)
            }
            tracker.inputObservation = observation
            // The frame is sized from the subject, so the tracker's noisy box size would make it
            // pulse. Follow position briskly and size slowly: real size changes (stepping
            // closer) are gradual, and zooms rescale the plan directly.
            let previous = current.subject
            let move: CGFloat = 0.3, grow: CGFloat = 0.06
            let width = previous.width + (box.width - previous.width) * grow
            let height = previous.height + (box.height - previous.height) * grow
            let midX = previous.midX + (box.midX - previous.midX) * move
            let midY = previous.midY + (box.midY - previous.midY) * move
            current.subject = CGRect(x: midX - width / 2, y: midY - height / 2, width: width, height: height)
            plan = current
        } catch {
            reset(message: "Lost the subject. Tap the sparkle to look again")
            return reading(light: light, zoomRequest: nil)
        }
        return reading(light: light, zoomRequest: updateGuidance())
    }

    // MARK: Finding a frame

    private func scout(_ pixelBuffer: CVPixelBuffer, tap: CGPoint?, baseline: CGFloat) {
        guard let scene = SceneMap(pixelBuffer: pixelBuffer) else {
            reset(message: "Could not read this scene. Try again")
            return
        }
        var subject = tap.map { Subject.at($0, in: scene) } ?? Subject.primary(in: scene)
        guard let box = validBox(subject.box) else {
            reset(message: "Nothing stands out here. Tap a subject")
            return
        }
        subject.box = box
        let result = FrameFinder.best(for: subject, in: scene, home: home, baseline: baseline)
        follow(subject, in: result.frame,
               message: result.improvesOnCurrent ? "Found a frame. Follow the line" : "This frame already works")
    }

    private func custom(_ frame: CGRect, in pixelBuffer: CVPixelBuffer) {
        // Track the strongest thing inside the drawn frame, or its middle when nothing stands out.
        var subject = Subject(box: frame.insetBy(dx: frame.width * 0.3, dy: frame.height * 0.3),
                              focus: CGPoint(x: 0.5, y: 0.5), isPerson: false)
        if let scene = SceneMap(pixelBuffer: pixelBuffer) {
            if let face = scene.faces.first(where: { frame.contains(CGPoint(x: $0.midX, y: $0.midY)) }) {
                subject = Subject.at(CGPoint(x: face.midX, y: face.midY), in: scene)
            } else if let object = scene.objects
                .filter({ frame.contains($0) && $0.width * $0.height < frame.width * frame.height * 0.7 })
                .max(by: { scene.attention(in: $0) < scene.attention(in: $1) }) {
                subject.box = object
            }
        }
        guard let box = validBox(subject.box.intersection(frame)) else {
            reset(message: "Draw a larger frame")
            return
        }
        subject.box = box
        follow(subject, in: frame, message: "Frame set. Follow the line")
    }

    private func follow(_ subject: Subject, in frame: CGRect, message: String) {
        let box = subject.box
        let unit = Plan.size(box)
        guard unit > 0, frame.width > 0 else { return }
        let focus = subject.focusPoint
        plan = Plan(
            subject: box,
            focus: subject.focus,
            frameOffset: CGPoint(x: (frame.minX - box.midX) / unit, y: (frame.minY - box.midY) / unit),
            frameScale: frame.width / unit,
            shape: frame.height / frame.width,
            placement: CGPoint(x: (focus.x - frame.minX) / frame.width, y: (focus.y - frame.minY) / frame.height),
            isPerson: subject.isPerson
        )
        startTracker(on: box)
        guidance = Guidance()
        zoomPause = 0
        self.message = message
    }

    private func zoomed(by factor: CGFloat) {
        guard var current = plan else { return }
        zoomPause = 0
        let wasRequested = guidance.requestedZoom
        guidance.requestedZoom = false
        if abs(factor - 1) < 0.02 {
            // A zoom the coach asked for that did not happen means the camera is at its limit.
            if wasRequested { guidance.zoomLimited = true }
            return
        }
        let view = Self.scaled(current, by: factor)
        let visibleFrame = view.frame.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        // A big subject can spill past the edges once zoomed in. That is fine while the frame
        // itself is still in view: keep tracking the part of the subject that remains.
        guard let box = validBox(view.subject), !visibleFrame.isNull,
              visibleFrame.width * visibleFrame.height > view.frame.width * view.frame.height * 0.5 else {
            reset(message: "The subject left the view. Tap the sparkle to look again")
            return
        }
        reanchor(&current, frame: view.frame, focus: view.focus, on: box)
    }

    /// The photographer switched lenses with a frame showing. Keep the frame when it still
    /// suits the new view. When it no longer does (a 2× lens makes it bigger than the view, a
    /// wider lens makes it tiny), find a new frame around the same subject for this lens.
    private func lensChanged(by factor: CGFloat, in pixelBuffer: CVPixelBuffer) {
        guard var current = plan else { return }
        zoomPause = 0
        guidance.requestedZoom = false
        guard abs(factor - 1) >= 0.02 else { return }
        let view = Self.scaled(current, by: factor)
        guard let box = validBox(view.subject), CGRect(x: 0, y: 0, width: 1, height: 1).contains(view.focus) else {
            reset(message: "Your subject is outside this lens. Tap the sparkle to look again")
            return
        }
        let size = view.frame.width / home.width
        let visible = view.frame.intersection(home)
        let fits = (0.8...1.25).contains(size) && !visible.isNull &&
            visible.width * visible.height >= view.frame.width * view.frame.height * 0.8
        guard !fits, let scene = SceneMap(pixelBuffer: pixelBuffer) else {
            reanchor(&current, frame: view.frame, focus: view.focus, on: box)
            return
        }
        let subject = Subject(box: box,
                              focus: CGPoint(x: min(1, max(0, (view.focus.x - box.minX) / box.width)),
                                             y: min(1, max(0, (view.focus.y - box.minY) / box.height))),
                              isPerson: current.isPerson)
        let result = FrameFinder.best(for: subject, in: scene, home: home, baseline: 1)
        follow(subject, in: result.frame,
               message: result.improvesOnCurrent ? "New frame for this lens. Follow the line" : "This frame already works")
    }

    /// The plan's frame, subject and focus point after the view zooms by `factor` around its center.
    private static func scaled(_ plan: Plan, by factor: CGFloat) -> (frame: CGRect, subject: CGRect, focus: CGPoint) {
        func rect(_ r: CGRect) -> CGRect {
            CGRect(x: (r.minX - 0.5) * factor + 0.5, y: (r.minY - 0.5) * factor + 0.5,
                   width: r.width * factor, height: r.height * factor)
        }
        let focus = plan.focusPoint
        return (rect(plan.frame), rect(plan.subject),
                CGPoint(x: (focus.x - 0.5) * factor + 0.5, y: (focus.y - 0.5) * factor + 0.5))
    }

    /// Anchors the plan on the visible part of the subject, so the frame stays exactly where it is.
    private func reanchor(_ current: inout Plan, frame: CGRect, focus: CGPoint, on box: CGRect) {
        let unit = Plan.size(box)
        current.subject = box
        current.focus = CGPoint(x: min(1, max(0, (focus.x - box.minX) / box.width)),
                                y: min(1, max(0, (focus.y - box.minY) / box.height)))
        current.frameOffset = CGPoint(x: (frame.minX - box.midX) / unit, y: (frame.minY - box.midY) / unit)
        current.frameScale = frame.width / unit
        plan = current
        startTracker(on: box)
        guidance.restartZoomCount()
    }

    private func startTracker(on box: CGRect) {
        sequence = VNSequenceRequestHandler()
        let request = VNTrackObjectRequest(detectedObjectObservation: VNDetectedObjectObservation(boundingBox: SceneMap.flipped(box)))
        request.trackingLevel = .accurate
        tracker = request
    }

    // MARK: Guidance

    /// Updates the message and returns a zoom factor when it is time to zoom.
    private func updateGuidance() -> CGFloat? {
        guard let frame = plan?.frame else { return nil }
        let step = guidance.update(frame: frame, home: home)
        message = step.message
        if step.zoom != nil { zoomPause = 45 }
        return step.zoom
    }

    private func reset(message: String) {
        sequence = VNSequenceRequestHandler()
        tracker = nil
        plan = nil
        guidance = Guidance()
        zoomPause = 0
        self.message = message
    }

    private func reading(light: String, zoomRequest: CGFloat?) -> Reading {
        guard let plan = plan else {
            return Reading(frame: nil, subject: nil, focus: nil, target: nil, instruction: message,
                           light: light, aligned: false, zoomRequest: nil)
        }
        let target = CGPoint(x: home.minX + plan.placement.x * home.width, y: home.minY + plan.placement.y * home.height)
        return Reading(frame: plan.frame, subject: plan.subject, focus: plan.focusPoint, target: target,
                       instruction: message, light: light, aligned: guidance.isAligned, zoomRequest: zoomRequest,
                       zooming: zoomPause > 0)
    }

    private func validBox(_ box: CGRect) -> CGRect? {
        guard box.origin.x.isFinite, box.origin.y.isFinite,
              box.width.isFinite, box.height.isFinite else { return nil }
        let clipped = box.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !clipped.isNull, clipped.width >= 0.02, clipped.height >= 0.02 else { return nil }
        return clipped
    }

    // MARK: Light

    private func lightDescription(_ buffer: CVPixelBuffer) -> String {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return "Light unavailable" }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let planar = CVPixelBufferIsPlanar(buffer)
        let format = CVPixelBufferGetPixelFormatType(buffer)
        let isYUV = format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
                    format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        guard isYUV || format == kCVPixelFormatType_32BGRA else { return "Light unavailable" }
        let width = planar ? CVPixelBufferGetWidthOfPlane(buffer, 0) : CVPixelBufferGetWidth(buffer)
        let height = planar ? CVPixelBufferGetHeightOfPlane(buffer, 0) : CVPixelBufferGetHeight(buffer)
        let stride = planar ? CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) : CVPixelBufferGetBytesPerRow(buffer)
        guard width > 0, height > 0,
              let base = planar ? CVPixelBufferGetBaseAddressOfPlane(buffer, 0) : CVPixelBufferGetBaseAddress(buffer) else {
            return "Light unavailable"
        }
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        var total = 0.0
        var count = 0
        for y in sampleStride(limit: height) {
            for x in sampleStride(limit: width) {
                if isYUV {
                    let raw = Double(bytes[y * stride + x])
                    total += format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                        ? min(255, max(0, (raw - 16) * 255 / 219)) : raw
                } else {
                    let offset = y * stride + x * 4
                    total += 0.0722 * Double(bytes[offset]) + 0.7152 * Double(bytes[offset + 1]) + 0.2126 * Double(bytes[offset + 2])
                }
                count += 1
            }
        }
        let mean = total / Double(max(count, 1))
        if mean < 60 { return "Low light, hold steady" }
        if mean > 205 { return "Bright light, watch the highlights" }
        return "Even light"
    }

    private func sampleStride(limit: Int) -> StrideTo<Int> {
        Swift.stride(from: 0, to: limit, by: max(1, limit / 32))
    }
}

/// Turns where the suggested frame sits into one instruction: pan first, then zoom, then lock in.
/// It holds no Vision state, so tests can drive it with plain rectangles.
struct Guidance {
    struct Step: Equatable {
        var message: String
        /// Set when it is time to zoom by this factor.
        var zoom: CGFloat?
    }

    private(set) var isAligned = false
    private var alignedFrames = 0
    private var centeredFrames = 0
    /// The axis of the last pan instruction, so near-diagonal offsets do not flip between two.
    private var pansSideways: Bool?
    /// The last step asked for a zoom that has not been reported back yet.
    var requestedZoom = false
    /// The camera could not zoom any further, so the photographer has to move instead.
    var zoomLimited = false

    /// Starts the hold-still count again, after the view changed under the frame.
    mutating func restartZoomCount() { centeredFrames = 0 }

    mutating func update(frame: CGRect, home: CGRect) -> Step {
        let size = frame.width / home.width
        let dx = frame.midX - home.midX
        let dy = frame.midY - home.midY
        let offset = max(abs(dx), abs(dy))

        // Separate enter and exit thresholds keep the aligned state from flickering.
        if isAligned {
            if offset > 0.07 || abs(size - 1) > 0.16 { isAligned = false }
        } else {
            alignedFrames = (offset < 0.04 && abs(size - 1) < 0.1) ? alignedFrames + 1 : 0
            if alignedFrames >= 5 { isAligned = true }
        }
        if isAligned { return Step(message: "Locked in. Take it") }

        let sizeRight = abs(size - 1) < 0.1
        // Once holding still for a zoom, a small wobble should not switch back to panning.
        let panThreshold: CGFloat = centeredFrames > 0 ? 0.09 : 0.06
        if offset > panThreshold || sizeRight {
            centeredFrames = 0
            let sideways: Bool
            switch pansSideways {
            case true?: sideways = abs(dx) * 1.3 >= abs(dy)
            case false?: sideways = abs(dx) > abs(dy) * 1.3
            case nil: sideways = abs(dx) >= abs(dy)
            }
            pansSideways = sideways
            if sideways {
                return Step(message: dx > 0 ? "Move your phone right" : "Move your phone left")
            }
            return Step(message: dy > 0 ? "Move your phone down" : "Move your phone up")
        }
        pansSideways = nil

        // Centered, but the frame is bigger or smaller than the view.
        if zoomLimited { return Step(message: size < 1 ? "Step closer" : "Step back") }
        centeredFrames += 1
        guard centeredFrames >= 8 else {
            return Step(message: size < 1 ? "Hold still to zoom in" : "Hold still to zoom out")
        }
        centeredFrames = 0
        requestedZoom = true
        return Step(message: size < 1 ? "Zooming in" : "Zooming out", zoom: 1 / size)
    }
}
