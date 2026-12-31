import Flutter
import UIKit
import WebKit

private func readerError(_ code: String, _ message: String) -> FlutterError {
  FlutterError(code: "reader-" + code, message: message, details: nil)
}

/// Observe the release point without winning a gesture or delaying WebKit.
/// Only a matching DOM handle hit during this touch can request a callback.
final class SelectionReleaseObserver: UIGestureRecognizer {
  private var start: CGPoint?
  private var size: CGSize?
  private var request: Int?
  var release: ((Int, CGVector) -> Void)?

  override init(target: Any?, action: Selector?) {
    super.init(target: target, action: action)
    cancelsTouchesInView = false
    delaysTouchesBegan = false
    delaysTouchesEnded = false
  }

  override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
  override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    guard start == nil, touches.count == 1, let touch = touches.first, touch.type == .direct,
          let view else { state = .failed; return }
    start = touch.location(in: view)
    size = view.bounds.size
  }

  func arm(_ id: Int) {
    if start != nil && state == .possible { request = id }
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    defer { state = .failed }
    guard let request, let start, let view, view.bounds.size == size,
          let touch = touches.first else { return }
    let end = touch.location(in: view)
    let delta = CGVector(dx: end.x - start.x, dy: end.y - start.y)
    if hypot(delta.dx, delta.dy) >= 8 { release?(request, delta) }
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }

  override func reset() {
    super.reset()
    start = nil
    request = nil
    size = nil
  }
}

/// Own the unmodified confirmation keys only while an explicit preview is
/// active. UIKit can otherwise consume Return for focus navigation before it
/// reaches either Flutter or the DOM. No extra view covers the document.
final class RegionKeyContainer: UIView {
  private var request: Int?
  private var forward: ((String) -> Void)?
  private var lease = UUID().uuidString
  override var canBecomeFirstResponder: Bool { request != nil }

  func begin(_ id: Int, forward: @escaping (String) -> Void) {
    lease = UUID().uuidString
    request = id
    self.forward = forward
    if window != nil { becomeFirstResponder() }
    UIMenuSystem.main.setNeedsRebuild()
  }

  func finish(_ id: Int? = nil) {
    guard let current = request, id == nil || current == id else { return }
    request = nil
    forward = nil
    if isFirstResponder { resignFirstResponder() }
    UIMenuSystem.main.setNeedsRebuild()
  }

  override var keyCommands: [UIKeyCommand]? {
    guard request != nil, window == nil || isFirstResponder else { return nil }
    return ["\r", UIKeyCommand.inputEscape].map { input in
      let key = UIKeyCommand(title: "", action: #selector(handleReviewKey(_:)),
                             input: input, propertyList: lease)
      key.wantsPriorityOverSystemBehavior = true
      return key
    }
  }

  @objc func handleReviewKey(_ command: UIKeyCommand) {
    guard window == nil || isFirstResponder, command.propertyList as? String == lease,
          let input = command.input, input == "\r" || input == UIKeyCommand.inputEscape else { return }
    forward?(input == "\r" ? "Enter" : "Escape")
  }
}

private final class ReaderPane: NSObject, FlutterPlatformView {
  let container: RegionKeyContainer
  weak var owner: ReaderHost?
  init(frame: CGRect, owner: ReaderHost) {
    container = RegionKeyContainer(frame: frame)
    container.clipsToBounds = true
    self.owner = owner
  }
  func view() -> UIView { container }
  deinit { owner?.detach(container) }
}

/// One reader per implicit Flutter engine. Flutter owns composition and size.
/// A fresh web view, origin, message handler and resource inventory belong to
/// each open. Neither a replaced view nor its pending tasks can publish events.
final class ReaderHost: NSObject, FlutterPlatformViewFactory, WKNavigationDelegate, WKScriptMessageHandler {
  private let channel: FlutterMethodChannel
  private let publicationClosed: () -> Void
  private weak var container: RegionKeyContainer?
  private var web: WKWebView?
  private weak var selectionRelease: SelectionReleaseObserver?
  private var scheme: ReaderScheme?
  private var endpoint: URL?
  private var session: String?
  private var opening: FlutterResult?
  private var requestedSize: CGSize?
  private var visible = false
  private var color = UIColor.systemBackground
  private var documentStarted = false
  private var rules: WKContentRuleList?
  private let io = DispatchQueue(label: "io.busystack.busybooks.publication", qos: .userInitiated)
  private static let frameLimit = 1024 * 1024

  init(registrar: FlutterPluginRegistrar, publicationClosed: @escaping () -> Void = {}) {
    self.publicationClosed = publicationClosed
    let name = "io.busystack.busybooks/reader"
    channel = FlutterMethodChannel(name: name, binaryMessenger: registrar.messenger())
    super.init()
    registrar.register(self, withId: name)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(FlutterMethodNotImplemented); return }
      self.handle(call, result)
    }
  }

  func create(withFrame frame: CGRect, viewIdentifier: Int64, arguments: Any?) -> FlutterPlatformView {
    let pane = ReaderPane(frame: frame, owner: self)
    container = pane.container
    mount()
    return pane
  }

  fileprivate func detach(_ old: UIView) {
    if container === old {
      container?.finish()
      container = nil
      requestedSize = nil
      close()
    }
  }

  private var sized: Bool {
    guard let size = requestedSize, let bounds = container?.bounds else { return false }
    return abs(size.width - bounds.width) < 1 && abs(size.height - bounds.height) < 1
  }

  private func mount() {
    guard let container = container, let web = web, let url = endpoint else { return }
    if web.superview !== container {
      web.frame = container.bounds
      web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      container.addSubview(web)
    }
    web.isHidden = !visible || !sized
    if !documentStarted && sized {
      documentStarted = true
      web.load(URLRequest(url: url))
    }
  }

  private func handle(_ call: FlutterMethodCall, _ reply: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    switch call.method {
    case "open":
      guard let args = args, let token = args["session"] as? String,
            !token.isEmpty, token.utf8.count <= 128,
            let cache = args["cacheDirectory"] as? String,
            let publication = args["publicationPath"] as? String,
            let id = args["id"] as? String, let format = args["format"] as? String,
            let bootstrap = Bundle.main.url(
              forResource: FlutterDartProject.lookupKey(forAsset: "assets/reader/bootstrap.js"),
              withExtension: nil)
      else { reply(readerError("open", "Invalid publication descriptor")); return }
      close()
      // The bundled PDF.js render path calls Map.getOrInsertComputed directly.
      if #unavailable(iOS 26.2), format == "pdf" {
        reply(readerError("engine", "PDF reading requires iPadOS 26.2 or later"))
        return
      }
      session = token
      opening = reply
      let loading = (args["loadingQuery"] as? String)?.removingPercentEncoding ?? ""
      let host = "r-" + UUID().uuidString.lowercased()
      var url = URLComponents()
      url.scheme = "busybooks"
      url.host = host
      url.path = "/index_linux.html"
      url.queryItems = [URLQueryItem(name: "session", value: token),
                        URLQueryItem(name: "loading", value: loading)]
      endpoint = url.url
      io.async { [weak self] in
        let resources = Result {
          try ReaderResources(cache: cache, publication: publication, id: id,
                              format: format, assets: bootstrap.deletingLastPathComponent())
        }
        DispatchQueue.main.async { [weak self] in
          guard let self = self, self.endpoint?.host == host else { return }
          do { self.configure(ReaderScheme(host: host, resources: try resources.get())) }
          catch { self.close(readerError("resources", "Invalid prepared publication: \(error.localizedDescription)")) }
        }
      }
    case "close":
      close()
      reply(nil)
    case "surface":
      guard let canvas = args?["canvas"] as? NSNumber else {
        reply(readerError("surface", "Missing canvas color")); return
      }
      let value = canvas.uint32Value
      color = UIColor(red: CGFloat((value >> 16) & 255) / 255,
                      green: CGFloat((value >> 8) & 255) / 255,
                      blue: CGFloat(value & 255) / 255, alpha: 1)
      web?.underPageBackgroundColor = color
      container?.backgroundColor = color
      reply(nil)
    case "bounds":
      guard let w = args?["width"] as? Double, let h = args?["height"] as? Double,
            w > 0, h > 0, w.isFinite, h.isFinite else {
        reply(readerError("bounds", "Invalid reader bounds")); return
      }
      let size = CGSize(width: w, height: h)
      requestedSize = size
      acknowledge(size, attempts: 60, reply)
    case "visible":
      guard let show = call.arguments as? Bool, !show || sized else {
        reply(readerError("bounds", "Reader allocation changed")); return
      }
      if visible != show { UIMenuSystem.main.setNeedsRebuild() }
      visible = show
      if !show { container?.finish(); web?.endEditing(true) }
      mount()
      reply(nil)
    case "dispatch":
      dispatch(call.arguments as? String, reply)
    case "capture":
      guard let web = web, !web.isHidden else {
        reply(readerError("capture", "No visible reader")); return
      }
      web.takeSnapshot(with: nil) { [weak self, weak web] image, error in
        guard let web = web, self?.web === web, let data = image?.pngData(), data.count <= 64 << 20 else {
          reply(readerError("capture", error?.localizedDescription ?? "Snapshot unavailable")); return
        }
        reply(FlutterStandardTypedData(bytes: data))
      }
    case "focus", "focusChrome", "hasFocus":
      guard let token = args?["session"] as? String, token == session, let web = web else {
        if call.method == "hasFocus" { reply(false) }
        else { reply(readerError("focus", "Reader is unavailable")) }
        return
      }
      if call.method == "hasFocus" {
        reply(!web.isHidden && web.window?.isKeyWindow == true && Self.hasResponder(web))
      } else if call.method == "focusChrome" {
        web.endEditing(true)
        web.resignFirstResponder()
        reply(nil)
      } else if !web.isHidden && (Self.hasResponder(web) || web.becomeFirstResponder()) {
        reply(nil)
      } else {
        reply(readerError("focus", "Cannot focus the inactive reader"))
      }
    default: reply(FlutterMethodNotImplemented)
    }
  }

  private func forward(_ command: [String: Any], session token: String) {
    guard session == token, visible, web?.isHidden == false, sized else { return }
    var frame = command
    frame["session"] = token
    guard let payload = try? JSONSerialization.data(withJSONObject: frame) else { return }
    dispatch(String(decoding: payload, as: UTF8.self)) { _ in }
  }

  private func dispatch(_ frame: String?, _ reply: @escaping FlutterResult) {
    guard let web = web, let token = session, let frame,
          Self.valid(frame, owner: token, command: true) else {
      reply(readerError("dispatch", "Invalid or obsolete reader command")); return
    }
    // Pass JSON as a string argument so JS parses escaped UTF-16 chunk
    // boundaries. Never interpolate a command into executable script.
    web.callAsyncJavaScript("window.busybooks.dispatch(JSON.parse(frame))",
                            arguments: ["frame": frame], in: nil, in: .page) { [weak self, weak web] result in
      guard let web = web, self?.web === web else {
        reply(readerError("closed", "Reader replaced")); return
      }
      switch result {
      case .success: reply(nil)
      case .failure(let error): reply(readerError("dispatch", error.localizedDescription))
      }
    }
  }

  private static func hasResponder(_ view: UIView) -> Bool {
    view.isFirstResponder || view.subviews.contains(where: hasResponder)
  }

  private func acknowledge(_ size: CGSize, attempts: Int, _ reply: @escaping FlutterResult) {
    guard size == requestedSize, attempts > 0 else {
      reply(readerError("bounds", "Reader bounds not applied")); return
    }
    if sized {
      mount()
      reply(nil)
    } else {
      // Platform-view creation and UIKit layout can trail Flutter's frame.
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) {
        self.acknowledge(size, attempts: attempts - 1, reply)
      }
    }
  }

  private func configure(_ loader: ReaderScheme) {
    if let rules = rules { install(loader, rules); return }
    // Block network requests even for the document's subframes. CSP and
    // navigation policy independently limit scripts, frames and destinations.
    let blocked = ["http", "https", "ws", "wss", "ftp", "file"]
    let filter = "[" + blocked.map {
      #"{"trigger":{"url-filter":"^\#($0):"},"action":{"type":"block"}}"#
    }.joined(separator: ",") + "]"
    WKContentRuleListStore.default().compileContentRuleList(
      forIdentifier: "BusyBooksOffline1", encodedContentRuleList: filter
    ) { [weak self] rules, error in
      guard let self = self, self.endpoint?.host == loader.host else { return }
      guard let rules = rules else {
        self.close(readerError("policy", error?.localizedDescription ?? "Cannot enforce offline policy"))
        return
      }
      self.rules = rules
      self.install(loader, rules)
    }
  }

  private func install(_ loader: ReaderScheme, _ rules: WKContentRuleList) {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.setURLSchemeHandler(loader, forURLScheme: "busybooks")
    config.userContentController.add(rules)
    config.userContentController.add(ReaderMessages(self), name: "busybooks")
    config.preferences.javaScriptCanOpenWindowsAutomatically = false
    let browser = WKWebView(frame: .zero, configuration: config)
    let observer = SelectionReleaseObserver(target: nil, action: nil)
    observer.release = { [weak self, weak browser, token = session] request, delta in
      guard let self, let browser, browser === self.web, let token else { return }
      self.forward(["action": "selectionHandle", "request": request, "dx": delta.dx, "dy": delta.dy],
                   session: token)
    }
    browser.addGestureRecognizer(observer)
    selectionRelease = observer
    browser.navigationDelegate = self
    browser.allowsLinkPreview = false
    browser.scrollView.contentInsetAdjustmentBehavior = .never
    browser.underPageBackgroundColor = color
    web = browser
    scheme = loader
    mount()
    let reply = opening
    opening = nil
    reply?(nil)
  }

  private func close(_ reason: FlutterError = readerError("closed", "Reader replaced")) {
    container?.finish()
    let reply = opening
    opening = nil
    if session != nil { publicationClosed() }
    session = nil
    endpoint = nil
    documentStarted = false
    if visible { UIMenuSystem.main.setNeedsRebuild() }
    visible = false
    web?.navigationDelegate = nil
    web?.configuration.userContentController.removeScriptMessageHandler(forName: "busybooks")
    scheme?.cancelAll()
    web?.stopLoading()
    web?.removeFromSuperview()
    web = nil
    scheme = nil
    reply?(reason)
  }

  // Decode only the envelope. A UTF-16 chunk can end halfway through a
  // surrogate pair. Parsing the chunk as an NSString would reject that valid
  // transfer before the shared protocol has a chance to reassemble it.
  private struct Header: Decodable {
    let session: String
    let type: String?
    let action: String?
  }

  private struct Interaction: Decodable {
    let request: Int
  }

  private static func envelope(_ frame: String, owner: String, command: Bool) -> String? {
    guard frame.utf8.count <= frameLimit,
          let header = try? JSONDecoder().decode(Header.self, from: Data(frame.utf8)),
          header.session == owner,
          let name = command ? header.action : header.type, !name.isEmpty else { return nil }
    return name
  }

  static func valid(_ frame: String, owner: String, command: Bool) -> Bool {
    envelope(frame, owner: owner, command: command) != nil
  }

  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    let frame = message.frameInfo
    guard let token = session, message.webView === web, frame.isMainFrame,
          frame.securityOrigin.protocol == "busybooks", frame.securityOrigin.host == endpoint?.host,
          frame.request.url == endpoint, let text = message.body as? String else { return }
    guard let type = Self.envelope(text, owner: token, command: false) else {
      emitFailure("Invalid reader event or bridge frame limit exceeded", bridge: true)
      return
    }
    if type == "regionReview" || type == "regionSelected" || type == "regionDismissed" || type == "selectionHandle",
       let event = try? JSONDecoder().decode(Interaction.self, from: Data(text.utf8)) {
      switch type {
      case "selectionHandle":
        if visible && web?.isHidden == false { selectionRelease?.arm(event.request) }
        return
      case "regionReview":
        guard visible, web?.isHidden == false else { return }
        container?.begin(event.request) { [weak self] key in
          self?.forward(["action": "regionKey", "request": event.request, "key": key], session: token)
        }
        return
      case "regionSelected", "regionDismissed":
        container?.finish(event.request)
      default: break
      }
    }
    channel.invokeMethod("event", arguments: text)
  }

  var shortcutSession: String? {
    guard visible, sized, let web, !web.isHidden, web.window?.isKeyWindow == true,
          container?.canBecomeFirstResponder == false, !Self.hasResponder(web) else { return nil }
    return session
  }

  func requestShortcut(_ input: String, session token: String) {
    guard token == shortcutSession else { return }
    // A separate method keeps UIKit shortcuts outside publication messages.
    channel.invokeMethod("readerShortcut", arguments: ["session": token, "key": input])
  }

  private func emitFailure(_ message: String, bridge: Bool = false) {
    guard let token = session else { return }
    let event = ["type": bridge ? "bridgeError" : "error", "session": token, "message": message]
    do {
      let data = try JSONSerialization.data(withJSONObject: event)
      channel.invokeMethod("event", arguments: String(decoding: data, as: UTF8.self))
    } catch { assertionFailure("Invalid native reader event: \(error)") }
  }

  func webView(_ browser: WKWebView, decidePolicyFor action: WKNavigationAction,
               decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    guard browser === web, let target = action.targetFrame, let url = action.request.url,
          !action.shouldPerformDownload else { decisionHandler(.cancel); return }
    let allowed = target.isMainFrame
      ? (url == endpoint && action.navigationType == .other && browser.backForwardList.currentItem == nil)
      : (url.scheme == "blob" || url.absoluteString == "about:blank")
    decisionHandler(allowed ? .allow : .cancel)
  }

  func webView(_ browser: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    if browser === web { emitFailure(error.localizedDescription) }
  }

  func webView(_ browser: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
               withError error: Error) {
    if browser === web { emitFailure(error.localizedDescription) }
  }

  func webViewWebContentProcessDidTerminate(_ browser: WKWebView) {
    guard browser === web else { return }
    emitFailure("The reader process terminated. Reopen the book.")
    close()
  }
}

private final class ReaderMessages: NSObject, WKScriptMessageHandler {
  weak var host: ReaderHost?
  init(_ host: ReaderHost) { self.host = host }
  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    host?.userContentController(controller, didReceive: message)
  }
}
