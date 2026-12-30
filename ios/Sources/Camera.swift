import AVFoundation
import WebRTC

/// The baby's phone: camera and microphone.
@MainActor
final class Camera {
    let audio: RTCAudioTrack
    let video: RTCVideoTrack
    private let source: RTCVideoSource
    let capturer: RTCCameraVideoCapturer
    private var position = AVCaptureDevice.Position.back

    init() {
        let quiet = RTCMediaConstraints(mandatoryConstraints: [
            "googEchoCancellation": "false", "googNoiseSuppression": "false",
            "googHighpassFilter": "false", "googAutoGainControl": "true"
        ], optionalConstraints: nil)
        audio = Link.factory.audioTrack(with: Link.factory.audioSource(with: quiet), trackId: "sound")
        source = Link.factory.videoSource()
        source.adaptOutputFormat(toWidth: 960, height: 720, fps: 15)
        video = Link.factory.videoTrack(with: source, trackId: "video")
        capturer = RTCCameraVideoCapturer(delegate: source)
    }

    func start() {
        let devices = RTCCameraVideoCapturer.captureDevices()
        guard let device = devices.first(where: { $0.position == position }) ?? devices.first else { return }
        func width(_ f: AVCaptureDevice.Format) -> Int32 { CMVideoFormatDescriptionGetDimensions(f.formatDescription).width }
        let formats = RTCCameraVideoCapturer.supportedFormats(for: device)
        guard let format = formats.min(by: { abs(width($0) - 960) < abs(width($1) - 960) }) else { return }
        capturer.startCapture(with: device, format: format, fps: 15)
    }

    func flip() {
        position = position == .back ? .front : .back
        capturer.stopCapture { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.start() } }
        }
    }

    func stop() { capturer.stopCapture() }
}
