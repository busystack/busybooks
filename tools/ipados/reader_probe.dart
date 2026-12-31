// Dedicated qualification target. No fixture entry points in lib/main.dart.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:busybooks/src/app/app_settings.dart';
import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/reading/application/reader_controller.dart';
import 'package:busybooks/src/reading/presentation/reader_screen.dart';
import 'package:busybooks/src/workspace/workspace_controller.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../prepare_engine_probe.dart' show engineFixtures;

late final Directory root, report;
final clock = Stopwatch()..start();
void record(String event, [Object? data]) {
  final line = jsonEncode({
    'ms': clock.elapsedMilliseconds,
    'event': event,
    'rss': ProcessInfo.currentRss,
    'data': data,
  });
  File('$reportPath/results.jsonl')
      .writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
  debugPrint(line);
}

String get reportPath => report.path;
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  root = Directory(
    '${(await getApplicationCacheDirectory()).path}/BusyBooks-M2',
  );
  report = Directory('${root.path}/report')..createSync(recursive: true);
  FlutterError.onError = (details) {
    record('flutterError', details.exceptionAsString());
    FlutterError.presentError(details);
  };
  try {
    final dir = Directory('${root.path}/profile')..createSync(recursive: true);
    record('launch', Platform.operatingSystemVersion);
    final store = await ReadingDataStore.open(dir.path);
    final settings = await StartupAppSettings.load(
      JsonFileLocalSettingsStore('${dir.path}/settings.json'),
      database: store,
    );
    runApp(
      ProviderScope(
        overrides: [
          startupAppSettingsProvider.overrideWithValue(settings),
          readingDataStoreProvider.overrideWithValue(store),
        ],
        child: WidgetsApp(
          color: const Color(0xffffffff),
          debugShowCheckedModeBanner: false,
          builder: (context, child) => const Probe(),
        ),
      ),
    );
  } catch (e, st) {
    record('startupError', '$e\n$st');
    rethrow;
  }
}

Future<void> pause(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

class Probe extends ConsumerStatefulWidget {
  const Probe({super.key});
  @override
  ConsumerState<Probe> createState() => _ProbeState();
}

class _ProbeState extends ConsumerState<Probe> with WidgetsBindingObserver {
  late final reader = ref.read(readerControllerProvider.notifier);
  late final workspace = ref.read(workspaceControllerProvider.notifier);
  StreamSubscription<Map<String, dynamic>>? subscription;
  String title = 'BusyBooks';
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(run());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(subscription?.cancel());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    record('lifecycle', state.name);
    if (state == AppLifecycleState.inactive && reader.snapshot.ready) {
      unawaited(reader.flush());
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(readerControllerProvider);
    return ColoredBox(
      color: const Color(0xffffffff),
      child: SafeArea(
        child: Column(
          children: [
            Text(
              '$title · ${state.error ?? state.phase}',
              style: const TextStyle(color: Color(0xff222222)),
            ),
            Expanded(
              child: NativeReaderSurface(
                bookId: state.bookId ?? '',
                active: state.bookId != null && state.error == null,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Object? get anchor => reader.snapshot.location['anchor'];
  Future<void> ready() async {
    for (int i = 0; i < 160; i++) {
      final state = reader.snapshot;
      if (state.error != null) throw StateError(state.error!);
      if (reader.interactive && anchor != null) return;
      await pause(100);
    }
    throw StateError(
      'Timeout ${reader.snapshot.phase} ${reader.snapshot.failures.keys} ${reader.viewport} ${reader.interactive}',
    );
  }

  Future<void> capture(String name) async {
    final bytes = await readerChannel.invokeMethod<Uint8List>('capture');
    await File('$reportPath/$name.png').writeAsBytes(bytes!);
    record('snapshot', [name, bytes.length]);
  }

  Future<void> checkTransport() async {
    for (final frame in [
      {'session': 'obsolete', 'action': 'next'},
      {
        'session': reader.sessionId,
        'action': 'next',
        'value': 'x' * (1024 * 1024),
      },
    ]) {
      try {
        await readerChannel.invokeMethod<void>('dispatch', jsonEncode(frame));
        throw StateError('Invalid command accepted');
      } on PlatformException catch (e) {
        if (e.code != 'reader-dispatch') rethrow;
        record(
          'rejected',
          frame.containsKey('value') ? 'oversize' : 'obsolete',
        );
      }
    }
    await reader.send('chrome', {
      'value': {'dark': false, 'padding': '😀' * 70000},
    });
    await reader.flush();
    record('multiFrame', reader.snapshot.phase);
    final reveal = await reader.coverForModal();
    await pause(200);
    if (reader.snapshot.surfaceVisible || reader.snapshot.modalFrame == null) {
      throw StateError('Modal did not cover native surface');
    }
    await reveal();
    await ready();
    record('modal', reader.snapshot.surfaceVisible);
  }

  Future<void> run() async {
    try {
      subscription = reader.events.stream.listen((event) {
        final type = event['type'] as String;
        if ([
          'location',
          'ready',
          'opened',
          'selection',
          'error',
          'diagnostic',
          'qualification',
          'navigationError',
          'bridgeError',
          'feedback',
          'pageText',
          'annotationViewport',
        ].contains(type)) {
          record(
            type,
            type == 'qualification'
                ? event
                : [
                    event['anchor'],
                    event['message'],
                    event['noText'],
                    reader.viewport.toString(),
                  ],
          );
        }
      });
      await reader.show(true);
      final plan = File('${root.path}/plan.json');
      final options = plan.existsSync()
          ? jsonDecode(plan.readAsStringSync()) as Map
          : const {};
      final names =
          (options['names'] as List?)?.cast<String>() ?? engineFixtures;
      for (final name in names) {
        if (!engineFixtures.contains(name) &&
            ![
              'long.epub',
              'long.pdf',
              'mixed-pages.pdf',
              'formats/comic-long.cbz',
              'damaged.pdf',
              'protected.epub',
              'formats/comic-corrupt.cbz',
              'formats/comic-rar4-stored.cbr',
            ].contains(name)) {
          throw ArgumentError(name);
        }
        setState(() => title = name);
        final invalid = [
          'damaged.pdf',
          'protected.epub',
          'formats/comic-corrupt.cbz',
          'formats/comic-rar4-stored.cbr',
        ].contains(name);
        record('start', name);
        try {
          final book = (await workspace.openPath('${root.path}/fixtures/$name'))
              .books
              .single;
          if (invalid) throw StateError('Invalid publication accepted');
          record('stored', book.anchor);
          if (options['switch'] == true) {
            final alternate = (await workspace.openPath(
              '${root.path}/fixtures/fixed-layout.epub',
            )).books.single;
            await workspace.openPath('${root.path}/fixtures/$name');
            final obsolete = reader.open(alternate.id);
            await pause(10);
            await reader.open(book.id);
            await obsolete;
          } else {
            await reader.open(book.id);
          }
          await ready();
          await pause(800);
          if (reader.stateBookId != book.id) {
            throw StateError('Obsolete publication');
          }
          if (options['transport'] == true) await checkTransport();
          final start = anchor;
          if (options['capture'] != false) await capture(name.split('/').last);
          if (options['hold'] == true) {
            record('hold', start);
            if (options['retry'] == true) {
              while (reader.snapshot.error == null) {
                await pause(200);
              }
              record('terminated', reader.snapshot.error);
              await reader.retry(book.id);
              await ready();
              await pause(500);
              await capture('retry');
              record('recovered', anchor);
              await reader.close();
              record('closed', name);
            }
            return;
          }
          await reader.send('next');
          await pause(500);
          await reader.flush();
          record('navigated', [start, anchor]);
          if (options['appearance'] == true) {
            final before = anchor;
            final change = switch (book.format) {
              'pdf' => {'zoom': '1.5'},
              _ when reader.appearanceRules.pageColor => {'color': 'sepia'},
              _ => {'direction': 'rtl'},
            };
            await reader.setAppearance(change);
            await pause(600);
            await reader.flush();
            final setting = change.entries.single;
            final actual = reader.appearance[setting.key];
            if (actual != setting.value) {
              throw StateError('Appearance did not retain ${setting.key}');
            }
            record('appearance', [
              before,
              anchor,
              reader.appearance['color'],
              reader.appearance['zoom'],
            ]);
            if (setting.key == 'direction') record('comicDirection', actual);
            await capture('appearance-${name.split('/').last}');
          }
          if (reader.snapshot.failures.isNotEmpty) {
            throw StateError(reader.snapshot.failures.keys.toString());
          }
          record('complete', name);
        } catch (e, st) {
          if (invalid && e is! StateError) {
            record('rejectedPublication', [
              name,
              e.runtimeType.toString(),
              e.toString(),
            ]);
          } else {
            record('exception', [name, '$e', '$st']);
          }
        }
        await reader.close();
        record('closed', name);
      }
      record('done');
    } catch (e, st) {
      record('fatal', '$e\n$st');
    }
  }
}
