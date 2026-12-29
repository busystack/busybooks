import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

// PublicationFiles.m owns the Darwin ABI. These synchronous calls are safe
// in the existing worker and do not require a Flutter binary messenger.
final _image = DynamicLibrary.executable();
final _identity = _image
    .lookupFunction<
      Int32 Function(Pointer<Utf8>, Int32, Pointer<Uint64>, Pointer<Uint64>),
      int Function(Pointer<Utf8>, int, Pointer<Uint64>, Pointer<Uint64>)
    >('busybooks_identity');
final _capacity = _image
    .lookupFunction<
      Int32 Function(Pointer<Utf8>, Pointer<Uint64>),
      int Function(Pointer<Utf8>, Pointer<Uint64>)
    >('busybooks_available_bytes');
final _exclude = _image
    .lookupFunction<Int32 Function(Pointer<Utf8>), int Function(Pointer<Utf8>)>(
      'busybooks_exclude_cache',
    );

void _check(int code, String path, String operation) {
  if (code != 0) {
    throw FileSystemException(operation, path, OSError(operation, code));
  }
}

String iPadInstance(String path, {required bool directory}) => using((arena) {
  final device = arena<Uint64>(), inode = arena<Uint64>();
  _check(
    _identity(
      path.toNativeUtf8(allocator: arena),
      directory ? 1 : 0,
      device,
      inode,
    ),
    path,
    'Cannot identify publication path',
  );
  return 'ios:${device.value}:${inode.value}';
});

int iPadAvailableBytes(String path) => using((arena) {
  final bytes = arena<Uint64>();
  _check(
    _capacity(path.toNativeUtf8(allocator: arena), bytes),
    path,
    'Cannot check cache disk space',
  );
  return bytes.value;
});

Future<void> prepareIPadCache(String path) async {
  if (await FileSystemEntity.isLink(path)) {
    throw FileSystemException('Cache must be a physical directory', path);
  }
  await Directory(path).create(recursive: true);
  using(
    (arena) => _check(
      _exclude(path.toNativeUtf8(allocator: arena)),
      path,
      'Cannot exclude publication cache from backup',
    ),
  );
}
