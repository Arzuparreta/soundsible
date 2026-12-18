import AVFoundation
import SwiftUI
import UIKit

/// The camera sheet the pairing screen scans a QR code with.
struct QRScannerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var authorization: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var hasCamera = AVCaptureDevice.default(for: .video) != nil

    let onScan: (String) -> Void

    var body: some View {
        NavigationStack {
            Group {
                if !hasCamera {
                    ContentUnavailableView(
                        StationMessages.native("camera.unavailable"),
                        systemImage: "video.slash"
                    )
                } else {
                    switch authorization {
                    case .authorized:
                        QRScannerView(onScan: onScan)
                            .ignoresSafeArea(edges: .bottom)
                    case .notDetermined:
                        ProgressView(StationMessages.shell("common.loading"))
                            .task {
                                let granted = await AVCaptureDevice.requestAccess(for: .video)
                                authorization = granted ? .authorized : .denied
                            }
                    case .denied, .restricted:
                        ContentUnavailableView {
                            Label(StationMessages.native("camera.denied"), systemImage: "lock.fill")
                        } actions: {
                            if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                                Button(StationMessages.native("camera.openSettings")) {
                                    openURL(settingsURL)
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }
                    @unknown default:
                        ContentUnavailableView(
                            StationMessages.native("camera.unavailable"),
                            systemImage: "video.slash"
                        )
                    }
                }
            }
            .navigationTitle(StationMessages.native("auth.scanQR"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(StationMessages.shell("common.cancel")) { dismiss() }
                }
            }
        }
    }
}

private nonisolated final class CaptureSessionBox: @unchecked Sendable {
    let session = AVCaptureSession()
}

/// Camera view that reports the first QR payload it sees.
struct QRScannerView: UIViewControllerRepresentable {
    let onScan: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerController {
        let controller = ScannerController()
        controller.onScan = onScan
        return controller
    }

    func updateUIViewController(_ controller: ScannerController, context: Context) {}

    final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onScan: ((String) -> Void)?
        private let sessionBox = CaptureSessionBox()
        private var session: AVCaptureSession { sessionBox.session }
        /// Serializes start and stop. `startRunning` blocks for long enough
        /// to trip the watchdog if called on the main thread.
        private let sessionQueue = DispatchQueue(label: "com.soundsible.player.capture")
        private var preview: AVCaptureVideoPreviewLayer?
        private var hasReported = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black

            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input)
            else { return }
            session.addInput(input)

            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]

            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            layer.frame = view.bounds
            view.layer.addSublayer(layer)
            preview = layer

            let box = sessionBox
            sessionQueue.async {
                box.session.startRunning()
            }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            preview?.frame = view.bounds
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            let box = sessionBox
            sessionQueue.async {
                if box.session.isRunning {
                    box.session.stopRunning()
                }
            }
        }

        nonisolated func metadataOutput(
            _ output: AVCaptureMetadataOutput,
            didOutput metadataObjects: [AVMetadataObject],
            from connection: AVCaptureConnection
        ) {
            guard let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let value = object.stringValue else { return }
            Task { @MainActor [weak self] in
                self?.reportScan(value)
            }
        }

        private func reportScan(_ value: String) {
            guard !hasReported else { return }
            hasReported = true
            onScan?(value)
        }
    }
}
