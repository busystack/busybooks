import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../annotations/application/annotation_drafts.dart';
import '../../library/domain/book.dart';
import '../../platform/app_platform.dart';
import '../../reading/application/reader_controller.dart';
import '../../workspace/workspace_controller.dart';
import '../../workspace/workspace_model.dart';
import '../application/book_presentation.dart';

/// A route excursion permanently invalidates an in-flight operation, even if
/// the user returns to the same URI. Only an explicit commit can move it.
final class NavigationGuard {
  NavigationGuard(
    this.router, {
    this.canActivate,
    this.validateActivation,
    bool followFileOpenings = false,
  }) : origin = router.routeInformationProvider.value.uri {
    _current = origin;
    _source.addListener(_changed);
    if (followFileOpenings) (_fileOpens[_source] ??= {}).add(this);
  }

  final GoRouter router;
  RouteInformationProvider get _source => router.routeInformationProvider;
  Uri get location => _source.value.uri;
  final Uri origin;
  final bool Function()? canActivate;
  final Future<bool> Function()? validateActivation;
  late Uri _current;
  Uri? _target;
  bool _invalid = false;
  VoidCallback? onInvalidated;

  static final _fileOpens = Expando<Set<NavigationGuard>>();

  bool get current =>
      !_invalid && location == _current && (canActivate?.call() ?? true);

  Future<bool> valid() async {
    if (!current) return false;
    final validate = validateActivation;
    return validate == null || await validate() && current;
  }

  void _changed() {
    if (_invalid) return;
    final value = location;
    if (value == _target) {
      _current = value;
      _target = null;
    } else if (value != _current) {
      _invalid = true;
      onInvalidated?.call();
    }
  }

  bool go(Uri target) {
    if (!current) return false;
    _target = target;
    // Explicit file requests are serialized. A queued file may follow its
    // predecessor, but a search result or recovery dialog cannot.
    final pending = _fileOpens[_source];
    if (pending != null && pending.contains(this)) {
      for (final other in pending) {
        if (other.current) other._target = target;
      }
    }
    router.go(target.toString());
    return current;
  }

  void dispose() {
    _fileOpens[_source]?.remove(this);
    _source.removeListener(_changed);
    onInvalidated = null;
  }
}

/// Serializes changes of publication. Pickers and recovery dialogs must run
/// outside the queue because their actions can start another opening.
final class WorkspaceNavigation {
  WorkspaceNavigation(this.container, this.guard);
  final ProviderContainer container;
  final NavigationGuard guard;
  WorkspaceController get workspace =>
      container.read(workspaceControllerProvider.notifier);
  ReaderController get reader =>
      container.read(readerControllerProvider.notifier);

  Future<bool> openBook(Book book) => open(() async {
    final prepared = await workspace.prepareBook(book);
    if (prepared.id != book.id) {
      throw StateError('The prepared book does not match the requested book.');
    }
    return Workspace.forBook(prepared);
  }, keepCollection: true);

  Future<bool> open(
    Future<Workspace> Function() prepare, {
    bool keepCollection = false,
  }) => workspace.navigate(() async {
    if (!await guard.valid()) return false;
    final candidate = await prepare();
    final book = candidate.isBook ? candidate.books.single : null;
    final path = book == null ? '/workspace' : readingRoute(book.id);
    final reopen = book != null && guard.location.path == path;
    final activated = await handoff(
      validate: guard.valid,
      activate: () => workspace.activateWorkspace(
        candidate,
        keepCollection: keepCollection,
        validate: guard.valid,
        accept: () => reopen ? guard.current : guard.go(Uri(path: path)),
      ),
    );
    if (!activated || !guard.current) return false;
    if (reopen) {
      // The router retains an existing reading page on a same-book reopen.
      await reader.open(book.id);
    }
    return guard.current;
  });

  /// Called inside the navigation queue after the destination is loaded.
  /// The outgoing renderer must still own its session during the final flush.
  Future<bool> handoff({
    required Future<bool> Function() validate,
    required FutureOr<bool> Function() activate,
    AnnotationOpenRequest? incomingAnnotation,
  }) async {
    if (!await validate()) return false;
    if (!hasDesktopHost && !container.exists(readerControllerProvider)) {
      return activate();
    }
    await container.read(annotationDraftsProvider.notifier).flush();
    if (!await validate()) return false;
    final source = guard.location, previous = reader.stateBookId;
    var activated = false;
    try {
      await reader.close(incomingAnnotation: incomingAnnotation);
      if (!await validate() || reader.stateBookId != null) return false;
      activated = await activate();
      return activated;
    } finally {
      // Close can invalidate a search result. The retained page will not
      // remount after a rejection, so restore its reader if it still owns it.
      if (!activated &&
          previous != null &&
          reader.stateBookId == null &&
          guard.location == source &&
          bookIdForRoute(source.path) == previous &&
          container.read(workspaceControllerProvider).openedBook?.id ==
              previous) {
        await reader.open(previous);
      }
    }
  }

  /// Desktop keeps its reader for the return trip. Leaving an iPad reader
  /// also ends its Files presentation and security scope.
  Future<void> leaveReader(Uri target) => workspace.navigate(() async {
    if (!guard.current) return;
    if (isIPad && container.exists(readerControllerProvider)) {
      await container.read(annotationDraftsProvider.notifier).flush();
      if (!guard.current) return;
      await reader.close();
      if (!guard.current) return;
    }
    if (hasDesktopHost) {
      await reader.flush();
      if (!guard.current) return;
      await container.read(narrationControllerProvider.notifier).stop();
    }
    guard.go(target);
  });
}
