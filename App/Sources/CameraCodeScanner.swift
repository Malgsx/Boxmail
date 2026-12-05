import AVFoundation
import SwiftUI
import UIKit
import InboxUI

/// The Connect screen's camera: QR codes through AVFoundation's metadata output. It asks for the
/// camera the first time; refused, it says so in one sentence and points at the paste button
/// below it.
struct CameraCodeScanner: CodeScanner {
    func makeView(onCode: @escaping @MainActor (String) -> Void) -> AnyView {
        AnyView(CameraScannerView(onCode: onCode))
    }
}

private struct CameraScannerView: View {
    let onCode: @MainActor (String) -> Void
    private let accessState: State<AVAuthorizationStatus>
    private let setupFailedState: State<Bool>
    private var access: AVAuthorizationStatus { accessState.wrappedValue }

    init(onCode: @escaping @MainActor (String) -> Void) {
        self.onCode = onCode
        accessState = State(initialValue: AVCaptureDevice.authorizationStatus(for: .video))
        setupFailedState = State(initialValue: false)
    }

    var body: some View {
        Group {
            if AVCaptureDevice.default(for: .video) == nil {
                note("This device has no camera to read the code with. Paste a link instead.", settings: false)
            } else {
                switch access {
                case .authorized:
                    if setupFailedState.wrappedValue {
                        note("The camera couldn't be started. Paste a link instead.", settings: false)
                    } else {
                        CameraPreview(onCode: onCode, onFailure: { setupFailedState.wrappedValue = true })
                    }
                case .notDetermined:
                    Color.clear.task {
                        let granted = await AVCaptureDevice.requestAccess(for: .video)
                        accessState.wrappedValue = granted ? .authorized : .denied
                    }
                case .restricted:
                    note("Camera access is restricted on this device. Paste a link instead.", settings: false)
                default:
                    note("\(AppIdentity.displayName) isn't allowed to use the camera. Turn it on in Settings, or paste a link instead.", settings: true)
                }
            }
        }
    }

    private func note(_ sentence: String, settings: Bool) -> some View {
        VStack(spacing: 14) {
            Text(sentence)
                .font(.callout)
                .foregroundStyle(.white.opacity(0.85))
                .multilineTextAlignment(.center)
            if settings {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The live picture, filling the well.
private struct CameraPreview: UIViewRepresentable {
    let onCode: @MainActor (String) -> Void
    let onFailure: @MainActor () -> Void

    func makeCoordinator() -> ScannerSession { ScannerSession() }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.videoGravity = .resizeAspectFill
        view.previewLayer.session = context.coordinator.session
        context.coordinator.onCode = onCode
        context.coordinator.onFailure = onFailure
        context.coordinator.start()
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {
        context.coordinator.onCode = onCode
        context.coordinator.onFailure = onFailure
    }

    static func dismantleUIView(_ view: PreviewView, coordinator: ScannerSession) {
        coordinator.stop()
    }
}

private final class PreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

/// The capture session, configured and run on its own queue; codes are delivered on the main
/// queue. A code is passed on once, and again only after a few seconds (a person holding the
/// phone still over a code that was refused can try it again without leaving the screen).
private final class ScannerSession: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "boxmail.camera")
    /// The queue's alone.
    private var configured = false
    /// The main queue's alone.
    var onCode: (@MainActor (String) -> Void)?
    var onFailure: (@MainActor () -> Void)?
    private var last: (code: String, at: Date)?

    func start() {
        queue.async { [self] in
            if configureIfNeeded() {
                if !session.isRunning { session.startRunning() }
            }
        }
    }

    func stop() {
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
        }
    }

    private func configureIfNeeded() -> Bool {
        guard !configured else { return true }
        configured = true
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            DispatchQueue.main.async { [weak self] in self?.onFailure?() }
            return false
        }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else {
            DispatchQueue.main.async { [weak self] in self?.onFailure?() }
            return false
        }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        if output.availableMetadataObjectTypes.contains(.qr) {
            output.metadataObjectTypes = [.qr]
        }
        return true
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        let codes = metadataObjects.compactMap { ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }
        guard let code = codes.first else { return }
        // The delegate queue is the main queue (setMetadataObjectsDelegate above).
        MainActor.assumeIsolated {
            let now = Date()
            if let last, last.code == code, now.timeIntervalSince(last.at) < 4 { return }
            last = (code, now)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onCode?(code)
        }
    }
}
