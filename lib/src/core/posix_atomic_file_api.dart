import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

part 'linux_atomic_file_api.dart';

/// Both native implementations return errno on failure, null on success.
/// Do not emulate exclusive creation with a separate existence check.
abstract interface class PosixAtomicFileApi {
  static final PosixAtomicFileApi instance = Platform.isMacOS || Platform.isIOS
      ? _MacAtomicFileApi()
      : LinuxAtomicFileApi.instance;
  static const fileExistsError = 17;

  bool get isAvailable;
  int? exchange(String firstPath, String secondPath);
  int? replace(String source, String destination);
  int? publishNoReplace(String source, String destination);
}

final class _MacAtomicFileApi implements PosixAtomicFileApi {
  final _rename = DynamicLibrary.process()
      .lookupFunction<
        Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Uint32),
        int Function(Pointer<Utf8>, Pointer<Utf8>, int)
      >('renamex_np', isLeaf: true);
  final _errno = DynamicLibrary.process()
      .lookupFunction<Pointer<Int32> Function(), Pointer<Int32> Function()>(
        '__error',
        isLeaf: true,
      );
  static const _swap = 2, _exclusive = 4; // Darwin stdio.h

  @override
  bool get isAvailable => true;
  @override
  int? exchange(String firstPath, String secondPath) =>
      _publish(firstPath, secondPath, _swap);
  @override
  int? replace(String source, String destination) =>
      _publish(source, destination, 0);
  @override
  int? publishNoReplace(String source, String destination) =>
      _publish(source, destination, _exclusive);

  int? _publish(String from, String to, int flags) => using((arena) {
    final source = from.toNativeUtf8(allocator: arena);
    final target = to.toNativeUtf8(allocator: arena);
    final error = _errno();
    return _rename(source, target, flags) == 0 ? null : error.value;
  });
}
