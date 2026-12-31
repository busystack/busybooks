import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../core/operation_failure.dart';
import '../library/data/document_access.dart';

final class IPadDocuments implements DocumentAccess {
  static final instance = IPadDocuments._();
  static const _channel = MethodChannel('io.busystack.busybooks/documents');

  IPadDocuments._() {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'incoming':
          _incoming.add(null);
        case 'changed':
          _changes.add(call.arguments as String);
        default:
          throw MissingPluginException(call.method);
      }
    });
  }

  final _incoming = StreamController<void>.broadcast();
  final _changes = StreamController<String>.broadcast();
  Stream<void> get incoming => _incoming.stream;
  Stream<String> get changes => _changes.stream;

  Future<T?> _invoke<T>(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on PlatformException catch (e) {
      throw OperationFailure(
        method,
        FailureKind.values.asNameMap()[e.code] ?? FailureKind.storage,
        'Files request failed',
      );
    }
  }

  DocumentGrant _grant(Map value) =>
      DocumentGrant(value['path'] as String, value['bookmark'] as Uint8List);
  Future<List<DocumentGrant>> _select(String method, [bool? multiple]) async {
    final result = await _invoke<List>(method, multiple);
    return result!.cast<Map>().map(_grant).toList(growable: false);
  }

  Future<List<DocumentGrant>> pick({bool multiple = false}) =>
      _select('pick', multiple);
  Future<DocumentGrant?> next() async => (await _select('next')).firstOrNull;

  Future<T> transfer<T>(Future<T> Function(String directory) action) async {
    final directory = Directory((await _invoke<String>('transferDirectory'))!);
    try {
      return await action(directory.path);
    } finally {
      try {
        await directory.delete(recursive: true);
      } on FileSystemException {
        // A leftover private transfer is cleared on the first transfer of the next app launch.
      }
    }
  }

  Future<String?> importBackup(String directory) =>
      _invoke<String>('importBackup', directory);

  Future<bool> exportReadingData(String path) async =>
      await _invoke<bool>('exportReadingData', path) ?? false;

  @override
  Future<DocumentRead> stage(DocumentGrant grant, String directory) async {
    final result = await _invoke<Map>('stage', {
      'token': directory,
      'directory': directory,
      'bookmark': grant.bookmark,
    });
    return (grant: _grant(result!), digest: result['sha256'] as String);
  }

  Future<void> watch(DocumentGrant grant, String id, String token) async {
    await _invoke<Map>('watch', {
      'token': token,
      'id': id,
      'bookmark': grant.bookmark,
    });
  }

  @override
  Future<void> cancel(String token) =>
      _invoke<void>('cancel', {'token': token});
}
