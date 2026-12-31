import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private weak var reader: ReaderHost?

  // UIKit continues up the responder chain when Flutter leaves the first
  // chord unhandled. Never also dispatch from pressesBegan or a key monitor.
  override var keyCommands: [UIKeyCommand]? {
    guard let token = reader?.shortcutSession else { return super.keyCommands }
    return (super.keyCommands ?? []) + Self.readerCommands(token)
  }

  static func readerCommands(_ session: String) -> [UIKeyCommand] {
    ["f", "r"].map { input in
      let command = UIKeyCommand(title: "", action: #selector(readerShortcut(_:)), input: input,
                                 modifierFlags: input == "f" ? [.command] : [.command, .shift],
                                 propertyList: session)
      command.wantsPriorityOverSystemBehavior = true
      return command
    }
  }

  @objc func readerShortcut(_ command: UIKeyCommand) {
    guard let token = command.propertyList as? String, let input = command.input else { return }
    reader?.requestShortcut(input, session: token)
  }

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let speech = engineBridge.pluginRegistry.registrar(forPlugin: "BusyBooksSpeech")
      .map(ReaderSpeech.install(with:))
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "BusyBooksReadingFonts") {
      ReadingFonts.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "BusyBooksReader") {
      Documents.shared.register(registrar.messenger())
      // The engine retains its platform-view factory. The delegate must
      // not extend that engine's lifetime when it is replaced.
      let factory = ReaderHost(registrar: registrar, publicationClosed: { [weak speech] in speech?.cancelReading() })
      reader = factory
    }
  }
}
