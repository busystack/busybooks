#import <Foundation/Foundation.h>
#include <errno.h>
#include <sys/mount.h>
#include <sys/stat.h>

// Called synchronously from the database isolate. Keep SDK structs in C.
static int checkedPath(const char *path, BOOL directory, struct stat *info) {
  if (!path || path[0] != '/') return EINVAL;
  if (lstat(path, info) < 0) return errno;
  if (directory ? !S_ISDIR(info->st_mode) : !S_ISREG(info->st_mode)) return EINVAL;
  char home[PATH_MAX], resolved[PATH_MAX];
  if (!realpath(NSHomeDirectory().fileSystemRepresentation, home) ||
      !realpath(path, resolved)) return errno;
  const size_t length = strlen(home);
  if (strncmp(home, resolved, length) != 0 ||
      (resolved[length] && resolved[length] != '/')) return EACCES;
  return 0;
}

#define BB_EXPORT __attribute__((visibility("default"), used))

BB_EXPORT int32_t busybooks_identity(const char *path, int32_t directory,
                                     uint64_t *device, uint64_t *inode) {
  @autoreleasepool {
    struct stat info;
    int error = checkedPath(path, directory != 0, &info);
    if (error) return error;
    *device = (uint32_t)info.st_dev;
    *inode = info.st_ino;
    return 0;
  }
}

BB_EXPORT int32_t busybooks_available_bytes(const char *path, uint64_t *bytes) {
  @autoreleasepool {
    struct stat info;
    int error = checkedPath(path, YES, &info);
    if (error) return error;
    struct statfs volume;
    if (statfs(path, &volume) < 0) return errno;
    if (!volume.f_bsize || volume.f_bavail > INT64_MAX / volume.f_bsize) return EOVERFLOW;
    *bytes = volume.f_bavail * volume.f_bsize;
    return 0;
  }
}

BB_EXPORT int32_t busybooks_exclude_cache(const char *path) {
  @autoreleasepool {
    struct stat info;
    int error = checkedPath(path, YES, &info);
    if (error) return error;
    NSURL *url = [NSURL fileURLWithFileSystemRepresentation:path isDirectory:YES relativeToURL:nil];
    NSError *failure = nil;
    if (![url setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:&failure]) {
      return [failure.domain isEqualToString:NSPOSIXErrorDomain] ? (int32_t)failure.code : EIO;
    }
    return 0;
  }
}
