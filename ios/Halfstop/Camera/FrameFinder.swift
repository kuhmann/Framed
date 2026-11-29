import CoreGraphics
import CoreVideo
import Vision

/// One frame's worth of scene understanding: where the eye goes (attention saliency),
/// which things stand out (objectness), and where the faces are.
/// Rectangles are normalized with the origin at the top left of the upright frame.
struct SceneMap {
    let objects: [CGRect]
    let faces: [CGRect]
    private let columns: Int
    private let rows: Int
    private let integral: [Double]

    init?(pixelBuffer: CVPixelBuffer) {
        let attention = VNGenerateAttentionBasedSaliencyImageRequest()
        let objectness = VNGenerateObjectnessBasedSaliencyImageRequest()
        let faceRequest = VNDetectFaceRectanglesRequest()
        #if targetEnvironment(simulator)
        // The simulator has no Neural Engine, so these run on the CPU there.
        for request in [attention, objectness, faceRequest] as [VNRequest] { request.usesCPUOnly = true }
        #endif
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        do {
            try handler.perform([attention, objectness, faceRequest])
        } catch {
            return nil
        }
        guard let heat = attention.results?.first?.pixelBuffer,
              CVPixelBufferGetPixelFormatType(heat) == kCVPixelFormatType_OneComponent32Float,
              CVPixelBufferLockBaseAddress(heat, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(heat, .readOnly) }

        let width = CVPixelBufferGetWidth(heat)
        let height = CVPixelBufferGetHeight(heat)
        let stride = CVPixelBufferGetBytesPerRow(heat)
        guard width > 1, height > 1, let base = CVPixelBufferGetBaseAddress(heat) else { return nil }

        objects = (objectness.results?.first?.salientObjects ?? []).map { SceneMap.flipped($0.boundingBox) }
        faces = (faceRequest.results ?? []).map { SceneMap.flipped($0.boundingBox) }

        var grid = [Double](repeating: 0, count: width * height)
        for y in 0..<height {
            let row = (base + y * stride).assumingMemoryBound(to: Float32.self)
            for x in 0..<width {
                grid[y * width + x] = Double(max(0, row[x]))
            }
        }
        // People draw the eye more than the saliency model alone suggests.
        for face in faces {
            let x0 = max(0, Int(face.minX * CGFloat(width))), x1 = min(width, Int(face.maxX * CGFloat(width)) + 1)
            let y0 = max(0, Int(face.minY * CGFloat(height))), y1 = min(height, Int(face.maxY * CGFloat(height)) + 1)
            guard x0 < x1, y0 < y1 else { continue }
            for y in y0..<y1 { for x in x0..<x1 { grid[y * width + x] += 1 } }
        }

        var table = [Double](repeating: 0, count: (width + 1) * (height + 1))
        for y in 0..<height {
            for x in 0..<width {
                table[(y + 1) * (width + 1) + x + 1] = grid[y * width + x]
                    + table[y * (width + 1) + x + 1]
                    + table[(y + 1) * (width + 1) + x]
                    - table[y * (width + 1) + x]
            }
        }
        columns = width
        rows = height
        integral = table
    }

    /// Total attention inside a rectangle. Parts outside the frame count as zero.
    func attention(in rect: CGRect) -> Double {
        let x0 = clampIndex(rect.minX * CGFloat(columns), columns)
        let x1 = clampIndex(rect.maxX * CGFloat(columns), columns)
        let y0 = clampIndex(rect.minY * CGFloat(rows), rows)
        let y1 = clampIndex(rect.maxY * CGFloat(rows), rows)
        guard x1 > x0, y1 > y0 else { return 0 }
        let w = columns + 1
        return integral[y1 * w + x1] - integral[y0 * w + x1] - integral[y1 * w + x0] + integral[y0 * w + x0]
    }

    var totalAttention: Double { attention(in: CGRect(x: 0, y: 0, width: 1, height: 1)) }

    /// The brightest spot of the attention map, as a small box.
    func attentionPeak() -> CGRect {
        var best = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
        var bestValue = -1.0
        let size: CGFloat = 0.2
        for y in Swift.stride(from: CGFloat(0), through: 1 - size, by: 0.05) {
            for x in Swift.stride(from: CGFloat(0), through: 1 - size, by: 0.05) {
                let box = CGRect(x: x, y: y, width: size, height: size)
                let value = attention(in: box)
                if value > bestValue { bestValue = value; best = box }
            }
        }
        return best
    }

    private func clampIndex(_ value: CGFloat, _ limit: Int) -> Int {
        guard value.isFinite else { return 0 }
        return min(limit, max(0, Int(value.rounded())))
    }

    static func flipped(_ box: CGRect) -> CGRect {
        CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
    }
}

/// What the photo is about, and the point of it that composition should place.
struct Subject {
    var box: CGRect
    /// The point to place on a thirds line, relative to the box (eyes for people).
    var focus: CGPoint
    var isPerson: Bool

    var focusPoint: CGPoint {
        CGPoint(x: box.minX + focus.x * box.width, y: box.minY + focus.y * box.height)
    }

    /// Picks what the scene is about: people first, then the most compact standout object,
    /// then wherever attention peaks.
    static func primary(in scene: SceneMap) -> Subject {
        if let person = person(from: scene.faces) { return person }
        let candidates = scene.objects.filter { $0.width * $0.height < 0.7 && $0.width > 0.03 && $0.height > 0.03 }
        if let best = candidates.max(by: { scene.attention(in: $0) / sqrt(area($0)) < scene.attention(in: $1) / sqrt(area($1)) }) {
            return Subject(box: best, focus: CGPoint(x: 0.5, y: 0.5), isPerson: false)
        }
        return Subject(box: scene.attentionPeak(), focus: CGPoint(x: 0.5, y: 0.5), isPerson: false)
    }

    /// The subject under a tap: a face, then the smallest object, then a box around the finger.
    static func at(_ point: CGPoint, in scene: SceneMap) -> Subject {
        let hitFaces = scene.faces.filter { $0.insetBy(dx: -$0.width * 0.5, dy: -$0.height * 0.5).contains(point) }
        if let person = person(from: hitFaces) { return person }
        let hits = scene.objects.filter { $0.contains(point) && $0.width * $0.height < 0.7 }
        if let smallest = hits.min(by: { area($0) < area($1) }) {
            return Subject(box: smallest, focus: CGPoint(x: 0.5, y: 0.5), isPerson: false)
        }
        let box = CGRect(x: point.x - 0.11, y: point.y - 0.11, width: 0.22, height: 0.22)
        return Subject(box: box, focus: CGPoint(x: 0.5, y: 0.5), isPerson: false)
    }

    /// Grows the faces into a head-and-shoulders box and aims at the eye line.
    private static func person(from faces: [CGRect]) -> Subject? {
        guard let largest = faces.max(by: { area($0) < area($1) }) else { return nil }
        let group = faces.filter { area($0) >= area(largest) * 0.25 }.reduce(largest) { $0.union($1) }
        let box = CGRect(x: group.minX - group.width * 0.6,
                         y: group.minY - largest.height * 0.35,
                         width: group.width * 2.2,
                         height: group.height + largest.height * 1.6)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !box.isNull, box.width > 0, box.height > 0 else { return nil }
        let eyes = CGPoint(x: group.midX, y: group.minY + largest.height * 0.4)
        return Subject(box: box,
                       focus: CGPoint(x: (eyes.x - box.minX) / box.width, y: (eyes.y - box.minY) / box.height),
                       isPerson: true)
    }

    static func area(_ r: CGRect) -> Double { Double(r.width * r.height) }
}

/// Scores possible frames around a subject and returns the best. Every frame has the shape
/// of `home`, the part of the view that becomes the photo at the chosen aspect ratio.
enum FrameFinder {
    struct Result {
        var frame: CGRect
        /// Where the subject's focus point lands inside the frame, from 0 to 1.
        var placement: CGPoint
        var improvesOnCurrent: Bool
    }

    private static let scales: [CGFloat] = [1, 0.9, 0.8, 0.7, 0.6, 0.5, 0.42, 0.35, 0.3, 0.25, 0.2]
    private static let thirds = [CGPoint(x: 1.0 / 3, y: 1.0 / 3), CGPoint(x: 2.0 / 3, y: 1.0 / 3),
                                 CGPoint(x: 1.0 / 3, y: 2.0 / 3), CGPoint(x: 2.0 / 3, y: 2.0 / 3)]
    /// How far a frame may reach past the current view. Panning reveals that part.
    private static let overreach: CGFloat = 0.15

    /// `baseline` is the scale of the photographer's own framing inside this view: 1 normally,
    /// smaller after Halfstop widens to survey. Frames are judged against that framing, and
    /// zooming away from it costs a little in either direction.
    static func best(for subject: Subject, in scene: SceneMap, home: CGRect, baseline: CGFloat) -> Result {
        let b = min(1, max(0.2, baseline))
        let current = CGRect(x: home.midX - home.width * b / 2, y: home.midY - home.height * b / 2,
                             width: home.width * b, height: home.height * b)
        let currentScore = score(current, subject, scene, isCurrent: true, scale: b, baseline: b) ?? -.infinity
        var best = (frame: current, score: currentScore)

        let needed = max(subject.box.width / home.width, subject.box.height / home.height) / 0.85
        for scale in scales where scale >= needed && scale >= b * 0.35 {
            let width = home.width * scale
            let height = home.height * scale
            let step: CGFloat = 0.03
            var y = -overreach
            while y <= 1 - height + overreach + 0.0001 {
                var x = -overreach
                while x <= 1 - width + overreach + 0.0001 {
                    let frame = CGRect(x: x, y: y, width: width, height: height)
                    if let value = score(frame, subject, scene, isCurrent: false, scale: scale, baseline: b),
                       value > best.score {
                        best = (frame, value)
                    }
                    x += step
                }
                y += step
            }
        }

        // Only move the photographer when the gain is clear.
        let worthIt = best.score > currentScore + 0.12
        let frame = worthIt ? best.frame : current
        let focus = subject.focusPoint
        let placement = CGPoint(x: (focus.x - frame.minX) / frame.width, y: (focus.y - frame.minY) / frame.height)
        return Result(frame: frame, placement: placement, improvesOnCurrent: worthIt)
    }

    /// Higher is better. Nil when the frame would cut through the subject.
    private static func score(_ frame: CGRect, _ subject: Subject, _ scene: SceneMap,
                              isCurrent: Bool, scale: CGFloat, baseline: CGFloat) -> Double? {
        let w = frame.width
        let h = frame.height
        let margin = min(w, h) * 0.02
        let subjectBox = subject.box
        if !isCurrent {
            guard subjectBox.minX >= frame.minX + margin, subjectBox.maxX <= frame.maxX - margin,
                  subjectBox.minY >= frame.minY + margin, subjectBox.maxY <= frame.maxY - margin else { return nil }
        }

        // Placement: the focus point near a thirds point, or centered for big subjects.
        let focus = subject.focusPoint
        let u = CGPoint(x: (focus.x - frame.minX) / w, y: (focus.y - frame.minY) / h)
        let relativeArea = Subject.area(subjectBox) / Double(w * h)
        let big = relativeArea > 0.3 || subjectBox.width / w > 0.55 || subjectBox.height / h > 0.65
        var placement = 0.0
        for point in thirds {
            placement = max(placement, (big ? 0.8 : 1.0) * closeness(u, point))
        }
        let centerWeight = big ? 1.0 : (subject.isPerson ? 0.7 : 0.85)
        placement = max(placement, centerWeight * closeness(u, CGPoint(x: 0.5, y: 0.5)))
        if subject.isPerson && u.y > 0.55 { placement *= 0.5 }  // eyes belong in the upper half

        // Size: the subject should read clearly without crowding the frame.
        let low = subject.isPerson ? 0.12 : 0.04
        let high = 0.45
        let size: Double
        if relativeArea < low {
            size = sqrt(relativeArea / low)
        } else if relativeArea > high {
            size = max(0, 1 - (relativeArea - high) * 2)
        } else {
            size = 1
        }

        // Clean edges: little attention sitting right on the border.
        let visible = frame.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !visible.isNull, visible.width > 0, visible.height > 0 else { return nil }
        let inside = scene.attention(in: frame)
        let band = min(w, h) * 0.035
        let inner = frame.insetBy(dx: band, dy: band)
        let innerVisible = inner.intersection(visible)
        let innerArea = innerVisible.isNull ? 0 : Subject.area(innerVisible)
        let bandArea = max(1e-6, Subject.area(visible) - innerArea)
        let edgeDensity = (inside - scene.attention(in: inner)) / bandArea
        let meanDensity = inside / max(1e-6, Subject.area(visible))
        let edges = 1 - min(1, edgeDensity / (meanDensity * 1.2 + 1e-6))

        // Focus: how much of the frame's attention belongs to the subject.
        let focusShare = inside > 1e-6 ? scene.attention(in: subjectBox) / inside : 0

        // Cutting other things in half reads as careless.
        var cuts = 0.0
        for other in scene.objects + scene.faces where !other.intersects(subjectBox) || Subject.area(other) < Subject.area(subjectBox) * 3 {
            let overlap = other.intersection(frame)
            guard !overlap.isNull else { continue }
            let share = Subject.area(overlap) / max(1e-6, Subject.area(other))
            if share > 0.15 && share < 0.85 { cuts += 0.2 }
        }

        let unseen = max(0, 1 - Subject.area(visible) / Double(w * h))
        let zoomCost = abs(log(Double(scale / baseline))) * 0.18

        return 1.6 * placement + 0.7 * size + 0.6 * edges + 0.6 * min(1, focusShare)
            - min(0.6, cuts) - 1.5 * unseen - zoomCost
    }

    private static func closeness(_ a: CGPoint, _ b: CGPoint) -> Double {
        let dx = Double(a.x - b.x), dy = Double(a.y - b.y)
        return exp(-(dx * dx + dy * dy) / (2 * 0.07 * 0.07))
    }
}
