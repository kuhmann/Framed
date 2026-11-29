import AVFoundation
import SwiftUI
import UIKit

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    /// The preview connection only exists once the session is configured off the main
    /// thread. When this flips, SwiftUI calls updateUIView and the rotation is re-checked.
    let isRunning: Bool

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.backgroundColor = .black
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        uiView.setNeedsLayout()
    }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        var previewLayer: AVCaptureVideoPreviewLayer {
            // layerClass guarantees the type.
            layer as! AVCaptureVideoPreviewLayer
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if let connection = previewLayer.connection,
               connection.isVideoRotationAngleSupported(90),
               connection.videoRotationAngle != 90 {
                connection.videoRotationAngle = 90
            }
        }
    }
}

/// Maps normalized frame coordinates onto a view that shows the frame with aspect fill,
/// matching `AVLayerVideoGravity.resizeAspectFill`.
struct FillMapping {
    let view: CGSize
    let frame: CGSize

    private var scale: CGFloat {
        guard frame.width > 0, frame.height > 0 else { return 1 }
        return max(view.width / frame.width, view.height / frame.height)
    }

    var drawn: CGSize { CGSize(width: frame.width * scale, height: frame.height * scale) }
    var origin: CGPoint { CGPoint(x: (view.width - drawn.width) / 2, y: (view.height - drawn.height) / 2) }

    func point(_ p: CGPoint) -> CGPoint {
        CGPoint(x: origin.x + p.x * drawn.width, y: origin.y + p.y * drawn.height)
    }

    func rect(_ r: CGRect) -> CGRect {
        CGRect(x: origin.x + r.minX * drawn.width, y: origin.y + r.minY * drawn.height,
               width: r.width * drawn.width, height: r.height * drawn.height)
    }

    func normalized(_ p: CGPoint) -> CGPoint {
        guard drawn.width > 0, drawn.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        return CGPoint(x: (p.x - origin.x) / drawn.width, y: (p.y - origin.y) / drawn.height)
    }
}
