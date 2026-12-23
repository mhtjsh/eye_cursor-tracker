import AVFoundation
import GazeCore

/// Camera → face tracker, on one background queue. Late frames are dropped, never queued, so the Mac cannot fall behind.
final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    struct Reading: Sendable { var sample: GazeSample, blink: Float, faceCentre: SIMD2<Float>, distance: Float, time: TimeInterval }
    enum Failure: LocalizedError {
        case noCamera, busy
        var errorDescription: String? { self == .noCamera ? "No camera found." : "The camera couldn't be started. Another app may be using it." }
    }

    /// Called on the main queue for every frame; nil means no face.
    var onReading: ((Reading?) -> Void)?
    /// Called on the main queue if capture dies.
    var onFailure: ((Error) -> Void)?
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "saccade.camera", qos: .userInitiated)
    private var tracker: FaceTracker?, features: FeatureExtractor?, device: AVCaptureDevice?
    private var observers: [NSObjectProtocol] = []

    override init() {
        super.init()
        for n in [ProcessInfo.thermalStateDidChangeNotification, .NSProcessInfoPowerStateDidChange] {
            observers.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: nil) { [weak self] _ in self?.queue.async { self?.applyFrameRate() } })
        }
        observers.append(NotificationCenter.default.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: .main) { [weak self] _ in self?.onFailure?(Failure.busy) })
        observers.append(NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: .main) { [weak self] n in
            if let self, let d = n.object as? AVCaptureDevice, d == self.device { self.queue.async { self.tearDown() }; self.onFailure?(Failure.noCamera) }
        })
    }

    func start() {
        queue.async { [self] in
            do {
                if device == nil { try configure() }
                tracker?.reset()
                if !session.isRunning { session.startRunning() }
                applyFrameRate()
                if !session.isRunning { throw Failure.busy }
            } catch { DispatchQueue.main.async { self.onFailure?(error) } }
        }
    }

    func stop() { queue.async { [self] in if session.isRunning { session.stopRunning() } } }

    private func tearDown() {
        session.stopRunning(); session.inputs.forEach(session.removeInput); session.outputs.forEach(session.removeOutput); device = nil
    }

    private func configure() throws {
        // The built-in camera sits in a fixed place above the screen, which is what makes calibration last.
        guard let d = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external], mediaType: .video, position: .unspecified).devices.first else { throw Failure.noCamera }
        tracker = try tracker ?? FaceTracker(); features = try features ?? FeatureExtractor()
        // Centre Stage pans and zooms on its own, which would look like head movement.
        AVCaptureDevice.centerStageControlMode = .app
        AVCaptureDevice.isCenterStageEnabled = false

        session.beginConfiguration(); defer { session.commitConfiguration() }
        let input = try AVCaptureDeviceInput(device: d), out = AVCaptureVideoDataOutput()
        guard session.canAddInput(input) else { throw Failure.busy }
        session.addInput(input)
        out.alwaysDiscardsLateVideoFrames = true
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        out.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddOutput(out) else { session.removeInput(input); throw Failure.busy }
        session.addOutput(out)
        for p in [AVCaptureSession.Preset.hd1920x1080, .hd1280x720, .high] where session.canSetSessionPreset(p) { session.sessionPreset = p; break }
        device = d
    }

    /// 30 fps normally; 15 when the Mac is hot or saving power.
    private func applyFrameRate() {
        guard let d = device else { return }
        let info = ProcessInfo.processInfo, eased = info.isLowPowerModeEnabled || info.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        let want = eased ? 15.0 : 30.0
        guard let r = d.activeFormat.videoSupportedFrameRateRanges.first(where: { $0.minFrameRate <= want && want <= $0.maxFrameRate + 0.01 }), (try? d.lockForConfiguration()) != nil else { return }
        let t = want >= r.maxFrameRate ? r.minFrameDuration : CMTime(value: 1, timescale: CMTimeScale(want))
        d.activeVideoMinFrameDuration = t; d.activeVideoMaxFrameDuration = t
        d.unlockForConfiguration()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(buffer), let tracker, let features else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let reading: Reading? = autoreleasepool {
            guard let o = try? tracker.process(pb, time: now) else { return nil }
            let s = features.extract(o), nose = o.landmarks[168]
            return Reading(sample: s, blink: min(o.blendshapes[9], o.blendshapes[10]), faceCentre: SIMD2(nose.x / o.imageSize.x, nose.y / o.imageSize.y), distance: s.head[5], time: now)
        }
        DispatchQueue.main.async { self.onReading?(reading) }
    }
}
