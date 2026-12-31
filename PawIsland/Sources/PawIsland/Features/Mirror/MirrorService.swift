import AppKit
import AVFoundation
import Observation

struct CameraInfo: Identifiable, Equatable {
    var id: String
    var name: String
    var symbol: String
}

/// One use of the camera. Everything about it is slow (up to seconds), so it is made, started and ended
/// on the camera queue only; the main thread gets the finished preview layer.
private final class Capture: @unchecked Sendable {
    private let lock = NSLock()
    private var ended = false
    private var session: AVCaptureSession?
    private(set) var layer: AVCaptureVideoPreviewLayer?

    /// May be called from any thread: a start that is still waiting its turn then never touches the camera.
    func cancel() { lock.withLock { ended = true } }
    private var cancelled: Bool { lock.withLock { ended } }

    /// The preview, once the camera is running; nil when it could not be used or is no longer wanted.
    func start(_ id: String, mirrored: Bool) -> AVCaptureVideoPreviewLayer? {
        guard !cancelled, let device = AVCaptureDevice(uniqueID: id), let input = try? AVCaptureDeviceInput(device: device) else { return nil }
        let s = AVCaptureSession()
        if s.canSetSessionPreset(.medium) { s.sessionPreset = .medium }
        guard s.canAddInput(input) else { return nil }
        s.addInput(input)
        let preview = AVCaptureVideoPreviewLayer(session: s)
        preview.videoGravity = .resizeAspectFill
        preview.backgroundColor = NSColor.black.cgColor
        if let connection = preview.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = mirrored
        }
        session = s
        layer = preview
        guard !cancelled else { return nil }
        s.startRunning()
        return s.isRunning ? preview : nil
    }

    func end() {
        session?.stopRunning()
        session?.inputs.forEach { session?.removeInput($0) }
        layer?.session = nil
        session = nil
        layer = nil
    }
}

/// The capture session exists only while the Mirror tab is on screen. The tab opens at once;
/// the camera list and the picture follow when they are ready.
@Observable
final class MirrorService {
    /// Kept from the last visit, so that the list is there at once.
    var cameras: [CameraInfo] = []
    var selected: String?
    var authorization = AVAuthorizationStatus.notDetermined
    /// The picture, once the camera runs.
    private(set) var preview: AVCaptureVideoPreviewLayer?
    /// Still finding the cameras or starting one.
    private(set) var loading = true

    /// Our own use of the camera, from before it is switched on until after it is off.
    @ObservationIgnored private(set) var running = false
    @ObservationIgnored private var capture: Capture?
    @ObservationIgnored private let queue = DispatchQueue(label: "mirror", qos: .userInitiated)
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var mirrored = true
    @ObservationIgnored var onRunningChange: (() -> Void)?

    func appear(preferred: String?, mirrored: Bool) {
        self.mirrored = mirrored
        visible = true
        if capture == nil { loading = true }
        if observers.isEmpty {
            for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.look() })
            }
        }
        look(preferred: preferred)
    }

    func stop() {
        visible = false
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        endCapture()
        loading = true
    }

    /// Finds the cameras in the background, then starts the chosen one.
    private func look(preferred: String? = nil) {
        queue.async { [weak self] in
            let authorization = AVCaptureDevice.authorizationStatus(for: .video)
            let found = Self.devices()
            DispatchQueue.main.async {
                guard let self, self.visible else { return }
                self.authorization = authorization
                if self.cameras != found { self.cameras = found }
                let old = self.selected
                if let preferred, found.contains(where: { $0.id == preferred }) { self.selected = preferred }
                if !found.contains(where: { $0.id == self.selected }) { self.selected = found.first?.id }
                if self.selected != old { self.endCapture() }
                self.startCapture()
            }
        }
    }

    private func startCapture() {
        guard capture == nil else { return }
        guard authorization == .authorized, let id = selected else { loading = false; return }
        loading = true
        let mine = Capture(), mirrored = mirrored
        capture = mine
        running = true
        onRunningChange?()
        queue.async { [weak self] in
            let layer = mine.start(id, mirrored: mirrored)
            DispatchQueue.main.async {
                guard let self, self.capture === mine else { return }
                self.preview = layer
                self.loading = false
                if layer == nil { self.endCapture() }
            }
        }
    }

    private func endCapture() {
        guard let old = capture else { return }
        capture = nil
        preview = nil
        old.cancel()
        queue.async { [weak self] in
            old.end()
            DispatchQueue.main.async {
                guard let self, self.capture == nil, self.running else { return }
                self.running = false
                self.onRunningChange?()
            }
        }
    }

    func requestAccess() {
        if authorization == .notDetermined {
            NSApp.activate(ignoringOtherApps: true)
            AVCaptureDevice.requestAccess(for: .video) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.authorization = AVCaptureDevice.authorizationStatus(for: .video)
                    if self.visible && self.authorization == .authorized { self.startCapture() }
                }
            }
        } else {
            openSettingsPane("com.apple.preference.security?Privacy_Camera")
        }
    }

    private static func devices() -> [CameraInfo] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
                                         mediaType: .video, position: .unspecified).devices.map { d in
            let symbol = d.deviceType == .continuityCamera ? "video.fill" : d.localizedName.contains("Display") ? "display" : "web.camera"
            return CameraInfo(id: d.uniqueID, name: d.localizedName, symbol: symbol)
        }
    }

    func select(_ id: String) {
        guard id != selected else { return }
        selected = id
        endCapture()
        startCapture()
    }

    func demo() {
        cameras = [CameraInfo(id: "1", name: "MacBook Camera", symbol: "web.camera"),
                   CameraInfo(id: "2", name: "iPhone Camera", symbol: "video.fill"),
                   CameraInfo(id: "3", name: "Studio Display Camera", symbol: "display")]
        selected = "1"
        authorization = .authorized
    }
}
