#ifndef BUSYBOOKS_COMIC_RESOURCE_POLICY_H_
#define BUSYBOOKS_COMIC_RESOURCE_POLICY_H_

#include <cstdint>
#include <set>
#include <string>
#include <stdexcept>

namespace busybooks {
constexpr uint64_t kMiB = 1024 * 1024;
// Process exit codes shared with the CBR adapter in comic_book.dart.
enum class ComicError { damaged = 2, limit = 3, encrypted = 4, unsupported = 5,
                        diskFull = 6, storage = 7 };

struct ComicFailure final : std::runtime_error {
  ComicFailure(ComicError reason, const std::string& diagnostic)
      : std::runtime_error(diagnostic), reason(reason) {}
  const ComicError reason;
};

enum class ComicResource { page, info, discard };

inline ComicResource comic_resource(const std::string& name) {
  for (std::size_t at = 0; at < name.size();) {
    const auto end = name.find('/', at);
    const auto component = name.substr(
        at, end == name.npos ? name.size() - at : end - at);
    if (component == "__MACOSX" || component == ".DS_Store" ||
        component.rfind("._", 0) == 0) {
      return ComicResource::discard;
    }
    if (end == name.npos) break;
    at = end + 1;
  }
  const auto slash = name.find_last_of('/');
  auto base = name.substr(slash == name.npos ? 0 : slash + 1);
  for (char& c : base) {
    if (c >= 'A' && c <= 'Z') c += 32;
  }
  const auto dot = base.find_last_of('.');
  const auto extension = dot == base.npos ? "" : base.substr(dot);
  static const std::set<std::string> pages = {
      ".jpg", ".jpeg", ".jpe", ".jfif", ".png", ".webp"};
  static const std::set<std::string> unsupported = {
      ".gif", ".bmp", ".tif", ".tiff", ".avif", ".heic", ".heif",
      ".jxl", ".jp2", ".j2k", ".jpf", ".svg", ".ico", ".ppm",
      ".pnm", ".pgm", ".pbm", ".dib", ".jng", ".apng", ".jxr",
      ".wdp", ".hdp", ".dds", ".tga", ".psd"};
  if (pages.count(extension)) return ComicResource::page;
  if (unsupported.count(extension)) {
    throw ComicFailure(ComicError::unsupported, "Unsupported comic page image: " + name);
  }
  return base == "comicinfo.xml" ? ComicResource::info : ComicResource::discard;
}

struct ComicResourceBudget {
  uint64_t retained = 0, discarded = 0;
  unsigned metadata = 0, pages = 0;

  ComicResource add(const std::string& name, uint64_t size) {
    const auto kind = comic_resource(name);
    if (kind == ComicResource::page && ++pages > 10000) {
      throw ComicFailure(ComicError::limit, "A comic must contain 1 to 10000 supported pages");
    }
    if (size > 64 * kMiB) {
      throw ComicFailure(ComicError::limit, "Comic entry resource limit exceeded (64 MiB)");
    }
    if (kind == ComicResource::discard) {
      discarded += size;
      if (discarded > 128 * kMiB) {
        throw ComicFailure(ComicError::limit,
            "Discarded comic resources exceed the 128 MiB verification budget");
      }
    } else {
      if (kind == ComicResource::info &&
          (size > kMiB || ++metadata > 1)) {
        throw ComicFailure(ComicError::limit, "ComicInfo.xml must be unique and at most 1 MiB");
      }
      retained += size;
      if (retained > 4096 * kMiB) {
        throw ComicFailure(ComicError::limit, "Comic page resource limit exceeded");
      }
    }
    return kind;
  }
};
}  // namespace busybooks
#endif  // BUSYBOOKS_COMIC_RESOURCE_POLICY_H_
