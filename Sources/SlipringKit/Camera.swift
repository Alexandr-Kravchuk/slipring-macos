/// Reads the webcam. Never pans, tilts or zooms, and stops macOS from doing so.
import AVFoundation
import IOKit.audio
import QuartzCore

final class Camera: NSObject, FrameSource, AVCaptureVideoDataOutputSampleBufferDelegate {
    private static let fresh = 0.5  // seconds
    private static let retryEvery = 8.0  // some cameras, such as an iPhone, need several seconds to start

    private let name: String
    private let queue = DispatchQueue(label: "slipring camera", qos: .userInteractive)
    private let setup = DispatchQueue(label: "slipring camera setup")
    private let guarding = NSLock()
    private var newest: Frame?
    private var session: AVCaptureSession?, device: AVCaptureDevice?
    private var timer: DispatchSourceTimer?

    /// All cameras but the virtual ones, which are never used: Slipring would film itself.
    static var all: [AVCaptureDevice] {
        let types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .external, .continuityCamera]
        return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified).devices
            .filter { $0.transportType != Int32(bitPattern: UInt32(kIOAudioDeviceTransportTypeVirtual)) }
    }

    /// An empty name means the camera that the user prefers.
    static func find(_ name: String) throws -> AVCaptureDevice {
        let real = all
        if name.isEmpty {
            let preferred = AVCaptureDevice.systemPreferredCamera
            if let camera = real.first(where: { $0.uniqueID == preferred?.uniqueID }) ?? real.first { return camera }
            throw SetupError("No camera found. Plug one in, or open the lid.")
        }
        if let camera = real.first(where: { $0.localizedName == name }) { return camera }
        let known = real.map { "\"\($0.localizedName)\"" }.joined(separator: ", ")
        throw SetupError("Camera not found: \"\(name)\". This Mac has: \(known.isEmpty ? "none" : known).")
    }

    init(_ name: String) throws {
        self.name = name
        super.init()
        AVCaptureDevice.centerStageControlMode = .app  // following the user around would not match the room photo
        AVCaptureDevice.isCenterStageEnabled = false
        try start()
        let timer = DispatchSource.makeTimerSource(queue: setup)
        timer.schedule(deadline: .now() + Self.retryEvery, repeating: Self.retryEvery)
        timer.setEventHandler { [weak self] in
            guard let self, !ok else { return }
            do { try start() } catch { logger.error("Restarting the camera failed: \(error)") }
        }
        timer.resume()
        self.timer = timer
    }

    private func start() throws {
        session?.stopRunning()
        let device = try Self.find(name), session = AVCaptureSession(), output = AVCaptureVideoDataOutput()
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input), session.canAddOutput(output) else {
            throw SetupError("The camera \"\(device.localizedName)\" cannot be used.")
        }
        session.beginConfiguration()
        session.addInput(input)
        session.addOutput(output)
        session.sessionPreset = session.canSetSessionPreset(.hd1920x1080) ? .hd1920x1080 : .high
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Full.width,
            kCVPixelBufferHeightKey as String: Full.height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspectFill,
        ]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        session.commitConfiguration()
        session.startRunning()
        Self.configure(device) {
            let rates = device.activeFormat.videoSupportedFrameRateRanges
            if let rate = rates.first(where: { $0.minFrameRate < 30.5 && $0.maxFrameRate > 29.5 }) {
                let wanted = CMTime(value: 1, timescale: CMTimeScale(Full.rate))
                let duration = min(max(wanted, rate.minFrameDuration), rate.maxFrameDuration)
                device.activeVideoMinFrameDuration = duration
                device.activeVideoMaxFrameDuration = duration
            }
            if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { device.whiteBalanceMode = .continuousAutoWhiteBalance }
            if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
        }
        guarding.withLock { (self.session, self.device) = (session, device) }
        logger.notice("Using the camera \(device.localizedName, privacy: .public)")
    }

    private static func configure(_ device: AVCaptureDevice, _ change: () -> Void) {
        guard (try? device.lockForConfiguration()) != nil else { return }
        change()
        device.unlockForConfiguration()
    }

    var latest: Frame? { guarding.withLock { newest } }

    var ok: Bool { latest.map { CACurrentMediaTime() - $0.time < Self.fresh } ?? false }

    /// Effects that macOS adds to every picture, and that spoil the outline or the match with the room photo.
    var problem: String {
        guard let device = guarding.withLock({ device }) else { return "" }
        var on: [String] = []
        if device.isPortraitEffectActive { on.append("Portrait") }
        if #available(macOS 15, *), device.isBackgroundReplacementActive { on.append("Background") }
        if AVCaptureDevice.reactionEffectGesturesEnabled && device.canPerformReactionEffects { on.append("Reactions") }
        return on.isEmpty ? "" : "Turn off \(on.joined(separator: " and ")) in the green video menu in the menu bar."
    }

    func lock() {
        guard let device = guarding.withLock({ device }) else { return }
        Self.configure(device) {
            if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
            if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
            if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
        }
    }

    /// Give the camera back as it was: on automatic.
    func stop() {
        timer?.cancel()
        setup.sync {
            guard let device, let session else { return }
            Self.configure(device) {
                if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
                if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { device.whiteBalanceMode = .continuousAutoWhiteBalance }
                if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            }
            session.stopRunning()
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let picture = sample.imageBuffer, Full.fits(picture) else { return }
        let frame = Frame(picture: picture, time: CACurrentMediaTime())
        guarding.withLock { newest = frame }
    }
}
