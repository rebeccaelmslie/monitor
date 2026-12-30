import Foundation
import WebRTC

/// One encrypted connection between the two phones: sound, video and a small message channel.
@MainActor
final class Link: NSObject {
    static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(),
                                        decoderFactory: RTCDefaultVideoDecoderFactory())
    }()

    let attempt: String
    private(set) var pc: RTCPeerConnection!
    private var channel: RTCDataChannel?
    private var waiting: [RTCIceCandidate] = []
    private var hasRemote = false
    var videoSender: RTCRtpSender?
    var wantsVideo = false
    var lastHeard = Date()
    var energy: (Double, Double)?   // last total energy and duration of the microphone

    var onCandidate: (@MainActor ([String: Any]) -> Void)?
    var onMessage: (@MainActor ([String: Any]) -> Void)?
    var isOpen: Bool { channel?.readyState == .open }
    var reachedOtherPhone: Bool { hasRemote }

    init(attempt: String) {
        self.attempt = attempt
        super.init()
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.continualGatheringPolicy = .gatherContinually
        config.iceServers = [
            RTCIceServer(urlStrings: ["stun:stun.l.google.com:19302", "stun:stun.cloudflare.com:3478"]),
            // The PeerJS library's public default relay
            RTCIceServer(urlStrings: ["turn:eu-0.turn.peerjs.com:3478", "turn:us-0.turn.peerjs.com:3478"],
                         username: "peerjs", credential: "peerjsp")
        ]
        pc = Self.factory.peerConnection(with: config, constraints: Self.plain, delegate: self)
    }

    static let plain = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)

    // Parent's side
    func offer() async throws -> (sdp: String, audio: RTCAudioTrack?, video: RTCVideoTrack?) {
        let receive = RTCRtpTransceiverInit()
        receive.direction = .recvOnly
        let audio = pc.addTransceiver(of: .audio, init: receive)
        let video = pc.addTransceiver(of: .video, init: receive)
        channel = pc.dataChannel(forLabel: "monitor", configuration: RTCDataChannelConfiguration())
        channel?.delegate = self
        let sdp = try await pc.offer(for: Self.plain)
        try await pc.setLocalDescription(sdp)
        return (sdp.sdp, audio?.receiver.track as? RTCAudioTrack, video?.receiver.track as? RTCVideoTrack)
    }

    func accept(answer: String) async throws {
        try await pc.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: answer))
        flush()
    }

    // Baby's side
    func answer(offer: String, audio: RTCAudioTrack, video: RTCVideoTrack) async throws -> String {
        try await pc.setRemoteDescription(RTCSessionDescription(type: .offer, sdp: offer))
        _ = pc.add(audio, streamIds: ["baby"])
        videoSender = pc.add(video, streamIds: ["baby"])
        let sdp = try await pc.answer(for: Self.plain)
        try await pc.setLocalDescription(sdp)
        videoSender?.track = nil   // video is only sent while the parent asks for it
        flush()
        return sdp.sdp
    }

    func add(candidate c: [String: Any]) {
        guard let sdp = c["candidate"] as? String, let line = c["sdpMLineIndex"] as? Int else { return }
        let candidate = RTCIceCandidate(sdp: sdp, sdpMLineIndex: Int32(line), sdpMid: c["sdpMid"] as? String)
        if hasRemote { pc.add(candidate) { _ in } } else { waiting.append(candidate) }
    }

    private func flush() {
        hasRemote = true
        for c in waiting { pc.add(c) { _ in } }
        waiting = []
    }

    func send(_ object: [String: Any]) {
        guard isOpen, let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        channel?.sendData(RTCDataBuffer(data: data, isBinary: false))
    }

    func close() {
        onMessage = nil
        onCandidate = nil
        channel?.delegate = nil
        channel?.close()
        pc.close()
    }

    nonisolated private func onMain(_ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
    }
}

extension Link: RTCPeerConnectionDelegate {
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        var c: [String: Any] = ["candidate": candidate.sdp, "sdpMLineIndex": Int(candidate.sdpMLineIndex)]
        if let mid = candidate.sdpMid { c["sdpMid"] = mid }
        onMain { self.onCandidate?(c) }
    }
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        dataChannel.delegate = self
        onMain { self.channel = dataChannel }
    }
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    nonisolated func peerConnectionShouldNegotiate(_ pc: RTCPeerConnection) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didChange newState: RTCIceConnectionState) { Trace.log("ice state \(newState.rawValue)") }
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
}

extension Link: RTCDataChannelDelegate {
    nonisolated func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) { Trace.log("channel state \(dataChannel.readyState.rawValue)") }
    nonisolated func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard let object = try? JSONSerialization.jsonObject(with: buffer.data) as? [String: Any] else { return }
        onMain {
            self.lastHeard = Date()
            self.onMessage?(object)
        }
    }
}
