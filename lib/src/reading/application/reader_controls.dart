import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../annotations/application/annotation_commands.dart';
import '../../annotations/application/annotation_drafts.dart';
import '../../library/data/record_validation.dart'
    show validateAnnotationAnchor;
import '../../library/domain/book.dart';
import '../../platform/app_platform.dart';
import '../../library/domain/immutable_json.dart';
import '../../workspace/workspace_controller.dart';
import '../domain/reading_navigation.dart';
import 'dictionary_service.dart';
import 'reader_session.dart';
import 'reader_state.dart';

/// Captured before a native selection can collapse or its menu can close.
class ReaderSelectionTarget {
  const ReaderSelectionTarget(
    this.bookId,
    this.session,
    this.presentation,
    this.text,
    this.rect, {
    this.passage,
    this.selectionRevision,
    this.annotationId,
  });
  final Map<String, dynamic>? passage;
  final int? selectionRevision;
  final String? annotationId;
  final String bookId, session, text;
  final int presentation;
  final Rect? rect;
}

enum ReaderSelectionAction { highlight, copy, search, lookUp, readAloud }

/// The passage belongs to the selection intent, independently of native pixels.
class ReaderSelectionMenuOwner {
  ReaderSelectionMenuOwner._(this.target, this._focusRevision);
  final ReaderSelectionTarget target;
  final int _focusRevision;
}

/// Ownership of one primary-window appearance menu, after draft handoff.
class ReaderAppearanceMenuOwner {
  const ReaderAppearanceMenuOwner._(
    this.bookId,
    this.session,
    this.presentation,
  );
  final String bookId, session;
  final int presentation;
}

/// Owns selections, menus and dictionary requests for the primary window.
/// Every asynchronous handoff checks session, presentation and selection.
final class ReaderControls {
  ReaderControls(
    this.host,
    this.ref, {
    required this.setPanel,
    required this.setSelection,
    required this.pendingViewport,
    required this.enqueue,
    required this.readAloud,
    required this.selectTextLabel,
  });
  final ReaderPresentationHost host;
  final Ref ref;
  final void Function(ReaderPanel?) setPanel;
  final void Function(Map<String, dynamic>?) setSelection;
  final String Function() selectTextLabel;
  final Future<void>? Function() pendingViewport;
  final Future<void> Function(Future<void> Function()) enqueue;
  final Future<void> Function(Map<String, dynamic>) readAloud;
  ReaderState get state => host.snapshot;
  int get _focusRevision => host.focusRevision;
  String get _session => host.sessionId;
  bool get _suspended => host.suspended;
  bool get _routeVisible => host.routeVisible;
  bool get interactive => host.interactive;
  int _presentation = 0;
  int get presentation => _presentation;
  bool get menuOpen =>
      _selectionMenuOwner != null || _appearanceMenuOwner != null;
  bool get active => _panelActive || menuOpen;

  void resetSelection() => _selectionIntent = null;
  void invalidatePresentation() {
    _presentation++;
    invalidateLookup();
    resetSelection();
  }

  void workspaceHidden() {
    _panelRequest++;
    if (_panelActive) {
      unawaited(_dismissReaderControls(restoreFocus: false));
    } else {
      unawaited(dismissSelectionMenu());
      unawaited(dismissAppearanceMenu());
    }
  }

  Future<void> routeHidden() async {
    _panelRequest++;
    if (_panelActive) {
      await _dismissReaderControls(restoreFocus: false);
    } else {
      await dismissSelectionMenu();
      await dismissAppearanceMenu();
      invalidateLookup();
    }
  }

  Future<void> receiveSelection(Map<String, dynamic> event) async {
    final replaced =
        event['anchor'] is Map &&
        (!sameReadingAnchor(event['anchor'], _selectionIntent?['anchor']) ||
            event['text'] != _selectionIntent?['text']);
    if (replaced) _selectionRevision++;
    final selection = event['anchor'] is Map ? immutableJson(event) : null;
    if (selection != null) _selectionIntent = selection;
    setSelection(selection);
    if (replaced) {
      if (_panelActive) {
        await dismissReaderControls(restoreFocus: false);
      } else {
        await dismissSelectionMenu();
      }
    }
    if (!isIPad && event['anchor'] is Map && event['settled'] == true) {
      requestSelectionMenu();
    }
  }

  bool get _panelActive => state.panel != null;
  int _panelRequest = 0;
  int _selectionRevision = 0;
  Map<String, dynamic>? _selectionIntent;
  ReaderSelectionMenuOwner? _selectionMenuOwner;
  Future<void> Function()? _selectionMenuDismiss;
  DictionaryRequest? _lookupRequest;
  DictionaryResult? _lookupResult;
  String? _lookupTerm;
  int _lookupRevision = 0;

  void invalidateLookup() {
    ++_lookupRevision;
    _lookupRequest?.cancel();
    _lookupRequest = null;
    _lookupResult = null;
    _lookupTerm = null;
  }

  ReaderSelectionTarget? captureSelection({bool preserveWhitespace = false}) {
    if (!state.ready || !_routeVisible || _suspended || state.bookId == null) {
      return null;
    }
    final passage = _selectionMenuOwner?.target.passage ?? state.selection;
    final rawText = passage?['text'] as String? ?? '';
    final text = preserveWhitespace ? rawText : rawText.trim();
    if (text.isEmpty) return null;
    return ReaderSelectionTarget(
      state.bookId!,
      _session,
      _presentation,
      text,
      selectionRect(host.viewport, passage?['rect']),
      passage: passage,
      selectionRevision: _selectionRevision,
    );
  }

  bool _ownsSelection(ReaderSelectionTarget target, {int? presentation}) =>
      ref.mounted &&
      state.ready &&
      _routeVisible &&
      !_suspended &&
      target.bookId == state.bookId &&
      target.session == _session &&
      (presentation ?? target.presentation) == _presentation &&
      (target.selectionRevision == null ||
          target.selectionRevision == _selectionRevision);

  Future<void> searchSelection({ReaderSelectionTarget? selection}) async {
    final target = selection ?? captureSelection(preserveWhitespace: true);
    if (target == null) {
      host.events.add({'type': 'feedback', 'message': selectTextLabel()});
      return;
    }
    if (!_ownsSelection(target)) return;
    await dismissReaderControls(restoreFocus: false);
    if (!_ownsSelection(target, presentation: target.presentation + 1)) {
      return;
    }
    await host.focusChrome();
    if (!_ownsSelection(target, presentation: target.presentation + 1)) {
      return;
    }
    host.events.add({
      'type': 'searchSelection',
      'bookId': target.bookId,
      'session': _session,
      'presentation': _presentation,
      'text': target.text,
    });
  }

  Future<ReaderSelectionTarget?> prepareLookup({
    ReaderSelectionTarget? selection,
  }) async {
    final target = selection ?? captureSelection();
    if (target == null || !_ownsSelection(target)) return null;
    await dismissReaderControls(restoreFocus: false);
    if (!_ownsSelection(target, presentation: target.presentation + 1)) {
      return null;
    }
    return ReaderSelectionTarget(
      target.bookId,
      target.session,
      _presentation,
      target.text.trim(),
      target.rect,
      passage: target.passage,
      selectionRevision: target.selectionRevision,
      annotationId: target.annotationId,
    );
  }

  Future<void> lookup(ReaderSelectionTarget target) async {
    if (!_ownsSelection(target)) return;
    await _showLookupPanel(target.text);
    if (target.selectionRevision != null &&
            target.selectionRevision != _selectionRevision ||
        target.session != _session ||
        target.bookId != state.bookId ||
        target.presentation + 1 != _presentation ||
        !_panelActive ||
        !_routeVisible ||
        !state.ready) {
      return;
    }
    _lookupTerm = target.text;
    unawaited(_runLookup());
  }

  Future<void> _runLookup() async {
    final term = _lookupTerm;
    if (term == null || !_panelActive) {
      return;
    }
    _lookupRequest?.cancel();
    final revision = ++_lookupRevision,
        session = _session,
        presentation = _presentation,
        bookId = state.bookId;
    bool current() =>
        ref.mounted &&
        revision == _lookupRevision &&
        session == _session &&
        presentation == _presentation &&
        bookId == state.bookId &&
        _lookupTerm == term &&
        _panelActive &&
        _routeVisible &&
        !_suspended &&
        state.ready;
    Future<void> update(Map<String, dynamic> value) async {
      if (!current()) return;
      final panel = state.panel!;
      setPanel(
        ReaderPanel(
          bookId: panel.bookId,
          session: panel.session,
          presentation: panel.presentation,
          term: term,
          lookup: value,
        ),
      );
    }

    try {
      await update({'status': 'loading'});
      if (!current()) return;
      _lookupResult = null;
      final request = ref.read(dictionaryServiceProvider).lookup(term);
      _lookupRequest = request;
      final result = await request.result;
      if (!current()) return;
      _lookupRequest = null;
      _lookupResult = result;
      await update(result.toJson());
    } catch (_) {
      if (current()) {
        await update({'status': 'unavailable'}).catchError((Object _) {});
      }
    }
  }

  Future<void> dismissReaderControls({bool restoreFocus = true}) {
    _panelRequest++;
    return _dismissReaderControls(restoreFocus: restoreFocus);
  }

  Future<void> _dismissReaderControls({bool restoreFocus = true}) async {
    final panel = state.panel;
    final session = _session, presentation = _presentation;
    final focusRevision = _focusRevision;
    await dismissSelectionMenu();
    await dismissAppearanceMenu();
    if (!ref.mounted || session != _session || presentation != _presentation) {
      return;
    }
    _presentation++;
    invalidateLookup();
    if (panel != null) setPanel(null);
    if (restoreFocus && panel != null) {
      final dismissed = _presentation;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!ref.mounted ||
            session != _session ||
            dismissed != _presentation ||
            focusRevision != _focusRevision ||
            !_routeVisible ||
            _suspended) {
          return;
        }
        _restoreLookupFocus(session, dismissed);
      });
      WidgetsBinding.instance.scheduleFrame();
    }
  }

  Map<String, dynamic> publicationFocusEvent() => {
    'type': 'focusBook',
    'session': _session,
    'presentation': _presentation,
    'focusRevision': _focusRevision,
  };

  void _restoreLookupFocus(String session, int presentation) =>
      host.events.add({
        ...publicationFocusEvent(),
        'restorePublicationFocus': true,
        'session': session,
        'presentation': presentation,
      });

  bool ownsFocusRequest(Map<String, dynamic> event) =>
      ref.mounted &&
      _routeVisible &&
      !_suspended &&
      state.ready &&
      !_panelActive &&
      _appearanceMenuOwner == null &&
      _selectionMenuOwner == null &&
      event['session'] == _session &&
      event['focusRevision'] == _focusRevision &&
      event['presentation'] == _presentation;

  void requestSelectionMenu({ReadingAnnotation? annotation, Object? rect}) {
    if (!interactive || state.bookId == null) return;
    if (annotation != null) _selectionRevision++;
    final passage = annotation == null
        ? state.selection
        : <String, dynamic>{
            'anchor': annotation.anchor,
            'text': annotation.text,
            'reference': annotation.reference,
          };
    if (passage?['anchor'] is! Map) return;
    _selectionIntent = passage;
    validateAnnotationAnchor(
      passage!['anchor'],
      host.book!.format,
      annotation?.kind.name ?? 'highlight',
    );
    final snapshot = immutableJson(passage);
    final pending = ref
        .read(annotationDraftsProvider)
        .pendingAt(state.bookId!, snapshot['anchor']);
    final target = ReaderSelectionTarget(
      state.bookId!,
      _session,
      _presentation,
      snapshot['text'] as String? ?? '',
      selectionRect(host.viewport, rect ?? snapshot['rect']),
      passage: snapshot,
      selectionRevision: _selectionRevision,
      annotationId: annotation?.id ?? pending?.id,
    );
    if (_selectionMenuOwner?.target.selectionRevision == _selectionRevision) {
      return;
    }
    host.events.add({'type': 'selectionMenu', 'target': target});
  }

  Future<void> dismissSelectionMenu() async {
    final dismiss = _selectionMenuDismiss;
    _selectionMenuOwner = null;
    _selectionMenuDismiss = null;
    await dismiss?.call();
  }

  ReadingAnnotation? selectionAnnotation(ReaderSelectionTarget target) =>
      target.annotationId == null
      ? null
      : ref
            .read(annotationDraftsProvider)
            .findAnnotation(
              target.bookId,
              target.annotationId!,
              ref.read(workspaceControllerProvider).annotations,
            );

  Future<void> _dismissForMenu() async {
    await dismissReaderControls(restoreFocus: false);
    var pending = pendingViewport();
    while (pending != null) {
      await pending;
      pending = pendingViewport();
    }
  }

  Future<ReaderSelectionMenuOwner?> prepareSelectionMenu(
    ReaderSelectionTarget target, {
    required Future<void> Function() dismiss,
  }) async {
    if (!_ownsSelection(target) || !interactive) return null;
    bool current() =>
        _ownsSelection(target, presentation: target.presentation + 1) &&
        interactive;
    await _dismissForMenu();
    if (!current()) return null;
    await host.focusChrome();
    if (!current()) return null;
    final ownedTarget = ReaderSelectionTarget(
      target.bookId,
      target.session,
      _presentation,
      target.text,
      target.rect,
      passage: target.passage,
      selectionRevision: target.selectionRevision,
      annotationId: target.annotationId,
    );
    final owner = ReaderSelectionMenuOwner._(ownedTarget, _focusRevision);
    _selectionMenuOwner = owner;
    _selectionMenuDismiss = dismiss;
    return owner;
  }

  bool ownsSelectionMenu(ReaderSelectionMenuOwner owner) =>
      ref.mounted &&
      identical(owner, _selectionMenuOwner) &&
      owner.target.bookId == state.bookId &&
      owner.target.session == _session &&
      owner.target.presentation == _presentation &&
      owner.target.selectionRevision == _selectionRevision &&
      (owner.target.annotationId == null ||
          selectionAnnotation(owner.target) != null) &&
      interactive;

  void finishSelectionMenu(
    ReaderSelectionMenuOwner owner, {
    bool restoreFocus = false,
  }) {
    if (!identical(owner, _selectionMenuOwner)) return;
    final current = ownsSelectionMenu(owner);
    _selectionMenuOwner = null;
    _selectionMenuDismiss = null;
    if (restoreFocus && current) _restoreSelectionFocus(owner);
  }

  void _restoreSelectionFocus(ReaderSelectionMenuOwner owner) {
    if (ref.mounted &&
        _ownsSelection(owner.target) &&
        owner._focusRevision == _focusRevision) {
      _restoreLookupFocus(owner.target.session, owner.target.presentation);
    }
  }

  Future<void> selectionMenuAction(
    ReaderSelectionMenuOwner owner,
    ReaderSelectionAction action, {
    String? color,
  }) {
    if (!ownsSelectionMenu(owner)) return Future.value();
    finishSelectionMenu(owner);
    return enqueue(() => _selectionMenuAction(owner, action, color: color));
  }

  Future<void> _selectionMenuAction(
    ReaderSelectionMenuOwner owner,
    ReaderSelectionAction action, {
    String? color,
  }) async {
    final target = owner.target;
    if (!_ownsSelection(target)) return;
    final passage = target.passage!;
    final existing = selectionAnnotation(target);
    if (target.annotationId != null && existing == null) return;
    switch (action) {
      case ReaderSelectionAction.highlight:
        await ref
            .read(annotationCommandsProvider)
            .highlight(
              target.bookId,
              passage['anchor'],
              text: target.text,
              reference: passage['reference'] ?? '',
              existing: existing,
              color: color,
            );
      case ReaderSelectionAction.copy:
        await Clipboard.setData(ClipboardData(text: target.text));
      case ReaderSelectionAction.search:
        await searchSelection(selection: target);
      case ReaderSelectionAction.lookUp:
        final lookup = await prepareLookup(selection: target);
        if (lookup != null) {
          host.events.add({'type': 'lookup', 'target': lookup});
        }
      case ReaderSelectionAction.readAloud:
        await readAloud(passage);
    }
    if ({
      ReaderSelectionAction.highlight,
      ReaderSelectionAction.copy,
      ReaderSelectionAction.readAloud,
    }.contains(action)) {
      _restoreSelectionFocus(owner);
    }
  }

  Rect? Function()? appearanceAnchor;
  ReaderAppearanceMenuOwner? _appearanceMenuOwner;
  Future<void> Function()? _appearanceMenuDismiss;

  Future<void> dismissAppearanceMenu() async {
    final dismiss = _appearanceMenuDismiss;
    _appearanceMenuOwner = null;
    _appearanceMenuDismiss = null;
    await dismiss?.call();
  }

  /// Retires the previous reader control and waits for its measured viewport
  /// before granting a menu ownership of the current session/presentation.
  Future<ReaderAppearanceMenuOwner?> prepareAppearanceMenu({
    required Future<void> Function() dismiss,
  }) async {
    if (!interactive) return null;
    final bookId = state.bookId!, session = _session, previous = _presentation;
    await _dismissForMenu();
    if (!ref.mounted ||
        !interactive ||
        bookId != state.bookId ||
        session != _session ||
        _presentation != previous + 1) {
      return null;
    }
    final owner = ReaderAppearanceMenuOwner._(bookId, session, _presentation);
    _appearanceMenuOwner = owner;
    _appearanceMenuDismiss = dismiss;
    return owner;
  }

  bool ownsAppearanceMenu(ReaderAppearanceMenuOwner owner) =>
      ref.mounted &&
      identical(owner, _appearanceMenuOwner) &&
      owner.bookId == state.bookId &&
      owner.session == _session &&
      owner.presentation == _presentation &&
      interactive;

  void finishAppearanceMenu(ReaderAppearanceMenuOwner owner) {
    if (!identical(owner, _appearanceMenuOwner)) return;
    _appearanceMenuOwner = null;
    _appearanceMenuDismiss = null;
  }

  void openAppearanceSettings(ReaderAppearanceMenuOwner owner) {
    if (ownsAppearanceMenu(owner)) {
      host.events.add({'type': 'readingSettings', 'bookId': owner.bookId});
    }
  }

  bool ownsReaderPanel(ReaderPanel panel) =>
      ref.mounted &&
      state.panel?.presentation == panel.presentation &&
      panel.presentation == _presentation &&
      panel.session == _session &&
      panel.bookId == state.bookId &&
      state.ready &&
      _routeVisible &&
      !_suspended;

  Future<void> _showLookupPanel(String term) async {
    if (!state.ready || !_routeVisible || _suspended) return;
    final session = _session, request = ++_panelRequest;
    bool current() =>
        ref.mounted &&
        request == _panelRequest &&
        session == _session &&
        _routeVisible &&
        !_suspended &&
        state.ready;
    if (!current()) return;
    await _dismissReaderControls(restoreFocus: false);
    if (!current()) return;
    final presentation = _presentation;
    await host.focusChrome();
    if (!current() || presentation != _presentation) return;
    setPanel(
      ReaderPanel(
        bookId: state.bookId!,
        session: session,
        presentation: presentation,
        term: term,
      ),
    );
  }

  Future<void> retryLookup(ReaderPanel panel) async {
    if (ownsReaderPanel(panel)) {
      await _runLookup();
    }
  }

  void openLookupEntry(ReaderPanel panel) {
    final entry = _lookupResult?.entry;
    if (ownsReaderPanel(panel) &&
        entry != null &&
        entry.scheme == 'https' &&
        entry.host == 'en.wiktionary.org' &&
        entry.path.startsWith('/wiki/')) {
      host.events.add({'type': 'dictionaryEntry', 'url': entry.toString()});
    }
  }
}
