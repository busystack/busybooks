import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:busybooks/src/annotations/application/annotation_drafts.dart';
import 'package:busybooks/src/annotations/presentation/annotation_popover.dart';
import 'package:busybooks/src/app/app_router.dart';
import 'package:busybooks/src/app/app_settings.dart';
import 'package:busybooks/src/app/system_accent.dart';
import 'package:busybooks/src/app/window_control_service.dart';
import 'package:busybooks/src/book_workspace/application/book_sidebar_controller.dart';
import 'package:busybooks/src/core/typography.dart';
import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/library/domain/book.dart';
import 'package:busybooks/src/platform/gtk_header_icon_service.dart';
import 'package:busybooks/src/platform/speech_service.dart';
import 'package:busybooks/src/reading/application/dictionary_service.dart';
import 'package:busybooks/src/reading/application/reader_controller.dart';
import 'package:busybooks/src/search/book_search_session.dart';
import 'package:busybooks/src/workspace/workspace_controller.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:path/path.dart' as p;

import 'forwarding_store.dart';

Future<void> waitForReader(bool Function() done) async {
  final watch = Stopwatch()..start();
  while (!done()) {
    if (watch.elapsed > const Duration(seconds: 5)) {
      fail('Expected reader transition did not complete');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

Future<void> annotationHostEvent(
  int id,
  String action, {
  String? text,
  int? inputRevision,
}) async {
  final reply = Completer<void>();
  ServicesBinding.instance.channelBuffers.push(
    annotationPopoverChannel.name,
    annotationPopoverChannel.codec.encodeMethodCall(
      MethodCall('event', {
        'id': id,
        'action': action,
        'value': text,
        'inputRevision': inputRevision,
      }),
    ),
    (_) => reply.complete(),
  );
  await reply.future;
}

class FixtureSettings implements LocalSettingsStore {
  @override
  Future<Map<String, dynamic>> load() async => {};
  @override
  Future<void> save(Map<String, dynamic> json) async {}
}

class FixtureSpeech implements SpeechService {
  final calls = <({String action, Map<String, dynamic> args})>[];
  final _events = StreamController<SpeechEvent>.broadcast();
  Object? stopError;
  Completer<List<String>>? voicesReply;
  Completer<void>? speakReply, pauseReply, stopReply;

  @override
  Stream<SpeechEvent> get events => _events.stream;

  int get current =>
      calls.lastWhere((c) => c.action == 'speak').args['utterance'] as int;

  void finish({int? utterance, SpeechEnd reason = SpeechEnd.completed}) =>
      _events.add((utterance: utterance ?? current, reason: reason));

  @override
  Future<List<SpeechVoice>> voices() async {
    calls.add((action: 'voices', args: {}));
    final names =
        await (voicesReply?.future ??
            Future.value(['Fixture Voice', 'Fixture Voice 2']));
    return [for (final name in names) (id: name, label: name)];
  }

  @override
  Future<void> speak({
    required int utterance,
    required String text,
    required String voice,
    required num speed,
  }) async {
    calls.add((
      action: 'speak',
      args: {
        'utterance': utterance,
        'text': text,
        'voice': voice,
        'speed': speed,
      },
    ));
    await speakReply?.future;
  }

  @override
  Future<void> pause() async {
    calls.add((action: 'pause', args: {}));
    await pauseReply?.future;
  }

  @override
  Future<void> resume() async {
    calls.add((action: 'resume', args: {}));
  }

  @override
  Future<void> stop() async {
    calls.add((action: 'stop', args: {}));
    if (stopError != null) throw stopError!;
    await stopReply?.future;
  }

  @override
  Future<void> dispose() => _events.close();
}

class ReaderFixture {
  ReaderFixture(this.directory, this.store, this.container);
  final Directory directory;
  final ReadingDataStore store;
  final ProviderContainer container;
  String session = '';
  Future<void> Function(Map)? onDispatch;
  Future<dynamic> Function(MethodCall)? onNativeCall;
  final calls = <MethodCall>[];
  final acceptedDispatches = <Map>[];
  final rejectedDispatches = <Map>[];
  int dispatchFailures = 0;
  bool acknowledgeFlush = true;
  bool nativeFocused = true;
  int _verification = 0;
  ReaderController get reader =>
      container.read(readerControllerProvider.notifier);
  ReaderState get state => container.read(readerControllerProvider);
  BookSidebarState get sidebar =>
      container.read(bookSidebarProvider(state.bookId!));
  BookSidebarController get sidebarController =>
      container.read(bookSidebarProvider(state.bookId!).notifier);
  BookSearchState get search => container.read(bookSearchSessionProvider);
  BookSearchController get searchController =>
      container.read(bookSearchSessionProvider.notifier);
  static Future<ReaderFixture> create(
    String fixture, {
    SpeechService? speech,
    Duration? startupTimeout,
    ReadingDataStore Function(ReadingDataStore)? wrapStore,
    bool ownedOriginal = false,
    Directory? profileDirectory,
    bool initialize = true,
    GtkHeaderIconService? headerIcons,
    WindowControlService? windowControls,
    DictionaryService? dictionary,
    LocalSettingsStore? settingsStore,
    BookSearchController Function()? searchController,
  }) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final directory =
        profileDirectory ??
        await Directory.systemTemp.createTemp('busybooks-reading-controls-');
    final store = await ReadingDataStore.open(
      p.join(directory.path, 'profile'),
    );
    final container = ProviderContainer(
      overrides: [
        busyBooksRouting,
        if (searchController != null)
          bookSearchSessionProvider.overrideWith(searchController),
        if (dictionary != null)
          dictionaryServiceProvider.overrideWithValue(dictionary),
        if (windowControls != null)
          linuxAccentPlatformProvider.overrideWithValue(false),
        if (headerIcons != null)
          gtkHeaderIconServiceProvider.overrideWithValue(headerIcons),
        if (windowControls != null)
          windowControlServiceProvider.overrideWith((ref) => windowControls),
        if (speech != null) speechServiceProvider.overrideWithValue(speech),
        if (startupTimeout != null)
          readerStartupTimeoutProvider.overrideWithValue(startupTimeout),
        readingDataStoreProvider.overrideWithValue(
          wrapStore?.call(store) ?? store,
        ),
        startupAppSettingsProvider.overrideWithValue(
          StartupAppSettings(AppSettings(), settingsStore ?? FixtureSettings()),
        ),
      ],
    );
    final test = ReaderFixture(directory, store, container);
    container.listen(readerControllerProvider.select((s) => s.panel), (
      _,
      panel,
    ) {
      if (panel != null) {
        test.lookupUpdates.add({
          'lookupTerm': panel.term,
          'lookup': panel.lookup,
        });
      }
    });

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(readerChannel, (call) async {
          test.calls.add(call);
          if (call.method == 'dispatch' &&
              utf8.encode(call.arguments as String).length > 1048576) {
            test.dispatchFailures++;
            test.rejectedDispatches.add({
              'action': jsonDecode(call.arguments as String)['action'],
              'bytes': utf8.encode(call.arguments as String).length,
            });
            throw PlatformException(
              code: 'reader-message',
              message: 'Invalid renderer message',
            );
          }
          final nativeResult = await test.onNativeCall?.call(call);
          if (call.method == 'focusChrome') test.nativeFocused = false;
          if (call.method == 'focus') test.nativeFocused = true;
          if (call.method == 'hasFocus') {
            return nativeResult ?? test.nativeFocused;
          }
          if (call.method == 'capturePopover' || call.method == 'popover') {
            return nativeResult;
          }
          if (call.method == 'capture') {
            return image.encodePng(image.Image(width: 2, height: 2));
          }
          if (call.method == 'open') {
            test.session = (call.arguments as Map)['session'] as String;
          }
          if (call.method == 'dispatch') {
            final command = jsonDecode(call.arguments as String) as Map;
            if (command['action'] == 'layoutVisibility') {
              scheduleMicrotask(
                () => test.event('layoutVisibility', {
                  'request': command['request'],
                  'revision': command['revision'],
                  'visible': command['visible'],
                }),
              );
            }
          }
          if (test.acknowledgeFlush &&
              call.method == 'dispatch' &&
              jsonDecode(call.arguments as String)['action'] == 'flush') {
            final request = jsonDecode(call.arguments as String)['request'];
            scheduleMicrotask(
              () => test.event('flushed', {'request': request}),
            );
          }
          if (call.method == 'dispatch' && test.onDispatch == null) {
            final command = jsonDecode(call.arguments as String) as Map;
            if (command['action'] == 'appearance' &&
                command['request'] != null) {
              scheduleMicrotask(
                () => test.event('appearanceResult', {
                  'request': command['request'],
                }),
              );
            }
          }
          if (call.method == 'dispatch' && test.onDispatch != null) {
            await test.onDispatch!(jsonDecode(call.arguments as String) as Map);
          }
          if (call.method == 'dispatch') {
            test.acceptedDispatches.add(
              jsonDecode(call.arguments as String) as Map,
            );
          }
          return null;
        });
    try {
      final original = ownedOriginal
          ? (await File('test/fixtures/$fixture')
                    .copy(p.join(directory.path, fixture)))
                .path
          : p.absolute('test/fixtures/$fixture');
      final book = await container
          .read(workspaceControllerProvider.notifier)
          .openPath(original);
      container.read(appRouterProvider).go('/read/${book.books.single.id}');
      container.read(bookSearchSessionProvider);
      await test.reader.open(book.books.single.id);
      if (initialize) {
        await test.event('ready');
        await test.event('opened', {
          'typography': fixture == 'reflowable.epub' || fixture == 'long.epub'
              ? TypographyCapabilities.reflowable.toJson()
              : TypographyCapabilities.none.toJson(),
        });
        await test.reader.show(true);
      }
      return test;
    } catch (_) {
      await test.dispose(deleteDirectory: profileDirectory == null);
      rethrow;
    }
  }

  Future<void> event(
    String type, [
    Map<String, dynamic> args = const {},
  ]) async {
    if (type == 'opened' &&
        (args['session'] ?? session) == reader.sessionId &&
        state.bookId != null) {
      await reader.updateViewport(
        const Rect.fromLTWH(0, 0, 900, 650),
        bookId: state.bookId!,
      );
    }
    final reply = Completer<void>();
    ServicesBinding.instance.channelBuffers.push(
      readerChannel.name,
      readerChannel.codec.encodeMethodCall(
        MethodCall(
          'event',
          jsonEncode({'type': type, 'session': session, ...args}),
        ),
      ),
      (_) => reply.complete(),
    );
    await reply.future;
  }

  // A reply alone does not mean success: native dispatch rejection comes back
  // in an error envelope. Cold-open tests must not inject opened after that.
  Future<void> checkedEvent(
    String type, [
    Map<String, dynamic> args = const {},
  ]) async {
    if (type == 'opened' &&
        (args['session'] ?? session) == reader.sessionId &&
        state.bookId != null) {
      await reader.updateViewport(
        const Rect.fromLTWH(0, 0, 900, 650),
        bookId: state.bookId!,
      );
    }
    final reply = Completer<void>();
    ServicesBinding.instance.channelBuffers.push(
      readerChannel.name,
      readerChannel.codec.encodeMethodCall(
        MethodCall(
          'event',
          jsonEncode({'type': type, 'session': session, ...args}),
        ),
      ),
      (bytes) {
        try {
          readerChannel.codec.decodeEnvelope(bytes!);
          reply.complete();
        } catch (error, trace) {
          reply.completeError(error, trace);
        }
      },
    );
    return reply.future;
  }

  Future<void> finishColdOpen() async {
    expectSync(state.ready, isFalse);
    expectSync(state.phase, 'initializing');
    Object? deliveryError;
    try {
      await checkedEvent('ready');
    } catch (error) {
      deliveryError = error;
    }
    final opens = acceptedDispatches.where(
      (m) => m['action'] == 'open' && m['session'] == session,
    );
    expectSync(
      {
        'deliveryError': deliveryError?.toString(),
        'rejectedDispatches': rejectedDispatches,
        'acceptedOpenCommands': opens.length,
      },
      {
        'deliveryError': null,
        'rejectedDispatches': [],
        'acceptedOpenCommands': 1,
      },
    );
    expectSync(
      utf8.encode(jsonEncode(opens.single)).length,
      lessThanOrEqualTo(1048576),
    );
    expectSync(state.ready, isFalse);
    expectSync(state.phase, 'opening');
    // Only a successfully delivered open command may produce this simulated
    // first-passage response. Actual native rendering is a separate gate.
    await checkedEvent('opened');
    await reader.show(true);
    expectSync(state.ready, isTrue);
    expectSync(state.phase, 'usable');
    expectSync(state.error, isNull);
    expectSync(state.failures, isEmpty);
  }

  List<Map> get dispatches => calls
      .where((c) => c.method == 'dispatch')
      .map((c) => jsonDecode(c.arguments as String) as Map)
      .toList();
  AnnotationDraftController get notes =>
      container.read(annotationDraftsProvider.notifier);
  AnnotationDraftState get drafts => container.read(annotationDraftsProvider);
  final lookupUpdates = <Map>[];
  String? editedAnnotation;
  ReaderSelectionTarget? editingTarget;
  Map get panelSnapshot => {
    'kind': 'lookup',
    'presentation': state.panel?.presentation,
    'lookupTerm': state.panel?.term,
    'lookup': state.panel?.lookup,
    'annotationId': editedAnnotation,
    'session': reader.sessionId,
    'note': editedAnnotation == null
        ? null
        : drafts.effectiveNote(
            drafts.findAnnotation(
              state.bookId!,
              editedAnnotation!,
              reader.annotations,
            )!,
          ),
  };
  Future<ReaderSelectionMenuOwner> selectionMenuOwner(
    Map<String, dynamic> passage, {
    String type = 'selection',
  }) async {
    final request = reader.events.stream.firstWhere(
      (e) => e['type'] == 'selectionMenu',
    );
    await event(type, {'settled': true, ...passage});
    final target = (await request)['target'] as ReaderSelectionTarget;
    return (await reader.controls.prepareSelectionMenu(
      target,
      dismiss: () async {},
    ))!;
  }

  Future<void> openAnnotationNote(
    ReadingAnnotation annotation, {
    Object? rect,
  }) async {
    final current = drafts.findAnnotation(
      annotation.bookId,
      annotation.id,
      reader.annotations,
    );
    if (current == null) return;
    editedAnnotation = current.id;
  }

  Future<void> openSelectionNote() async {
    await event('selection', {
      'anchor': {'page': 0, 'textOffset': 1, 'textLength': 3},
      'text': 'ABC',
      'reference': 'Page 1',
      'settled': false,
    });
    editedAnnotation = null;
    editingTarget = reader.controls.captureSelection(preserveWhitespace: true);
  }

  Future<void> action(
    String action, [
    Map<String, dynamic> args = const {},
  ]) async {
    switch (action) {
      case 'lookupRetry':
        unawaited(reader.controls.retryLookup(state.panel!));
      case 'lookupFullEntry':
        reader.controls.openLookupEntry(state.panel!);
      case 'dismiss':
        await reader.dismissReaderControls();
      case 'searchSelection':
        await reader.controls.searchSelection();
      case 'noteDraft':
      case 'highlight':
      case 'annotationNote':
        if (editedAnnotation == null) {
          final target = editingTarget;
          if (target?.passage?['anchor'] == null ||
              target!.bookId != state.bookId) {
            return;
          }
          final created = DateTime.now().microsecondsSinceEpoch;
          final annotation = ReadingAnnotation({
            'id': 'annotation-$created',
            'kind': 'annotation',
            'bookId': target.bookId,
            'annotationKind': 'highlight',
            'anchor': target.passage!['anchor'],
            'text': target.text,
            'reference': target.passage!['reference'] ?? '',
            'note': '',
            'color': 'yellow',
            'created': created,
          });
          notes.create(annotation, '');
          editedAnnotation = annotation.id;
        }
        final a = drafts.findAnnotation(
          state.bookId!,
          editedAnnotation!,
          reader.annotations,
        );
        if (a == null) return;
        notes.edit(a, args['note'] as String);
        if (action != 'noteDraft') await notes.save(a.id);
      default:
        throw StateError('Unmigrated test action: $action');
    }
  }

  Future<void> verifyNote(String id, String note) async {
    final verification = ++_verification;
    final bookId = state.bookId!;
    expectSync(
      (await store.execute(LoadAnnotations(bookId))).single.note,
      note,
    );
    expectSync(reader.annotations.single.id, id);
    expectSync(reader.annotations.single.note, note);
    final markdown = p.join(directory.path, 'notes-$verification.md');
    await store.execute(ExportMarkdown(bookId, markdown, overwrite: true));
    expectSync(await File(markdown).readAsString(), contains(note));
    final backup = p.join(directory.path, 'notes-$verification.busybooks');
    await store.execute(CreateBackup(backup, preferences: {}));
    final restored = await ReadingDataStore.open(
      p.join(directory.path, 'restored-$verification'),
    );
    try {
      await restored.execute(RestoreBackup(backup));
      final records = await restored.execute(LoadAnnotations(bookId));
      expectSync(records.single.id, id);
      expectSync(records.single.note, note);
    } finally {
      await restored.close();
    }
  }

  Future<void> dispose({bool deleteDirectory = true}) async {
    try {
      await reader.close();
    } finally {
      container.dispose();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(readerChannel, null);
      await store.close();
      if (deleteDirectory) await directory.delete(recursive: true);
    }
  }
}

class PersistenceFailure extends ForwardingStore {
  PersistenceFailure(super.inner);
  bool fail = true;
  @override
  Future<T> execute<T>(StoreRequest<T> request) {
    if (request case SaveReading(position: != null) when fail) {
      return Future.error(const FileSystemException('Injected database full'));
    }
    return super.execute(request);
  }
}
