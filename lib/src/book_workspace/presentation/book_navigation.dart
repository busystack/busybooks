import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../annotations/application/annotation_drafts.dart';
import '../../app/app_router.dart';
import '../../app/busybooks_design.dart';
import '../../library/domain/book.dart';
import '../../reading/application/reader_controller.dart';
import '../../search/book_search_session.dart';
import '../../workspace/workspace_controller.dart';
import '../application/book_presentation.dart';
import '../application/book_sidebar_controller.dart';

Future<void> _dismissBookOverlay(
  ProviderContainer container,
  String id,
  bool narrow,
) async {
  if (!narrow) return;
  container.read(bookSearchSessionProvider.notifier).dismissForActivation();
  await container.read(bookSidebarProvider(id).notifier).setOpen(false);
}

Future<void> openReading(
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
  final router = container.read(appRouterProvider);
  final origin = router.routeInformationProvider.value.uri;
  final target = origin.path == readingRoute(id)
      ? origin
      : Uri(
          path: readingRoute(id),
          queryParameters: showAnnotationSidebar
              ? {'panel': 'annotations'}
              : null,
        );
  if (origin == target && anchor == null) {
    return;
  }
  bool sameRoute() => router.routeInformationProvider.value.uri == origin;
  bool current() => sameRoute() && (canActivate?.call() ?? true);
  Future<bool> valid() async =>
      current() &&
      (validateActivation == null || await validateActivation()) &&
      current();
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
  final targetAnchor = anchor == null ? null : jsonEncode(anchor);
  Future<bool> sourceValid() async {
    if (!annotationAvailable()) return false;
    if (annotationId == null || targetAnchor == null) return true;
    final notes = container.read(annotationDraftsProvider);
    final draft = notes.drafts[annotationId];
    if (draft?.creating == true && draft?.creationWritten == false) {
      final source = notes.sources[annotationId];
      return source?.bookId == id && jsonEncode(source?.anchor) == targetAnchor;
    }
    try {
      final stored = await container.read(readingDataStoreProvider).call(
        'annotation',
        {'id': annotationId, 'bookId': id},
      ) as Map;
      return jsonEncode(stored['anchor']) == targetAnchor &&
          annotationAvailable();
    } on Object {
      return false;
    }
  }

  await container.read(workspaceControllerProvider.notifier).navigate(() async {
    if (!current()) return;
    if (container.read(workspaceControllerProvider).openedBook?.id != id) {
      await container
          .read(workspaceControllerProvider.notifier)
          .loadBook(id, activate: true, isCurrent: current);
    }
    if (!await valid() || !annotationAvailable()) return;
    final reader = container.read(readerControllerProvider.notifier);
    final unavailable =
        annotationRequest != null &&
        container.read(workspaceControllerProvider).bookById(id)?.available ==
            false;
    final passage = unavailable ? null : anchor;
    if (unavailable && annotationId != null) {
      container.read(bookSearchSessionProvider.notifier).dismissForActivation();
      final sidebar = container.read(bookSidebarProvider(id).notifier);
      await sidebar.selectPanel(BookSidebarPanel.annotations);
      if (!await valid() || !annotationAvailable()) return;
      sidebar.selectAnnotation(annotationId);
    }
    if (passage != null) {
      if (!await valid()) return;
      await _dismissBookOverlay(container, id, narrow);
      if (!await valid() ||
          !sameRoute() ||
          !(canActivate?.call() ?? true) ||
          !annotationAvailable()) {
        return;
      }
      if (origin == target && reader.stateBookId == id && !reader.suspended) {
        if (!sameRoute() || !await valid() || !annotationAvailable()) {
          return;
        }
        if (reader.interactive) {
          await reader.navigateFromSidebar(
            passage,
            bookId: id,
            validateNavigation: () async =>
                await valid() && await sourceValid() && await valid(),
            annotation: annotationRequest,
          );
          return;
        }
      }
    }
    ReaderJumpRequest? pending;
    if (passage != null) {
      final routes = router.routeInformationProvider;
      var arrived = origin == target;
      ReaderJumpRequest? request;
      bool ownsRoute() =>
          routes.value.uri == (arrived ? target : origin) ||
          (!arrived && routes.value.uri == target);
      void routeChanged() {
        if (!arrived && routes.value.uri == target) arrived = true;
        if (!ownsRoute()) request?.cancel();
      }

      // The query/result validator survives an owned route through its deferred
      // activation lease; source existence is checked again after readiness.
      Future<bool> validateJump() async {
        if (!ownsRoute() ||
            !(canActivate?.call() ?? true) ||
            !annotationAvailable()) {
          return false;
        }
        if (!await sourceValid()) return false;
        return ownsRoute() &&
            (canActivate?.call() ?? true) &&
            annotationAvailable() &&
            (validateActivation == null || await validateActivation()) &&
            ownsRoute() &&
            (canActivate?.call() ?? true) &&
            annotationAvailable();
      }

      routes.addListener(routeChanged);
      request = reader.deferJump(
        bookId: id,
        anchor: passage,
        useCurrentOpening:
            sameReaderBookRoutes(origin.path, target.path) &&
            reader.stateBookId == id,
        isCurrent: () =>
            ownsRoute() &&
            container.read(workspaceControllerProvider).openedBook?.id == id &&
            (canActivate?.call() ?? true),
        validate: validateJump,
        annotation: annotationRequest,
        onReleased: () => routes.removeListener(routeChanged),
      );
      pending = request;
      onDeferred?.call(request);
    }
    if (origin != target) {
      await reader.setWorkspaceVisible(false);
      if (!await valid() || !annotationAvailable()) {
        pending?.cancel();
        if (sameRoute() && bookIdForRoute(origin.path) != null) {
          await reader.setWorkspaceVisible(true);
        }
        return;
      }
      if (showAnnotationSidebar && annotationId != null) {
        container
            .read(bookSearchSessionProvider.notifier)
            .dismissForActivation();
      }
      router.go(target.toString());
    }
    if (unavailable) {
      annotationRequest.finish(AnnotationOpenOutcome.geometryUnavailable);
    }
  });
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
        await sidebar.selectPanel(BookSidebarPanel.annotations);
        if (reader.ownsAnnotationRecovery(request)) {
          sidebar.recoverAnnotation(request);
        }
      }),
    );
  }
  try {
    await openReading(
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
    if (!openPopover &&
        ownsRoute() &&
        (canActivate?.call() ?? true) &&
        (validateActivation == null || await validateActivation()) &&
        ownsRoute() &&
        (canActivate?.call() ?? true)) {
      request?.finish(AnnotationOpenOutcome.geometryUnavailable);
    }
  } finally {
    if (request != null && !request.deferred) {
      request.finish(AnnotationOpenOutcome.cancelled);
    }
  }
  if (bookIdForRoute(router.routeInformationProvider.value.uri.path) !=
          bookId ||
      !(canActivate?.call() ?? true)) {
    return;
  }
  if (validateActivation != null && !await validateActivation()) return;
  if (bookIdForRoute(router.routeInformationProvider.value.uri.path) !=
          bookId ||
      !(canActivate?.call() ?? true)) {
    return;
  }
  final sidebar = container.read(bookSidebarProvider(bookId).notifier);
  if (!openPopover) {
    if (annotation != null) {
      container.read(bookSearchSessionProvider.notifier).dismissForActivation();
    }
    await sidebar.selectPanel(BookSidebarPanel.annotations);
  }
  if (annotation != null) {
    sidebar.selectAnnotation(annotation.id);
  }
}
