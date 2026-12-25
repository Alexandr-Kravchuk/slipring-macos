/// Sends pictures to the virtual camera that OBS Studio installs. OBS itself does not have to run.
///
/// macOS only accepts virtual cameras from registered developers, so Slipring borrows this one: like OBS, it
/// puts its pictures into the camera's input stream.
import CoreMedia
import CoreMediaIO

final class VirtualCamera: PictureSink {
    static let name = "OBS Virtual Camera"
    private static let id = "7626645E-4425-469E-9D8B-97E0FA59AC75"  // the same in every release of OBS
    private static let retryEvery = 3.0

    private struct Link {
        let device: CMIODeviceID, stream: CMIOStreamID, queue: CMSimpleQueue
    }

    private let connecting = DispatchQueue(label: "slipring virtual camera")
    private let lock = NSLock()
    private var link: Link?
    private var timer: DispatchSourceTimer?

    init() {
        connecting.sync { connect() }
        let timer = DispatchSource.makeTimerSource(queue: connecting)
        timer.schedule(deadline: .now() + Self.retryEvery, repeating: Self.retryEvery)
        timer.setEventHandler { [weak self] in self?.connect() }  // it may be installed later, or replaced by an update
        timer.resume()
        self.timer = timer
    }

    var problem: String {
        lock.withLock { link } != nil ? ""
            : "The call cannot see Slipring yet: open OBS once and choose Start Virtual Camera, then quit OBS."
    }

    func send(_ picture: Picture) {
        guard let queue = lock.withLock({ link?.queue }) else { return }
        guard CMSimpleQueueGetCount(queue) < CMSimpleQueueGetCapacity(queue), let sample = Self.sample(picture) else { return }
        let owned = Unmanaged.passRetained(sample)  // the camera releases it
        if CMSimpleQueueEnqueue(queue, element: owned.toOpaque()) != noErr { owned.release() }
    }

    func stop() {
        timer?.cancel()
        connecting.sync { disconnect() }
    }

    /// Wraps a picture for "now".
    static func sample(_ picture: Picture) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?, sample: CMSampleBuffer?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: picture, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(Full.rate)),
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: picture, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        return sample
    }

    private func connect() {
        let device = Self.device()
        if let link = lock.withLock({ link }) {
            if link.device == device { return }
            disconnect()
        }
        guard let device, let stream = Self.input(of: device) else { return }
        var queue: Unmanaged<CMSimpleQueue>?
        let copied = CMIOStreamCopyBufferQueue(stream, { _, _, _ in }, nil, &queue)
        guard copied == noErr, let queue = queue?.takeRetainedValue() else {
            logger.error("The virtual camera gave no queue (\(copied))")
            return
        }
        let started = CMIODeviceStartStream(device, stream)
        guard started == noErr else {
            logger.error("The virtual camera did not start (\(started))")
            return
        }
        lock.withLock { link = Link(device: device, stream: stream, queue: queue) }
        logger.notice("Connected to the virtual camera")
    }

    private func disconnect() {
        let old: Link? = lock.withLock {
            defer { link = nil }
            return link
        }
        if let old { CMIODeviceStopStream(old.device, old.stream) }
    }

    private static func device() -> CMIODeviceID? {
        numbers(of: CMIOObjectID(kCMIOObjectSystemObject), kCMIOHardwarePropertyDevices).first { device in
            var address = address(kCMIODevicePropertyDeviceUID), used: UInt32 = 0
            var uid: Unmanaged<CFString>?
            let size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard CMIOObjectGetPropertyData(device, &address, 0, nil, size, &used, &uid) == noErr else { return false }
            return (uid?.takeRetainedValue() as String?)?.caseInsensitiveCompare(id) == .orderedSame
        }
    }

    /// A virtual camera has two streams: one that apps watch, and one that takes pictures in.
    private static func input(of device: CMIODeviceID) -> CMIOStreamID? {
        numbers(of: device, kCMIODevicePropertyStreams).first { stream in
            var address = address(kCMIOStreamPropertyDirection), used: UInt32 = 0, direction: UInt32 = 1
            let size = UInt32(MemoryLayout<UInt32>.size)
            return CMIOObjectGetPropertyData(stream, &address, 0, nil, size, &used, &direction) == noErr && direction == 0
        }
    }

    private static func address(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(selector),
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    private static func numbers(of object: CMIOObjectID, _ selector: Int) -> [UInt32] {
        var address = address(selector), size: UInt32 = 0, used: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var numbers = [UInt32](repeating: 0, count: Int(size) / MemoryLayout<UInt32>.size)
        guard CMIOObjectGetPropertyData(object, &address, 0, nil, size, &used, &numbers) == noErr else { return [] }
        return numbers
    }
}
