import CoreImage
import SwiftUI
import UIKit

@main
struct HalfstopApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
                .preferredColorScheme(.dark)
        }
    }
}

/// A photo on its way into the lab. Crops are normalized with a top-left origin.
struct LabSource: Identifiable {
    let id = UUID()
    let image: CIImage
    let fromCamera: Bool
    /// The chosen aspect ratio's crop, always applied.
    let crop: CGRect?
    /// The frame Halfstop suggested but the photographer had not lined up yet. Optional in the lab.
    let suggestedCrop: CGRect?
    let date = Date()

    init?(data: Data, fromCamera: Bool, crop: CGRect? = nil, suggestedCrop: CGRect? = nil) {
        guard let image = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return nil }
        self.init(image: image, fromCamera: fromCamera, crop: crop, suggestedCrop: suggestedCrop)
    }

    init(image: CIImage, fromCamera: Bool, crop: CGRect? = nil, suggestedCrop: CGRect? = nil) {
        // Move the extent to the origin so later crops and borders line up.
        self.image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        self.fromCamera = fromCamera
        self.crop = crop
        self.suggestedCrop = suggestedCrop
    }

    static func sample() -> LabSource? {
        guard let image = UIImage(named: "Sample"), let ciImage = CIImage(image: image) else { return nil }
        return LabSource(image: ciImage, fromCamera: false)
    }
}

struct RootView: View {
    @StateObject private var camera = CameraModel()
    @State private var labSource: LabSource?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ViewfinderView(camera: camera) { labSource = $0 }
            .fullScreenCover(item: $labSource) { source in
                LabView(source: source) { labSource = nil }
            }
            .onReceive(camera.captures) { labSource = $0 }
            .onAppear { camera.start() }
            .onChange(of: scenePhase) { _, phase in
                updateCamera(phase: phase, labOpen: labSource != nil)
            }
            .onChange(of: labSource == nil) { _, labClosed in
                updateCamera(phase: scenePhase, labOpen: !labClosed)
            }
    }

    /// The camera only runs while the viewfinder is on screen.
    private func updateCamera(phase: ScenePhase, labOpen: Bool) {
        if phase == .active && !labOpen {
            camera.start()
        } else {
            camera.stop()
        }
    }
}
