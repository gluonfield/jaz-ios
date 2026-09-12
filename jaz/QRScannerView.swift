import AVFoundation
import SwiftUI
import UIKit

// AVFoundation-backed QR scanner wrapped as a SwiftUI view. The desktop
// shows the pairing URL as a QR code; this scans it and hands the raw
// string back so the connect flow can parse `?key=...`.

struct QRScannerView: UIViewControllerRepresentable {
    var onScan: (String) -> Void
    var onError: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onScan: onScan, onError: onError)
    }

    func makeUIViewController(context: Context) -> QRScannerController {
        QRScannerController(coordinator: context.coordinator)
    }

    func updateUIViewController(_ controller: QRScannerController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        let onScan: (String) -> Void
        let onError: (String) -> Void
        private var hasFired = false
        var isActive = false

        init(onScan: @escaping (String) -> Void, onError: @escaping (String) -> Void) {
            self.onScan = onScan
            self.onError = onError
        }

        nonisolated func metadataOutput(_ output: AVCaptureMetadataOutput,
                                        didOutput metadataObjects: [AVMetadataObject],
                                        from connection: AVCaptureConnection) {
            guard let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let value = obj.stringValue else { return }
            Task { @MainActor in
                guard self.isActive, !self.hasFired else { return }
                self.hasFired = true
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                self.onScan(value)
            }
        }
    }
}

final class QRScannerController: UIViewController {
    private let coordinator: QRScannerView.Coordinator
    private let session = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private let captureQueue = DispatchQueue(label: "jaz.qr-capture")
    private var configureTask: Task<Void, Never>?
    private var isVisible = false

    init(coordinator: QRScannerView.Coordinator) {
        self.coordinator = coordinator
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isVisible = true
        coordinator.isActive = true
        startIfReady()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if session.inputs.isEmpty {
            configureTask = Task { await configure() }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isVisible = false
        coordinator.isActive = false
        configureTask?.cancel()
        configureTask = nil
        // Queue stop even if a previously queued start has not run yet.
        captureQueue.async { [session] in
            session.stopRunning()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    private func configure() async {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            break
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            guard isVisible, !Task.isCancelled else { return }
            guard granted else {
                coordinator.onError("Camera access is required to scan the QR code.")
                return
            }
        default:
            coordinator.onError("Enable Camera access for jaz in Settings to scan the QR code.")
            return
        }

        guard isVisible, !Task.isCancelled else { return }
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else {
            coordinator.onError("This device can't access the camera.")
            return
        }

        if session.canAddInput(input) {
            session.addInput(input)
        } else {
            coordinator.onError("Couldn't start the camera.")
            return
        }

        let output = AVCaptureMetadataOutput()
        if session.canAddOutput(output) {
            session.addOutput(output)
            output.setMetadataObjectsDelegate(coordinator, queue: .main)
            output.metadataObjectTypes = [.qr]
        } else {
            coordinator.onError("Couldn't start the QR detector.")
            return
        }

        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.insertSublayer(layer, at: 0)
        self.previewLayer = layer

        startIfReady()
    }

    private func startIfReady() {
        guard isVisible, !session.inputs.isEmpty else { return }
        captureQueue.async { [session] in
            if !session.isRunning {
                session.startRunning()
            }
        }
    }
}
