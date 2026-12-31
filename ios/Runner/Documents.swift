import CryptoKit
import Flutter
import UIKit
import UniformTypeIdentifiers

enum DocumentFailure: String, Error {
  case missing, denied, unsupported, changed, limit, diskFull, storage, cancelled

  static func classify(_ error: Error) -> DocumentFailure {
    if let failure = error as? DocumentFailure { return failure }
    let value = error as NSError
    if value.domain == NSCocoaErrorDomain {
      switch value.code {
      case NSFileNoSuchFileError, NSFileReadNoSuchFileError: return .missing
      case NSFileReadNoPermissionError: return .denied
      case NSFileWriteOutOfSpaceError: return .diskFull
      case NSUserCancelledError: return .cancelled
      default: break
      }
    }
    if value.domain == NSPOSIXErrorDomain {
      switch Int32(value.code) {
      case ENOSPC: return .diskFull
      case ENOENT: return .missing
      case EPERM, EACCES: return .denied
      default: break
      }
    }
    return .storage
  }

  var channelError: FlutterError {
    FlutterError(code: rawValue, message: "Document access failed", details: nil)
  }
}

// Observation owns one successful scope until the reader closes or the scene
// backgrounds. Never wait for Flutter to acknowledge a coordinated deletion.
private final class OriginalPresenter: NSObject, NSFilePresenter {
  let presentedItemOperationQueue = OperationQueue.main
  private(set) var presentedItemURL: URL?
  let changed: () -> Void
  private let scope: URL

  init(url: URL, scope: URL, changed: @escaping () -> Void) {
    presentedItemURL = url
    self.scope = scope
    self.changed = changed
  }

  func presentedItemDidChange() { changed() }
  func presentedItemDidMove(to newURL: URL) {
    presentedItemURL = newURL
    changed()
  }
  func accommodatePresentedItemDeletion(completionHandler: @escaping (Error?) -> Void) {
    changed()
    completionHandler(nil)
  }
  func stop() {
    NSFileCoordinator.removeFilePresenter(self)
    scope.stopAccessingSecurityScopedResource()
  }
}

// One coordinator per request. Cancellation stops both a provider wait and
// an accessor already copying bytes. No caller supplies a source pathname.
final class DocumentRead {
  private let coordinator = NSFileCoordinator()
  private let lock = NSLock()
  private var cancelled = false
  private var presenter: OriginalPresenter?

  func cancel() {
    lock.lock()
    cancelled = true
    lock.unlock()
    coordinator.cancel()
  }

  func stop() {
    cancel()
    lock.lock()
    let old = presenter
    presenter = nil
    lock.unlock()
    old?.stop()
  }

  func check() throws {
    lock.lock()
    defer { lock.unlock() }
    if cancelled { throw DocumentFailure.cancelled }
  }

  // On My iPad can keep a scoped bookmark readable after Files moves the
  // original (or an enclosing folder) to Recently Deleted. The process's
  // own trashDirectory does not cover a provider's external .Trash.
  static func requireLiveLocation(_ url: URL) throws {
    guard url.isFileURL else { throw DocumentFailure.denied }
    if url.standardizedFileURL.pathComponents.contains(".Trash") {
      throw DocumentFailure.missing
    }
  }

  static func limit(_ name: String) throws -> Int {
    let lower = name.lowercased()
    if lower.hasSuffix(".cbz") { return 1024 << 20 }
    if lower.hasSuffix(".pdf") {
      if #unavailable(iOS 26.2) { throw DocumentFailure.unsupported }
      return 256 << 20
    }
    if lower.hasSuffix(".epub") { return 256 << 20 }
    if [".fb2", ".fbz", ".fb2.zip"].contains(where: lower.hasSuffix) { return 64 << 20 }
    throw DocumentFailure.unsupported
  }

  // The worker creates a new private directory per request. Resolve the
  // parent against Application Support before creating the exclusive file.
  static func destination(_ directory: String, name: String) throws -> URL {
    let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                              appropriateFor: nil, create: false)
    let parent = support.appendingPathComponent("cache/documents").resolvingSymlinksInPath()
    let dir = URL(fileURLWithPath: directory, isDirectory: true).resolvingSymlinksInPath()
    guard parent.path == support.resolvingSymlinksInPath().path + "/cache/documents",
          dir.deletingLastPathComponent().path == parent.path,
          dir.lastPathComponent.hasPrefix(".busybooks-"), !name.contains("/"),
          name != ".", name != "..", !name.isEmpty else { throw DocumentFailure.denied }
    return dir.appendingPathComponent(name, isDirectory: false)
  }

  private func stamp(_ fd: Int32) throws -> [Int64] {
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw DocumentFailure.denied }
    return [Int64(info.st_dev), Int64(bitPattern: info.st_ino), info.st_size,
            Int64(info.st_mtimespec.tv_sec), Int64(info.st_mtimespec.tv_nsec),
            Int64(info.st_ctimespec.tv_sec), Int64(info.st_ctimespec.tv_nsec)]
  }

  func stream(_ url: URL, to target: URL?, limit: Int) throws -> String {
    try check()
    try Self.requireLiveLocation(url)
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    defer { close(fd) }
    let before = try stamp(fd)
    let size = before[2]
    guard size >= 0, size <= limit else { throw DocumentFailure.limit }
    let output: FileHandle?
    if let target {
      let space = try target.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityKey])
      guard let bytes = space.volumeAvailableCapacity else { throw DocumentFailure.storage }
      guard bytes >= size + (64 << 20) else { throw DocumentFailure.diskFull }
      let out = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
      guard out >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
      output = FileHandle(fileDescriptor: out, closeOnDealloc: true)
    } else { output = nil }
    let input = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    var digest = SHA256()
    var count = 0
    while true {
      try check()
      let n = try autoreleasepool { () throws -> Int in
        guard let chunk = try input.read(upToCount: 256 << 10), !chunk.isEmpty else { return 0 }
        guard count + chunk.count <= size else { throw DocumentFailure.changed }
        try output?.write(contentsOf: chunk)
        digest.update(data: chunk)
        return chunk.count
      }
      if n == 0 { break }
      count += n
    }
    try output?.close()
    let current = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard current >= 0 else { throw DocumentFailure.changed }
    defer { close(current) }
    guard count == size, try stamp(fd) == before, try stamp(current) == before else {
      throw DocumentFailure.changed
    }
    return digest.finalize().map { String(format: "%02x", $0) }.joined()
  }

  func read(_ data: Data, directory: String?, expected: String?, changed: @escaping () -> Void)
    throws -> [String: Any] {
    var stale = false
    let url: URL
    do {
      url = try URL(resolvingBookmarkData: data, options: [.withoutUI, .withoutImplicitStartAccessing],
                    relativeTo: nil, bookmarkDataIsStale: &stale)
    } catch {
      throw DocumentFailure.classify(error) == .missing ? DocumentFailure.missing : .denied
    }
    try check()
    try Self.requireLiveLocation(url)
    guard url.startAccessingSecurityScopedResource() else { throw DocumentFailure.denied }
    var transferred = false
    defer { if !transferred { url.stopAccessingSecurityScopedResource() } }
    let name = url.lastPathComponent
    let limit = try Self.limit(name)
    let target = try directory.map { try Self.destination($0, name: name) }
    let mark = stale ? try Documents.bookmark(url) : data
    var error: NSError?
    var outcome: Result<String, Error>?
    coordinator.coordinate(readingItemAt: url, options: [], error: &error) { item in
      outcome = Result {
        let hash = try stream(item, to: target, limit: limit)
        if let expected {
          guard hash == expected else { throw DocumentFailure.changed }
          let observer = OriginalPresenter(url: item, scope: url, changed: changed)
          lock.lock()
          defer { lock.unlock() }
          guard !cancelled else { throw DocumentFailure.cancelled }
          NSFileCoordinator.addFilePresenter(observer)
          presenter = observer
          transferred = true
        }
        return hash
      }
    }
    if let error { throw error }
    guard let outcome else { throw DocumentFailure.storage }
    let hash = try outcome.get()
    try check()
    return ["path": url.path, "bookmark": FlutterStandardTypedData(bytes: mark), "sha256": hash]
  }
}

final class Documents: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
  static let shared = Documents()
  weak var scene: UIWindowScene?
  private var channel: FlutterMethodChannel?
  private var pending: (([URL]) -> Void)?
  private weak var picker: UIDocumentPickerViewController?
  private var incoming = [URL]()
  private var ready = false
  private var reads = [String: DocumentRead]()
  private var observing: String?
  private let work = DispatchQueue(label: "io.busystack.busybooks.documents", qos: .userInitiated)

  static func bookmark(_ url: URL) throws -> Data {
    let data = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil,
                                    relativeTo: nil)
    guard !data.isEmpty, data.count <= 1 << 20 else { throw DocumentFailure.limit }
    return data
  }

  private func authorize(_ urls: [URL], result: @escaping FlutterResult) {
    work.async {
      do {
        let grants = try urls.map { url -> [String: Any] in
          try DocumentRead.requireLiveLocation(url)
          guard url.startAccessingSecurityScopedResource() else {
            throw DocumentFailure.denied
          }
          defer { url.stopAccessingSecurityScopedResource() }
          _ = try DocumentRead.limit(url.lastPathComponent)
          return ["path": url.path, "bookmark": FlutterStandardTypedData(bytes: try Self.bookmark(url))]
        }
        DispatchQueue.main.async { result(grants) }
      } catch {
        DispatchQueue.main.async { result(DocumentFailure.classify(error).channelError) }
      }
    }
  }

  func accept(_ contexts: Set<UIOpenURLContext>) {
    for context in contexts where context.url.isFileURL {
      incoming.append(context.url)
    }
    if ready && !incoming.isEmpty { channel?.invokeMethod("incoming", arguments: nil) }
  }

  func suspend() {
    if let token = observing {
      reads.removeValue(forKey: token)?.stop()
      observing = nil
    }
  }

  func register(_ messenger: FlutterBinaryMessenger) {
    ready = false
    let bridge = FlutterMethodChannel(name: "io.busystack.busybooks/documents", binaryMessenger: messenger)
    channel = bridge
    bridge.setMethodCallHandler(handle)
  }

  private var transfers: URL?

  private func transferDirectory() throws -> URL {
    let files = FileManager.default
    if transfers == nil {
      let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                  appropriateFor: nil, create: true)
      var root = support.appendingPathComponent("cache/reading-transfers", isDirectory: true)
      if files.fileExists(atPath: root.path) { try files.removeItem(at: root) }
      try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      var options = URLResourceValues()
      options.isExcludedFromBackup = true
      try root.setResourceValues(options)
      transfers = root.resolvingSymlinksInPath()
    }
    let directory = transfers!.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    return directory
  }

  private func transferLocation(_ path: String) throws -> URL {
    let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
    guard let transfers, url.deletingLastPathComponent().path == transfers.path,
          UUID(uuidString: url.lastPathComponent) != nil,
          try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
    else { throw DocumentFailure.denied }
    return url
  }

  static func stageBackup(_ source: URL, to target: URL) throws {
    try DocumentRead.requireLiveLocation(source)
    guard source.pathExtension.lowercased() == "busybooks" else { throw DocumentFailure.unsupported }
    guard source.startAccessingSecurityScopedResource() else { throw DocumentFailure.denied }
    defer { source.stopAccessingSecurityScopedResource() }
    var error: NSError?
    var outcome: Result<String, Error>?
    NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &error) { item in
      // Reserve room for ZIP framing beyond the portable manifest limit.
      outcome = Result { try DocumentRead().stream(item, to: target, limit: 130 << 20) }
    }
    if let error { throw error }
    guard let outcome else { throw DocumentFailure.storage }
    _ = try outcome.get()
  }

  private func present(_ view: UIDocumentPickerViewController, result: @escaping FlutterResult,
                       completion: @escaping ([URL]) -> Void) {
    guard pending == nil, let scene, scene.activationState == .foregroundActive,
          let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController,
          root.viewIfLoaded?.window != nil, root.presentedViewController == nil else {
      result(DocumentFailure.storage.channelError)
      return
    }
    pending = completion
    picker = view
    view.delegate = self
    view.presentationController?.delegate = self
    root.present(view, animated: true)
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    let token = args?["token"] as? String
    switch call.method {
    case "next":
      ready = true
      if incoming.isEmpty { result([]) }
      else { authorize([incoming.removeFirst()], result: result) }
    case "pick":
      // Files labels .fb2.zip as ZIP. Allow it only in this picker and
      // enforce the full compound suffix before creating any grant.
      let types: [UTType] = [.pdf, .epub, .zip] + ["fb2", "fbz", "cbz"].compactMap {
        UTType(filenameExtension: $0)
      }
      let view = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
      view.allowsMultipleSelection = call.arguments as? Bool == true
      present(view, result: result) { urls in
        if urls.isEmpty { result([]) } else { self.authorize(urls, result: result) }
      }
    case "transferDirectory":
      do { result(try transferDirectory().path) }
      catch { result(DocumentFailure.classify(error).channelError) }
    case "importBackup":
      do {
        guard let path = call.arguments as? String else { throw DocumentFailure.denied }
        let directory = try transferLocation(path)
        let target = directory.appendingPathComponent("BusyBooks.busybooks")
        let type = UTType(exportedAs: "io.busystack.busybooks.backup", conformingTo: .zip)
        let view = UIDocumentPickerViewController(forOpeningContentTypes: [type], asCopy: false)
        present(view, result: result) { urls in
          guard let source = urls.first else { result(nil); return }
          self.work.async {
            let outcome = Result { try Self.stageBackup(source, to: target) }
            DispatchQueue.main.async {
              switch outcome {
              case .success: result(target.path)
              case .failure(let error): result(DocumentFailure.classify(error).channelError)
              }
            }
          }
        }
      } catch { result(DocumentFailure.classify(error).channelError) }
    case "exportReadingData":
      do {
        guard let path = call.arguments as? String else { throw DocumentFailure.denied }
        let url = URL(fileURLWithPath: path)
        _ = try transferLocation(url.deletingLastPathComponent().path)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard ["busybooks", "md"].contains(url.pathExtension), values.isRegularFile == true,
              values.isSymbolicLink == false else { throw DocumentFailure.denied }
        let view = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        present(view, result: result) { result(!$0.isEmpty) }
      } catch { result(DocumentFailure.classify(error).channelError) }
    case "cancel":
      if let token {
        reads.removeValue(forKey: token)?.stop()
        if observing == token { observing = nil }
      }
      result(nil)
    case "stage", "watch":
      let watch = call.method == "watch"
      let directory = args?["directory"] as? String
      let expected = args?["id"] as? String
      guard let token, reads[token] == nil, let mark = args?["bookmark"] as? FlutterStandardTypedData,
            mark.data.count <= 1 << 20, watch ? expected != nil : directory != nil else {
        result(DocumentFailure.denied.channelError)
        return
      }
      if watch {
        guard scene?.activationState != .background else { result(DocumentFailure.cancelled.channelError); return }
        suspend()
        observing = token
      }
      let request = DocumentRead()
      reads[token] = request
      work.async {
        let outcome = Result {
          try request.read(mark.data, directory: watch ? nil : directory, expected: watch ? expected : nil) {
            if self.observing == token { self.channel?.invokeMethod("changed", arguments: token) }
          }
        }
        DispatchQueue.main.async {
          guard self.reads[token] === request else { result(DocumentFailure.cancelled.channelError); return }
          if !watch { self.reads.removeValue(forKey: token) }
          switch outcome {
          case .success(let value): result(value)
          case .failure(let error):
            self.reads.removeValue(forKey: token)?.stop()
            if self.observing == token { self.observing = nil }
            result(DocumentFailure.classify(error).channelError)
          }
        }
      }
    default: result(FlutterMethodNotImplemented)
    }
  }

  private func finish(_ urls: [URL]) {
    guard let callback = pending else { return }
    pending = nil
    picker = nil
    callback(urls)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    if controller === picker { finish(urls) }
  }
  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    if controller === picker { finish([]) }
  }
  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    if presentationController.presentedViewController === picker { finish([]) }
  }
}
