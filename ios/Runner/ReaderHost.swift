import Flutter
import UIKit
import WebKit

private func readerError(_ code: String, _ message: String) -> FlutterError {
  FlutterError(code: "reader-" + code, message: message, details: nil)
}

private final class ReaderPane: NSObject, FlutterPlatformView {
  let container: UIView
  weak var owner: ReaderHost?
  init(frame: CGRect, owner: ReaderHost) {
    container = UIView(frame: frame)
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
  private weak var container: UIView?
  private var web: WKWebView?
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

  init(registrar: FlutterPluginRegistrar) {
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
      visible = show
      if !show { web?.endEditing(true) }
      mount()
      reply(nil)
    case "dispatch":
      guard let web = web, let token = session, let frame = call.arguments as? String,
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
    let reply = opening
    opening = nil
    session = nil
    endpoint = nil
    documentStarted = false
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

  private static func valid(_ frame: String, owner: String, command: Bool) -> Bool {
    guard frame.utf8.count <= frameLimit,
          let header = try? JSONDecoder().decode(Header.self, from: Data(frame.utf8)),
          header.session == owner,
          let name = command ? header.action : header.type else { return false }
    return !name.isEmpty
  }

  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    let frame = message.frameInfo
    guard let token = session, message.webView === web, frame.isMainFrame,
          frame.securityOrigin.protocol == "busybooks", frame.securityOrigin.host == endpoint?.host,
          frame.request.url == endpoint, let text = message.body as? String else { return }
    guard Self.valid(text, owner: token, command: false) else {
      emitFailure("Invalid reader event or bridge frame limit exceeded", bridge: true)
      return
    }
    channel.invokeMethod("event", arguments: text)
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
