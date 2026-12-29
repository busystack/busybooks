import CryptoKit
@testable import BusyBooks
import Foundation
import Testing
import UIKit

struct RunnerTests {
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
