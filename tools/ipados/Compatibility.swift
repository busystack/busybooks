import Flutter
import WebKit

// Build in the disposable compatibility target only.
final class CompatibilityFactory: NSObject, FlutterPlatformViewFactory {
  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol { FlutterStandardMessageCodec.sharedInstance() }
  func create(withFrame frame: CGRect, viewIdentifier: Int64, arguments: Any?) -> FlutterPlatformView {
    CompatibilityView(frame, arguments as! String)
  }
}

final class CompatibilityView: NSObject, FlutterPlatformView, WKScriptMessageHandler, WKURLSchemeHandler {
  private var browser: WKWebView!
  private let local: URL
  private let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
  init(_ frame: CGRect, _ url: String) {
    local = URL(string:url)!
    super.init()
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.userContentController.add(self, name:"busybooks")
    config.setURLSchemeHandler(self, forURLScheme:"busybooks")
    browser = WKWebView(frame:frame, configuration:config)
    browser.load(URLRequest(url:URL(string:"busybooks://reader/capabilities.html")!))
  }
  func view() -> UIView { browser }
  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    guard message.frameInfo.isMainFrame, let json = message.body as? String,
          json.utf8.count < 8192, let scheme = message.frameInfo.request.url?.scheme else { return }
    let result = folder.appendingPathComponent("wk-\(scheme).json")
    do { try Data(json.utf8).write(to: result, options: .atomic) }
    catch { print("PROBE write failed \(error)") }
    print("PROBE \(json)")
    if scheme == "busybooks" {
      browser.load(URLRequest(url:local))
    }
  }
  func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
    let types = ["html":"text/html","js":"text/javascript","mjs":"text/javascript","css":"text/css","wasm":"application/wasm"]
    guard let url = urlSchemeTask.request.url, url.host == "reader",
          let type = types[url.pathExtension], !url.path.contains(".."),
          let file = Bundle.main.url(forResource:FlutterDartProject.lookupKey(forAsset:"assets/reader"+url.path), withExtension:nil)
    else { urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist)); return }
    do {
      let bytes = try Data(contentsOf:file)
      let headers = ["Content-Type":type, "Content-Length":String(bytes.count)]
      urlSchemeTask.didReceive(HTTPURLResponse(url:url,statusCode:200,httpVersion:"HTTP/1.1",headerFields:headers)!)
      urlSchemeTask.didReceive(bytes)
      urlSchemeTask.didFinish()
    } catch { urlSchemeTask.didFailWithError(error) }
  }
  func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}
}
