@preconcurrency import AVFoundation
import Observation
import SwiftUI
import UIKit

/// The composer's camera: a live preview over the lower half of the screen
/// and one shutter. The picture it takes is handed back as an upload, and
/// the sheet closes.
struct CameraCaptureSheet: View {
    var onCapture: (AttachmentUpload) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var camera = CameraCapture()

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black
            if let error = camera.error {
                Text(error)
                    .font(JazFont.ui(14))
                    .foregroundStyle(.white.opacity(0.8))
                    .multilineTextAlignment(.center)
                    .padding(32)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                CameraPreview(camera: camera)
                shutter
                    .padding(.bottom, 20)
            }
        }
        .ignoresSafeArea()
        .task {
            await camera.start()
        }
        .onDisappear {
            camera.stop()
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    private var shutter: some View {
        Button {
            Task {
                guard let data = await camera.capture() else { return }
                onCapture(AttachmentUpload(
                    name: "photo-\(UUID().uuidString.prefix(8)).jpg",
                    mimeType: "image/jpeg",
                    size: data.count,
                    data: data
                ))
                dismiss()
            }
        } label: {
            Circle()
                .fill(.white)
                .frame(width: 58, height: 58)
                .padding(5)
                .overlay(Circle().strokeBorder(.white, lineWidth: 3))
                .opacity(camera.ready && !camera.capturing ? 1 : 0.4)
        }
        .buttonStyle(PressableButtonStyle(pressedScale: 0.92))
        .disabled(!camera.ready || camera.capturing)
        .accessibilityLabel("Take picture")
    }
}

/// One back-camera session that takes JPEG stills.
@Observable
final class CameraCapture: NSObject, AVCapturePhotoCaptureDelegate {
    private(set) var ready = false
    private(set) var capturing = false
    private(set) var error: String?

    @ObservationIgnored let session = AVCaptureSession()
    @ObservationIgnored weak var previewLayer: AVCaptureVideoPreviewLayer?
    @ObservationIgnored private let output = AVCapturePhotoOutput()
    @ObservationIgnored private let queue = DispatchQueue(label: "jaz.camera-capture")
    @ObservationIgnored private var rotation: AVCaptureDevice.RotationCoordinator?
    @ObservationIgnored private var rotationObservation: NSKeyValueObservation?
    @ObservationIgnored private var pending: CheckedContinuation<Data?, Never>?
    @ObservationIgnored private var stopped = false

    func start() async {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                error = "Camera access is needed to take a picture."
                return
            }
        default:
            error = "Enable Camera access for jaz in Settings to take pictures."
            return
        }
        guard !stopped else { return }
        let back = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        guard let device = back ?? AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input),
              session.canAddOutput(output)
        else {
            error = "This device can't access the camera."
            return
        }
        session.beginConfiguration()
        session.sessionPreset = .photo
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()
        followRotation(of: device)

        await withCheckedContinuation { continuation in
            queue.async { [session] in
                session.startRunning()
                continuation.resume()
            }
        }
        if stopped {
            stop()
        } else {
            ready = session.isRunning
        }
    }

    func stop() {
        stopped = true
        ready = false
        rotationObservation = nil
        pending?.resume(returning: nil)
        pending = nil
        queue.async { [session] in
            session.stopRunning()
        }
    }

    /// The picture as JPEG data, or nil when none could be taken.
    func capture() async -> Data? {
        guard ready, !capturing else { return nil }
        capturing = true
        defer { capturing = false }
        if let angle = rotation?.videoRotationAngleForHorizonLevelCapture,
           let connection = output.connection(with: .video),
           connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
        let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
        return await withCheckedContinuation { continuation in
            pending = continuation
            output.capturePhoto(with: settings, delegate: self)
        }
    }

    nonisolated func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = error == nil ? photo.fileDataRepresentation() : nil
        let failure = error?.localizedDescription
        Task { @MainActor in
            if data == nil {
                self.error = failure ?? "Couldn't take the picture."
            }
            self.pending?.resume(returning: data)
            self.pending = nil
        }
    }

    /// Keeps the preview upright as the device turns.
    private func followRotation(of device: AVCaptureDevice) {
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        rotation = coordinator
        applyPreviewRotation()
        rotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview) { [weak self] _, _ in
            let camera = self
            Task { @MainActor in
                camera?.applyPreviewRotation()
            }
        }
    }

    private func applyPreviewRotation() {
        guard let angle = rotation?.videoRotationAngleForHorizonLevelPreview,
              let connection = previewLayer?.connection,
              connection.isVideoRotationAngleSupported(angle)
        else { return }
        connection.videoRotationAngle = angle
    }
}

private struct CameraPreview: UIViewRepresentable {
    var camera: CameraCapture

    func makeUIView(context: Context) -> CameraPreviewView {
        let view = CameraPreviewView()
        view.previewLayer.session = camera.session
        camera.previewLayer = view.previewLayer
        return view
    }

    func updateUIView(_ view: CameraPreviewView, context: Context) {}
}

private final class CameraPreviewView: UIView {
    let previewLayer = AVCaptureVideoPreviewLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        previewLayer.videoGravity = .resizeAspectFill
        layer.addSublayer(previewLayer)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        previewLayer.frame = bounds
    }
}
