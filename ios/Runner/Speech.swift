import AVFAudio
import Flutter
import UIKit

final class ReaderSpeech: NSObject, FlutterPlugin, AVSpeechSynthesizerDelegate {
  private let synthesizer = AVSpeechSynthesizer()
  private let audio = AVAudioSession.sharedInstance()
  private let channel: FlutterMethodChannel
  private var current: (id: Int, utterance: AVSpeechUtterance)?
  private var sessionActive = false
  private var interrupted = false
  private var observers = [NSObjectProtocol]()

  static func register(with registrar: FlutterPluginRegistrar) {
    _ = install(with: registrar)
  }

  static func install(with registrar: FlutterPluginRegistrar) -> ReaderSpeech {
    let service = ReaderSpeech(registrar)
    registrar.addMethodCallDelegate(service, channel: service.channel)
    registrar.publish(service)
    return service
  }

  private init(_ registrar: FlutterPluginRegistrar) {
    channel = FlutterMethodChannel(name: "io.busystack.busybooks/speech", binaryMessenger: registrar.messenger())
    super.init()
    synthesizer.delegate = self
    synthesizer.usesApplicationAudioSession = true
    observe(UIScene.willDeactivateNotification) { service, _ in service.cancelReading() }
    observe(AVAudioSession.interruptionNotification) { service, notification in
      guard let value = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
            let type = AVAudioSession.InterruptionType(rawValue: value) else { return }
      service.interrupted = type == .began
      if type == .began { service.cancelReading() }
    }
    observe(AVAudioSession.routeChangeNotification) { service, notification in
      guard let value = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
            AVAudioSession.RouteChangeReason(rawValue: value) == .oldDeviceUnavailable else { return }
      service.cancelReading()
    }
    observe(AVAudioSession.mediaServicesWereLostNotification) { service, _ in service.cancelReading() }
  }

  private func observe(_ name: Notification.Name, _ action: @escaping (ReaderSpeech, Notification) -> Void) {
    observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
      [weak self] notification in
      if let self { action(self, notification) }
    })
  }

  static func rate(_ speed: Double) -> Float {
    // Scale either side of Apple's default independently to retain the
    // normal speaking rate at 1× across voices and OS versions.
    let speed = Float(min(2, max(0.5, speed)))
    let normal = AVSpeechUtteranceDefaultSpeechRate
    if speed <= 1 {
      return normal - (normal - AVSpeechUtteranceMinimumSpeechRate) * (1 - speed)
    }
    return normal + (AVSpeechUtteranceMaximumSpeechRate - normal) * (speed - 1)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    do {
      switch call.method {
      case "voices":
        let locale = Locale.current
        result(AVSpeechSynthesisVoice.speechVoices().map { voice in
          ["id": voice.identifier, "name": voice.name,
           "language": locale.localizedString(forIdentifier: voice.language) ?? voice.language]
        })
      case "speak":
        guard let args = call.arguments as? [String: Any], let id = args["utterance"] as? Int,
              id > 0, let text = args["text"] as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let speed = args["speed"] as? Double, speed.isFinite,
              !interrupted,
              UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive })
        else { throw SpeechFailure.unavailable }
        stop()
        try audio.setCategory(.playback, mode: .spokenAudio)
        try audio.setActive(true)
        sessionActive = true
        let utterance = AVSpeechUtterance(string: text)
        if let voice = args["voice"] as? String, !voice.isEmpty {
          utterance.voice = AVSpeechSynthesisVoice(identifier: voice)
        }
        utterance.rate = Self.rate(speed)
        current = (id, utterance)
        synthesizer.speak(utterance)
        result(nil)
      case "pause":
        guard current != nil, synthesizer.pauseSpeaking(at: .immediate) else { throw SpeechFailure.unavailable }
        result(nil)
      case "resume":
        guard current != nil, synthesizer.continueSpeaking() else { throw SpeechFailure.unavailable }
        result(nil)
      case "stop":
        stop()
        result(nil)
      default: result(FlutterMethodNotImplemented)
      }
    } catch {
      stop()
      result(FlutterError(code: "speechUnavailable", message: nil, details: nil))
    }
  }

  func cancelReading() {
    stop()
    // Also invalidate Dart passage extraction between native utterances.
    send(0, "cancelled")
  }

  private func send(_ id: Int, _ reason: String) {
    channel.invokeMethod("event", arguments: ["utterance": id, "reason": reason])
  }

  private func releaseAudio() {
    if sessionActive {
      sessionActive = false
      try? audio.setActive(false, options: .notifyOthersOnDeactivation)
    }
  }

  private func stop() {
    let previous = current
    current = nil
    synthesizer.stopSpeaking(at: .immediate)
    releaseAudio()
    if let previous { send(previous.id, "cancelled") }
  }

  private func finish(_ utterance: AVSpeechUtterance, reason: String) {
    DispatchQueue.main.async { [weak self] in
      guard let self, let current = self.current, current.utterance === utterance else { return }
      self.current = nil
      self.releaseAudio()
      self.send(current.id, reason)
    }
  }

  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    finish(utterance, reason: "completed")
  }

  func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
    finish(utterance, reason: "cancelled")
  }

  func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    stop()
    observers.forEach(NotificationCenter.default.removeObserver)
    observers.removeAll()
    channel.setMethodCallHandler(nil)
  }

  private enum SpeechFailure: Error { case unavailable }
}
