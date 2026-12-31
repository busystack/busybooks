import Vision
import XCTest

// Standalone UI test target. The only supported data set is the disposable
// BB3-Tests folder with an Alpine collection and a noted "chapter" highlight.
@MainActor
final class Probe: XCTestCase {
  #if targetEnvironment(simulator)
    let app = XCUIApplication(bundleIdentifier: "io.busystack.busybooks")
  #else
    let app = XCUIApplication(bundleIdentifier: "io.busystack.busybooks.dev")
  #endif
  let pdf = "A Quiet PDF Library · Book · BB3-long.pdf"
  let comic = "Comic Library · Book · BB3-comic-long.cbz"

  override func setUp() {
    super.setUp()
    continueAfterFailure = false
  }

  func mark(_ event: String) {
    print("MEASURE", Int(Date().timeIntervalSince1970 * 1_000_000), event)
  }

  func capture(_ name: String) {
    let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    screenshot.name = name
    screenshot.lifetime = .keepAlways
    add(screenshot)
    print("CAPTURE", name, app.windows.firstMatch.frame)
  }

  func item(_ label: String) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", label))
      .firstMatch
  }

  func expect(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
    let element = item(label)
    XCTAssertTrue(
      element.exists || element.waitForExistence(timeout: 10), "Missing " + label, file: file,
      line: line)
  }

  func hit(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
    let element = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", label)
    ).firstMatch
    XCTAssertTrue(
      element.exists || element.waitForExistence(timeout: 5), "Missing " + label, file: file,
      line: line)
    // A control can be on screen before the next reader session is ready.
    // Never count a tap on a disabled command as an activation.
    if !element.isEnabled {
      guard element.wait(for: \.isEnabled, toEqual: true, timeout: 15) else {
        XCTFail("Disabled " + label, file: file, line: line)
        return
      }
    }
    // Route changes can briefly expose an offscreen item in the AX tree.
    if !element.isHittable {
      XCTAssertTrue(
        element.wait(for: \.isHittable, toEqual: true, timeout: 4),
        "Unreachable " + label, file: file, line: line)
    }
    element.tap()
  }

  func start() {
    app.terminate()
    app.launch()
    expect("Open Book")
    let w = app.windows.firstMatch
    if w.frame.width <= 500 { expandWindow(w) }
  }

  func expandWindow(_ window: XCUIElement) {
    // The title bar in a floating iPad window can occupy one or two rows.
    for y: CGFloat in [16, 32] {
      guard window.frame.width <= 500 else { return }
      window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(
        CGVector(dx: 0, dy: y)
      ).doubleTap()
      sleep(2)
    }
    // Double-tapping the title bar can leave a floating window unchanged.
    // Drag its actual resize handle to the screen corner in that case.
    let frame = window.frame
    guard frame.width <= 500 else { return }
    let screen = XCUIScreen.main.screenshot().image.size
    let destination = window.coordinate(withNormalizedOffset: .zero).withOffset(
      CGVector(dx: screen.width - frame.minX - 10, dy: screen.height - frame.minY - 15))
    window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(
      CGVector(dx: -7, dy: -7)
    ).press(forDuration: 0.25, thenDragTo: destination)
    sleep(2)
  }

  func recent(_ label: String) {
    if !item(label).exists && item("Show Sidebar").exists { hit("Show Sidebar") }
    if label == pdf && !item(label).exists {
      openFile("long", "pdf", first: true)
      return
    }
    expect(label)
    item(label).tap()
  }

  func epub() {
    if item("Show Sidebar").exists && !item("BB3 Alpine").exists { hit("Show Sidebar") }
    if item("BB3 Alpine").exists {
      recent("BB3 Alpine")
      expect("EPUB Two")
      item("EPUB Two").tap()
    } else {
      recent("EPUB Two")
    }
    expect("Next Page")
    expect("Print page")
  }

  func showAnnotations() {
    if !item("Filter").exists {
      hit("More Actions")
      hit("Annotations")
    }
    expect("Filter")
  }

  func openNote() {
    showAnnotations()
    let row = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label BEGINSWITH 'Highlight' AND label CONTAINS 'chapter'"))
      .firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    row.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5)).tap()
    expect("Edit Note")
  }

  @discardableResult
  func selectLibrary() -> XCUICoordinate {
    start()
    epub()
    hit("More Actions")
    hit("Outline")
    hit("First chapter")
    expect("Print page 17 · ")
    hit("Search")
    let paragraph = app.staticTexts.matching(
      NSPredicate(format: "label BEGINSWITH 'A library passage'")
    ).firstMatch
    XCTAssertTrue(paragraph.waitForExistence(timeout: 6))
    sleep(1)
    let word = paragraph.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5))
    word.press(forDuration: 1.2)
    sleep(1)
    capture("selection-with-search")
    expect("Highlight · Yellow")
    expect("Highlight · Green")
    expect("Highlight · Pink")
    expect("Highlight · Blue")
    expect("English Wiktionary")
    return word
  }

  func testSystemCopy() {
    selectLibrary()
    copySelectionIntoSearch()
  }

  // Keep the direct check strict. Only exercise the second gesture when
  // WebKit left the selection active without presenting its edit menu.
  func testSelectionMenuRecovery() throws {
    let word = selectLibrary()
    try XCTSkipIf(
      app.menuItems["Copy"].firstMatch.waitForExistence(timeout: 5),
      "Copy was already available after the long press.")
    expect("Highlight · Yellow")
    word.tap()
    XCTAssertTrue(app.menuItems["Copy"].firstMatch.waitForExistence(timeout: 5))
    capture("menu-after-tap")
    copySelectionIntoSearch()
  }

  private func copySelectionIntoSearch() {
    hit("Copy")
    let field = app.textFields.firstMatch
    field.tap()
    field.press(forDuration: 1.1)
    hit("Paste")
    sleep(1)
    XCTAssertEqual(field.value as? String, "library")
    capture("system-copy")
    hit("Close Search")
    hit("Home")
  }

  // Locate the two blue handles on the standard-tint test iPad using the
  // public screen image. The text frame alone varies by typeface and scale.
  func handleCenter(_ line: CGRect, start: Bool) throws -> XCUICoordinate {
    let screen = XCUIScreen.main.screenshot().image
    let crop = CGRect(
      x: line.minX, y: start ? line.minY - 16 : line.maxY - 3,
      width: line.width * 0.55, height: 19
    ).integral
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let image = UIGraphicsImageRenderer(size: crop.size, format: format).image { _ in
      screen.draw(at: CGPoint(x: -crop.minX, y: -crop.minY))
    }
    let w = Int(crop.width)
    let h = Int(crop.height)
    var pixels = [UInt8](repeating: 0, count: w * h * 4)
    try pixels.withUnsafeMutableBytes { bytes in
      let context = try XCTUnwrap(
        CGContext(
          data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      context.draw(try XCTUnwrap(image.cgImage), in: CGRect(origin: .zero, size: crop.size))
    }
    var x = 0
    var y = 0
    var count = 0
    for i in 0..<(w * h) {
      let r = Int(pixels[i * 4])
      let g = Int(pixels[i * 4 + 1])
      let b = Int(pixels[i * 4 + 2])
      guard b > 170, b - r > 100, b - g > 50 else { continue }
      x += i % w
      y += i / w
      count += 1
    }
    let n = try XCTUnwrap(count > 20 ? CGFloat(count) : nil, "Missing blue handle")
    let offset = CGVector(dx: crop.minX + CGFloat(x) / n, dy: crop.minY + CGFloat(y) / n)
    return app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(offset)
  }

  func testSelectionHandles() throws {
    start()
    epub()
    hit("More Actions")
    hit("Outline")
    hit("First chapter")
    expect("Print page 17 · ")
    hit("Search")
    let line = app.staticTexts.matching(
      NSPredicate(format: "label BEGINSWITH 'A library passage'")
    ).firstMatch
    XCTAssertTrue(line.waitForExistence(timeout: 6))
    // In the English EPUB Two fixture this sentence fits on one line in
    // landscape. Drag near each end of "passage" using the public text frame.
    let before = line.frame
    func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
      line.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }
    point(0.22, 0.5).press(forDuration: 1.2)
    expect("Highlight · Green")
    capture("selected-passage")
    try handleCenter(before, start: true).press(
      forDuration: 0.36, thenDragTo: point(0.04, 0.4), withVelocity: .slow,
      thenHoldForDuration: 0.35)
    capture("extended-start")
    try handleCenter(before, start: false).press(
      forDuration: 0.36, thenDragTo: point(0.41, 0.6), withVelocity: .slow,
      thenHoldForDuration: 0.35)
    capture("extended-end")
    XCTAssertEqual(before.midX, line.frame.midX, accuracy: 2)
    XCTAssertEqual(before.midY, line.frame.midY, accuracy: 2)
    hit("Search in This Book")
    let field = app.textFields.firstMatch
    let value = field.value as? String ?? ""
    XCTAssertTrue(value.contains("library passage stays"))
    capture("extended-query")
    hit("Close Search")
    hit("Home")
  }

  func addRegion() {
    // The command exposes its shortcut alongside the accessible title.
    expect("Add Region")
    let command = item("Add Region")
    XCTAssertTrue(command.isEnabled)
    command.tap()
  }

  func testIllustrationRegion() {
    start()
    epub()
    hit("More Actions")
    hit("Outline")
    hit("First chapter")
    expect("Print page 17 · ")
    if item("Hide Sidebar").exists { hit("Hide Sidebar") }
    expect("Fixture art")
    let art = item("Fixture art")
    let startPoint = art.coordinate(withNormalizedOffset: CGVector(dx: 0.21, dy: 0.24))
    let endPoint = art.coordinate(withNormalizedOffset: CGVector(dx: 0.73, dy: 0.81))
    hit("More Actions")
    addRegion()
    expect("Cancel")
    startPoint.press(forDuration: 0.3, thenDragTo: endPoint)
    XCTAssertTrue(item("Save").isEnabled)
    capture("illustration-preview")
    hit("Save")
    expect("Region saved")
    capture("illustration-confirmation")
    hit("Annotations")
    expect("Filter")
    expect("Region")
    capture("illustration-annotations")
    hit("Home")
  }

  func testFixedRegion() {
    start()
    openFile("fixed-layout", "epub", first: true)
    expect("Next Page")
    if item("Hide Sidebar").exists { hit("Hide Sidebar") }
    sleep(1)
    hit("More Actions")
    addRegion()
    expect("Cancel")
    let w = app.windows.firstMatch
    w.coordinate(withNormalizedOffset: CGVector(dx: 0.41, dy: 0.44)).press(
      forDuration: 0.3,
      thenDragTo: w.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.6)))
    capture("fixed-region-review")
    XCTAssertTrue(item("Save").isEnabled)
    hit("Save")
    expect("Region saved")
    hit("Annotations")
    expect("Filter")
    expect("Region")
    capture("fixed-region-saved")
    hit("Home")
  }

  func testSelectionActions() {
    selectLibrary()
    hit("English Wiktionary · Online")
    expect("Look Up")
    capture("dictionary-consent")
    hit("Cancel")
    if !item("Highlight · Yellow").exists {
      let paragraph = app.staticTexts.matching(
        NSPredicate(format: "label BEGINSWITH 'A library passage'")
      ).firstMatch
      paragraph.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).press(
        forDuration: 1.2)
    }
    expect("Search in This Book")
    hit("Search in This Book")
    sleep(2)
    capture("selection-query")
    XCTAssertEqual(app.textFields.firstMatch.value as? String, "library")
    hit("Close Search")
    hit("Home")
  }

  func testSelectionWithSearch() {
    selectLibrary()
    hit("Highlight · Green")
    sleep(1)
    capture("green-mark")
    hit("Close Search")
    showAnnotations()
    XCTAssertTrue(
      app.descendants(matching: .any).matching(
        NSPredicate(format: "label BEGINSWITH 'Highlight' AND label CONTAINS 'library'")
      ).firstMatch.waitForExistence(timeout: 5))
    capture("saved-highlight")
    let annotation = app.descendants(matching: .any).matching(
      NSPredicate(format: "label BEGINSWITH 'Highlight' AND label CONTAINS 'library'")
    ).firstMatch
    annotation.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).tap()
    expect("Close")
    expect("Highlight Color")
    hit("Blue")
    sleep(1)
    XCTAssertTrue(item("Blue").isSelected)
    capture("changed-highlight")
    if item("Close").exists { app.buttons["Close"].firstMatch.tap() }
    hit("Home")
  }

  func testInput() {
    start()
    epub()
    for n in 1...3 {
      openNote()
      mark("editor \(n)")
      hit("Edit Note")
      XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
      mark("typing \(n)")
      app.typeText(" café \(n)")
      mark("typed \(n)")
      sleep(1)
      capture("input-\(n)")
      hit("OK")
      expect("Edit Note")
      app.buttons["Close"].firstMatch.tap()
      mark("search \(n)")
      hit("Search")
      if item("Clear text").exists { hit("Clear text") }
      app.textFields.firstMatch.tap()
      mark("query \(n)")
      app.typeText("chap")
      mark("entered \(n)")
      sleep(1)
      app.typeText("ter")
      sleep(1)
      capture("results-\(n)")
      mark("results \(n)")
      hit("Close Search")
      expect("Filter")
    }
    hit("Home")
    sleep(2)
  }

  func testInputComparison() {
    start()
    epub()
    // The same seven characters, the same app process, two delivery methods.
    func enter(_ value: String, tap: Bool) {
      guard tap else {
        app.typeText(value)
        return
      }
      for letter in value {
        let key = app.keyboards.firstMatch.keys.matching(
          NSPredicate(
            format: "label ==[c] %@ OR identifier ==[c] %@", String(letter), String(letter))
        ).firstMatch
        XCTAssertTrue(key.waitForExistence(timeout: 3))
        key.tap()
      }
    }
    for (n, tap) in [false, true, true, false].enumerated() {
      let id = "\(n)-" + (tap ? "keys" : "bulk")
      openNote()
      hit("Edit Note")
      XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
      sleep(1)
      mark("typing \(id)")
      enter("chapter", tap: tap)
      sleep(1)
      mark("typed \(id)")
      capture("note-\(id)")
      hit("OK")
      expect("Edit Note")
      app.buttons["Close"].firstMatch.tap()
      hit("Search")
      if item("Clear text").exists { hit("Clear text") }
      app.textFields.firstMatch.tap()
      XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
      sleep(1)
      mark("query \(id)")
      enter("chap", tap: tap)
      sleep(1)
      enter("ter", tap: tap)
      sleep(1)
      mark("results \(id)")
      capture("search-\(id)")
      XCTAssertEqual((app.textFields.firstMatch.value as? String)?.lowercased(), "chapter")
      expect("Next Result")
      hit("Close Search")
      expect("Filter")
    }
    hit("Home")
    sleep(2)
  }

  func testSwitching() {
    start()
    // Running the Files matrix can push either book out of Recent. Keep any
    // picker work out of the timed opens and identify it in the trace.
    if item("Show Sidebar").exists { hit("Show Sidebar") }
    for (title, name, ext) in [(pdf, "long", "pdf"), (comic, "comic-long", "cbz")] {
      if !item(title).exists || !item(title).isHittable {
        mark("prepare " + ext)
        openFile(name, ext, first: true)
        expect("Page ")
        hit("Home")
        expect("Open Book")
      }
    }
    for n in 1...5 {
      for (title, kind) in [(pdf, "pdf"), (comic, "comic")] {
        let entry = item(title)
        XCTAssertTrue(entry.wait(for: \.isHittable, toEqual: true, timeout: 8))
        mark("open \(kind) \(n)")
        entry.tap()
        expect("Next Page")
        let page = physicalPage()
        XCTAssertTrue(page.waitForExistence(timeout: 12))
        let initial = page.label
        mark("ready \(kind) \(n)")
        if item("Hide Sidebar").exists { hit("Hide Sidebar") }
        hit("Show Sidebar")
        hit("Hide Sidebar")
        hit("Next Page")
        sleep(1)
        XCTAssertNotEqual(page.label, initial)
        hit("Previous Page")
        sleep(1)
        XCTAssertEqual(page.label, initial)
        mark("close \(kind) \(n)")
        hit("Home")
        expect("Open Book")
        sleep(2)
        mark("rest \(kind) \(n)")
      }
    }
  }

  func thumbnail(_ number: Int) -> XCUIElement {
    app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Physical page \(number) / 400"))
      .firstMatch
  }

  // The fixture has Roman page labels, a physical-page footer and a unique
  // heading in the embedded page. Crop the sidebar OUT of the OCR input.
  func verifyPage(_ number: Int, _ name: String) throws {
    expect("Page \(number) · ")
    let selected = thumbnail(number)
    XCTAssertTrue(selected.waitForExistence(timeout: 5))
    XCTAssertTrue(selected.isSelected)
    let other = thumbnail(number == 1 ? 2 : 1)
    if other.exists { XCTAssertFalse(other.isSelected) }
    sleep(1)
    capture(name)
    // The device may provide portrait backing pixels with rotation metadata.
    // Render in UIKit coordinates first. Never accept text from a thumbnail.
    let image = XCUIScreen.main.screenshot().image
    let size = image.size
    XCTAssertGreaterThan(size.width, size.height)
    let crop = CGRect(
      x: size.width * 0.36, y: size.height * 0.11,
      width: size.width * 0.63, height: size.height * 0.42)
    let rendered = UIGraphicsImageRenderer(size: crop.size).image { _ in
      image.draw(at: CGPoint(x: -crop.minX, y: -crop.minY))
    }
    let page = try XCTUnwrap(rendered.cgImage)
    let proof = XCTAttachment(image: rendered)
    proof.name = name + "-document"
    proof.lifetime = .keepAlways
    add(proof)
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["en-US"]
    try VNImageRequestHandler(cgImage: page).perform([request])
    let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(
      separator: " "
    ).lowercased()
    print(
      "PDFSTATE", name, selected.label.replacingOccurrences(of: "\n", with: "/"),
      selected.isSelected, text)
    XCTAssertTrue(text.contains("quiet library"))
    XCTAssertFalse(text.contains("page " + String(number + 1)))
    XCTAssertNotNil(text.range(of: "page +\(number)\\b", options: .regularExpression))
  }

  func physicalPage() -> XCUIElement {
    app.staticTexts.matching(
      NSPredicate(format: "label MATCHES %@", "Page [0-9]+ · [0-9]+%")
    ).firstMatch
  }

  func firstPhysicalPage() throws {
    let footer = physicalPage()
    XCTAssertTrue(footer.waitForExistence(timeout: 8))
    let label = footer.label
    let initial = try XCTUnwrap(Int(label.split(separator: " ")[1]))
    print("STARTING PAGE", initial)
    guard (1...10).contains(initial) else {
      XCTFail("Start the disposable PDF within its first ten physical pages")
      return
    }
    for number in (1..<initial).reversed() {
      hit("Previous Page")
      expect("Page \(number) · ")
    }
    expect("Page 1 · ")
  }

  func testThumbnails() throws {
    start()
    recent(pdf)
    expect("Next Page")
    try firstPhysicalPage()
    hit("More Actions")
    hit("Thumbnails")
    // Restoring page 1 may legitimately restore its lower half. Explicitly
    // jump to the top of page 1 before checking the first heading.
    XCTAssertTrue(thumbnail(1).waitForExistence(timeout: 6))
    thumbnail(1).tap()
    try verifyPage(1, "initial")
    let target = thumbnail(2)
    XCTAssertTrue(target.isHittable)
    print("DESTINATION", target.label)
    target.tap()
    try verifyPage(2, "destination")
    hit("Home")
    expect("Open Book")
    start()
    recent(pdf)
    expect("Next Page")
    try verifyPage(2, "reopened")
    hit("Previous Page")
    expect("Page 1 · ")
    hit("Home")
  }

  // Scroll only the thumbnail list. Keep the physical page unchanged until
  // the requested preview is visibly inside the sidebar and tapped.
  func revealPreview(_ number: Int, movingForward: Bool) {
    let w = app.windows.firstMatch
    let upper = w.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.32))
    let lower = upper.withOffset(CGVector(dx: 0, dy: 340))
    let start = movingForward ? lower : upper
    let end = movingForward ? upper : lower
    let target = thumbnail(number)
    for _ in 0..<14 {
      // A clipped row can advertise a hittable button when only its outer
      // padding is visible. Require enough space for this fixture's preview.
      if target.exists && target.isHittable && target.frame.height >= 180 { return }
      start.press(
        forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.25)
    }
    XCTFail("Could not reveal physical page \(number)")
  }

  func testDistantThumbnails() throws {
    start()
    openFile("long", "pdf", first: true)
    expect("Next Page")
    try firstPhysicalPage()
    hit("More Actions")
    hit("Thumbnails")
    expect("Page i · Physical page 1 / 400")
    thumbnail(1).tap()
    try verifyPage(1, "far-initial")
    revealPreview(16, movingForward: true)
    expect("Page 1 · ")
    let target = thumbnail(16)
    // The publisher starts decimal numbering at 17 on physical page 3.
    XCTAssertTrue(target.label.hasPrefix("Page 30 · Physical page 16 / 400"))
    XCTAssertFalse(target.isSelected)
    print("DESTINATION", target.label)
    capture("far-preview")
    target.tap()
    try verifyPage(16, "far-destination")
    hit("Home")
    expect("Open Book")
    start()
    recent(pdf)
    expect("Next Page")
    try verifyPage(16, "far-reopened")
    revealPreview(1, movingForward: false)
    thumbnail(1).tap()
    try verifyPage(1, "far-restored")
    hit("Home")
  }

  // A newline produces HID keyboardReturnOrEnter on iPad. The named
  // XCUIKeyboardKey.return did not deliver a key press on the test runtimes.
  func pressReturn() {
    app.typeKey("\n", modifierFlags: [])
  }

  // iPadOS can map Command-period to logical Escape. Keep the named key
  // separate so that the result distinguishes the two input paths.
  func pressCancel() {
    app.typeKey(".", modifierFlags: [.command])
  }

  func testNamedEscape() {
    start()
    epub()
    hit("Appearance")
    expect("Page color")
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(item("Page color").waitForNonExistence(timeout: 4))
    hit("Home")
  }

  func testRegionFocus() {
    start()
    epub()
    hit("More Actions")
    hit("Outline")
    hit("First chapter")
    expect("Print page 17 · ")
    hit("Search")
    let query = app.textFields.firstMatch
    query.tap()
    app.typeKey("r", modifierFlags: [])
    XCTAssertEqual((query.value as? String)?.lowercased(), "r")
    app.typeKey("r", modifierFlags: [.command, .shift])
    XCTAssertFalse(item("Save").waitForExistence(timeout: 1))
    XCTAssertEqual((query.value as? String)?.lowercased(), "r")
    hit("Close Search")
    app.typeKey("r", modifierFlags: [])
    XCTAssertFalse(item("Save").waitForExistence(timeout: 1))
    app.typeKey("r", modifierFlags: [.command, .shift])
    expect("Save")
    XCTAssertFalse(item("Save").isEnabled)
    app.typeKey(.rightArrow, modifierFlags: [])
    XCTAssertTrue(item("Save").isEnabled)
    hit("Cancel")
    XCTAssertTrue(item("Save").waitForNonExistence(timeout: 4))
    XCTAssertFalse(item("Region saved").exists)
    hit("Home")
  }

  func checkRegionKeys(_ name: String) {
    if item("Hide Sidebar").exists { hit("Hide Sidebar") }
    // Next Page is present even before the publication has loaded. Wait
    // for the command policy to enable the actual reader after any resize.
    let options = item(name == "illustration" ? "Appearance" : "View Options")
    XCTAssertTrue(options.waitForExistence(timeout: 12))
    XCTAssertTrue(options.wait(for: \.isEnabled, toEqual: true, timeout: 12))
    for save in [true, false] {
      app.typeKey("r", modifierFlags: [.command, .shift])
      expect("Save")
      XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == 'Save'")).count, 1)
      XCTAssertFalse(item("Save").isEnabled)
      if save { capture(name + "-key-start") }
      app.typeKey(.rightArrow, modifierFlags: [])
      XCTAssertTrue(item("Save").isEnabled)
      if save { capture(name + "-key-moved") }
      app.typeKey(.downArrow, modifierFlags: [.shift])
      XCTAssertTrue(item("Save").isEnabled)
      capture(name + (save ? "-key-save" : "-key-cancel"))
      if save {
        pressReturn()
        expect("Region saved")
        capture(name + "-key-confirmed")
      } else {
        pressCancel()
      }
      XCTAssertTrue(item("Cancel").waitForNonExistence(timeout: 5))
    }
    showAnnotations()
    expect("Region")
    capture(name + "-key-result")
    hit("Home")
  }

  func testKeyboardPDF() {
    start()
    recent(pdf)
    expect("View Options")
    expect("Next Page")
    checkRegionKeys("pdf")
  }

  func testKeyboardComic() {
    start()
    if item(comic).exists { recent(comic) } else { openFile("comic-long", "cbz", first: true) }
    expect("Next Page")
    expect("Page ")
    checkRegionKeys("comic")
  }

  func testKeyboardFixed() {
    start()
    openFile("fixed-layout", "epub", first: true)
    expect("Next Page")
    checkRegionKeys("fixed")
  }

  func testKeyboardIllustration() {
    start()
    epub()
    hit("More Actions")
    hit("Outline")
    hit("First chapter")
    expect("Print page 17 · ")
    checkRegionKeys("illustration")
  }

  func testReturnInPreview() {
    start()
    epub()
    hit("More Actions")
    hit("Outline")
    hit("First chapter")
    expect("Print page 17 · ")
    if item("Hide Sidebar").exists { hit("Hide Sidebar") }
    expect("Fixture art")
    hit("More Actions")
    addRegion()
    expect("Save")
    XCTAssertFalse(item("Save").isEnabled)
    app.typeKey(.rightArrow, modifierFlags: [])
    capture("preview-after-arrow")
    XCTAssertTrue(item("Save").isEnabled)
    pressReturn()
    expect("Region saved")
    capture("preview-after-return")
    hit("Annotations")
    expect("Region")
    hit("Home")
  }

  func testKeyboardMenus() {
    start()
    epub()
    hit("Appearance")
    expect("Page color")
    app.typeKey(.downArrow, modifierFlags: [])
    app.typeKey(.rightArrow, modifierFlags: [])
    expect("Monospace")
    capture("key-submenu")
    pressCancel()
    expect("Page color")
    pressCancel()
    XCTAssertTrue(item("Page color").waitForNonExistence(timeout: 4))
    app.typeKey("f", modifierFlags: [.command])
    expect("Close Search")
    capture("key-search")
    pressCancel()
    XCTAssertTrue(item("Close Search").waitForNonExistence(timeout: 4))
    hit("Home")
  }

  func testRegions() {
    start()
    for (title, name) in [(pdf, "pdf"), (comic, "cbz")] {
      if name == "cbz" && !item(title).exists {
        openFile("comic-long", "cbz", first: true)
      } else {
        recent(title)
      }
      expect("Next Page")
      if item("Hide Sidebar").exists { hit("Hide Sidebar") }
      // The toolbar is present during verification. The first tap must open
      // a menu for the new publication, even after switching from PDF to CBZ.
      let more = app.buttons["More Actions"].firstMatch
      XCTAssertTrue(more.waitForExistence(timeout: 8))
      XCTAssertTrue(more.wait(for: \.isEnabled, toEqual: true, timeout: 15))
      XCTAssertTrue(item("View Options").isEnabled)
      expect("Page ")
      for confirm in [false, true] {
        hit("More Actions")
        addRegion()
        expect("Cancel")
        let w = app.windows.firstMatch
        // Fit and rotation can leave a page boundary at window center.
        // Stay within one visible physical page and outside the review bar.
        var bounds = w.frame.insetBy(dx: w.frame.width * 0.32, dy: w.frame.height * 0.22)
        if name == "pdf" {
          let pages = app.otherElements.matching(
            NSPredicate(format: "label BEGINSWITH 'Page ' AND label ENDSWITH ', region'")
          ).allElementsBoundByIndex
          let visible = pages.lazy.map { $0.frame.intersection(bounds) }
            .filter { !$0.isNull && $0.height >= 80 }
          guard let page = visible.first else {
            XCTFail("No visible PDF target")
            return
          }
          bounds = page
        }
        let origin = w.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        let start = origin.withOffset(
          CGVector(
            dx: bounds.minX - w.frame.minX + bounds.width * 0.25,
            dy: bounds.minY - w.frame.minY + bounds.height * 0.25))
        start.press(
          forDuration: 0.3,
          thenDragTo: start.withOffset(
            CGVector(dx: bounds.width * 0.35, dy: bounds.height * 0.35)))
        capture(name + (confirm ? "-review" : "-cancel"))
        XCTAssertTrue(item("Save").isEnabled)
        hit(confirm ? "Save" : "Cancel")
        if confirm {
          expect("Region saved")
          capture(name + "-saved")
          hit("Annotations")
          expect("Filter")
        }
        XCTAssertTrue(item("Cancel").waitForNonExistence(timeout: 4))
      }
      expect("Region")
      capture(name + "-annotations")
      hit("Home")
    }
  }

  func testLayout() {
    start()
    epub()
    hit("More Actions")
    hit("Outline")
    expect("First chapter")
    capture("wide")
    if app.windows.firstMatch.frame.width >= 780 {
      let parent = item("First chapter")
      let disclosure = parent.coordinate(withNormalizedOffset: CGVector(dx: 0.09, dy: 0.5))
      if item("Nested passage").exists {
        disclosure.tap()
        XCTAssertTrue(item("Nested passage").waitForNonExistence(timeout: 3))
        capture("collapsed-outline")
      }
      disclosure.tap()
      expect("Nested passage")
      capture("expanded-outline")
      item("Nested passage").tap()
      expect("Print page 17 · ")
    }
    hit("Second chapter")
    capture("jump")
    expect("Print page 18 · ")
    sleep(1)
    capture("destination")
    if !item("First chapter").exists { hit("Show Sidebar") }
    hit("Return to Previous Passage")
    expect("Print page 17 · ")
    capture("history-return")
    if !item("First chapter").exists { hit("Show Sidebar") }
    hit("First chapter")
    expect("Print page 17 · ")
    sleep(1)
    capture("return")
    XCUIDevice.shared.orientation = .portrait
    sleep(2)
    expect("Next Page")
    capture("portrait")
    XCUIDevice.shared.orientation = .landscapeLeft
    sleep(2)
    expect("Next Page")
    capture("landscape")
    hit("Home")
  }

  func testFullRotation() {
    start()
    epub()
    hit("More Actions")
    hit("Outline")
    hit("First chapter")
    expect("Print page 17 · ")
    let window = app.windows.firstMatch
    defer { XCUIDevice.shared.orientation = .landscapeLeft }
    for portrait in [true, false] {
      XCUIDevice.shared.orientation = portrait ? .portrait : .landscapeLeft
      sleep(2)
      let screen = XCUIScreen.main.screenshot().image.size
      // A full-screen landscape window can reopen as a floating portrait
      // window. Expand from its title bar before asserting full-screen layout.
      if window.frame.width < screen.width - 10 || window.frame.height < screen.height - 10 {
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(
          CGVector(dx: 0, dy: 16)
        ).doubleTap()
        sleep(2)
      }
      expect("Print page 17 · ")
      let frame = window.frame
      let more = app.buttons["More Actions"].firstMatch
      print("ROTATION", portrait, frame, more.frame, more.isHittable)
      capture(portrait ? "portrait-full" : "landscape-full")
      XCTAssertEqual(frame.height > frame.width, portrait)
      XCTAssertEqual(max(frame.width, frame.height), max(screen.width, screen.height), accuracy: 2)
      XCTAssertEqual(min(frame.width, frame.height), min(screen.width, screen.height), accuracy: 2)
      XCTAssertTrue(frame.contains(more.frame))
      XCTAssertTrue(more.isHittable)
    }
    hit("More Actions")
    expect("Annotations")
    capture("rotation-menu")
    hit("Annotations")
    expect("Filter")
    capture("rotation-annotations")
    hit("Home")
  }

  func compactReader() -> XCUIElement {
    start()
    epub()
    hit("More Actions")
    hit("Outline")
    hit("First chapter")
    expect("Print page 17 · ")
    showAnnotations()
    let w = app.windows.firstMatch
    let origin = w.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
    w.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: -9, dy: -9))
      .press(forDuration: 0.35, thenDragTo: origin.withOffset(CGVector(dx: 345, dy: 428)))
    sleep(2)
    XCTAssertEqual(w.frame.width, 375, accuracy: 2)
    XCTAssertEqual(w.frame.height, 486, accuracy: 2)
    return w
  }

  func testCompact() {
    let w = compactReader()
    defer { expandWindow(w) }
    capture("compact")
    hit("Search")
    app.textFields.firstMatch.tap()
    app.typeText("chapter")
    let visible = app.keyboards.firstMatch.waitForExistence(timeout: 4)
    capture("compact-keyboard")
    print("SOFTWARE_KEYBOARD", visible)
    hit("Close Search")
    expect("Next Page")
    hit("Show Sidebar")
    expect("Filter")
    capture("temporary")
    hit("Hide Sidebar")
    expandWindow(w)
    XCTAssertGreaterThan(w.frame.width, 780)
    expect("Hide Sidebar")
    expect("Filter")
    capture("permanent-restored")
    hit("Home")
  }

  func testCompactEditor() {
    exerciseCompactEditor(input: .bulk)
  }

  func testCompactKeys() {
    exerciseCompactEditor(input: .keys)
  }

  func testCompactPaste() {
    exerciseCompactEditor(input: .paste)
  }

  private enum CompactInput {
    case bulk, keys, paste
  }

  // UIKit can expose the keyboard tree while the Dock is still visible.
  // Wait for a real typing target in the current screen coordinates.
  private func checkSoftwareKeyboard(_ keyboard: XCUIElement, phase: String) {
    let letter = keyboard.keys.matching(
      NSPredicate(format: "label ==[c] 'x' OR identifier ==[c] 'x'")
    ).firstMatch
    let ready =
      letter.waitForExistence(timeout: 4)
      && letter.wait(for: \.isHittable, toEqual: true, timeout: 4)
    capture(phase)
    XCTAssertTrue(ready, "Software keyboard not ready at " + phase)
    print("KEYBOARD", phase, keyboard.frame, letter.frame)
    XCTAssertTrue(keyboard.frame.contains(letter.frame))
    XCTAssertTrue(
      CGRect(origin: .zero, size: XCUIScreen.main.screenshot().image.size)
        .contains(letter.frame))
  }

  private func exerciseCompactEditor(input: CompactInput) {
    let window = compactReader()
    defer { expandWindow(window) }
    hit("Search")
    app.textFields.firstMatch.tap()
    let keyboard = app.keyboards.firstMatch
    checkSoftwareKeyboard(keyboard, phase: "compact-search-keyboard")
    hit("Close Search")
    hit("Show Sidebar")
    openNote()
    hit("Edit Note")
    checkSoftwareKeyboard(keyboard, phase: "compact-before-input")
    let note = app.textFields["Note"].firstMatch
    XCTAssertTrue(note.waitForExistence(timeout: 4))
    let initial = noteValue(note)
    let suffix = input == .paste ? initial : String(repeating: "\nx", count: 7)
    func pressTextMenu() {
      note.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.91)).press(forDuration: 1.1)
    }
    func tapEditMenu(_ label: String) {
      let matches = app.descendants(matching: .any).matching(
        NSPredicate(format: "label == %@", label))
      XCTAssertTrue(matches.firstMatch.waitForExistence(timeout: 4), "Missing " + label)
      let buttons = matches.allElementsBoundByIndex.filter { entry in
        entry.isHittable && !entry.frame.intersects(keyboard.frame)
          && window.frame.intersects(entry.frame)
      }
      guard let button = buttons.first else {
        XCTFail("Missing edit menu action " + label)
        return
      }
      let frame = button.frame
      window.coordinate(withNormalizedOffset: .zero).withOffset(
        CGVector(dx: frame.midX - window.frame.minX, dy: frame.midY - window.frame.minY)
      ).tap()
    }
    switch input {
    case .keys:
      // Query within the keyboard each time because its layout can change
      // when Return enables automatic capitalization.
      for _ in 0..<7 {
        for name in ["return", "x"] {
          let key = keyboard.descendants(matching: .any).matching(
            NSPredicate(format: "label ==[c] %@ OR identifier ==[c] %@", name, name)
          ).firstMatch
          XCTAssertTrue(key.waitForExistence(timeout: 3), "Missing software key " + name)
          key.tap()
        }
      }
    case .bulk:
      app.typeText(suffix)
    case .paste:
      XCTAssertGreaterThanOrEqual(initial.filter(\.isNewline).count, 7)
      pressTextMenu()
      tapEditMenu("Select All")
      tapEditMenu("Copy")
      hit("OK")
      hit("Edit Note")
      checkSoftwareKeyboard(keyboard, phase: "compact-before-paste")
      pressTextMenu()
      capture("before-paste-tap")
      tapEditMenu("Paste")
    }
    sleep(2)
    checkSoftwareKeyboard(keyboard, phase: "compact-note-settled")
    print("COMPACT_INPUT", input, keyboard.exists, note.exists, window.frame)
    XCTAssertTrue(keyboard.exists)
    let result = noteValue(note)
    XCTAssertTrue(result.hasPrefix(initial), "The previous note changed during typing")
    if input == .paste {
      XCTAssertEqual(String(result.dropFirst(initial.count)), suffix)
    } else {
      XCTAssertEqual(result.dropFirst(initial.count).lowercased(), suffix)
    }
    // A clipped five-point strip is still hittable through XCTest.
    for label in ["OK", "Close"] {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.isHittable)
      let frame = button.frame
      print("EDITOR", label, frame, keyboard.frame, window.frame)
      XCTAssertGreaterThanOrEqual(frame.width, 44)
      XCTAssertGreaterThanOrEqual(frame.height, 44)
      XCTAssertTrue(window.frame.contains(frame))
      XCTAssertLessThanOrEqual(frame.maxY, keyboard.frame.minY)
    }
    if input == .paste {
      pressTextMenu()
      tapEditMenu("Select All")
      tapEditMenu("Paste")
      XCTAssertEqual(noteValue(note), initial)
      capture("compact-paste-restored")
    }
    hit("OK")
    expect("Edit Note")
    app.buttons["Close"].firstMatch.tap()
    expandWindow(window)
    expect("Next Page")
    hit("Home")
  }

  private func noteValue(_ note: XCUIElement) -> String {
    guard let value = note.value as? String else {
      XCTFail("Note did not expose a text value")
      return ""
    }
    return value
  }

  func testAppearance() {
    start()
    epub()
    hit("Appearance")
    capture("appearance")
    for scheme in ["Sepia", "Light", "Dark", "System"] {
      if !item("Page color").exists && item("Appearance").exists { hit("Appearance") }
      item("Page color").tap()
      hit(scheme)
      sleep(1)
      capture(scheme)
    }
    if item("Close").exists { hit("Close") }
    expect("Print page")
    hit("Home")
  }

  func testTypography() {
    start()
    epub()
    hit("More Actions")
    hit("Outline")
    hit("First chapter")
    expect("Print page 17 · ")
    let changes = [("Font family", "Sans Serif"), ("Font size", "20 px"), ("Margins", "32 px")]
    for (name, choice) in changes {
      hit("Appearance")
      hit(name)
      hit(choice)
      expect("Print page 17 · ")
      capture("updated-" + name)
    }
    hit("Home")
    expect("Open Book")
    start()
    epub()
    expect("Print page 17 · ")
    for (name, choice) in changes {
      hit("Appearance")
      hit(name)
      expect(choice)
      let selected = item(choice)
      print("PREFERENCE", name, choice, selected.isSelected, selected.value as Any)
      capture("persisted-" + name)
      XCTAssertTrue(selected.isSelected || (selected.value as? String) == "1")
      selected.tap()
    }
    hit("Home")
  }

  func testReadAloudLifecycle() {
    start()
    recent(pdf)
    hit("More Actions")
    hit("Read Aloud")
    hit("Pause")
    expect("Resume")
    hit("Voice and Speed")
    hit("Voice")
    expect("System")
    capture("SpeechVoices")
    hit("System")
    hit("Resume")
    expect("Pause")
    XCUIDevice.shared.press(.home)
    app.activate()
    expect("Next Page")
    XCTAssertTrue(item("Read-Aloud Playback").waitForNonExistence(timeout: 5))
    hit("Home")
  }

  func testInstalledFontChooser() {
    start()
    epub()
    hit("Appearance")
    hit("More Reading Settings…")
    expect("Font family")
    item("Font family").tap()
    let search = app.textFields.firstMatch
    XCTAssertTrue(search.waitForExistence(timeout: 10))
    search.tap()
    search.typeText("Georgia")
    expect("Georgia")
    expect("Font preview: Georgia")
    capture("InstalledFontPreview")
    #if targetEnvironment(simulator)
      item("Georgia").tap()
      let family = item("Font family")
      XCTAssertTrue(family.waitForExistence(timeout: 8))
      XCTAssertTrue(family.label.contains("Georgia"))
      app.buttons["Close"].firstMatch.tap()
      expect("Print page")
      capture("InstalledFontInReader")
    #else
      app.buttons["Close"].firstMatch.tap()
      if item("Font family").exists {
        app.buttons["Close"].firstMatch.tap()
      }
      expect("Print page")
    #endif
  }

  #if targetEnvironment(simulator)
    // Run on a disposable profile with BB3-portable.busybooks in BB3-Tests.
    // The Linux fixture contains the unique Portable Linux collection.
    private func showPortableRestoreConfirmation() {
      start()
      hit("Settings")
      hit("Data")
      hit("Restore Backup")
      expect("Cancel")
      local()
      let backup = fixture("portable", "busybooks")
      XCTAssertTrue(backup.exists && backup.isHittable)
      backup.tap()
      let open = app.buttons["Open"].firstMatch
      if open.exists && open.isHittable { open.tap() }
      expect("Restore reading data into this profile?")
    }

    func testCancelPortableRestoreAtConfirmation() {
      showPortableRestoreConfirmation()
      cancelFilesPicker()
      expect("Back Up Reading Data")
      XCTAssertFalse(item("Open Book").exists)
    }

    // Run after testReadingDataPortability has saved an archive in BB3-Tests.
    func testBackupDestinationConflict() {
      start()
      hit("Settings")
      hit("Data")
      hit("Back Up Reading Data")
      expect("Cancel")
      local()
      let save = app.buttons["Save"].firstMatch
      XCTAssertTrue(save.exists && save.isHittable)
      save.tap()
      let keep = app.buttons["Keep Both"].firstMatch
      let replace = app.buttons["Replace"].firstMatch
      if keep.waitForExistence(timeout: 3) {
        capture("BackupDestinationConflict")
        keep.tap()
      } else if replace.exists {
        capture("BackupDestinationConflict")
        cancelFilesPicker()
        expect("Back Up Reading Data")
        return
      }
      expect("Backup saved")
    }

    func testReadingDataPortability() {
      showPortableRestoreConfirmation()
      let confirm = app.buttons["Restore Backup"].firstMatch
      XCTAssertTrue(confirm.exists && confirm.isHittable)
      confirm.tap()
      expect("Open Book")
      if !item("Portable Linux").exists && item("Show Sidebar").exists { hit("Show Sidebar") }
      expect("Portable Linux")
      hit("Settings")
      hit("Data")
      hit("Back Up Reading Data")
      expect("Cancel")
      local()
      let save = app.buttons["Save"].firstMatch
      let export = app.buttons["Export"].firstMatch
      XCTAssertTrue(save.exists || export.exists)
      if save.exists { save.tap() } else { export.tap() }
      expect("Backup saved")
    }
  #endif

  private func cancelFilesPicker() {
    let cancel = app.buttons["Cancel"].firstMatch
    XCTAssertTrue(cancel.waitForExistence(timeout: 8))
    cancel.tap()
    XCTAssertTrue(cancel.waitForNonExistence(timeout: 8))
  }

  #if targetEnvironment(simulator)
    func testAnnotationExportToFiles() {
      start()
      epub()
      hit("More Actions")
      hit("Export Annotations")
      expect("Cancel")
      local()
      let save = app.buttons["Save"].firstMatch
      XCTAssertTrue(save.exists && save.isHittable)
      save.tap()
      expect("Export saved")
    }
  #endif

  func testAnnotationExportPickerCancellation() {
    start()
    epub()
    hit("More Actions")
    hit("Export Annotations")
    expect("Cancel")
    capture("AnnotationExportPicker")
    cancelFilesPicker()
    expect("Print page")
  }

  func testReadingDataPickerCancellation() {
    start()
    hit("Settings")
    hit("Data")
    hit("Back Up Reading Data")
    sleep(2)
    capture("BackupExportPicker")
    cancelFilesPicker()
    expect("Back Up Reading Data")
    hit("Restore Backup")
    expect("Cancel")
    capture("BackupImportPicker")
    cancelFilesPicker()
    expect("Restore Backup")
  }

  func testBookmark() throws {
    start()
    recent(pdf)
    try firstPhysicalPage()
    if !item("Remove Bookmark").exists { hit("Bookmark") }
    expect("Remove Bookmark")
    hit("Next Page")
    expect("Page 2 · ")
    showAnnotations()
    capture("saved-bookmark")
    for row in app.descendants(matching: .any).matching(
      NSPredicate(format: "label BEGINSWITH 'Bookmark'")
    ).allElementsBoundByIndex {
      print("BOOKMARK", row.label.prefix(95), row.frame)
    }
    let mark = app.descendants(matching: .any).matching(
      NSPredicate(format: "label BEGINSWITH 'Bookmark' AND label != 'Bookmark'")
    ).firstMatch
    XCTAssertTrue(mark.waitForExistence(timeout: 5))
    mark.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5)).tap()
    expect("Close")
    capture("reopened-bookmark")
    app.buttons["Close"].firstMatch.tap()
    expect("Page 1 · ")
    expect("Remove Bookmark")
    hit("Remove Bookmark")
    if item("Delete").exists { hit("Delete") }
    expect("Bookmark")
    capture("removed-bookmark")
    hit("Home")
  }

  func testSearch() {
    start()
    epub()
    showAnnotations()
    hit("Search")
    app.textFields.firstMatch.tap()
    app.typeText("chapxyz")
    app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3) + "ter")
    expect("First chapter A library passage")
    expect("Second chapter A second library passage")
    capture("matches")
    hit("Next Result")
    sleep(1)
    capture("next")
    hit("Previous Result")
    sleep(1)
    capture("previous")
    hit("Close Search")
    expect("Filter")
    hit("Home")
  }

  func testSavedSearch() {
    start()
    epub()
    hit("Search")
    let category = app.buttons.matching(
      NSPredicate(format: "label CONTAINS 'Book Text' OR label CONTAINS 'Search category'")
    ).firstMatch
    XCTAssertTrue(category.waitForExistence(timeout: 5))
    category.tap()
    hit("Annotations")
    app.textFields.firstMatch.tap()
    app.typeText("café")
    sleep(1)
    capture("book-notes")
    let scope = app.buttons.matching(
      NSPredicate(
        format:
          "label CONTAINS 'Search scope' OR label CONTAINS 'This Book' OR label CONTAINS 'EPUB Two' OR label CONTAINS 'BB3 Alpine'"
      )
    ).firstMatch
    XCTAssertTrue(scope.waitForExistence(timeout: 5))
    scope.tap()
    item("Current Collection").tap()
    sleep(1)
    capture("collection-notes")
    scope.tap()
    item("All Saved Books").tap()
    sleep(1)
    capture("all-notes")
    hit("Close Search")
    hit("Home")
  }

  func testSort() {
    start()
    epub()
    showAnnotations()
    for sort in ["Type", "Recently added", "Book order"] {
      hit("Sort")
      hit(sort)
      capture(sort)
    }
    for filter in ["Highlights", "Bookmarks", "Regions", "All types"] {
      hit("Filter")
      hit(filter)
      capture("filter-" + filter)
    }
    hit("Filter")
    hit("With notes only")
    capture("notes-only")
    hit("Filter")
    hit("With notes only")
    hit("Home")
  }

  func testReopenNote() {
    start()
    epub()
    openNote()
    capture("read-only")
    hit("Edit Note")
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
    let edit = "Été " + String(Int(Date().timeIntervalSince1970))
    app.typeText("\n" + edit)
    capture("editing")
    XCUIDevice.shared.press(.home)
    sleep(2)
    app.activate()
    sleep(2)
    start()
    epub()
    openNote()
    capture("cold-note")
    XCTAssertTrue(
      app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", edit))
        .firstMatch.exists)
    app.buttons["Close"].firstMatch.tap()
    hit("Home")
  }

  func testSwitchAfterNote() {
    start()
    epub()
    openNote()
    hit("Edit Note")
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
    let edit = "Alpine " + String(Int(Date().timeIntervalSince1970))
    mark("typing handoff")
    app.typeText("\n" + edit)
    // Use direct dismissal, without OK or an explicit wait for persistence.
    app.buttons["Close"].firstMatch.tap()
    hit("More Actions")
    hit("Books")
    mark("switch handoff")
    item("A Quiet PDF Library").tap()
    expect("View Options")
    capture("after-handoff")
    let token = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS %@", edit)).firstMatch
    showAnnotations()
    XCTAssertFalse(token.exists)
    hit("More Actions")
    hit("Books")
    item("EPUB Two").tap()
    expect("Print page")
    openNote()
    XCTAssertTrue(token.waitForExistence(timeout: 5))
    capture("returned-to-note")
    app.buttons["Close"].firstMatch.tap()
    hit("Home")
  }

  func testEnlargedText() {
    start()
    capture("enlarged-home")
    epub()
    capture("enlarged-reader")
    hit("More Actions")
    capture("enlarged-menu")
    hit("Annotations")
    openNote()
    capture("enlarged-note")
    app.buttons["Close"].firstMatch.tap()
    hit("Search")
    app.textFields.firstMatch.tap()
    app.typeText("chapter")
    sleep(1)
    expect("Next Result")
    capture("enlarged-search")
    hit("Close Search")
    hit("Home")
  }

  func testAccess() throws {
    start()
    epub()
    try auditChapter(reopen: epub)
  }

  func testAccessControl() throws {
    // Identical note and backlink markup, in a separate publication without
    // the annotations accumulated by the selection and region tests.
    start()
    func openControl() {
      openFile("consent", "epub", first: true)
      expect("Next Page")
    }
    openControl()
    try auditChapter(reopen: openControl)
  }

  func testInlineLink() {
    start()
    epub()
    // A chapter jump would itself create a history entry, making a missed
    // tap indistinguishable from successful navigation on a one-screen page.
    expect("Print page 17 · ")
    XCTAssertFalse(item("Return to Previous Passage").exists)
    let link = app.links["backlink"].firstMatch
    XCTAssertTrue(link.waitForExistence(timeout: 6))
    print("LINK_TAP", link.frame, link.isHittable)
    capture("before-link")
    followBacklink(link)
    capture("after-link")
    returnFromBacklink()
    hit("Home")
  }

  private func tapPublicationFrame(_ frame: CGRect) {
    let window = app.windows.firstMatch
    XCTAssertFalse(frame.isEmpty)
    XCTAssertTrue(window.frame.contains(frame))
    window.coordinate(withNormalizedOffset: .zero).withOffset(
      CGVector(dx: frame.midX - window.frame.minX, dy: frame.midY - window.frame.minY)
    ).tap()
  }

  private func followBacklink(_ link: XCUIElement) {
    tapPublicationFrame(link.frame)
    expect("Return to Previous Passage")
    XCTAssertFalse(item("Highlight Color").exists)
    XCTAssertFalse(item("Edit Note").exists)
  }

  private func returnFromBacklink() {
    hit("Return to Previous Passage")
    expect("Print page 17 · ")
    XCTAssertTrue(item("Return to Previous Passage").waitForNonExistence(timeout: 5))
  }

  private func showFirstChapter() {
    hit("More Actions")
    hit("Outline")
    hit("First chapter")
    expect("Print page 17 · ")
    if item("Show Sidebar").exists { hit("Show Sidebar") }
  }

  private func auditChapter(reopen: () -> Void) throws {
    showFirstChapter()
    // Reopening establishes a fresh history so that activating the backlink
    // has an observable result even when its destination is on the same page.
    hit("Home")
    reopen()
    expect("Print page 17 · ")
    XCTAssertFalse(item("Return to Previous Passage").exists)
    let publication = app.webViews.containing(.link, identifier: "backlink").firstMatch
    let backlink = publication.links["backlink"].firstMatch
    XCTAssertTrue(backlink.waitForExistence(timeout: 10), "Expected the native publication link")
    let linkFrame = backlink.frame
    print("PUBLICATION_LINK", linkFrame, "hittable", backlink.isHittable)

    // WebKit can expose the trailing period separately from the link. Resolve
    // this specific glyph in the publication tree before handling its audit.
    let punctuation = publication.staticTexts.matching(identifier: ".").allElementsBoundByIndex
      .map(\.frame).first {
        !$0.isEmpty
          && abs($0.minX - linkFrame.maxX) <= 2
          && abs($0.midY - linkFrame.midY) <= 2
          && !linkFrame.contains(CGPoint(x: $0.midX, y: $0.midY))
      }
    if let punctuation {
      tapPublicationFrame(punctuation)
      expect("Print page 17 · ")
      XCTAssertFalse(item("Highlight Color").exists)
      XCTAssertFalse(item("Edit Note").exists)
      if item("Return to Previous Passage").exists {
        // WebKit's touch adjustment can activate the adjacent link. The
        // period is still static text in the accessibility tree.
        print("PUBLICATION_TOUCH_ADJUSTMENT adjacent backlink")
        returnFromBacklink()
      }
    }
    capture("reader-audit")
    if #available(iOS 17.0, *) {
      try app.performAccessibilityAudit { issue in
        guard let target = issue.element else { return false }
        print(
          "AUDIT", issue.auditType.rawValue, target.elementType.rawValue,
          target.label.prefix(64), target.frame, issue.compactDescription)
        if issue.auditType == .hitRegion, target.elementType == .staticText,
          target.label == ".", let punctuation, target.frame == punctuation
        {
          print(
            "AUDIT_CLASSIFICATION static EPUB punctuation beside verified backlink", punctuation)
          return true
        }
        return false
      }
    }
    followBacklink(backlink)
    capture("audited-backlink-activated")
    returnFromBacklink()
    hit("Home")
  }

  func testCollection() {
    start()
    capture("home")
    epub()
    hit("More Actions")
    hit("Books")
    capture("books")
    item("A Quiet PDF Library").tap()
    expect("View Options")
    capture("switched")
    hit("Home")
  }

  func testSettings() {
    start()
    capture("home")
    hit("Settings")
    capture("settings")
    item("Application appearance").tap()
    hit("Light")
    capture("light-settings")
    item("Application appearance").tap()
    hit("Dark")
    capture("dark-settings")
  }

  func testPrivacyPolicy() {
    start()
    hit("Main Menu")
    hit("About BusyBooks")
    hit("Privacy Policy")
    expect("GEEGEMS TECHNOLOGIES INC.")
    expect("Wikimedia Privacy Policy")
    capture("privacy-policy")
  }

  func testPDFOptions() {
    start()
    recent(pdf)
    expect("View Options")
    expect("Page 1 · ")
    // The menu can be dismissed before PDF.js has replaced the page. Read
    // the native publication geometry before taking each screenshot.
    let page = app.otherElements.matching(
      NSPredicate(format: "label BEGINSWITH 'Page ' AND label ENDSWITH ', region'")
    ).firstMatch
    let windowHeight = app.windows.firstMatch.frame.height
    func waitForPage(_ name: String, _ matches: (CGRect) -> Bool) {
      let deadline = Date().addingTimeInterval(10)
      while Date() < deadline {
        if page.exists {
          let rect = page.frame
          if rect.width > 0 && rect.height > 0 && matches(rect) {
            print("PDFGEOMETRY", name, rect)
            capture(name)
            return
          }
        }
        Thread.sleep(forTimeInterval: 0.2)
      }
      capture(name + "-timeout")
      XCTFail(
        "PDF geometry did not settle for \(name), last frame \(page.exists ? page.frame : .zero)")
    }
    hit("View Options")
    capture("pdf-options")
    if item("View Options").exists && !item("Rotation").exists { hit("View Options") }
    item("Zoom").tap()
    hit("150%")
    waitForPage("zoom") { $0.height > windowHeight && $0.height > $0.width }
    if item("View Options").exists && !item("Rotation").exists { hit("View Options") }
    item("Rotation").tap()
    hit("90°")
    waitForPage("rotate") { $0.width > $0.height }
    if item("View Options").exists && !item("Rotation").exists { hit("View Options") }
    item("Rotation").tap()
    hit("0°")
    waitForPage("upright") { $0.height > $0.width }
    if item("View Options").exists && !item("Zoom").exists { hit("View Options") }
    item("Zoom").tap()
    hit("Fit page")
    waitForPage("fit") { $0.height < windowHeight && $0.height > $0.width }
    if item("Close").exists { hit("Close") }
    hit("Home")
  }

  func fixture(_ name: String, _ ext: String, _ root: XCUIApplication? = nil) -> XCUIElement {
    let folder = (root ?? app)
    let query = folder.cells.matching(
      NSPredicate(
        format:
          "identifier == %@ OR identifier == %@ OR label BEGINSWITH %@ OR label BEGINSWITH %@",
        "BB3-" + name + ", " + ext, "BB3-" + name + "." + ext + ", " + ext,
        "BB3-" + name + ", " + ext, "BB3-" + name + "." + ext + ", " + ext)
    ).firstMatch
    for _ in 0..<6 {
      // Files exposes prefetched cells below the picker. A tap on the
      // sliver at its lower edge can leave the picker open without a book.
      if query.exists && query.isHittable && query.frame.midY < folder.frame.maxY - 100 {
        return query
      }
      let start = folder.coordinate(withNormalizedOffset: CGVector(dx: 0.63, dy: 0.69))
      let end = folder.coordinate(withNormalizedOffset: CGVector(dx: 0.63, dy: 0.32))
      start.press(forDuration: 0.05, thenDragTo: end)
      sleep(2)
    }
    return query
  }

  func local() {
    let side = app.cells["DOC.sidebar.item.On My iPad"].firstMatch
    if !side.waitForExistence(timeout: 1) {
      let sidebar = app.buttons["Show Sidebar"].firstMatch
      if item("BB3-Tests, Actions Menu").exists && (!sidebar.exists || !sidebar.isHittable) {
        // The compact picker is already inside the disposable directory.
        return
      }
      if sidebar.exists && sidebar.isHittable {
        sidebar.tap()
      } else if app.buttons["Browse"].firstMatch.exists {
        app.buttons["Browse"].firstMatch.tap()
      }
    }
    if side.waitForExistence(timeout: 3) { side.tap() } else { hit("On My iPad") }
    sleep(1)
    app.cells.matching(NSPredicate(format: "label BEGINSWITH 'BB3-Tests'")).firstMatch.tap()
    sleep(1)
  }
  func openFile(_ name: String, _ ext: String, first: Bool = false) {
    expect("Open Book")
    item("Open Book").tap()
    sleep(2)
    if first
      || !app.otherElements.matching(NSPredicate(format: "identifier ENDSWITH 'Title: BB3-Tests'"))
        .firstMatch.exists && !item("BB3-Tests").exists
    {
      local()
    }
    let selected = fixture(name, ext)
    if !selected.exists || !selected.isHittable {
      XCTFail("fixture not reachable: " + name)
      return
    }
    selected.tap()
    sleep(1)
    if app.buttons["Open"].firstMatch.exists && app.buttons["Open"].firstMatch.isHittable {
      app.buttons["Open"].firstMatch.tap()
    }
    sleep(2)
  }

  func testExternalConsent() {
    start()
    openFile("consent", "epub", first: true)
    expect("Next Page")
    hit("More Actions")
    hit("Outline")
    hit("First chapter")
    expect("Check external link")
    item("Check external link").tap()
    expect("Open External Link")
    let url = app.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS 'https://example.org/busybooks'")
    ).firstMatch
    XCTAssertTrue(url.waitForExistence(timeout: 4))
    capture("external-consent")
    hit("Cancel")
    XCTAssertTrue(item("Open External Link").waitForNonExistence(timeout: 4))
    expect("Check external link")
    capture("external-cancel")
    hit("Home")
  }

  func testFormats() {
    start()
    let formats = [
      ("epub2", "epub"), ("reflowable", "epub"), ("fixed-layout", "epub"), ("text", "pdf"),
      ("image-only", "pdf"), ("fiction-utf8", "fb2"), ("fiction", "fbz"), ("fiction.fb2", "zip"),
      ("comic-deflated", "cbz"),
    ]
    for (name, ext) in formats {
      openFile(name, ext, first: name == "epub2")
      // The navigation buttons are mounted while the original is still
      // being verified. The footer is populated only for a usable reader.
      let location = app.staticTexts.matching(
        NSPredicate(format: "label ENDSWITH %@", "%")
      ).firstMatch
      XCTAssertTrue(location.waitForExistence(timeout: 20), "No position for " + name)
      XCTAssertTrue(app.buttons["More Actions"].firstMatch.isEnabled)
      print("FORMAT_LOCATION", name, location.label)
      capture(name + "-" + ext)
      hit("Home")
      expect("Open Book")
    }
  }

  func testResumeOriginal() throws {
    start()
    recent(pdf)
    try firstPhysicalPage()
    hit("Next Page")
    expect("Page 2 · ")
    let frame = app.windows.firstMatch.frame
    capture("before-background")
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(
      app.wait(for: .runningBackground, timeout: 8)
        || app.state == .runningBackgroundSuspended)
    app.activate()
    // The app is foregrounded while the system is still animating its window.
    // Wait for the original geometry before sending a single navigation tap.
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 8))
    XCTAssertTrue(app.windows.firstMatch.wait(for: \.frame, toEqual: frame, timeout: 8))
    expect("Page 2 · ")
    capture("resumed")
    hit("Previous Page")
    expect("Page 1 · ")
    capture("after-resume")
    hit("Home")
    expect("Open Book")
    start()
    recent(pdf)
    expect("Page 1 · ")
    hit("Home")
    expect("Open Book")
  }

  #if targetEnvironment(simulator)
    // The separate simulator-only helper takes the write lock. Runner has
    // no diagnostic flags, no error injection and no alternate store.
    func testWriteLock() {
      start()
      epub()
      openNote()
      hit("Edit Note")
      for (cycle, value) in [(1, "R"), (2, "D")] {
        print("LOCK_REQUEST", cycle)
        sleep(2)
        app.typeText(value)
        expect("Retry")
        expect("Discard")
        capture("protected-\(cycle)")
        sleep(3)
        if cycle == 1 {
          hit("Retry")
        } else {
          hit("Discard")
          let confirm = app.buttons.matching(NSPredicate(format: "label == 'Discard'"))
          XCTAssertTrue(confirm.firstMatch.waitForExistence(timeout: 3))
          confirm.element(boundBy: confirm.count - 1).tap()
        }
        XCTAssertTrue(item("Retry").waitForNonExistence(timeout: 6))
        capture("restored-\(cycle)")
      }
    }

    func testMissingOriginal() {
      start()
      print("MISSING_SIM")
      sleep(3)
      recent("EPUB Two")
      expect("Locate Book")
      capture("missing-file")
      sleep(3)
      hit("Locate Book")
      sleep(2)
      if !item("BB3-Tests").exists { local() }
      let source = fixture("epub2", "epub")
      XCTAssertTrue(source.exists)
      source.tap()
      sleep(1)
      if app.buttons["Open"].firstMatch.exists { app.buttons["Open"].firstMatch.tap() }
      sleep(2)
      if !item("Next Page").exists { recent("EPUB Two") }
      expect("Print page")
      openNote()
      capture("relocated-note")
    }

    func testWebProcess() {
      start()
      print("BEFORE_WEBVIEW")
      sleep(2)
      epub()
      sleep(2)
      capture("before-interruption")
      print("WEBVIEW_OPEN")
      expect("Retry")
      capture("interrupted")
      hit("Retry")
      expect("Print page")
      capture("recovered")
      openNote()
      capture("recovered-note")
    }
  #endif
}

#if !targetEnvironment(simulator)
  extension Probe {
    func testPhysicalWebContent() {
      exercisePhysicalWebContent(interrupt: false)
    }

    func testPhysicalWebContentInterruption() {
      exercisePhysicalWebContent(interrupt: true)
    }

    private func exercisePhysicalWebContent(interrupt: Bool) {
      start()
      expect("Create Collection")
      print("WEBPROOF_HOME")
      sleep(10)

      epub()
      expect("Print page 17 · ")
      openNote()
      let expected = app.staticTexts.matching(
        NSPredicate(format: "label CONTAINS 'Été '")
      ).firstMatch
      XCTAssertTrue(expected.waitForExistence(timeout: 5))
      let note = expected.label
      XCTAssertFalse(note.isEmpty)
      capture("physical-web-before")
      app.buttons["Close"].firstMatch.tap()
      print("WEBPROOF_READER")
      sleep(12)

      hit("Home")
      expect("Create Collection")
      print("WEBPROOF_CLOSED")
      sleep(10)

      epub()
      expect("Print page")
      print("WEBPROOF_REOPENED")
      if !interrupt {
        sleep(6)
        hit("Home")
        return
      }
      let retry = app.buttons["Retry"].firstMatch
      guard retry.waitForExistence(timeout: 24) else {
        capture("physical-web-no-interruption")
        XCTFail("No independently delivered WebContent termination")
        return
      }
      capture("physical-web-interrupted")
      retry.tap()
      expect("Print page 17 · ")
      XCTAssertTrue(
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'A library passage'"))
          .firstMatch.waitForExistence(timeout: 6))
      showAnnotations()
      openNote()
      expect("Edit Note")
      let recovered = app.staticTexts.matching(NSPredicate(format: "label == %@", note)).firstMatch
      XCTAssertTrue(
        recovered.waitForExistence(timeout: 6), "Recovered note must match its exact text")
      capture("physical-web-recovered-note")
      app.buttons["Close"].firstMatch.tap()
      hit("Home")
    }
  }
#endif
