import AVFAudio
import CryptoKit
import Flutter
@testable import BusyBooks
import Foundation
import Testing
import UIKit

struct RunnerTests {
  @Test func speechRatePreservesDefaultAndStaysWithinSynthesizerLimits() {
    let rates = [0.5, 0.75, 1, 1.25, 2].map(ReaderSpeech.rate)
    #expect(rates == rates.sorted())
    #expect(Set(rates).count == rates.count)
    #expect(rates[0] >= AVSpeechUtteranceMinimumSpeechRate)
    #expect(rates[2] == AVSpeechUtteranceDefaultSpeechRate)
    #expect(rates[4] <= AVSpeechUtteranceMaximumSpeechRate)
  }

  @Test @MainActor func nativeCatalogueRequiresWebKitGlyphsAndOffersPreview() async throws {
    let service = ReadingFonts()
    let catalogue: Any? = await withCheckedContinuation { reply in
      service.handle(FlutterMethodCall(methodName: "catalogue", arguments: nil)) {
        reply.resume(returning: $0)
      }
    }
    let entries = try #require(catalogue as? [[String: String]])
    let id = try #require(entries.first(where: { $0["id"] == "Georgia" || $0["id"] == "Helvetica" })?["id"])
    let resolved: Any? = await withCheckedContinuation { reply in
      service.handle(FlutterMethodCall(methodName: "resolve", arguments: ["name": id])) {
        reply.resume(returning: $0)
      }
    }
    #expect((resolved as? [String: Any])?["family"] as? String == id)
    let preview: Any? = await withCheckedContinuation { reply in
      service.handle(FlutterMethodCall(methodName: "preview", arguments: [
        "name": id, "width": 220, "height": 90, "scale": 1.0, "size": 20.0, "weight": 400,
        "line": 1.5, "prose": "Reading", "bold": "bold", "italic": "italic",
        "foreground": 0xff000000, "background": 0xffffffff,
      ])) { reply.resume(returning: $0) }
    }
    let png = try #require(preview as? FlutterStandardTypedData)
    #expect(UIImage(data: png.data)?.size == CGSize(width: 220, height: 90))
  }

  @Test @MainActor func fallbackKeysBelongToTheirOriginalSession() {
    let keys = AppDelegate.readerCommands("first")
    #expect(keys.map(\.input) == ["f", "r"])
    #expect(keys.map(\.modifierFlags) == [.command, [.command, .shift]])
    #expect(keys.allSatisfy { $0.propertyList as? String == "first" })
    #expect(AppDelegate.readerCommands("new").allSatisfy { $0.propertyList as? String == "new" })
  }

  @Test @MainActor func releaseObservationNeverWinsAgainstWebKit() {
    let observer = SelectionReleaseObserver(target: nil, action: nil)
    let native = UIPanGestureRecognizer()
    #expect(!observer.canPrevent(native))
    #expect(!observer.canBePrevented(by: native))
    #expect(!observer.cancelsTouchesInView)
    #expect(!observer.delaysTouchesBegan)
    #expect(!observer.delaysTouchesEnded)
  }

  @Test @MainActor func returnAndEscapeAreOwnedByOneRegionPreview() throws {
    let view = RegionKeyContainer()
    var keys = [String]()
    #expect(!view.canBecomeFirstResponder)
    #expect(view.keyCommands == nil)
    view.begin(7) { keys.append($0) }
    let old = try #require(view.keyCommands?.first)
    view.begin(8) { keys.append($0) }
    view.finish(7)
    view.handleReviewKey(old)
    #expect(keys.isEmpty)
    let commands = try #require(view.keyCommands)
    #expect(commands.count == 2)
    #expect(commands.allSatisfy { $0.wantsPriorityOverSystemBehavior })
    for command in commands { view.handleReviewKey(command) }
    #expect(keys == ["Enter", "Escape"])
    view.finish(8)
    view.handleReviewKey(commands[0])
    #expect(keys.count == 2)
    #expect(view.keyCommands == nil)
  }

  @Test @MainActor func selectionAndAnnotationEventsBelongToTheLiveReader() {
    for type in ["selection", "regionSelected", "annotation", "annotationGeometry"] {
      let frame = #"{"session":"first","type":"\#(type)"}"#
      #expect(ReaderHost.valid(frame, owner: "first", command: false))
      #expect(!ReaderHost.valid(frame, owner: "second", command: false))
      #expect(!ReaderHost.valid(frame, owner: "first", command: true))
    }
    let command = #"{"session":"second","action":"watchAnnotation"}"#
    #expect(ReaderHost.valid(command, owner: "second", command: true))
    #expect(!ReaderHost.valid(command, owner: "first", command: true))
    #expect(!ReaderHost.valid(command, owner: "second", command: false))
  }

  @Test func iPadConfiguration() throws {
    let info = try #require(Bundle.main.infoDictionary)
    #expect(info["CFBundleDisplayName"] as? String == "BusyBooks")
    #expect(info["UIDeviceFamily"] as? [Int] == [2])
    #expect(info["UIRequiresFullScreen"] == nil)
    let manifest = try #require(info["UIApplicationSceneManifest"] as? [String: Any])
    #expect(manifest["UIApplicationSupportsMultipleScenes"] as? Bool == false)
    let orientations = try #require(info["UISupportedInterfaceOrientations~ipad"] as? [String])
    #expect(Set(orientations) == [
      "UIInterfaceOrientationPortrait",
      "UIInterfaceOrientationPortraitUpsideDown",
      "UIInterfaceOrientationLandscapeLeft",
      "UIInterfaceOrientationLandscapeRight",
    ])
  }
}

struct ReaderResourceTests {
  private func hash(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private func cache(_ kind: String, id: String, test: (URL) throws -> Void) throws {
    let root = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
                                           appropriateFor: nil, create: true)
      .appendingPathComponent(UUID().uuidString)
    let dir = root.appendingPathComponent("cache/\(kind)/\(id)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer {
      do { try FileManager.default.removeItem(at: root) }
      catch { Issue.record(error) }
    }
    try test(dir)
  }

  private func load(_ resources: ReaderResources, _ key: String) throws -> Data {
    var result = Data()
    var length = -1
    try resources.serve(key, begin: { _, size in length = size },
                        send: { result.append($0) }, check: {})
    #expect(result.count == length)
    return result
  }

  @Test func sealedInventory() throws {
    let id = hash(Data("source".utf8))
    try cache("epub", id: id) { dir in
      let bytes = Data("chapter".utf8)
      let file = hash(Data("chapter.xhtml".utf8))
      let index: [String: Any] = ["id": id, "version": 4, "resources": [
        "chapter.xhtml": ["size": bytes.count, "sha256": hash(bytes), "file": file]]]
      let data = try JSONSerialization.data(withJSONObject: index)
      let chapter = dir.appendingPathComponent(file)
      try bytes.write(to: chapter)
      try data.write(to: URL(fileURLWithPath: dir.path + ".json"))
      let seal = URL(fileURLWithPath: dir.path + ".json.sha256")
      try Data(hash(data).utf8).write(to: seal)
      func open() throws -> ReaderResources {
        try ReaderResources(cache: dir.path, publication: "", id: id, format: "epub", assets: dir)
      }
      let reader = try open()
      #expect(try load(reader, "/book-index") == data)
      #expect(try load(reader, "/book/" + file) == bytes)
      let unauthorized = hash(Data("unlisted".utf8))
      let foreign = dir.appendingPathComponent(unauthorized)
      try bytes.write(to: foreign)
      for path in ["/book/" + unauthorized, "/book/../settings.json", "/reading-data.sqlite",
                   "/publication", "/vendor/foliate/../settings.js", "/index.html"] {
        #expect(throws: (any Error).self) { try load(reader, path) }
      }
      try Data("changed".utf8).write(to: chapter)
      #expect(throws: (any Error).self) { try load(reader, "/book/" + file) }
      try FileManager.default.removeItem(at: chapter)
      try FileManager.default.createSymbolicLink(at: chapter, withDestinationURL: foreign)
      #expect(throws: (any Error).self) { try load(reader, "/book/" + file) }
      try Data(id.utf8).write(to: seal)
      #expect(throws: (any Error).self) { try open() }
    }
  }

  @Test func snapshotAndCancellation() throws {
    var pdf = Data(repeating: 42, count: 512 * 1024 + 1)
    let id = hash(pdf)
    try cache("pdf-v1", id: id) { dir in
      let file = dir.appendingPathComponent("publication.pdf")
      try pdf.write(to: file)
      let reader = try ReaderResources(cache: dir.path, publication: file.path, id: id,
                                       format: "pdf", assets: dir)
      #expect(try load(reader, "/publication") == pdf)
      #expect(throws: CancellationError.self) {
        try reader.serve("/publication", begin: { _, _ in Issue.record("Cancelled response") },
                         send: { _ in Issue.record("Cancelled bytes") },
                         check: { throw CancellationError() })
      }
      pdf[0] = 43
      try pdf.write(to: file)
      #expect(throws: (any Error).self) { try load(reader, "/publication") }
    }
  }
}

struct DocumentTests {
  @Test func readableDeletedOriginalIsStillMissing() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let folder = root.appendingPathComponent(".Trash/Books")
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    defer {
      do { try files.removeItem(at: root) }
      catch { Issue.record(error) }
    }
    let original = folder.appendingPathComponent("book.cbz")
    let output = root.appendingPathComponent("stage.cbz")
    try Data([1, 2, 3]).write(to: original)
    #expect(throws: DocumentFailure.missing) {
      try DocumentRead().stream(original, to: output, limit: 3)
    }
    #expect(!files.fileExists(atPath: output.path))
    #expect(throws: DocumentFailure.missing) {
      try DocumentRead.requireLiveLocation(root.appendingPathComponent(".Trash/book.cbz"))
    }
    try DocumentRead.requireLiveLocation(root.appendingPathComponent(".Trashcan/book.cbz"))
    try DocumentRead.requireLiveLocation(root.appendingPathComponent("Books/Trash.cbz"))
  }

  @Test func viewerTypesAndBoundedReads() throws {
    let info = try #require(Bundle.main.infoDictionary)
    #expect(info["LSSupportsOpeningDocumentsInPlace"] as? Bool == true)
    #expect(info["UIFileSharingEnabled"] == nil)
    let exported = try #require(info["UTExportedTypeDeclarations"] as? [[String: Any]])
    #expect(exported.count == 1)
    #expect(exported.first?["UTTypeIdentifier"] as? String == "io.busystack.busybooks.backup")
    let types = try #require(info["CFBundleDocumentTypes"] as? [[String: Any]])
    let viewers = types.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }
    #expect(types.allSatisfy { $0["CFBundleTypeRole"] as? String == "Viewer" })
    #expect(Set(viewers) == ["org.idpf.epub-container", "com.adobe.pdf",
                             "io.busystack.fb2", "io.busystack.fbz", "io.busystack.cbz"])
    #expect(try DocumentRead.limit("TEST.FB2.ZIP") == 64 << 20)
    #expect(try DocumentRead.limit("book.CBZ") == 1024 << 20)
    #expect(throws: DocumentFailure.unsupported) { try DocumentRead.limit("generic.zip") }
    #expect(throws: DocumentFailure.unsupported) { try DocumentRead.limit("comic.cbr") }
    #expect(throws: DocumentFailure.denied) {
      try DocumentRead.destination(NSHomeDirectory(), name: "settings.json")
    }
  }

  @Test func coordinatedInputIsReadOnlyExclusiveAndCancellable() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: root, withIntermediateDirectories: false)
    defer {
      do { try files.removeItem(at: root) }
      catch { Issue.record(error) }
    }
    let bytes = Data(repeating: 78, count: 300_000)
    let original = root.appendingPathComponent("file.epub")
    let output = root.appendingPathComponent("stage.epub")
    let link = root.appendingPathComponent("link.epub")
    try bytes.write(to: original)
    try files.createSymbolicLink(at: link, withDestinationURL: original)
    let read = DocumentRead()
    #expect(throws: DocumentFailure.limit) {
      try read.stream(original, to: output, limit: bytes.count - 1)
    }
    #expect(!files.fileExists(atPath: output.path))
    #expect(throws: (any Error).self) { try read.stream(link, to: output, limit: bytes.count) }
    var coordinated: Result<String, Error>?
    var error: NSError?
    NSFileCoordinator().coordinate(readingItemAt: original, options: [], error: &error) { item in
      coordinated = Result { try read.stream(item, to: output, limit: bytes.count) }
    }
    #expect(error == nil)
    #expect(try coordinated?.get() == SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
    #expect(try Data(contentsOf: output) == bytes)
    #expect(throws: (any Error).self) { try read.stream(original, to: output, limit: bytes.count) }
    read.cancel()
    #expect(throws: DocumentFailure.cancelled) { try read.stream(original, to: nil, limit: bytes.count) }
    #expect(try Data(contentsOf: original) == bytes)
  }
}
