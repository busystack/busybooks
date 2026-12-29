import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final random = Random.secure();
  final prefix =
      '/${List.generate(24, (_) => random.nextInt(256).toRadixString(16).padLeft(2, "0")).join()}/';
  const types = {
    'html': 'text/html',
    'js': 'text/javascript',
    'mjs': 'text/javascript',
    'css': 'text/css',
    'wasm': 'application/wasm',
  };
  server.listen((request) async {
    final path = request.uri.path;
    final response = request.response;
    try {
      final type = types[path.split('.').last];
      if (request.method != 'GET' ||
          request.headers.host != '127.0.0.1' ||
          !path.startsWith(prefix) ||
          !RegExp(r'^[a-zA-Z0-9./_-]+$').hasMatch(path) ||
          path.contains('..') ||
          type == null) {
        response.statusCode = 404;
      } else {
        final data = await rootBundle.load(
          'assets/reader/${path.substring(prefix.length)}',
        );
        response.headers.set('Content-Type', type);
        response.add(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        );
      }
    } catch (e) {
      debugPrint('probe resource failure $e');
      response.statusCode = 500;
    } finally {
      await response.close();
    }
  });
  runApp(
    UiKitView(
      viewType: 'compatibility',
      layoutDirection: TextDirection.ltr,
      creationParams:
          'http://127.0.0.1:${server.port}${prefix}capabilities.html',
      creationParamsCodec: const StandardMessageCodec(),
    ),
  );
}
