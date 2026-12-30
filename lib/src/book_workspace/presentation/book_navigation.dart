import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../annotations/application/annotation_drafts.dart';
import '../../app/app_navigation.dart';
import '../../platform/app_platform.dart';
import '../../app/busybooks_design.dart';
import '../../library/domain/book.dart';
import '../../reading/application/reader_controller.dart';
import '../../reading/domain/reading_navigation.dart';
import '../../search/book_search_session.dart';
import '../../workspace/workspace_controller.dart';
import '../application/book_presentation.dart';
import '../application/book_sidebar_controller.dart';
import 'workspace_navigation.dart';

Future<void> _dismissBookOverlay(
  ProviderContainer container,
  String id,
  bool narrow,
) async {
  if (!narrow) return;
  container.read(bookSearchSessionProvider.notifier).dismissForActivation();
  await container
      .read(bookSidebarProvider(id).notifier)
      .setOpen(false, temporary: isIPad);
}

/// Returns whether the route accepted this operation. A deferred passage
/// remains owned by its jump request until the renderer is ready.
Future<bool> openReading(
  BuildContext context,
  WidgetRef ref,
  String id, {
  Map<String, dynamic>? anchor,
  String? annotationId,
  AnnotationOpenRequest? annotationRequest,
  bool showAnnotationSidebar = false,
  bool Function()? canActivate,
  Future<bool> Function()? validateActivation,
  void Function(ReaderJumpRequest)? onDeferred,
}) async {
  final narrow =
      MediaQuery.sizeOf(context).width <
      BusyBooksSizes.workspaceSidebarBreakpoint;
  final container = ProviderScope.containerOf(context, listen: false);
  final targetAnchor = anchor == null
      ? null
      : jsonDecode(jsonEncode(anchor)) as Map<String, dynamic>;
  final guard = NavigationGuard(
    container.read(appRouterProvider),
    canActivate: canActivate,
    validateActivation: validateActivation,
  );
  final origin = guard.origin;
  final target = origin.path == readingRoute(id)
      ? origin
      : Uri(
          path: readingRoute(id),
          queryParameters: showAnnotationSidebar
              ? {'panel': 'annotations'}
              : null,
        );
  final navigation = WorkspaceNavigation(container, guard);
  final workspace = navigation.workspace;
  bool annotationAvailable() =>
      annotationId == null ||
      container
              .read(annotationDraftsProvider)
              .findAnnotation(
                id,
                annotationId,
                container.read(workspaceControllerProvider).annotations,
              ) !=
          null;
  Future<bool> sourceValid() async {
    if (!annotationAvailable()) return false;
    if (annotationId == null || targetAnchor == null) return true;
    final notes = container.read(annotationDraftsProvider);
    final draft = notes.drafts[annotationId];
    if (draft?.creating == true && draft?.creationWritten == false) {
      final source = notes.sources[annotationId];
      return source?.bookId == id &&
          sameReadingAnchor(source?.anchor, targetAnchor);
    }
    try {
      final stored = await workspace.readAnnotation(annotationId, bookId: id);
      return sameReadingAnchor(stored.anchor, targetAnchor) &&
          annotationAvailable();
    } on Object {
      return false;
    }
  }

  Future<bool> validTarget() async =>
      await guard.valid() && annotationAvailable();
  // Both an immediate and a deferred jump must recheck the saved source at
  // dispatch. The renderer can spend time waiting for a visible viewport.
  Future<bool> validateJump() async =>
      guard.current && await sourceValid() && await validTarget();

  ReaderJumpRequest? pending;
  try {
    if (origin == target && anchor == null) return await validTarget();
    return await workspace.navigate(() async {
      if (!guard.current) return false;
      final changingBooks =
          container.read(workspaceControllerProvider).openedBook?.id != id;
      if (changingBooks) {
        await workspace.loadBook(id, isCurrent: () => guard.current);
      }
      final reader = navigation.reader;
      final switching = reader.stateBookId != null && reader.stateBookId != id;
      if (!switching && !await validTarget()) return false;
      final unavailable =
          annotationRequest != null &&
          container.read(workspaceControllerProvider).bookById(id)?.available ==
              false;
      final passage = unavailable ? null : targetAnchor;
      if (passage != null && origin == target) {
        await _dismissBookOverlay(container, id, narrow);
        if (!await validTarget()) return false;
        if (reader.stateBookId == id && reader.interactive) {
          await reader.navigateFromSidebar(
            passage,
            bookId: id,
            validateNavigation: validateJump,
            annotation: annotationRequest,
          );
          return await validTarget();
        }
      }

      if (!switching && origin != target) {
        await reader.setWorkspaceVisible(false);
        var accepted = false;
        try {
          accepted = await validTarget();
          if (!accepted) return false;
        } finally {
          if (!accepted &&
              guard.location == origin &&
              bookIdForRoute(origin.path) != null) {
            await reader.setWorkspaceVisible(true);
          }
        }
      }

      // Close cancels the old reader's jump. Only install the new request
      // after that close, in the same turn as activation and routing.
      bool commit() {
        if (!guard.current) return false;
        if (passage != null) {
          final request = reader.deferJump(
            bookId: id,
            anchor: passage,
            useCurrentOpening:
                sameReaderBookRoutes(origin.path, target.path) &&
                reader.stateBookId == id,
            isCurrent: () =>
                guard.current &&
                container.read(workspaceControllerProvider).openedBook?.id ==
                    id,
            validate: validateJump,
            annotation: annotationRequest,
            onReleased: guard.dispose,
          );
          pending = request;
          guard.onInvalidated = request.cancel;
          onDeferred?.call(request);
        }
        if (origin == target) return true;
        if ((showAnnotationSidebar || unavailable) && annotationId != null) {
          container
              .read(bookSearchSessionProvider.notifier)
              .dismissForActivation();
        }
        workspace.activateLoadedBook(id);
        if (guard.go(target)) return true;
        pending?.cancel();
        return false;
      }

      final accepted = switching
          ? await navigation.handoff(
              validate: validateJump,
              activate: commit,
              incomingAnnotation: annotationRequest,
            )
          : commit();
      if (!accepted) return false;
      if (changingBooks) await workspace.recordBookOpen(id);
      if (origin != target && passage != null) {
        await _dismissBookOverlay(container, id, narrow);
      }
      if (unavailable) {
        annotationRequest.finish(AnnotationOpenOutcome.geometryUnavailable);
      }
      return guard.current && annotationAvailable();
    });
  } catch (_) {
    pending?.cancel();
    rethrow;
  } finally {
    // A deferred request now owns the guard until it completes or is canceled.
    if (pending == null) guard.dispose();
  }
}

Future<void> showAnnotations(
  BuildContext context,
  WidgetRef ref,
  String bookId, {
  String? annotationId,
  ReadingAnnotation? capturedAnnotation,
  bool originalUnavailable = false,
  bool editNote = false,
  bool Function()? canActivate,
  Future<bool> Function()? validateActivation,
  void Function(ReaderJumpRequest)? onDeferred,
}) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final router = container.read(appRouterProvider);
  final temporary =
      isIPad &&
      MediaQuery.sizeOf(context).width <
          BusyBooksSizes.workspaceSidebarBreakpoint;
  final notes = container.read(annotationDraftsProvider);
  final annotation =
      capturedAnnotation ??
      (annotationId == null
          ? null
          : notes.findAnnotation(
              bookId,
              annotationId,
              container.read(workspaceControllerProvider).annotations,
            ));
  if (annotationId != null && annotation?.id != annotationId) return;
  if (annotation != null && annotation.bookId != bookId) return;
  final data = container.read(workspaceControllerProvider);
  final draft = notes.drafts[annotation?.id];
  final openPopover =
      annotation != null &&
      !originalUnavailable &&
      data.bookById(bookId)?.available != false &&
      (draft?.creating != true || draft?.creationWritten == true);
  final reader = container.read(readerControllerProvider.notifier);
  bool ownsRoute() =>
      bookIdForRoute(router.routeInformationProvider.value.uri.path) == bookId;
  final request = annotation == null
      ? null
      : reader.beginAnnotationOpen(
          annotation,
          editing: editNote,
          ownsRoute: ownsRoute,
        );
  if (request != null) {
    unawaited(
      request.finished.then((outcome) async {
        if (!outcome.recoverable || !reader.ownsAnnotationRecovery(request)) {
          return;
        }
        container
            .read(bookSearchSessionProvider.notifier)
            .dismissForActivation();
        final sidebar = container.read(bookSidebarProvider(bookId).notifier);
        await sidebar.selectPanel(
          BookSidebarPanel.annotations,
          temporary: temporary,
        );
        if (reader.ownsAnnotationRecovery(request)) {
          sidebar.recoverAnnotation(request);
        }
      }),
    );
  }
  try {
    final accepted = await openReading(
      context,
      ref,
      bookId,
      anchor: openPopover ? annotation.anchor : null,
      annotationId: annotation?.id,
      annotationRequest: request,
      showAnnotationSidebar: !openPopover,
      canActivate: canActivate,
      validateActivation: validateActivation,
      onDeferred: onDeferred,
    );
    if (!accepted || !ownsRoute()) return;

    if (!openPopover && request != null) {
      // The recovery listener selects the annotation, relaxes any conflicting
      // filters and restores editing. Do not also open the sidebar here.
      request.finish(AnnotationOpenOutcome.geometryUnavailable);
    } else if (annotation == null) {
      await container
          .read(bookSidebarProvider(bookId).notifier)
          .selectPanel(BookSidebarPanel.annotations, temporary: temporary);
    } else {
      container
          .read(bookSidebarProvider(bookId).notifier)
          .selectAnnotation(annotation.id);
    }
  } finally {
    if (request != null && !request.deferred) {
      request.finish(AnnotationOpenOutcome.cancelled);
    }
  }
}
