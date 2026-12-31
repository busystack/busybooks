import CoreText
import Flutter
import UIKit
import WebKit

final class ReadingFonts: NSObject, FlutterPlugin {
  private var families: [String: Family]?
  private var catalogueRequests = [([String: Family]?) -> Void]()
  private var loadedAt: Date?
  private var probe: ReadingFontProbe?

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "io.busystack.busybooks/reading_fonts", binaryMessenger: registrar.messenger())
    let service = ReadingFonts()
    registrar.addMethodCallDelegate(service, channel: channel)
    registrar.publish(service)
  }

  private struct Face {
    let font: UIFont
    let weight: Int
    let italic: Bool
    var sources: [String] { [font.fontName, CTFontCopyFullName(font as CTFont) as String] }
    var spec: [String: Any] { ["sources": sources, "weight": weight, "italic": italic] }

    var probe: [String: Any] {
      // Compare an ASCII sample with Core Text to catch substitution even
      // when the configured CSS fallback itself draws visible glyphs.
      let line = CTLineCreateWithAttributedString(NSAttributedString(
        string: ReadingFontProbe.sample, attributes: [.font: font]
      ))
      return spec.merging(["width": CTLineGetTypographicBounds(line, nil, nil, nil)]) { _, width in width }
    }

    init(_ font: UIFont) {
      self.font = font
      italic = font.fontDescriptor.symbolicTraits.contains(.traitItalic)
      let traits = font.fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any]
      let value = traits?[.weight] as? Double ?? 0
      let weights: [(Double, Int)] = [
        (-0.8, 100), (-0.6, 200), (-0.4, 300), (0, 400), (0.23, 500),
        (0.3, 600), (0.4, 700), (0.56, 800), (0.62, 900),
      ]
      weight = weights.min(by: { abs($0.0 - value) < abs($1.0 - value) })!.1
    }
  }

  private struct Family {
    let name: String
    let label: String
    let faces: [Face]
    var local = false

    init?(name: String) {
      let fonts = UIFont.fontNames(forFamilyName: name).sorted().compactMap { UIFont(name: $0, size: 36) }
      var seen = Set<Int>()
      let faces = fonts.map(Face.init).filter { seen.insert($0.weight + ($0.italic ? 1000 : 0)).inserted }
      guard let normal = faces.filter({ !$0.italic }).min(by: {
        abs($0.weight - 400) < abs($1.weight - 400)
      }) else { return nil }
      self.name = name
      self.faces = faces
      label = CTFontCopyLocalizedName(normal.font as CTFont, kCTFontFamilyNameKey, nil) as String? ?? name
    }

    var resolution: [String: Any] {
      ["family": name, "faces": local ? faces.map(\.spec) : [], "cssFamily": !local]
    }

    func face(weight: Int, italic: Bool, size: CGFloat) -> UIFont? {
      let available = faces.filter { $0.italic == italic }
      let choices = available.isEmpty ? faces : available
      guard let nearest = choices.min(by: { abs($0.weight - weight) < abs($1.weight - weight) }),
            let font = UIFont(name: nearest.font.fontName, size: size) else { return nil }
      if italic && available.isEmpty,
         let descriptor = font.fontDescriptor.withSymbolicTraits(.traitItalic) {
        return UIFont(descriptor: descriptor, size: size)
      }
      return font
    }
  }

  private static let generics = [
    "serif": "Times New Roman", "sans-serif": "Helvetica", "monospace": "Courier New",
  ]

  private func catalogue(refresh: Bool = false, completion: @escaping ([String: Family]?) -> Void) {
    if !refresh, let families, let loadedAt,
       Date().timeIntervalSince(loadedAt) < 60, probe == nil {
      completion(families)
      return
    }
    catalogueRequests.append(completion)
    if probe != nil { return }
    let names = CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []
    let candidates = names.filter { !$0.hasPrefix(".") }.compactMap(Family.init(name:))
    let input = candidates.map { ["name": $0.name, "faces": $0.faces.map(\.probe)] as [String: Any] }
    probe = ReadingFontProbe(input: input) { [weak self] result in
      guard let self else { return }
      let ready = result.map { verified in
        Dictionary(uniqueKeysWithValues: candidates.compactMap { entry in
          guard let local = verified[entry.name] else { return nil }
          var family = entry
          family.local = local
          return (family.name, family)
        } as [(String, Family)])
      }
      self.families = ready
      self.loadedAt = Date()
      self.probe = nil
      let requests = self.catalogueRequests
      self.catalogueRequests.removeAll()
      requests.forEach { $0(ready) }
    }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "catalogue":
      catalogue(refresh: args["refresh"] as? Bool == true) { families in
        guard let families else { result(Self.unavailable); return }
        result(families.values.sorted {
          $0.label.localizedStandardCompare($1.label) == .orderedAscending
        }.map { ["id": $0.name, "label": $0.label] })
      }
    case "resolve", "preview":
      guard let name = args["name"] as? String else { result(Self.unavailable); return }
      if let generic = Self.generics[name] {
        if call.method == "resolve" {
          result(["family": name, "faces": [], "cssFamily": true])
        } else {
          result(Self.preview(Family(name: generic), args: args))
        }
        return
      }
      catalogue { families in
        let canonical = families?.keys.first { $0.caseInsensitiveCompare(name) == .orderedSame }
        guard let canonical, let family = families?[canonical],
              family.faces.allSatisfy({ UIFont(name: $0.font.fontName, size: 36) != nil }) else {
          result(Self.unavailable)
          return
        }
        result(call.method == "resolve" ? family.resolution : Self.preview(family, args: args))
      }
    default: result(FlutterMethodNotImplemented)
    }
  }

  private static let unavailable = FlutterError(code: "fontUnavailable", message: nil, details: nil)

  private static func preview(_ family: Family?, args: [String: Any]) -> Any {
    guard let family, let width = args["width"] as? Int, let height = args["height"] as? Int,
          (1...1024).contains(width), (1...512).contains(height),
          let scale = args["scale"] as? Double, (0.5...3).contains(scale),
          let size = args["size"] as? Double, (12...40).contains(size),
          let line = args["line"] as? Double, (1...2.2).contains(line),
          let weight = args["weight"] as? Int, (300...700).contains(weight),
          let prose = args["prose"] as? String, let bold = args["bold"] as? String,
          let italic = args["italic"] as? String, prose.count + bold.count + italic.count <= 4096,
          let foreground = (args["foreground"] as? NSNumber).flatMap({ UInt32(exactly: $0.int64Value) }),
          let background = (args["background"] as? NSNumber).flatMap({ UInt32(exactly: $0.int64Value) })
    else { return unavailable }

    func color(_ argb: UInt32) -> UIColor {
      UIColor(red: CGFloat((argb >> 16) & 255) / 255, green: CGFloat((argb >> 8) & 255) / 255,
              blue: CGFloat(argb & 255) / 255, alpha: CGFloat(argb >> 24) / 255)
    }

    let text = NSMutableAttributedString()
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineHeightMultiple = line
    for (sample, weight, italic) in [(prose, weight, false), (bold, 700, false), (italic, weight, true)] {
      guard let font = family.face(weight: weight, italic: italic, size: size) else { return unavailable }
      if text.length > 0 { text.append(NSAttributedString(string: " ")) }
      text.append(NSAttributedString(string: sample, attributes: [
        .font: font, .foregroundColor: color(foreground), .paragraphStyle: paragraph,
      ]))
    }
    let format = UIGraphicsImageRendererFormat()
    format.scale = scale
    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
    let image = UIGraphicsImageRenderer(size: bounds.size, format: format).image { context in
      color(background).setFill()
      context.fill(bounds)
      text.draw(with: bounds.insetBy(dx: 12, dy: 8), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    }
    guard let png = image.pngData() else { return unavailable }
    return FlutterStandardTypedData(bytes: png)
  }
}

/// Probe with the reader's nonpersistent WebKit configuration, including a
/// publication-style blob frame. Neither the probe nor the reader reads fonts.
final class ReadingFontProbe: NSObject, WKNavigationDelegate {
  static let sample = "WimQgjy 0816"
  private let browser: WKWebView
  private let input: [[String: Any]]
  private var completion: (([String: Bool]?) -> Void)?

  init(input: [[String: Any]], completion: @escaping ([String: Bool]?) -> Void) {
    self.input = input
    self.completion = completion
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    browser = WKWebView(frame: .zero, configuration: config)
    super.init()
    browser.navigationDelegate = self
    browser.loadHTMLString("<!doctype html><body></body>", baseURL: nil)
    DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
      self?.finish(nil)
    }
  }

  private func finish(_ result: [String: Bool]?) {
    let reply = completion
    completion = nil
    browser.stopLoading()
    reply?(result)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    Task { @MainActor [weak self] in
      guard let self else { return }
      let result = try? await browser.callAsyncJavaScript(
        Self.script, arguments: ["families": input, "sample": Self.sample], in: nil, contentWorld: .page
      )
      finish(result as? [String: Bool])
    }
  }

  private static let script = #"""
    const frame = document.createElement('iframe')
    const url = URL.createObjectURL(new Blob(['<!doctype html><body>'], {type: 'text/html'}))
    const loaded = new Promise((resolve, reject) => { frame.onload = resolve; frame.onerror = reject })
    frame.src = url
    document.body.append(frame)
    await loaded
    URL.revokeObjectURL(url)
    const contexts = [document, frame.contentDocument].map(doc => {
      const canvas = doc.createElement('canvas')
      canvas.width = 420; canvas.height = 56
      return [doc, canvas.getContext('2d', {willReadFrequently:true})]
    })
    const variants = async ([doc, ctx], family, local) => {
      const draw = (style, name) => {
        ctx.clearRect(0, 0, 420, 56)
        ctx.font = style + ' 36px ' + name
        const width = ctx.measureText(sample).width
        ctx.fillText(sample, 4, 40)
        const pixels = ctx.getImageData(0, 0, 420, 56).data
        let raster = 0, ink = 0
        for (let i = 3; i < pixels.length; i += 4) {
          raster = (Math.imul(raster, 31) + pixels[i]) | 0
          ink += pixels[i]
        }
        return {width, raster, ink}
      }
      for (const face of family.faces) {
        const style = (face.italic ? 'italic ' : '') + face.weight
        let name = JSON.stringify(family.name)
        let alias
        if (local) {
          alias = new doc.defaultView.FontFace('busybooks-probe',
            face.sources.map(value => 'local(' + JSON.stringify(value) + ')').join(','),
            {weight: String(face.weight), style: face.italic ? 'italic' : 'normal'})
          try { await alias.load() } catch { return false }
          doc.fonts.add(alias)
          name = 'busybooks-probe'
        }
        try {
          const serif = draw(style, name + ', serif')
          const mono = draw(style, name + ', monospace')
          // Independent fallback stacks must land on the same visible glyphs.
          if (!serif.ink || serif.raster !== mono.raster || Math.abs(serif.width - face.width) > 1.25) return false
        } finally {
          if (alias) doc.fonts.delete(alias)
        }
      }
      return true
    }
    const verified = {}
    for (const family of families) {
      if (await variants(contexts[0], family, true) && await variants(contexts[1], family, true)) {
        verified[family.name] = true
      } else if (await variants(contexts[0], family, false) && await variants(contexts[1], family, false)) {
        verified[family.name] = false
      }
    }
    return verified
    """#
}
