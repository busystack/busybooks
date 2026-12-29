import CryptoKit
import Flutter
import WebKit

/// Immutable authority for one prepared publication. Neither original paths nor
/// publication names are translated into URLs. Only the sealed inventory can
/// authorize a book resource, even if another file exists in the cache.
struct ReaderResources {
  struct Entry: Decodable {
    let file: String
    let size: Int
    let sha256: String
  }
  private struct Index: Decodable {
    let version: Int
    let format: String?
    let id: String
    let resources: [String: Entry]
  }

  private static let kinds = ["epub": "epub", "pdf": "pdf-v1", "fb2": "fb2-v2", "cbz": "comic-v2"]
  private static let types = [
    "html": "text/html", "js": "text/javascript", "mjs": "text/javascript",
    "css": "text/css", "wasm": "application/wasm", "ttf": "font/ttf",
    "pfb": "application/x-font-type1", "bcmap": "application/octet-stream",
    "icc": "application/vnd.iccprofile",
  ]
  private let directory: URL
  private let id: String
  private let index: Data?
  private let entries: [String: Entry]
  private let assets: URL
  private static let denied = URLError(.noPermissionsToReadFile)
  private static let invalid = URLError(.cannotDecodeContentData)

  private static func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private static func isHash(_ name: String) -> Bool {
    name.utf8.count == 64 && name.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  init(cache: String, publication: String, id: String, format: String, assets: URL) throws {
    let root = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath()
    let dir = URL(fileURLWithPath: cache, isDirectory: true).standardizedFileURL
    let physical = dir.resolvingSymlinksInPath()
    guard Self.isHash(id), let kind = Self.kinds[format],
          physical.path.hasPrefix(root.path + "/Library/"),
          physical.path.hasSuffix("/cache/\(kind)/\(id)"),
          FileManager.default.fileExists(atPath: physical.path),
          dir.path == physical.path || "/private" + dir.path == physical.path
    else { throw Self.denied }
    directory = physical
    self.id = id
    self.assets = assets
    if format == "pdf" {
      guard publication == dir.appendingPathComponent("publication.pdf").path else { throw Self.denied }
      entries = [:]
      index = nil
    } else {
      let bytes = try Self.read(physical.appendingPathExtension("json"), limit: 16 << 20)
      let seal = try Self.read(physical.appendingPathExtension("json.sha256"), limit: 64)
      guard Self.digest(bytes) == String(data: seal, encoding: .ascii) else { throw Self.invalid }
      let decoded = try JSONDecoder().decode(Index.self, from: bytes)
      guard decoded.id == id, decoded.version == (format == "epub" ? 4 : 3),
            (format == "epub" ? decoded.format == nil : decoded.format == format),
            !decoded.resources.isEmpty, decoded.resources.count <= 20000 else { throw Self.invalid }
      var allowed = [String: Entry]()
      for (name, entry) in decoded.resources {
        guard (0...(64 << 20)).contains(entry.size),
              Self.isHash(entry.sha256), Self.digest(Data(name.utf8)) == entry.file,
              allowed.updateValue(entry, forKey: entry.file) == nil else { throw Self.invalid }
      }
      entries = allowed
      index = bytes
    }
  }

  private static func source(_ url: URL, limit: Int) throws -> (FileHandle, Int) {
    // On hardware /var can itself be a symlink. Start at the trusted
    // application container and prohibit symlinks at every component below it.
    let root = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path
    let prefix = root + "/"
    guard url.path.hasPrefix(prefix) else { throw denied }
    let relative = String(url.path.dropFirst(prefix.count))
    guard !relative.split(separator: "/").contains("..") else { throw denied }
    let home = open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard home >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { close(home) }
    let descriptor = openat(home, relative, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var meta = stat()
    guard fstat(descriptor, &meta) == 0, meta.st_mode & S_IFMT == S_IFREG,
          meta.st_nlink == 1, meta.st_size >= 0, meta.st_size <= limit else { throw denied }
    return (handle, Int(meta.st_size))
  }

  private static func read(_ url: URL, limit: Int) throws -> Data {
    let (handle, size) = try source(url, limit: limit)
    let data = try handle.read(upToCount: size + 1) ?? Data()
    guard data.count == size else { throw invalid }
    return data
  }

  func serve(_ path: String, begin: (String, Int) throws -> Void,
             send: (Data) throws -> Void, check: () throws -> Void) throws {
    if path == "/publication", index == nil {
      let (file, size) = try Self.source(
        directory.appendingPathComponent("publication.pdf"), limit: 256 << 20)
      var hash = SHA256()
      func stream(_ consume: (Data) throws -> Void) throws {
        var remaining = size
        while remaining > 0 {
          try check()
          guard let part = try file.read(upToCount: min(remaining, 256 << 10)), !part.isEmpty
          else { throw Self.invalid }
          remaining -= part.count
          try consume(part)
        }
      }
      try stream { hash.update(data: $0) }
      guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == id else { throw Self.invalid }
      try file.seek(toOffset: 0)
      try begin("application/pdf", size)
      try stream(send)
      return
    }

    let bytes: Data
    let type: String
    if path == "/book-index", let index = index {
      bytes = index
      type = "application/json"
    } else if path.hasPrefix("/book/"), let entry = entries[String(path.dropFirst(6))] {
      bytes = try Self.read(directory.appendingPathComponent(entry.file), limit: entry.size)
      guard bytes.count == entry.size, Self.digest(bytes) == entry.sha256 else { throw Self.invalid }
      type = "application/octet-stream"
    } else {
      let key = String(path.dropFirst())
      let segments = key.components(separatedBy: "/")
      guard path.hasPrefix("/"), key.utf8.count <= 256,
            segments.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }),
            key.range(of: "[^a-zA-Z0-9_./-]", options: .regularExpression) == nil,
            let mime = Self.types[(key as NSString).pathExtension],
            mime != "text/html" || key == "index_linux.html",
            segments.count == 1 || key.hasPrefix("vendor/foliate/") || key.hasPrefix("vendor/pdfjs/")
      else { throw Self.denied }
      type = mime
      bytes = try Data(contentsOf: assets.appendingPathComponent(key), options: .mappedIfSafe)
    }
    try begin(type, bytes.count)
    if !bytes.isEmpty { try send(bytes) }
  }
}

/// WKURLSchemeTask forbids callbacks after stop. Serialize work off the main
/// thread and recheck ownership on the main queue for *each* response chunk.
final class ReaderScheme: NSObject, WKURLSchemeHandler {
  let host: String
  private let resources: ReaderResources
  private let queue = DispatchQueue(label: "io.busystack.busybooks.resources", qos: .userInitiated)
  private var tasks = Set<ObjectIdentifier>()

  init(host: String, resources: ReaderResources) {
    self.host = host
    self.resources = resources
  }

  func cancelAll() { tasks.removeAll() }
  func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
    tasks.remove(ObjectIdentifier(task))
  }

  func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
    guard let url = task.request.url, task.request.httpMethod == "GET",
          let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
          parts.scheme == "busybooks", parts.host == host, parts.port == nil,
          parts.user == nil, parts.password == nil, !parts.percentEncodedPath.contains("%")
    else { task.didFailWithError(URLError(.noPermissionsToReadFile)); return }
    let id = ObjectIdentifier(task)
    tasks.insert(id)
    queue.async { [self] in
      func deliver(_ callback: () -> Void) throws {
        try DispatchQueue.main.sync {
          guard tasks.contains(id) else { throw URLError(.cancelled) }
          callback()
        }
      }
      do {
        try deliver {}
        try resources.serve(url.path, begin: { type, size in
          let headers = ["Content-Type": type, "Content-Length": String(size),
                         "X-Content-Type-Options": "nosniff", "Cache-Control": "no-store",
                         "Referrer-Policy": "no-referrer"]
          guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                               headerFields: headers) else { throw URLError(.badURL) }
          try deliver { task.didReceive(response) }
        }, send: { bytes in try deliver { task.didReceive(bytes) } },
        check: { try deliver {} })
        try deliver { tasks.remove(id); task.didFinish() }
      } catch {
        DispatchQueue.main.sync {
          if tasks.remove(id) != nil { task.didFailWithError(error) }
        }
      }
    }
  }
}
