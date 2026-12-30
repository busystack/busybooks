import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart' show AsyncCallback;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../annotations/application/annotation_drafts.dart';
import '../../app/app_settings.dart';
import '../../book_workspace/application/book_sidebar_controller.dart';
import '../../core/appearance_rules.dart';
import '../../core/typography.dart';
import '../../library/data/reading_operations.dart';
import '../../library/domain/book.dart';
import '../../platform/app_platform.dart';
import '../../workspace/workspace_controller.dart';
import '../../workspace/workspace_model.dart';
import '../domain/annotation_transfer.dart' show inlineAnnotations;
import '../domain/publication_capabilities.dart';
import '../domain/reader_bridge.dart' show validReaderContentFocusEvent;
import 'narration_controller.dart';
import 'original_file_monitor.dart';
import 'passage_navigation.dart';
import 'publication_metadata.dart';
import 'publication_search.dart';
import 'reader_annotations.dart';
import 'reader_appearance.dart';
import 'reader_controls.dart';
import 'reader_session.dart';
import 'reader_state.dart';
import 'reader_surface.dart';
import 'reader_transport.dart';
import 'reading_position_writer.dart';
import 'thumbnail_window.dart';

export 'passage_navigation.dart'
    show AnnotationOpenRequest, AnnotationOpenOutcome, ReaderJumpRequest;
export 'publication_search.dart' show PublicationSearchState, SearchPhase;
export 'reader_controls.dart';
export 'reader_state.dart';
export 'reader_transport.dart' show readerChannel;

final readerStartupTimeoutProvider = Provider<Duration>(
  (_) => const Duration(seconds: 45),
);

class ReaderController extends Notifier<ReaderState>
    implements ReaderPresentationHost, NarrationSource, SidebarReader {
  @override
  Stream<Map<String, dynamic>> get passageEvents =>
      events.stream.where((event) => event['type'] == 'passage');

  @override
  Future<void> requestPassage(int revision, {required bool advance}) =>
      send(advance ? 'advanceSpeech' : 'passage', {'request': revision});

  @override
  bool get canSpeakNext => state.canSpeakNext;

  @override
  Future<void> showSpeakingAnchor(Object? anchor) =>
      send('speaking', {'anchor': anchor});

  @override
  ReaderState get snapshot => state;
  @override
  bool get mounted => ref.mounted;
  @override
  int get openingRevision => _openRevision;
  @override
  bool get routeVisible => _routeVisible;
  @override
  final events = StreamController<Map<String, dynamic>>.broadcast();
  Timer? _startupTimer;
  late final _search = PublicationSearch(
    send: send,
    read: () => state.search,
    publish: (value) => state = state.copy(search: value),
    session: () => _session,
    canSearch: () => canSearch,
  );

  late final ReaderSurface _surface = ReaderSurface(
    this,
    menuOpen: () => controls.menuOpen,
    feedback: (error) => _operationResult(ReaderOperation.viewport, error),
    setVisible: (visible) => state = state.copy(surfaceVisible: visible),
    setFrame: (frame) =>
        state = state.copy(modalFrame: frame, clearModalFrame: frame == null),
    reconcile: (current) => _styles.reconcile(current),
    onInteractive: (id, revision) => _navigation.consume(id, revision),
    sendLayout: (args, current) =>
        _send('layoutVisibility', args, isCurrent: current),
  );
  @override
  Rect get viewport => _surface.viewport;
  Map<String, dynamic> _chrome = {};
  late final ReaderControls controls = ReaderControls(
    this,
    ref,
    setPanel: (panel) =>
        state = state.copy(panel: panel, clearPanel: panel == null),
    setSelection: (selection) => state = state.copy(
      selection: selection,
      clearSelection: selection == null,
    ),
    pendingViewport: () => _surface.pendingViewport,
    enqueue: _transport.enqueue,
    readAloud: (passage) => isIPad
        ? Future<void>.error(
            UnsupportedError('Read aloud is unavailable on iPad'),
          )
        : ref
              .read(narrationControllerProvider.notifier)
              .start(passage: passage),
    selectTextLabel: () => _labels.selectText,
  );

  @override
  Future<void> dismissReaderControls({bool restoreFocus = true}) =>
      controls.dismissReaderControls(restoreFocus: restoreFocus);
  bool ownsFocusRequest(Map<String, dynamic> event) =>
      controls.ownsFocusRequest(event);

  @override
  String? get stateBookId => state.bookId;
  @override
  String get sessionId => _session;
  @override
  int get presentationId => controls.presentation;
  int get searchRevision => _search.revision;
  @override
  bool get interactive => _surface.interactive;
  late final _navigation = PassageNavigation(
    this,
    findAnnotation: _marks.findAnnotation,
    dispatch: _send,
    emit: events.add,
  );

  AnnotationOpenRequest beginAnnotationOpen(
    ReadingAnnotation annotation, {
    required bool editing,
    required bool Function() ownsRoute,
  }) => _navigation.beginAnnotationOpen(
    annotation,
    editing: editing,
    ownsRoute: ownsRoute,
  );

  bool ownsAnnotationRecovery(AnnotationOpenRequest request) =>
      _navigation.ownsAnnotationRecovery(request);

  ReaderJumpRequest deferJump({
    required String bookId,
    required Map<String, dynamic> anchor,
    bool useCurrentOpening = false,
    bool Function()? isCurrent,
    Future<bool> Function()? validate,
    AnnotationOpenRequest? annotation,
    VoidCallback? onReleased,
  }) => _navigation.deferJump(
    bookId: bookId,
    anchor: anchor,
    useCurrentOpening: useCurrentOpening,
    isCurrent: isCurrent,
    validate: validate,
    annotation: annotation,
    onReleased: onReleased,
  );

  bool _suspended = false;
  @override
  bool get suspended => _suspended;
  // Searching is safe while the reading surface is hidden behind a temporary
  // sidebar. Navigation/focus still require visible, interactive ownership.
  bool get canSearch =>
      capabilities.textSearch &&
      state.ready &&
      state.error == null &&
      _routeVisible &&
      !_suspended;
  Future<void> setWorkspaceVisible(bool value) {
    if (!value) {
      _focusRevision++;
      controls.workspaceHidden();
    }
    return _surface.setWorkspaceVisible(value);
  }

  Future<void> invalidateViewport() => _surface.invalidateViewport();
  bool get hasCurrentViewport => _surface.hasCurrentViewport;
  void requestViewportLayout() {
    events.add({'type': 'viewportNeeded', 'session': _session});
  }

  Future<bool> updateViewport(
    Rect rect, {
    required String bookId,
    bool Function()? isCurrent,
  }) => _surface.updateViewport(rect, bookId: bookId, isCurrent: isCurrent);

  Future<void> suspend() async {
    _navigation.cancelAnnotation(AnnotationOpenOutcome.sessionChanged);
    _focusRevision++;
    _navigation.cancelJump();
    if (state.bookId == null) {
      _suspended = true;
      _routeVisible = false;
      return;
    }
    final session = _session, visible = _routeVisible;
    if (!isIPad) {
      await ref.read(narrationControllerProvider.notifier).stop();
    }
    _styles.invalidate();
    if (state.ready) await send('cancelAppearance');
    await _transport.settled;
    await dismissReaderControls();
    if (session != _session) return;
    await cancelSearch();
    // PDF navigation/layout may need a rendered frame to settle. Capture and
    // drain native input while its surface can still produce frames;
    // a suspended reader has no further user input to flush.
    await _flushRenderer();
    if (session != _session) return;
    _suspended = true;
    _routeVisible = false;
    try {
      await _surface.applyVisibility();
    } catch (_) {
      if (session == _session) {
        _suspended = false;
        _routeVisible = visible;
      }
      rethrow;
    }
    _openRevision++;
    if (_preparationOwner != null) {
      await ref.read(readingDataStoreProvider).cancelPreparation();
    }
    _startupTimer?.cancel();
    if (!state.ready) {
      _surface.invalidateLayoutVisibility();
      _session = 'suspended:${++_generation}';
      await readerChannel.invokeMethod<void>('close');
    }
    try {
      await flush();
    } catch (_) {
      /* pending positions and annotation drafts stay protected for editing */
    }
  }

  PublicationCapabilities get capabilities =>
      PublicationCapabilities.forFormat(book?.format, fixedLayout: state.fixed);
  bool get textInteraction => capabilities.textSelection;
  bool get pageNavigation => book?.pageBased == true;
  bool get canBeginRegion =>
      interactive &&
      (capabilities.comicPresentation ||
          state.regionAvailable &&
              (capabilities.pageRegions || capabilities.illustrationRegions));
  late final _marks = ReaderAnnotations(
    this,
    ref,
    canBeginRegion: () => canBeginRegion,
    onBookmarkChanged: _bookmarkChanged,
  );

  Future<void> beginRegion() => _marks.beginRegion();
  // A Flutter toolbar can retain first responder after opening a preview.
  // Forward only keys delivered to Flutter, scoped to that same preview.
  bool handleRegionKey(
    KeyEvent event, {
    required bool shift,
    required bool control,
  }) {
    final request = _marks.regionRequest;
    if (!isIPad || request == null || event is KeyUpEvent) return false;
    final key = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowDown => 'ArrowDown',
      LogicalKeyboardKey.arrowRight => 'ArrowRight',
      LogicalKeyboardKey.arrowLeft => 'ArrowLeft',
      LogicalKeyboardKey.arrowUp => 'ArrowUp',
      LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter => 'Enter',
      LogicalKeyboardKey.escape => 'Escape',
      _ => null,
    };
    if (key == null) return false;
    if (event is KeyDownEvent || key.startsWith('Arrow')) {
      unawaited(
        _send(
          'regionKey',
          {
            'request': request,
            'key': key,
            'shiftKey': shift,
            'ctrlKey': control,
          },
          isCurrent: () => _marks.regionRequest == request,
        ).catchError((Object _) {}),
      );
    }
    return true;
  }

  String get highlightColor => _marks.highlightColor;
  void _bookmarkChanged() => state = state.copy(
    bookmarkPending: _marks.pendingAt(state.bookId, state.location),
  );
  bool get bookmarkPending => state.bookmarkPending;
  bool get canBookmark => _marks.canBookmark;
  bool get bookmarked => _marks.bookmarked;

  late final _transport = ReaderTransport(session: () => _session);
  bool _cacheRecoveryAttempted = false;
  Future<void>? _flushOperation;
  final _original = OriginalFileMonitor();
  String? _sourcePath;
  int _generation = 0;
  int _openRevision = 0;
  int? _preparationOwner;
  int _preparationSerial = 0;
  Future<PreparedPublication> _preparePublication(
    String id,
    BookSource source, {
    bool force = false,
  }) async {
    final store = ref.read(readingDataStoreProvider),
        owner = ++_preparationSerial;
    if (_preparationOwner != null) await store.cancelPreparation();
    _preparationOwner = owner;
    try {
      return await store.preparePublication(id, source, force: force);
    } finally {
      if (_preparationOwner == owner) _preparationOwner = null;
    }
  }

  bool _routeVisible = false;
  final _sessionPrefix =
      '${DateTime.now().microsecondsSinceEpoch}${Random.secure().nextInt(0x100000000)}';
  String _session = 'closed';
  late final _positions = ReadingPositionWriter(
    save: (id, value) =>
        ref.read(workspaceControllerProvider.notifier).savePosition(id, value),
    onResult: (id, error) {
      if (ref.mounted && state.bookId == id) {
        _operationResult(ReaderOperation.position, error);
      }
    },
  );
  @override
  ReaderState build() {
    listenSelf((previous, next) {
      if (next.error != null) _navigation.openingFailed(next.bookId);
      if (previous?.error != next.error) {
        _surface.invalidateLayoutVisibility();
        unawaited(_surface.applyVisibility());
      }
    });
    _transport.listen(
      receive: _event,
      onShortcut: (key) {
        if (!isIPad || !interactive || controls.active || state.panel != null) {
          return;
        }
        events.add({
          'type': 'key',
          'session': _session,
          'key': key,
          'meta': true,
          'shift': key == 'r',
        });
      },
      onWarning: (error) => _operationResult(ReaderOperation.update, error),
      acknowledge: _acknowledge,
    );
    ref.onDispose(() {
      _surface.dispose();
      unawaited(controls.dismissSelectionMenu());
      unawaited(controls.dismissAppearanceMenu());
      _navigation.cancelJump();
      _navigation.cancelAnnotation(AnnotationOpenOutcome.sessionChanged);
      _search.invalidate();
      _styles.invalidate();
      _session = 'disposed:${++_generation}';
      controls.invalidatePresentation();
      _openRevision++;
      _positions.dispose();
      _thumbnails.reset();
      _startupTimer?.cancel();
      unawaited(_original.stop());
      _transport.dispose();
      unawaited(events.close());
    });
    _marks.listen();
    return const ReaderState();
  }

  @override
  Book? get book =>
      ref.read(workspaceControllerProvider).bookById(state.bookId);
  List<ReadingAnnotation> get annotations => _marks.annotations;

  Map<String, dynamic> get appearance => _styles.value;
  AppearanceRules get appearanceRules => _styles.rules;
  AppLocalizations get _labels {
    final tag =
        ref.read(appSettingsControllerProvider).data['locale'] as String? ??
        WidgetsBinding.instance.platformDispatcher.locale.languageCode;
    return lookupAppLocalizations(Locale(tag == 'de' ? 'de' : 'en'));
  }

  Future<void> retry(String id, {bool Function()? isCurrent}) async {
    if (state.bookId != id || !(isCurrent?.call() ?? true)) return;
    final closingRevision = _openRevision + 1;
    await close();
    if (!ref.mounted ||
        _openRevision != closingRevision ||
        !(isCurrent?.call() ?? true)) {
      return;
    }
    await _open(id, force: true, isCurrent: isCurrent);
  }

  Future<void> open(String id) => _open(id);

  Future<void> _open(
    String id, {
    bool force = false,
    bool cacheRecovery = false,
    bool Function()? isCurrent,
  }) async {
    if (!cacheRecovery) _cacheRecoveryAttempted = false;
    _navigation.prepareOpening(id, force: force);
    _suspended = false;
    final current = ref.read(workspaceControllerProvider).bookById(id);
    if (current == null || !(isCurrent?.call() ?? true)) {
      _navigation.cancelJump();
      return;
    }
    final revision = ++_openRevision;
    _navigation.claim(id, revision);
    _operationResult(ReaderOperation.open, null);
    bool ownedOpening() =>
        ref.mounted && revision == _openRevision && (isCurrent?.call() ?? true);
    try {
      await controls.dismissSelectionMenu();
      await controls.dismissAppearanceMenu();
      if (!ownedOpening()) return;
      await dismissReaderControls(restoreFocus: false);
      if (!ownedOpening()) return;
      // A direct reader replacement (for example a restored route) can
      // still own a live renderer. Drain it before rotating the session.
      if (state.bookId != id && state.ready) {
        await _drainRenderer(ownedOpening);
        if (!ownedOpening()) return;
      }
    } catch (error) {
      _navigation.cancelOpening(revision);
      if (!ownedOpening()) return;
      if (state.bookId == id ||
          ref.read(workspaceControllerProvider).openedBook?.id != id) {
        _operationResult(ReaderOperation.controls, error);
      } else {
        _operationResult(ReaderOperation.open, error, destination: id);
      }
      return;
    }
    if (state.bookId != id || !state.ready) {
      controls.invalidateLookup();
      if (!state.ready) _styles.invalidate();
      _surface.invalidateLayoutVisibility();
      _session = 'preparing:${++_generation}';
      controls.resetSelection();
      state = ReaderState(bookId: id, phase: 'verifying');
    }
    final openingFocusRevision = _focusRevision;
    try {
      // Revalidate the original even when reusing a live renderer after routing.
      final source = current.path.isNotEmpty
          ? current.source
          : BookSource(current.details.paths.firstOrNull ?? '');
      final descriptor = await _preparePublication(id, source, force: force);
      final path = descriptor.path;
      if (!ownedOpening()) return;
      if (state.bookId == id && state.ready && _sourcePath == path) {
        await _styles.settled;
        final value = await _styles.resolve(
          appearance,
          capabilities: typographyCapabilities,
        );
        if (!ownedOpening()) return;
        _navigation.bind(revision);
        if (_surface.canRenderAppearance) {
          await send('appearance', {'value': value});
        } else {
          _styles.deferRender();
        }
        await syncAnnotations();
        await _surface.applyVisibility();
        await _navigation.consume(id, revision);
        if (ownedOpening() &&
            _routeVisible &&
            state.ready &&
            openingFocusRevision == _focusRevision) {
          events.add(controls.publicationFocusEvent());
        }
        return;
      }
      await flush();
      if (!ownedOpening()) return;
      await _original.stop();
      if (!ownedOpening()) return;
      if (!isIPad) {
        await ref.read(narrationControllerProvider.notifier).stop();
      }
      if (!ownedOpening()) return;
      _search.invalidate();
      _revealOnLocation = false;
      _metadata.reset();

      _thumbnails.reset();
      state = state.copy(clearPanel: true);
      controls.invalidatePresentation();
      state = ReaderState(bookId: id, phase: 'initializing');
      _sourcePath = path;
      _surface.invalidateLayoutVisibility();
      _session = '$_sessionPrefix${++_generation}';
      final session = _session;
      _navigation.bind(revision);
      _transport.clearDeliveryFailure();
      await _original.watch(
        descriptor,
        bookId: id,
        isCurrent: () =>
            ref.mounted &&
            _sourcePath == path &&
            state.bookId == id &&
            _session == session,
        onChanged: () => _verifyOriginal(path, id),
      );
      if (!ownedOpening()) return;
      _startupTimer?.cancel();
      _startupTimer = Timer(ref.read(readerStartupTimeoutProvider), () {
        if (session == _session) {
          state = state.copy(
            error: _labels.readerStartupTimedOut,
            errorKind: FailureKind.readerStartupTimeout,
          );
        }
      });
      await readerChannel.invokeMethod<void>('open', {
        ...descriptor.toJson(),
        if (isIPad) ...{'id': id, 'format': current.format},
        'session': _session,
        'loadingQuery': Uri.encodeQueryComponent(_labels.loadingBook),
      });
      if (!ownedOpening()) return;
      await _surface.applyVisibility();
      if (!ownedOpening()) return;
    } catch (error) {
      _navigation.cancelOpening(revision);
      // A native initialization result can arrive after another open/close.
      // Its error belongs to the superseded surface, not the current book.
      if (!ownedOpening()) return;
      _startupTimer?.cancel();
      await _original.stop();
      if (!ownedOpening()) return;
      _sourcePath = null;
      _surface.invalidateLayoutVisibility();
      _session = 'closed:${++_generation}';
      await readerChannel.invokeMethod<void>('close');
      if (!ownedOpening()) return;
      state = ReaderState(
        bookId: id,
        error: error.toString(),
        errorKind: FailureKind.classify(error),
      );
    }
  }

  void _armOpeningWatchdog() {
    _startupTimer?.cancel();
    final session = _session;
    // Publication opening has its own bounded budget after module initialization.
    // Larger originals get additional time without an unbounded activity reset.
    final duration = ref.read(readerStartupTimeoutProvider) * 3;
    _startupTimer = Timer(duration, () {
      if (session == _session && !_suspended && !state.ready) {
        state = state.copy(
          error: _labels.readerStartupTimedOut,
          errorKind: FailureKind.readerStartupTimeout,
          phase: 'failed',
        );
      }
    });
  }

  Future<void> _verifyOriginal(String path, String id) async {
    if (_sourcePath != path || state.bookId != id) return;
    final revision = _openRevision;
    try {
      final descriptor = await _preparePublication(id, BookSource(path));
      bool current() =>
          ref.mounted &&
          revision == _openRevision &&
          _sourcePath == path &&
          state.bookId == id;
      if (descriptor.document != null && current()) {
        await _original.stop();
        if (current()) {
          await _original.watch(
            descriptor,
            bookId: id,
            isCurrent: current,
            onChanged: () => _verifyOriginal(path, id),
          );
        }
      }
    } catch (error) {
      if (revision != _openRevision) return;
      Object issue = error;
      try {
        await flush();
      } catch (saveError) {
        issue = '$error\n$saveError';
      }
      if (revision != _openRevision) return;
      _styles.invalidate();
      _surface.invalidateLayoutVisibility();
      _session = 'closed:${++_generation}';
      await _original.stop();
      if (revision != _openRevision) return;
      await readerChannel.invokeMethod<void>('close');
      if (revision != _openRevision) return;
      state = state.copy(
        ready: false,
        clearSelection: true,
        error: issue.toString(),
        errorKind: FailureKind.classify(error),
      );
    }
  }

  bool _revealOnLocation = false;
  late final _metadata = PublicationMetadataHandler(
    coverFromData: (data) =>
        ref.read(readingDataStoreProvider).coverFromData(data),
    persist: (id, edit) =>
        ref.read(workspaceControllerProvider.notifier).updateBook(id, edit),
  );

  bool _acknowledge(Map<String, dynamic> msg) {
    if (msg['type'] == 'layoutVisibility') {
      _surface.acknowledge(msg);
      return true;
    }
    if (msg['type'] == 'appearanceResult') {
      _styles.acknowledge(msg);
      return true;
    }
    if (msg['type'] == 'annotationResult') {
      _navigation.acceptGeometry(msg);
      return true;
    }

    return false;
  }

  Future<bool> _openPublication() async {
    final session = _session;
    if (_suspended || state.phase != 'initializing' || state.error != null) {
      return false;
    }
    state = state.copy(phase: 'opening');
    _armOpeningWatchdog();
    final labels = _labels;
    final publication = book;
    if (publication == null) return false;
    final initialAppearance = await _styles.resolve(appearance);
    if (session != _session || _suspended) return false;
    final rendererAnnotations = _marks.rendererAnnotations;
    final inline = inlineAnnotations(rendererAnnotations);
    if (!inline && !await _marks.sendSnapshot(rendererAnnotations)) {
      return false;
    }
    if (session != _session || _suspended) return false;
    await send('open', {
      'format': publication.format,
      'title': publication.title,
      'generateCover': publication.cover == null,
      'labels': {
        'printPage': labels.printPage,
        'page': labels.page,
        'invalidPage': labels.invalidPage,
        'navigationInterrupted': labels.navigationInterrupted,
        'footnote': labels.footnote,
        'loadingBook': labels.loadingBook,
        'region': labels.region,
        'note': labels.note,
        'bookmark': labels.bookmark,
        'highlight': labels.highlight,
        'regionInstructions': isIPad
            ? labels.touchRegionInstructions
            : labels.regionInstructions,
        if (isIPad) ...{
          'confirmRegion': labels.save,
          'cancelRegion': labels.cancel,
        },
      },
      'anchor': publication.anchor,
      'appearance': initialAppearance,
      'chrome': _chrome,
      if (inline) 'annotations': rendererAnnotations,
    });

    return true;
  }

  Future<Map<String, dynamic>?> _publicationOpened(
    Map<String, dynamic> event,
  ) async {
    if (_suspended || state.phase != 'opening' || state.error != null) {
      return null;
    }
    _startupTimer?.cancel();
    state = state.copy(
      ready: true,
      phase: 'usable',
      typography: event.containsKey('typography')
          ? TypographyCapabilities.fromJson(event['typography'])
          : state.typography,
    );
    event = {
      ...event,
      'focusRevision': _focusRevision,
      'presentation': controls.presentation,
    };
    final openedBook = state.bookId!,
        openedRevision = _openRevision,
        openedSession = _session;
    await _navigation.consume(openedBook, openedRevision);
    if (!ref.mounted ||
        state.bookId != openedBook ||
        _openRevision != openedRevision ||
        _session != openedSession) {
      return null;
    }
    await ref
        .read(workspaceControllerProvider.notifier)
        .markReading(openedBook);

    return event;
  }

  void _recordLocation(Map<String, dynamic> event) {
    final anchor = event['anchor'];
    if (anchor is! Map) return;
    _transport.clearDeliveryFailure();
    _operationResult(ReaderOperation.delivery, null);
    state = state.copy(
      location: event,
      bookmarkPending: _marks.pendingAt(state.bookId, event),
    );
    final id = state.bookId;
    if (id == null) return;
    if (_revealOnLocation) {
      _revealOnLocation = false;
      ref.read(bookSidebarProvider(id).notifier).reveal();
    }
    _positions.record(
      id,
      ReadingPosition(
        anchor: anchor,
        progress: (event['progress'] as num? ?? 0).toDouble(),
        reference: event['reference'] as String?,
      ),
    );
  }

  Future<Map<String, dynamic>?> _updateMetadata(
    Map<String, dynamic> event,
  ) async {
    final accepted = await _metadata.receive(
      event,
      book: book,
      read: () => state,
      publish: (value) => state = value,
      isCurrent: () => ref.mounted && event['session'] == _session,
    );
    if (accepted == null || !ref.mounted || event['session'] != _session) {
      return null;
    }
    if (state.bookId != null) {
      ref
          .read(bookSidebarProvider(state.bookId!).notifier)
          .publication(
            outline: state.outline,
            status: state.outlineStatus,
            pages: state.pages,
            labels: state.labels,
          );
    }

    return accepted;
  }

  bool _recoveringFromError(Map<String, dynamic> event) {
    _search.invalidate();
    if (event['cacheFailure'] == true &&
        book?.format != 'pdf' &&
        !_cacheRecoveryAttempted) {
      _cacheRecoveryAttempted = true;
      _startupTimer?.cancel();
      state = state.copy(ready: false, phase: 'recovering');
      final session = _session, id = state.bookId!, revision = _openRevision;
      // Run after this event settles; close drains the inbound event tail.
      Timer(Duration.zero, () async {
        if (_session != session || _openRevision != revision) return;
        try {
          await close();
          await _open(id, force: true, cacheRecovery: true);
        } catch (error) {
          if (ref.mounted && state.bookId == id && session == _session) {
            state = state.copy(
              error: error.toString(),
              errorKind: FailureKind.classify(error),
            );
          }
        }
      });
      return true;
    }
    _styles.invalidate();
    _startupTimer?.cancel();
    debugPrint('BusyBooks reader error: ${event['message']}');
    state = state.copy(
      ready: false,
      error: event['message']?.toString() ?? 'Renderer failed',
      errorKind: FailureKind.unexpected,
    );

    return false;
  }

  Future<void> _event(Map<String, dynamic> event) async {
    if (event['session'] != _session) return;
    if (PublicationSearch.handles(event['type'])) {
      if (_search.accept(event)) events.add(event);
      return;
    }
    switch (event['type']) {
      case 'contentFocus':
        if (!validReaderContentFocusEvent(event) ||
            !await _acceptNativeContentFocus()) {
          return;
        }
        event = {...event, 'focusRevision': _focusRevision};
      case 'key':
        if (!await _acceptNativeContentFocus()) return;
      case 'focusChrome':
        if (!await _acceptNativeContentFocus()) return;
        event = {...event, 'focusRevision': _focusRevision};
      case 'ready':
        if (!await _openPublication()) return;
      case 'opened':
        final opened = await _publicationOpened(event);
        if (opened == null) return;
        event = opened;
      case 'location':
        if (_suspended || state.error != null) return;
        _recordLocation(event);
      case 'navigationJump':
        if (!isIPad) {
          await ref.read(narrationControllerProvider.notifier).stop();
        }
      case 'navigation':
        state = state.copy(navigation: ReaderNavigation.fromEvent(event));
      case 'pageText':
        if ((state.location['anchor'] as Map?)?['page'] == event['page']) {
          state = state.copy(
            location: {
              ...state.location,
              'text': event['text'],
              'noText': event['noText'],
            },
          );
        }
      case 'annotation':
        if (!_navigation.acceptTap(
          event,
          annotations,
          (item, rect) =>
              controls.requestSelectionMenu(annotation: item, rect: rect),
        )) {
          return;
        }
      case 'annotationGeometry':
        if (!_navigation.updateGeometry(event)) return;
      case 'regionAvailability':
        if (event['available'] is bool) {
          state = state.copy(regionAvailable: event['available'] as bool);
        }
      case 'regionDismissed':
        _marks.dismissRegion(event['request']);
        return;
      case 'regionSelected':
        if (!await _marks.acceptRegion(event)) return;
      case 'selection':
        await controls.receiveSelection(event);
      case 'metadata':
        final metadata = await _updateMetadata(event);
        if (metadata == null) return;
        event = metadata;
      case 'thumbnailError':
      case 'thumbnail':
        if (!_thumbnails.accept(event)) return;
      case 'navigationError':
        _revealOnLocation = false;
        events.add({
          'type': 'feedback',
          'message': _labels.navigationInterrupted,
        });
      case 'bridgeError':
        final error = StateError(
          event['message']?.toString() ?? 'Reader bridge delivery failed',
        );
        _transport.deliveryFailed(error);
        _operationResult(ReaderOperation.delivery, error);
      case 'flushed':
        _transport.flushed(event['request']);
      case 'diagnostic':
        debugPrint(
          'BusyBooks reader diagnostic [${state.bookId}/$_session/${event['stage']}]: ${event['message']}',
        );
      case 'error':
        if (_recoveringFromError(event)) return;
    }
    if (ref.mounted && event['session'] == _session) events.add(event);
  }

  @override
  Future<void> send(String action, [Map<String, dynamic> args = const {}]) =>
      _send(action, args);

  @override
  Future<void> focusPublication({required bool Function() isCurrent}) {
    final revision = _focusRevision, presentation = controls.presentation;
    final id = state.bookId;
    return _send(
      'focus',
      const {},
      isCurrent: () =>
          revision == _focusRevision &&
          presentation == controls.presentation &&
          state.bookId == id &&
          !controls.active &&
          isCurrent(),
    );
  }

  Future<void> _send(
    String action,
    Map<String, dynamic> args, {
    bool Function()? isCurrent,
    Future<bool> Function()? validateNavigation,
  }) async {
    final session = _session;
    bool current() =>
        ref.mounted && session == _session && (isCurrent?.call() ?? true);
    final navigation = const {
      'goto',
      'back',
      'forward',
      'next',
      'previous',
    }.contains(action);
    if ((navigation || action == 'focus') && !interactive) return;
    if (action == 'search' && !canSearch) return;
    if (!isIPad && navigation && ref.read(narrationControllerProvider).active) {
      await ref.read(narrationControllerProvider.notifier).stop();
    }
    if (!current()) return;
    if (action == 'focus') {
      if (!_routeVisible || !state.ready || controls.menuOpen) {
        return;
      }
      await readerChannel.invokeMethod<void>('focus', {'session': session});
      if (!current()) return;
    }
    await _transport.dispatch(
      action,
      args,
      current: current,
      validate: validateNavigation,
      beforeDispatch: navigation
          ? () {
              _navigation.cancelAnnotation(AnnotationOpenOutcome.superseded);
              _revealOnLocation = true;
            }
          : null,
    );
  }

  Future<AsyncCallback> coverForModal() => _surface.coverForModal();

  // Route visibility survives a native close/open on a retained reader route.
  // Page navigation owns this intent; modal coverage has separate leases.
  Future<void> show(bool value) async {
    _routeVisible = value;
    if (!value) {
      await controls.routeHidden();
      _focusRevision++;
      _styles.hide();
      if (state.ready) await send('cancelAppearance');
    }
    if (value && book?.format != 'pdf') {
      final session = _session, id = state.bookId;
      bool current() =>
          ref.mounted &&
          session == _session &&
          id == state.bookId &&
          _routeVisible &&
          !_suspended &&
          state.ready;
      if (!await _styles.reconcile(current)) return;
    }
    if (!value) requestThumbnailWindow(const []);
    if (value) requestViewportLayout();
    return _surface.applyVisibility();
  }

  Future<void> reloadOutline({String? bookId}) async {
    if ((bookId != null && bookId != state.bookId) || !state.ready) return;
    final session = _session;
    state = state.copy(outlineStatus: 'loading');
    try {
      await send('outline');
    } catch (error) {
      if (session == _session) state = state.copy(outlineStatus: 'error');
    }
  }

  @override
  Future<void> focusChrome() async {
    _focusRevision++;
    if (state.bookId == null || state.panel != null || controls.menuOpen) {
      return;
    }
    await readerChannel.invokeMethod<void>('focusChrome', {
      'session': _session,
    });
  }

  Future<bool> _dismissForSidebar() async {
    _focusRevision++;
    final session = _session;
    try {
      await dismissReaderControls(restoreFocus: false);
      if (session != _session) return false;
      await focusChrome();
      return session == _session;
    } catch (error) {
      if (session == _session) {
        _operationResult(ReaderOperation.controls, error);
      }
      return false;
    }
  }

  @override
  Future<bool> prepareChromeChange() => _dismissForSidebar();

  int _focusRevision = 0;
  @override
  int get focusRevision => _focusRevision;

  bool ownsContentFocus(Map<String, dynamic> event) =>
      ref.mounted &&
      event['session'] == _session &&
      event['focusRevision'] == _focusRevision &&
      interactive &&
      !controls.active;

  /// Null means ownership could not be established; it is never permission to
  /// reclaim focus. Both native hosts validate the captured renderer session.
  @override
  Future<bool?> nativeContentHasFocus() async {
    final session = _session;
    try {
      final focused = await readerChannel.invokeMethod<bool>('hasFocus', {
        'session': session,
      });
      return ref.mounted && session == _session ? focused : null;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<bool> _acceptNativeContentFocus() async {
    if (state.panel != null && interactive) {
      final session = _session, revision = _focusRevision;
      final focused = await nativeContentHasFocus();
      if (focused == true &&
          ref.mounted &&
          session == _session &&
          revision == _focusRevision) {
        await dismissReaderControls(restoreFocus: false);
      }
    }

    if (!interactive || controls.active || state.bookId == null) {
      return false;
    }
    final session = _session, revision = _focusRevision, id = state.bookId!;
    bool current() =>
        ref.mounted &&
        session == _session &&
        id == state.bookId &&
        revision == _focusRevision &&
        interactive &&
        !controls.active;
    final focused = await nativeContentHasFocus();
    if (focused != true || !current()) return false;
    return true;
  }

  Future<void> navigateFromSidebar(
    Map<String, dynamic> anchor, {
    required String bookId,
    Future<bool> Function()? validateNavigation,
    AnnotationOpenRequest? annotation,
  }) async {
    if (annotation == null) {
      _navigation.cancelAnnotation(AnnotationOpenOutcome.superseded);
    }
    if (state.bookId != bookId || !interactive) return;
    final session = _session;
    if (!await _dismissForSidebar() || !ref.mounted) return;
    if (!isIPad && ref.read(narrationControllerProvider).active) {
      await ref.read(narrationControllerProvider.notifier).stop();
    }
    if (session != _session || state.bookId != bookId) return;
    if (validateNavigation != null && !await validateNavigation()) return;
    if (!ref.mounted ||
        session != _session ||
        state.bookId != bookId ||
        !interactive) {
      return;
    }
    bool current() =>
        ref.mounted &&
        session == _session &&
        state.bookId == bookId &&
        interactive;
    if (annotation != null) {
      await _navigation.activateAnnotation(
        annotation,
        isCurrent: current,
        validateNavigation: validateNavigation,
      );
    } else {
      await _send(
        'goto',
        {'anchor': anchor},
        isCurrent: current,
        validateNavigation: validateNavigation,
      );
    }
  }

  void search(String query, {int offset = 0, int limit = 200}) =>
      _search.start(query, offset: offset, limit: limit);
  Future<bool> waitForSearch() => _search.wait();
  Future<bool> loadSearchWindow(int absoluteIndex) =>
      _search.loadWindow(absoluteIndex);
  Future<void> cancelSearch() =>
      _search.cancel(ready: ref.mounted && state.ready);

  Future<void> selectMatch(int index) async {
    if (!interactive || index < 0 || index >= state.matches.length) return;
    final session = _session, revision = _search.revision;
    final match = state.matches[index];
    if (!await _dismissForSidebar() || !ref.mounted) return;
    if (!isIPad && ref.read(narrationControllerProvider).active) {
      await ref.read(narrationControllerProvider.notifier).stop();
    }
    if (!ref.mounted ||
        !interactive ||
        session != _session ||
        revision != _search.revision ||
        index >= state.matches.length ||
        !identical(match, state.matches[index])) {
      return;
    }
    state = state.copy(search: state.search.copy(current: index));
    await send('goto', {'anchor': match['anchor']});
  }

  late final _thumbnails = ThumbnailWindow(
    send: send,
    read: () => state.previews,
    publish: (value) => state = state.copy(previews: value),
    failure: () => _labels.thumbnailFailed,
  );

  @override
  void requestThumbnailWindow(Iterable<int> pages) => _thumbnails.request(
    pages,
    count: state.pages,
    enabled: state.ready && pageNavigation,
    interactive: interactive,
  );

  void retryThumbnail(int page, {String? bookId}) {
    if (bookId == null || bookId == state.bookId) _thumbnails.retry(page);
  }

  Future<void> configureChrome(Map<String, dynamic> value) async {
    final session = _session;
    if (jsonEncode(value) == jsonEncode(_chrome)) return;
    _chrome = value;
    await readerChannel.invokeMethod<void>('surface', value);
    if (state.ready) {
      await send('chrome', {'value': value});
      await _styles.settled;
      if (session != _session || !state.ready) return;
      if (!_surface.canRenderAppearance) {
        _styles.deferRender();
        return;
      }
      final effective = await _styles.resolve(
        appearance,
        capabilities: typographyCapabilities,
      );
      if (session != _session || !state.ready) return;
      if (!_surface.canRenderAppearance) {
        _styles.deferRender();
        return;
      }
      await send('appearance', {'value': effective});
    }
  }

  bool get currentPageHasNoText =>
      book?.format == 'pdf' && state.location['noText'] == true;

  bool ownsAnnotationActivation(String session, int activation) =>
      _navigation.ownsAnnotationActivation(session, activation);

  void recoverAnnotation(
    ReadingAnnotation annotation,
    Rect anchor,
    Rect area, {
    bool editing = false,
  }) {
    if (annotation.bookId != state.bookId ||
        !anchor.isFinite ||
        !area.isFinite ||
        !anchor.overlaps(area)) {
      return;
    }
    events.add({
      'type': 'annotationRecovery',
      'session': _session,
      'annotation': annotation,
      'rect': anchor,
      'area': area,
      'editing': editing,
    });
  }

  Future<void> flush() {
    if (_flushOperation != null) return _flushOperation!;
    final operation = _flush();
    _flushOperation = operation.whenComplete(() => _flushOperation = null);
    return _flushOperation!;
  }

  Future<void> _flushRenderer() async {
    final session = _session;
    await _styles.settled;
    if (!ref.mounted || session != _session || !state.ready || _suspended) {
      return;
    }
    const operation = ReaderOperation.delivery;
    final previous = state.failures[operation];
    bool current() =>
        ref.mounted &&
        session == _session &&
        identical(previous, state.failures[operation]);
    try {
      await _transport.flush((request) => send('flush', {'request': request}));
    } catch (error) {
      if (current()) _operationResult(operation, error);
      rethrow;
    }
    if (current()) _operationResult(operation, null);
  }

  Future<void> _flush() async {
    await _flushRenderer();
    await _positions.flush();
    await ref.read(workspaceControllerProvider.notifier).flush();
  }

  Future<void> _drainRenderer(bool Function() isCurrent) async {
    _styles.invalidate();
    if (state.ready) await send('cancelAppearance');
    if (!isCurrent()) return;
    await flush();
    if (!isCurrent()) return;
    await _transport.settled;
  }

  Future<void> close({AnnotationOpenRequest? incomingAnnotation}) async {
    _navigation.cancelAnnotation(
      AnnotationOpenOutcome.sessionChanged,
      except: incomingAnnotation,
    );
    await controls.dismissSelectionMenu();
    await controls.dismissAppearanceMenu();
    _focusRevision++;
    _navigation.cancelJump();
    final revision = ++_openRevision;
    final session = _session;
    bool ownsClosing() =>
        ref.mounted && revision == _openRevision && session == _session;
    if (_preparationOwner != null) {
      await ref.read(readingDataStoreProvider).cancelPreparation();
      if (!ownsClosing()) return;
    }
    requestThumbnailWindow(const []);
    _startupTimer?.cancel();
    if (!isIPad) {
      await ref.read(narrationControllerProvider.notifier).stop();
    }
    if (!ownsClosing()) return;
    try {
      await _drainRenderer(ownsClosing);
      if (!ownsClosing()) return;
      await ref.read(annotationDraftsProvider.notifier).flush();
      if (!ownsClosing()) return;
      await _positions.flush();
      if (!ownsClosing()) return;
      await readerChannel.invokeMethod<void>('visible', false);
      if (!ownsClosing()) return;
      await _transport.settled;
      if (!ownsClosing()) return;
      // Keep the live session and file watcher until the host accepts close.
      // A rejected close still needs this session to reveal the source again.
      await readerChannel.invokeMethod<void>('close');
    } catch (error) {
      if (!ownsClosing()) return;
      await _surface.applyVisibility();
      rethrow;
    }
    if (!ownsClosing()) return;
    _session = 'closed:${++_generation}';
    _search.invalidate();
    _metadata.reset();
    _sourcePath = null;
    controls.invalidatePresentation();
    _surface.invalidateLayoutVisibility();
    state = const ReaderState();
    await _original.stop();
  }

  late final _styles = ReaderAppearance(
    this,
    ref,
    dark: () => _chrome['dark'] == true,
    canRender: () => _surface.canRenderAppearance,
    failure: () => _labels.fontApplyFailed,
    onResult: _operationResult,
  );

  void _operationResult(
    ReaderOperation operation,
    Object? error, {
    AppearanceChange? change,
    String? destination,
  }) {
    if (!ref.mounted ||
        state.bookId == null && operation != ReaderOperation.open) {
      return;
    }
    if (error == null && !state.failures.containsKey(operation)) return;
    final failures = Map.of(state.failures);
    if (error == null) {
      failures.remove(operation);
    } else {
      failures[operation] = ReaderFailure(
        operation,
        FailureKind.classify(error),
        _session,
        change: change,
        destination: destination,
      );
    }
    state = state.copy(failures: failures);
  }

  final _recovering = <ReaderFailure>{};

  /// Delayed banner actions cannot apply an old choice to a different book or
  /// supersede an edit that failed more recently.
  Future<void> recover(ReaderFailure failure) async {
    final operation = failure.operation;
    bool owns() =>
        ref.mounted &&
        _session == failure.session &&
        identical(state.failures[operation], failure);
    if (!owns() || !_recovering.add(failure)) return;
    try {
      switch (operation) {
        case ReaderOperation.open:
          final target = failure.destination!;
          bool stillActive() =>
              ref.mounted &&
              ref.read(workspaceControllerProvider).openedBook?.id == target;
          if (stillActive()) await _open(target, isCurrent: stillActive);
        case ReaderOperation.position:
          await _positions.flush();
        case ReaderOperation.appearance:
        case ReaderOperation.defaults:
          await _styles.retry(failure);
        case ReaderOperation.reconcile:
          if (_routeVisible) await show(true);
        case ReaderOperation.delivery:
          await _flushRenderer();
        case ReaderOperation.viewport:
          requestViewportLayout();
        case ReaderOperation.controls:
        case ReaderOperation.update:
          _operationResult(operation, null);
      }
    } catch (error) {
      if (owns()) {
        _operationResult(
          operation,
          error,
          change: failure.change,
          destination: failure.destination,
        );
      }
    } finally {
      _recovering.remove(failure);
    }
  }

  TypographyCapabilities get typographyCapabilities =>
      appearanceRules.typography;
  Future<void> setAppearance(
    Map<String, dynamic> changes, {
    bool defaults = false,
  }) => _styles.setAppearance(changes, defaults: defaults);
  Future<void> resetAppearance() => _styles.resetAppearance();

  Future<void> toggleBookmark({
    Future<bool> Function()? confirmRemoval,
    String note = '',
  }) => _marks.toggleBookmark(confirmRemoval: confirmRemoval, note: note);

  Future<void> highlight({
    String? color,
    String note = '',
    Map<String, dynamic>? passage,
  }) => _marks.highlight(color: color, note: note, passage: passage);

  Future<void> syncAnnotations() => _marks.syncAnnotations();
}

// Bind the two consumers to narrow reader interfaces, including when the
// reader is overridden in a separate ProviderScope.
ReaderController _reader(Ref ref) =>
    ref.read(readerControllerProvider.notifier);

final narrationControllerProvider =
    NotifierProvider<NarrationController, NarrationState>(
      () => NarrationController(_reader),
    );

final bookSidebarProvider = NotifierProvider.autoDispose
    .family<BookSidebarController, BookSidebarState, String>(
      (id) => BookSidebarController(id, reader: _reader),
    );

final readerControllerProvider =
    NotifierProvider<ReaderController, ReaderState>(ReaderController.new);
