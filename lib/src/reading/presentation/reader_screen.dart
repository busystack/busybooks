import 'package:yaru/yaru.dart';

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show Factory;
import 'package:flutter/gestures.dart'
    show EagerGestureRecognizer, OneSequenceGestureRecognizer;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/busybooks_design.dart';
import '../../platform/app_platform.dart';
import '../../app/busybooks_glyphs.dart';
import '../../app/busybooks_toast.dart';
import '../../app/command_focus.dart';
import '../../app/failure_messages.dart';
import '../../app/localization.dart';
import '../../app/product_actions.dart';
import '../../annotations/application/annotation_drafts.dart';
import '../../annotations/presentation/annotation_popover.dart';
import '../../library/domain/book.dart';
import '../../book_workspace/presentation/book_navigation.dart';
import '../../search/book_search_session.dart';
import '../../workspace/workspace_controller.dart';
import '../../workspace/workspace_model.dart';
import '../application/reader_controller.dart';
import 'selection_menu.dart';
import 'appearance_panel.dart';
import '../../app/command_registry.dart';
import '../../app/shortcut_binding.dart';
import '../../app/busybooks_search_field.dart';
import 'reader_panel.dart';
import 'speech_menu.dart';

class ReadingContent extends ConsumerStatefulWidget {
  const ReadingContent({
    super.key,
    required this.id,
    required this.active,
    required this.visible,
    this.focusOnOpen = true,
    this.focusRequest = 0,
  });
  final String id;
  final bool active, visible;
  final bool focusOnOpen;
  final int focusRequest;
  @override
  ConsumerState<ReadingContent> createState() => _ReadingContentState();
}

class _ReadingContentState extends ConsumerState<ReadingContent> {
  late final ReaderController _reader;
  late final AnnotationPopoverPresentation _annotationPopover;
  final _surface = GlobalKey<_NativeReaderSurfaceState>();
  StreamSubscription<Map<String, dynamic>>? _events;
  @override
  void initState() {
    super.initState();
    _reader = ref.read(readerControllerProvider.notifier);
    _annotationPopover = AnnotationPopoverPresentation(ref, _reader, context)
      ..attach();
    if (widget.active) {
      Future.microtask(() async {
        if (isIPad && mounted && widget.active) await _reader.show(true);
        if (mounted && widget.active) unawaited(_reader.open(widget.id));
      });
    }
    _events = _reader.events.stream.listen((event) {
      if (!mounted ||
          event['session'] != null && event['session'] != _reader.sessionId) {
        return;
      }
      if (isIPad &&
          widget.active &&
          widget.visible &&
          ModalRoute.of(context)?.isCurrent == true) {
        // The controller forwards this event only after validating the
        // request, anchor and session and awaiting the annotation write.
        if (event['type'] == 'regionSelected' &&
            event['session'] == _reader.sessionId) {
          final session = _reader.sessionId;
          final l = context.l10n;
          BusyBooksToastOverlay.show(
            context,
            message: l.regionSaved,
            actionLabel: l.annotations,
            onAction: () {
              if (!mounted ||
                  _reader.sessionId != session ||
                  _reader.stateBookId != widget.id ||
                  ModalRoute.of(context)?.isCurrent != true) {
                return;
              }
              BusyBooksCommandRegistryScope.read(context)
                  ?.execute(BusyBooksCommandIds.annotations);
            },
          );
        }
        if (event['type'] == 'key' && !busyBooksTextInputComposing()) {
          final focus = FocusManager.instance.primaryFocus;
          if (event['meta'] == true &&
              (focus is BusyBooksSearchFocusNode ||
                  focus?.context?.widget is EditableText ||
                  focus?.context?.findAncestorWidgetOfExactType<TextField>() !=
                      null)) {
            return;
          }
          if (event['key'] == 'Escape' && event['isComposing'] != true) {
            if (ref.read(bookSearchSessionProvider).active) {
              ref.read(bookSearchSessionProvider.notifier).close();
            } else if (_reader.stateBookId == widget.id &&
                ref.read(bookSidebarProvider(widget.id)).temporaryOpen) {
              unawaited(
                ref
                    .read(bookSidebarProvider(widget.id).notifier)
                    .setOpen(false, temporary: true),
              );
            } else if (ref.read(readerControllerProvider).selection != null) {
              unawaited(_reader.send('clearSelection'));
            }
            return;
          }
          final binding = BusyBooksKeyBinding.fromNativeEvent(event);
          final registry = BusyBooksCommandRegistryScope.read(context);
          if (binding != null && registry != null) {
            final command = registry.commandForNativeBinding(
              binding,
              repeat: event['repeat'] == true,
            );
            if (command != null) unawaited(registry.execute(command.id));
          }
        }
        if (event['type'] == 'readingSettings' &&
            event['bookId'] == widget.id) {
          _showSettings();
        }
      }
      if (event['session'] == _reader.sessionId) {
        if (event['type'] == 'annotationSurfaceHidden') {
          _annotationPopover.surfaceHidden(modal: event['modal'] == true);
        } else if (event['type'] == 'annotationViewport') {
          unawaited(_annotationPopover.updateViewport());
        }
      }
      if (!mounted ||
          (!widget.visible && event['type'] != 'annotationRecovery')) {
        return;
      }
      if (event['type'] == 'annotationRecovery' &&
          event['session'] == _reader.sessionId) {
        unawaited(
          runAppAction(
            context,
            () => _annotationPopover.show(
              event['annotation'] as ReadingAnnotation,
              event['rect'] as Rect,
              null,
              readerBounds: event['area'] as Rect,
              editing: event['editing'] == true,
            ),
          ),
        );
      }
      if (event['type'] == 'feedback') {
        BusyBooksToastOverlay.show(
          context,
          message: event['message'] as String,
        );
      }
      if (event['type'] == 'annotationPopover' &&
          widget.active &&
          event['session'] == _reader.sessionId) {
        unawaited(
          runAppAction(context, () async {
            final annotation = event['annotation'] as ReadingAnnotation;
            if (!await _annotationPopover.show(
                  annotation,
                  event['rect'] as Rect,
                  event['activation'] as int,
                  editing: event['editing'] == true,
                ) &&
                mounted &&
                widget.visible &&
                _reader.ownsAnnotationActivation(
                  event['session'] as String,
                  event['activation'] as int,
                )) {
              _reader.controls.requestSelectionMenu(
                annotation: annotation,
                rect: event['sourceRect'],
              );
            }
          }),
        );
      }
      if (event['type'] == 'annotationPopoverGeometry') {
        unawaited(_annotationPopover.move(event));
      }
      if (event['type'] == 'selectionMenu') {
        final target = event['target'] as ReaderSelectionTarget;
        unawaited(
          runAppAction(
            context,
            () => showReadingSelectionMenu(
              context,
              _reader,
              target,
              isCurrent: () =>
                  mounted &&
                  widget.active &&
                  widget.visible &&
                  widget.id == target.bookId &&
                  ModalRoute.of(context)?.isCurrent != false,
            ),
          ),
        );
      }
      if (event['type'] == 'external') {
        unawaited(externalLink(context, event['url'] as String));
      }
      if (event['type'] == 'lookup') {
        unawaited(
          runAppAction(
            context,
            () => dictionary(
              context,
              ref,
              target: event['target'] as ReaderSelectionTarget,
            ),
          ),
        );
      }
      if (event['type'] == 'dictionaryEntry') {
        unawaited(
          runAppAction(
            context,
            () => openDictionaryEntry(event['url'] as String),
          ),
        );
      }
      if (event['type'] == 'opened' || event['type'] == 'focusBook') {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              widget.active &&
              widget.visible &&
              ref.read(readerControllerProvider).ready &&
              ref.read(readerControllerProvider).bookId == widget.id &&
              ModalRoute.of(context)?.isCurrent == true &&
              _reader.ownsFocusRequest(event) &&
              (event['restorePublicationFocus'] == true ||
                  widget.focusOnOpen &&
                      !ref.read(bookSearchSessionProvider).active)) {
            _surface.currentState?.focusBook();
          }
        });
        if (event['restorePublicationFocus'] == true) {
          WidgetsBinding.instance.scheduleFrame();
        }
      }
      if (event['type'] == 'contentFocus' && _reader.ownsContentFocus(event)) {
        _surface.currentState?.mirrorNativeFocus();
      }
      if (event['type'] == 'viewportNeeded' &&
          event['session'] == _reader.sessionId) {
        _surface.currentState?.refreshViewport();
      }
      if (event['type'] == 'focusChrome' && _reader.ownsContentFocus(event)) {
        _surface.currentState?.leaveFocus(event['backwards'] == true);
      }
    });
  }

  RawDialogRoute<void>? _settings;
  void _closeSettings() {
    final route = _settings;
    _settings = null;
    if (route != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route.isActive) route.navigator?.removeRoute(route);
      });
      WidgetsBinding.instance.scheduleFrame();
    }
  }

  void _showSettings() {
    if (_settings != null) return;
    final session = _reader.sessionId;
    final route = _settings = RawDialogRoute<void>(
      barrierLabel: context.l10n.close,
      barrierColor: Colors.black26,
      transitionDuration: Duration.zero,
      pageBuilder: (c, _, _) => Center(
        child: Dialog(
          insetPadding: const EdgeInsets.all(12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480, maxHeight: 680),
            child: Column(
              children: [
                Row(
                  children: [
                    const SizedBox(width: 16),
                    Expanded(
                      child: Text(
                        c.l10n.appearance,
                        style: Theme.of(c).textTheme.titleMedium,
                      ),
                    ),
                    BusyBooksHeaderIconButton(
                      tooltip: c.l10n.close,
                      icon: BusyBooksGlyphs.close,
                      onPressed: _closeSettings,
                    ),
                  ],
                ),
                Expanded(
                  child: Consumer(
                    builder: (_, ref, _) {
                      ref.watch(
                        readerControllerProvider.select((s) => s.bookId),
                      );
                      return session == _reader.sessionId
                          ? const AppearancePanel(defaults: false)
                          : const SizedBox.shrink();
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    unawaited(
      Navigator.of(context).push(route).whenComplete(() {
        if (_settings == route) _settings = null;
      }),
    );
  }

  @override
  void didUpdateWidget(covariant ReadingContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.visible || widget.id != oldWidget.id) {
      unawaited(_annotationPopover.dismiss());
    }
    if (widget.active && (!oldWidget.active || oldWidget.id != widget.id)) {
      Future.microtask(() async {
        if (isIPad && mounted && widget.active) await _reader.show(true);
        if (mounted && widget.active) unawaited(_reader.open(widget.id));
      });
    }
    if (widget.focusRequest != oldWidget.focusRequest) {
      final request = widget.focusRequest, revision = _reader.focusRevision;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            widget.visible &&
            widget.focusOnOpen &&
            widget.focusRequest == request &&
            _reader.focusRevision == revision &&
            ModalRoute.of(context)?.isCurrent != false &&
            !ref.read(bookSearchSessionProvider).active) {
          _surface.currentState?.focusBook();
        }
      });
    }
  }

  @override
  void dispose() {
    _annotationPopover.dispose();
    _closeSettings();
    unawaited(_events?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (isIPad) {
      ref.listen(readerControllerProvider.select((s) => (s.bookId, s.error)), (
        _,
        value,
      ) {
        if (value.$1 != widget.id || value.$2 != null) {
          _closeSettings();
          unawaited(_annotationPopover.dismiss());
        }
      });
    }
    if (!isIPad) {
      ref.listen(annotationDraftsProvider, (_, _) {
        unawaited(_annotationPopover.refresh());
      });
    }
    ref.watch(
      readerControllerProvider.select(
        (s) => (
          s.bookId,
          s.error,
          s.errorKind,
          s.ready,
          s.phase,
          s.panel,
          s.failures,
        ),
      ),
    );
    final state = ref.read(readerControllerProvider);
    final (book, loading, progress) = ref.watch(
      workspaceControllerProvider.select(
        (s) => (s.bookById(widget.id), s.loading, s.progress.fraction),
      ),
    );
    final l = context.l10n;
    final error = state.bookId == widget.id && state.error != null;
    final openingFailed =
        state.failures[ReaderOperation.open]?.destination == widget.id;
    final noteFailure = ref.watch(
      annotationDraftsProvider.select(
        (drafts) => drafts.drafts.entries.any(
          (e) =>
              e.value.error != null &&
              drafts.sources[e.key]?.bookId == widget.id,
        ),
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) => Column(
        children: [
          if (noteFailure)
            BusyBooksBanner(
              title: l.noteSaveFailed,
              actionLabel: l.annotations,
              onAction: () => showAnnotations(context, ref, widget.id),
            ),
          if (!error)
            for (final failure in state.failuresFor(widget.id))
              BusyBooksBanner(
                key: ValueKey(failure.operation),
                title: recoveryMessage(l, switch (failure.operation) {
                  ReaderOperation.open => l.bookError,
                  ReaderOperation.position => l.positionSaveFailed,
                  ReaderOperation.appearance => l.appearanceFailed,
                  ReaderOperation.defaults => l.defaultAppearanceFailed,
                  ReaderOperation.reconcile => l.readerLayoutFailed,
                  ReaderOperation.delivery => l.readerDeliveryFailed,
                  ReaderOperation.viewport => l.readerLayoutFailed,
                  ReaderOperation.controls => l.readerControlsFailed,
                  ReaderOperation.update => l.readerUpdateFailed,
                }, failure.kind),
                actionLabel: failure.operation.retryable ? l.retry : l.close,
                onAction: () => _reader.recover(failure),
              ),
          if (error)
            BusyBooksBanner(
              title:
                  state.errorKind == null ||
                      state.errorKind == FailureKind.unexpected
                  ? l.bookError
                  : failureMessage(l, state.errorKind!),
              actionLabel: l.retry,
              onAction: () async {
                try {
                  await _reader.retry(widget.id);
                } catch (e) {
                  if (context.mounted) {
                    BusyBooksToastOverlay.show(context, message: l.bookError);
                  }
                }
              },
            ),
          if (state.panel case final panel? when panel.bookId == widget.id)
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: constraints.maxHeight * .55,
              ),
              child: ReaderInformationPanel(
                key: ValueKey((panel.session, panel.presentation)),
                panel: panel,
              ),
            ),
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: NativeReaderSurface(
                    key: _surface,
                    bookId: widget.id,
                    active:
                        widget.visible &&
                        state.bookId == widget.id &&
                        state.error == null,
                  ),
                ),
                if (error)
                  Positioned.fill(
                    child: Center(
                      child: book == null
                          ? Text(l.bookError)
                          : Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (!book.available)
                                  BusyBooksStatusBox(
                                    message: l.originalBookUnavailable,
                                    kind: BusyBooksStatusKind.warning,
                                  ),
                                BusyBooksPushButton.standard(
                                  onPressed: () =>
                                      showAnnotations(context, ref, book.id),
                                  child: Text(l.annotations),
                                ),
                                if ({
                                  FailureKind.missing,
                                  FailureKind.changed,
                                  FailureKind.denied,
                                  if (isIPad) FailureKind.storage,
                                }.contains(state.errorKind))
                                  BusyBooksPushButton.standard(
                                    onPressed: () =>
                                        locateBook(context, ref, book.id),
                                    child: Text(l.locateBook),
                                  ),
                              ],
                            ),
                    ),
                  ),
                if (!error &&
                    !openingFailed &&
                    (!state.ready || state.bookId != widget.id))
                  Positioned.fill(
                    child: ColoredBox(
                      color: BusyBooksSurfaceColors.of(context).view,
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const YaruCircularProgressIndicator(),
                            const SizedBox(height: BusyBooksSpacing.lg),
                            if (loading)
                              SizedBox(
                                width: 300,
                                child: YaruLinearProgressIndicator(
                                  value: progress,
                                ),
                              ),
                            Text(
                              state.phase == 'initializing'
                                  ? l.initializingReader
                                  : state.phase == 'opening'
                                  ? l.openingPassage
                                  : l.loadingBook,
                            ),
                            BusyBooksPushButton.standard(
                              child: Text(l.cancel),
                              onPressed: () async {
                                ref.read(readingDataStoreProvider).cancel();
                                await _reader.suspend();
                                if (context.mounted) {
                                  await returnToWorkspace(context, ref);
                                }
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (hasDesktopHost) const _PlaybackBar(),
        ],
      ),
    );
  }
}

class _PlaybackBar extends ConsumerWidget {
  const _PlaybackBar();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(narrationControllerProvider),
        controller = ref.read(narrationControllerProvider.notifier),
        l = context.l10n;
    if (state.error != null) {
      return BusyBooksBanner(
        title: state.error == 'no-text' ? l.noSpeechText : l.speechUnavailable,
        actionLabel: l.retry,
        onAction: controller.start,
      );
    }
    if (!state.active) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: BusyBooksSpacing.sm),
      child: Semantics(
        container: true,
        label: l.playback,
        liveRegion: true,
        child: Row(
          children: [
            BusyBooksHeaderIconButton(
              tooltip: state.paused ? l.resume : l.pause,
              icon: state.paused ? BusyBooksGlyphs.play : BusyBooksGlyphs.pause,
              onPressed: state.loading ? null : controller.pauseResume,
            ),
            Expanded(
              child: BusyBooksHeaderTooltip(
                message: state.text,
                child: Text(
                  state.text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            Builder(
              builder: (anchorContext) => BusyBooksHeaderIconButton(
                tooltip: l.speechOptions,
                icon: BusyBooksGlyphs.settings,
                onPressed: () => showSpeechOptionsMenu(anchorContext, ref),
              ),
            ),
            BusyBooksHeaderIconButton(
              tooltip: l.stop,
              icon: BusyBooksGlyphs.stop,
              onPressed: controller.stop,
            ),
          ],
        ),
      ),
    );
  }
}

class NativeReaderSurface extends ConsumerStatefulWidget {
  const NativeReaderSurface({
    super.key,
    required this.bookId,
    required this.active,
  });
  final String bookId;
  final bool active;
  @override
  ConsumerState<NativeReaderSurface> createState() =>
      _NativeReaderSurfaceState();
}

class _NativeReaderSurfaceState extends ConsumerState<NativeReaderSurface>
    with WidgetsBindingObserver {
  late final ReaderController _reader;
  final _focus = BusyBooksPublicationFocusNode();
  Rect? _last;
  String? _lastSession;
  int _layoutRevision = 0;
  int? _focusIntent;
  String? _focusSession;
  int? _mirroredNativeRevision;
  String? _mirroredNativeSession;
  bool _mirroringNativeFocus = false;
  bool _presenting = false;
  bool _viewportRejected = false;
  bool _queued = false;
  @override
  void initState() {
    super.initState();
    _reader = ref.read(readerControllerProvider.notifier);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeMetrics() => _schedule();
  @override
  void didUpdateWidget(covariant NativeReaderSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active ||
        oldWidget.bookId != widget.bookId) {
      _layoutRevision++;
      _last = null;
      _lastSession = null;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _focus.dispose();
    super.dispose();
  }

  void focusBook() {
    _focusIntent = _reader.focusRevision;
    _focusSession = _reader.sessionId;
    _mirroredNativeRevision = _focusIntent;
    _mirroredNativeSession = _focusSession;
    _focus.requestFocus();
    _sendOwnedFocus();
  }

  void mirrorNativeFocus() {
    if (!mounted || !widget.active) return;
    // A genuine native focus event is also the intent to retain publication
    // focus through a bounds-only hide/reveal. Mirroring still sends no native
    // focus request back to the surface that already owns it.
    _focusIntent = _reader.focusRevision;
    _focusSession = _reader.sessionId;
    final revision = _focusIntent!, session = _focusSession!;
    final alreadyMirrored =
        _mirroredNativeRevision == revision &&
        _mirroredNativeSession == session;
    _mirroredNativeRevision = revision;
    _mirroredNativeSession = session;
    if (_focus.hasFocus || alreadyMirrored) return;
    final presentation = _reader.presentationId, id = widget.bookId;
    _mirroringNativeFocus = true;
    _focus.requestFocus();
    // Mirroring can make a desktop Flutter view take OS focus from its native
    // sibling. Reconcile only a confirmed loss of this exact pointer/focus
    // intent. A focusin from that reconciliation is already mirrored above.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      bool current() =>
          mounted &&
          widget.active &&
          widget.bookId == id &&
          _reader.stateBookId == id &&
          _reader.sessionId == session &&
          _reader.focusRevision == revision &&
          _reader.presentationId == presentation &&
          _reader.interactive &&
          _focus.hasFocus &&
          ModalRoute.of(context)?.isCurrent != false;
      if (!current()) return;
      final focused = await _reader.nativeContentHasFocus();
      if (focused == false && current()) _sendOwnedFocus();
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void _sendOwnedFocus() {
    final revision = _focusIntent, session = _focusSession;
    final presentation = _reader.presentationId;
    bool current() =>
        mounted &&
        widget.active &&
        _focus.hasFocus &&
        revision != null &&
        session != null &&
        _focusIntent == revision &&
        _reader.focusRevision == revision &&
        _focusSession == session &&
        _reader.sessionId == session &&
        _reader.presentationId == presentation &&
        _reader.stateBookId == widget.bookId &&
        _reader.interactive &&
        ModalRoute.of(context)?.isCurrent != false;
    if (current()) {
      unawaited(_reader.focusPublication(isCurrent: current));
    }
  }

  void leaveFocus(bool backwards) {
    unawaited(_reader.focusChrome());
    if (backwards) {
      _focus.previousFocus();
    } else {
      _focus.nextFocus();
    }
  }

  void refreshViewport() {
    _layoutRevision++;
    _last = null;
    _lastSession = null;
    _viewportRejected = false;
    _schedule();
    WidgetsBinding.instance.scheduleFrame();
  }

  void _schedule() {
    if (_queued) return;
    _queued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _queued = false;
      if (!mounted || !widget.active) return;
      final box = context.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) return;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      _acceptBounds(rect);
    });
  }

  void _acceptBounds(Rect rect) {
    if (!mounted || !widget.active || _reader.stateBookId != widget.bookId) {
      return;
    }
    final session = _reader.sessionId;
    if (_last == rect &&
        _lastSession == session &&
        ((_reader.hasCurrentViewport && _reader.viewport == rect) ||
            _presenting ||
            _viewportRejected)) {
      return;
    }
    _last = rect;
    _lastSession = session;
    final revision = ++_layoutRevision;
    _presenting = true;
    _viewportRejected = false;
    bool current() =>
        mounted &&
        widget.active &&
        revision == _layoutRevision &&
        _reader.sessionId == session &&
        _reader.stateBookId == widget.bookId;
    unawaited(() async {
      try {
        if (!await _reader.updateViewport(
          rect,
          bookId: widget.bookId,
          isCurrent: current,
        )) {
          if (current()) _viewportRejected = true;
          return;
        }
        if (!mounted || !current()) return;
        // Measured reader visibility is layout intent, even under a dialog.
        // Modal leases separately
        // keep native pixels and input covered until the dialog is removed.
        // Dropping this intent while a modal is current leaves the acknowledged
        // allocation cached, with no later measurement to reveal the book.
        await _reader.setWorkspaceVisible(true);
        if (current()) _sendOwnedFocus();
      } finally {
        if (current()) {
          _presenting = false;
          if (!_viewportRejected && !_reader.hasCurrentViewport) {
            refreshViewport();
          }
        }
      }
    }());
  }

  @override
  Widget build(BuildContext context) {
    final colors = BusyBooksSurfaceColors.of(context),
        theme = Theme.of(context);
    final readerState = ref.watch(
      readerControllerProvider.select(
        (s) => (surfaceVisible: s.surfaceVisible, modalFrame: s.modalFrame),
      ),
    );
    // Flutter's Wayland subsurface is above the GTK parent buffer. Leave
    // these pixels to the existing native reader and its annotation editor.
    final showNativeContent =
        theme.platform == TargetPlatform.linux &&
        widget.active &&
        readerState.surfaceVisible &&
        readerState.modalFrame == null;
    final chrome = <String, dynamic>{
      'dark': theme.brightness == Brightness.dark,
      'accent': theme.colorScheme.primary.toARGB32(),
      'canvas': colors.view.toARGB32(),
      'foreground': colors.foreground.toARGB32(),
      'selection': theme.colorScheme.primary.withValues(alpha: .35).toARGB32(),
      'locale': Localizations.localeOf(context).languageCode,
      'reducedMotion': MediaQuery.disableAnimationsOf(context),
    };
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.active) unawaited(_reader.configureChrome(chrome));
    });
    _schedule();
    return Focus(
      focusNode: _focus,
      onFocusChange: (value) {
        if (!value) {
          _focusIntent = null;
          _focusSession = null;
          _mirroringNativeFocus = false;
          // Native content can itself make Flutter inactive. Explicit chrome
          // handoffs own OS focus; reacting to this blur would focus-loop.
        } else if (widget.active) {
          if (_mirroringNativeFocus) {
            _mirroringNativeFocus = false;
            return;
          }
          _focusIntent = _reader.focusRevision;
          _focusSession = _reader.sessionId;
          _sendOwnedFocus();
        }
      },
      child: _ReaderSurfaceBounds(
        onBounds: _acceptBounds,
        child: ColoredBox(
          color: showNativeContent ? Colors.transparent : colors.view,
          child: Platform.isIOS
              ? Stack(
                  fit: StackFit.expand,
                  children: [
                    UiKitView(
                      viewType: readerChannel.name,
                      gestureRecognizers: {
                        Factory<OneSequenceGestureRecognizer>(
                          EagerGestureRecognizer.new,
                        ),
                      },
                      onPlatformViewCreated: (_) => refreshViewport(),
                    ),
                    if (readerState.modalFrame != null)
                      RawImage(image: readerState.modalFrame, fit: BoxFit.fill),
                  ],
                )
              : readerState.modalFrame != null
              ? RawImage(image: readerState.modalFrame, fit: BoxFit.fill)
              : const SizedBox.expand(),
        ),
      ),
    );
  }
}

// Layout/paint, rather than widget rebuild frequency, owns native geometry.
// This observes intermediate sidebar animation frames and inline banner changes.
class _ReaderSurfaceBounds extends SingleChildRenderObjectWidget {
  const _ReaderSurfaceBounds({required this.onBounds, required super.child});
  final ValueChanged<Rect> onBounds;
  @override
  RenderObject createRenderObject(BuildContext context) =>
      _ReaderSurfaceBoundsRender(onBounds);
  @override
  void updateRenderObject(
    BuildContext context,
    _ReaderSurfaceBoundsRender renderObject,
  ) => renderObject.onBounds = onBounds;
}

class _ReaderSurfaceBoundsRender extends RenderProxyBox {
  _ReaderSurfaceBoundsRender(this.onBounds);
  ValueChanged<Rect> onBounds;
  bool _queued = false;
  void _report() {
    if (_queued) return;
    _queued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _queued = false;
      if (attached && hasSize) onBounds(localToGlobal(Offset.zero) & size);
    });
  }

  @override
  void performLayout() {
    super.performLayout();
    _report();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    if (attached && hasSize) onBounds(localToGlobal(Offset.zero) & size);
  }
}
