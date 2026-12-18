import AVFoundation
import Foundation
import GenioCore
@preconcurrency import WebRTC

/// One OpenAI Live session. Media goes through WebRTC's native audio unit and
/// a custom DAT video source. The data channel carries UTF-8 events only.
@MainActor
final class LiveRTCTransport: NSObject, GPTLiveTransport {
  var onMessage: ((Data) -> Void)?
  var onFailure: ((String) -> Void)?
  /// Set from CallSession.start() after AudioManager.releaseForCall().
  var activatedByCall = false
  /// Local submission time, not an acknowledgement from the model.
  private(set) var lastVideoFrame: Date?

  private static let factory: RTCPeerConnectionFactory = {
    RTCInitializeSSL()
    // The pinned native factory's default video codec is H.264.
    return RTCPeerConnectionFactory()
  }()

  private let glasses: GlassesManager
  private var peer: RTCPeerConnection?
  private var events: RTCDataChannel?
  private var video: RTCRtpTransceiver?
  private var source: RTCVideoSource?
  private var capturer: RTCVideoCapturer?
  private var ownsAudio = false
  private var forwarding = false
  private var silenced = false

  init(glasses: GlassesManager) {
    self.glasses = glasses
    super.init()
  }

  func makeOffer() async throws -> String {
    guard peer == nil, !silenced else { throw CancellationError() }
    do {
      try prepareAudio()
      let config = RTCConfiguration()
      config.sdpSemantics = .unifiedPlan
      config.continualGatheringPolicy = .gatherOnce
      let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
      guard let pc = Self.factory.peerConnection(with: config, constraints: constraints, delegate: self)
      else { throw TransportError.setup }
      peer = pc

      // The audio track negotiates both directions. WebRTC plays the remote
      // track directly and does the echo cancellation and rate conversion.
      let mic = Self.factory.audioTrack(with: Self.factory.audioSource(with: constraints), trackId: "mic")
      let options = RTCRtpTransceiverInit()
      options.direction = .sendOnly
      guard pc.add(mic, streamIds: ["genio"]) != nil,
            let video = pc.addTransceiver(of: .video, init: options),
            let channel = pc.dataChannel(forLabel: "oai-events", configuration: RTCDataChannelConfiguration())
      else { throw TransportError.setup }
      self.video = video
      events = channel
      channel.delegate = self

      // No trickle endpoint. Send localDescription only after gathering all candidates.
      // In stable signaling state WebRTC generates an offer for this overload.
      try await pc.setLocalDescription()
      let deadline = ContinuousClock.now + .seconds(5)
      while pc.iceGatheringState != .complete {
        guard !silenced else { throw CancellationError() }
        guard ContinuousClock.now < deadline else { throw TransportError.ice }
        try await Task.sleep(for: .milliseconds(50))
      }
      try Task.checkCancellation()
      guard !silenced, let offer = pc.localDescription else { throw CancellationError() }
      guard offer.sdp.contains("a=candidate:") else { throw TransportError.ice }
      guard offer.sdp.contains("m=video"), offer.sdp.localizedCaseInsensitiveContains("H264/90000")
      else { throw TransportError.setup }
      return offer.sdp
    } catch {
      close()
      throw error
    }
  }

  func applyAnswer(_ sdp: String) async throws {
    guard let peer, !silenced else { throw CancellationError() }
    do {
      try await peer.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: sdp))
      try Task.checkCancellation()
      guard !silenced else { throw CancellationError() }
    } catch {
      close()
      throw error
    }
  }

  /// The app calls this after receiving session.started. Attaching a track
  /// later needs no renegotiation. A rejected video m-line leaves voice usable.
  func sessionStarted() {
    var direction = RTCRtpTransceiverDirection.inactive
    guard !silenced, !forwarding, let video,
          video.currentDirection(&direction), direction == .sendOnly else { return }
    forwarding = true
    glasses.onGenioFrame = { [weak self] sample in self?.submit(sample) }
  }

  func send(_ data: Data) -> Bool {
    guard let events, events.readyState == .open else { return false }
    return events.sendData(RTCDataBuffer(data: data, isBinary: false))
  }

  /// Stop both directions of media while the channel can still receive session.closed.
  /// A delayed close must never alter the next call's audio or camera.
  func silence() {
    guard !silenced else { return }
    silenced = true
    if forwarding {
      glasses.onGenioFrame = nil
      forwarding = false
    }
    detachVideo()
    for transceiver in peer?.transceivers ?? [] {
      transceiver.sender.track?.isEnabled = false
      transceiver.receiver.track?.isEnabled = false
      transceiver.stopInternal()
    }
    releaseAudio()
  }

  func close() {
    silence()
    events?.delegate = nil
    events?.close()
    events = nil
    video = nil
    peer?.delegate = nil
    peer?.close()
    peer = nil
    onMessage = nil
    onFailure = nil
  }

  // MARK: - Bluetooth audio

  private func prepareAudio() throws {
    let rtc = RTCAudioSession.sharedInstance()
    rtc.useManualAudio = true
    rtc.isAudioEnabled = false
    let config = RTCAudioSessionConfiguration()
    config.category = AVAudioSession.Category.playAndRecord.rawValue
    config.mode = AVAudioSession.Mode.voiceChat.rawValue
    config.categoryOptions = [.allowBluetoothHFP]
    config.sampleRate = 16_000
    config.ioBufferDuration = 0.02
    RTCAudioSessionConfiguration.setWebRTC(config)

    if activatedByCall {
      // CallKit already configured and activated this session.
      rtc.audioSessionDidActivate(rtc.session)
    } else {
      rtc.lockForConfiguration()
      defer { rtc.unlockForConfiguration() }
      try rtc.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
      try rtc.setActive(true)
    }
    ownsAudio = true
    guard rtc.session.isInputAvailable else { throw TransportError.microphone }
    rtc.isAudioEnabled = true
  }

  private func releaseAudio() {
    guard ownsAudio else { return }
    ownsAudio = false
    let rtc = RTCAudioSession.sharedInstance()
    rtc.isAudioEnabled = false
    if activatedByCall {
      rtc.audioSessionDidDeactivate(rtc.session)
    } else {
      rtc.lockForConfiguration()
      defer { rtc.unlockForConfiguration() }
      try? rtc.setActive(false)
    }
  }

  // MARK: - Glasses video

  private func submit(_ sample: CMSampleBuffer?) {
    guard forwarding, let video else { return }
    guard let sample else {
      detachVideo()
      return
    }
    guard let image = CMSampleBufferGetImageBuffer(sample),
          RTCCVPixelBuffer.supportedPixelFormats().contains(NSNumber(value: CVPixelBufferGetPixelFormatType(image)))
    else { return }
    if source == nil {
      let source = Self.factory.videoSource()
      let track = Self.factory.videoTrack(with: source, trackId: "glasses")
      video.sender.track = track
      guard video.sender.track != nil else { return }
      self.source = source
      capturer = RTCVideoCapturer(delegate: source)
    }
    guard let source, let capturer else { return }
    // DAT delivers upright, decoded pixel buffers. No JPEG round trip or phone camera.
    let frame = RTCVideoFrame(
      buffer: RTCCVPixelBuffer(pixelBuffer: image), rotation: ._0,
      timeStampNs: Int64(DispatchTime.now().uptimeNanoseconds))
    source.capturer(capturer, didCapture: frame)
    lastVideoFrame = Date()
  }

  private func detachVideo() {
    if source != nil { video?.sender.track = nil }
    capturer = nil
    source = nil
    lastVideoFrame = nil
  }

  private enum TransportError: LocalizedError {
    case setup, microphone, ice, disconnected

    var errorDescription: String? {
      switch self {
      case .setup: return String(localized: "Could not set up Live audio and H.264 video.")
      case .microphone: return String(localized: "No microphone is available for Live.")
      case .ice: return String(localized: "Could not gather WebRTC network candidates.")
      case .disconnected: return String(localized: "The Live connection was lost.")
      }
    }
  }

  private nonisolated func connectionFailed() {
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.silenced else { return }
      self.silence()
      self.onFailure?(TransportError.disconnected.localizedDescription)
    }
  }
}

extension LiveRTCTransport: RTCDataChannelDelegate {
  nonisolated func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
    let data = buffer.data
    // Preserve the channel's order, including a final usage event before close.
    DispatchQueue.main.async { [weak self] in self?.onMessage?(data) }
  }

  nonisolated func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
    if dataChannel.readyState == .closed { connectionFailed() }
  }
}

extension LiveRTCTransport: RTCPeerConnectionDelegate {
  nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange state: RTCIceConnectionState) {
    if state == .failed || state == .closed { connectionFailed() }
  }

  nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange state: RTCPeerConnectionState) {
    if state == .failed || state == .closed { connectionFailed() }
  }

  nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange state: RTCSignalingState) {}
  nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange state: RTCIceGatheringState) {}
  nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
  nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
  nonisolated func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
  nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
  nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
  nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
}
