import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import '../annotations/application/annotation_drafts.dart';
import '../book_workspace/application/book_presentation.dart';
import '../book_workspace/presentation/book_navigation.dart';
import '../book_workspace/presentation/workspace_navigation.dart';
import '../library/data/reading_operations.dart';
import '../library/data/document_access.dart';
import '../platform/ipad_documents.dart';
import '../library/domain/book.dart';
import '../library/domain/book_edit.dart';
import '../library/domain/book_format.dart';
import '../platform/app_platform.dart';
import '../reading/application/reader_controller.dart';
import '../workspace/workspace_controller.dart';
import '../workspace/workspace_model.dart';
import 'app_navigation.dart';
import 'app_settings.dart';
import 'busybooks_design.dart';
import 'busybooks_dialogs.dart';
import 'busybooks_glyphs.dart';
import 'busybooks_toast.dart';
import 'failure_messages.dart';
import 'localization.dart';
import 'settings_page.dart';

Future<void> showError(BuildContext context, Object error) async {
  if (FailureKind.classify(error) == FailureKind.cancelled) return;
  await showErrorMessage(context, failureMessage(context.l10n, error));
}

Future<void> showErrorMessage(BuildContext context, String message) =>
    showBusyBooksModalDialog<void>(
      context,
      builder: (c) => BusyBooksDialogShell(
        title: c.l10n.error,
        actions: [
          BusyBooksDialogButton(
            label: c.l10n.close,
            onPressed: () => Navigator.pop(c),
          ),
        ],
        children: [
          SelectableText(contextMenuBuilder: busyBooksTextContextMenu, message),
        ],
      ),
    );
Future<void> runAppAction(
  BuildContext context,
  FutureOr<void> Function() action,
) async {
  try {
    await action();
  } catch (error) {
    final target =
        rootNavigatorKey.currentState?.overlay?.context ??
        (context.mounted ? context : null);
    if (target != null && target.mounted) await showError(target, error);
  }
}

Future<bool> confirm(
  BuildContext context,
  String title,
  String message, {
  bool destructive = false,
  String? acceptLabel,
}) async =>
    await showBusyBooksModalDialog<bool>(
      context,
      builder: (c) => BusyBooksDialogShell(
        title: title,
        actions: [
          BusyBooksDialogButton(
            label: c.l10n.cancel,
            onPressed: () => Navigator.pop(c, false),
          ),
          BusyBooksDialogButton(
            label: acceptLabel ?? (destructive ? c.l10n.delete : c.l10n.open),
            destructive: destructive,
            suggested: !destructive,
            onPressed: () => Navigator.pop(c, true),
          ),
        ],
        children: [Text(message)],
      ),
    ) ??
    false;
Future<String?> textPrompt(
  BuildContext context,
  String title, {
  String value = '',
  bool multiline = false,
  String? help,
}) async {
  final controller = TextEditingController(text: value);
  try {
    return await showBusyBooksModalDialog<String>(
      context,
      builder: (c) => BusyBooksDialogShell(
        title: title,
        actions: [
          BusyBooksDialogButton(
            label: c.l10n.cancel,
            onPressed: () => Navigator.pop(c),
          ),
          BusyBooksDialogButton(
            label: c.l10n.save,
            suggested: true,
            onPressed: () => Navigator.pop(c, controller.text),
          ),
        ],
        children: [
          if (help != null) Text(help),
          BusyBooksGroupedTextEntry(
            label: title,
            controller: controller,
            autofocus: true,
            minLines: multiline ? 3 : 1,
            maxLines: multiline ? 8 : 1,
            onSubmitted: (_) => Navigator.pop(c, controller.text),
          ),
        ],
      ),
    );
  } finally {
    controller.dispose();
  }
}

final bookFileTypes = XTypeGroup(
  label: 'EPUB / PDF / FB2 / CBZ / CBR',
  // GTK's extension patterns are case sensitive. Use ordinary suffix variants
  // so compound names remain visible without accepting generic ZIP/RAR files.
  extensions: Platform.isLinux
      ? [for (final suffix in bookSuffixes) ..._suffixCases(suffix)]
      : bookSuffixes,
);

Iterable<String> _suffixCases(String suffix) sync* {
  if (suffix.isEmpty) {
    yield '';
    return;
  }
  final first = suffix[0], rest = suffix.substring(1);
  for (final tail in _suffixCases(rest)) {
    yield '$first$tail';
    if (first.toUpperCase() != first) yield '${first.toUpperCase()}$tail';
  }
}

Future<void> _withNavigation(
  BuildContext context,
  Future<void> Function(WorkspaceNavigation) action, {
  bool Function()? canActivate,
  Future<bool> Function()? validateActivation,
  bool followFileOpenings = false,
}) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final guard = NavigationGuard(
    container.read(appRouterProvider),
    canActivate: () => context.mounted && (canActivate?.call() ?? true),
    validateActivation: validateActivation,
    followFileOpenings: followFileOpenings,
  );
  try {
    await action(WorkspaceNavigation(container, guard));
  } catch (error) {
    if (context.mounted && guard.current) await showError(context, error);
  } finally {
    guard.dispose();
  }
}

Future<void> openPaths(
  BuildContext context,
  WidgetRef ref, {
  List<String>? paths,
  DocumentGrant? document,
  String? expectedId,
  bool acceptChanged = false,
  bool Function()? canActivate,
  Future<bool> Function()? validateActivation,
}) async {
  if (!canOpenPublications) return showError(context, FailureKind.unsupported);
  final guarded = canActivate != null || validateActivation != null;
  final operationContext = guarded
      ? context
      : rootNavigatorKey.currentState?.overlay?.context ?? context;
  await _withNavigation(
    operationContext,
    (navigation) async {
      final guard = navigation.guard;
      if (!await guard.valid()) return;
      final chosen =
          document ??
          (isIPad && paths == null
              ? (await IPadDocuments.instance.pick()).firstOrNull
              : null);
      if (isIPad && chosen == null) return;
      final selected = chosen != null
          ? [chosen.path]
          : paths ??
                [
                  if (await openFile(acceptedTypeGroups: [bookFileTypes])
                      case final file?)
                    file.path,
                ];
      for (final path in selected) {
        if (!operationContext.mounted) return;
        final proceed = await _openWithRecovery(
          operationContext,
          ref,
          navigation.guard,
          () => navigation.open(
            () => navigation.workspace.preparePath(
              path,
              expectedId: expectedId,
              document: chosen,
              acceptChanged: acceptChanged,
            ),
          ),
        );
        if (!proceed) return;
      }
    },
    canActivate: canActivate,
    validateActivation: validateActivation,
    followFileOpenings: !guarded && hasDesktopHost,
  );
}

Future<void> openCollection(BuildContext context, WidgetRef ref) async {
  final controller = ref.read(workspaceControllerProvider.notifier);
  try {
    await controller.refresh();
  } catch (error) {
    if (context.mounted) await showError(context, error);
    return;
  }
  if (!context.mounted) return;
  final collections = ref.read(workspaceControllerProvider).collections;
  final id = await showBusyBooksModalDialog<String>(
    context,
    builder: (c) => BusyBooksDialogShell(
      title: c.l10n.openCollection,
      actions: [
        BusyBooksDialogButton(
          label: c.l10n.cancel,
          onPressed: () => Navigator.pop(c),
        ),
      ],
      children: [
        if (collections.isEmpty) Text(c.l10n.noCollections),
        SizedBox(
          height: 360,
          child: ListView(
            children: [
              for (final collection in collections)
                BusyBooksActionRow(
                  title: collection.name,
                  subtitle: '${collection.count} · ${c.l10n.books}',
                  leading: const Icon(BusyBooksGlyphs.folder),
                  onTap: () => Navigator.pop(c, collection.id),
                ),
            ],
          ),
        ),
      ],
    ),
  );
  if (id != null && context.mounted) await openCollectionId(context, ref, id);
}

Future<void> openCollectionId(
  BuildContext context,
  WidgetRef ref,
  String id, {
  bool Function()? canActivate,
  Future<bool> Function()? validateActivation,
}) => _withNavigation(
  context,
  (navigation) async {
    await navigation.open(() => navigation.workspace.loadCollection(id));
  },
  canActivate: canActivate,
  validateActivation: validateActivation,
);

Future<void> openRecent(
  BuildContext context,
  WidgetRef ref,
  RecentResource resource, {
  bool Function()? canActivate,
  Future<bool> Function()? validateActivation,
}) => _withNavigation(
  context,
  (navigation) async {
    if (!resource.isBook) {
      await navigation.open(
        () => navigation.workspace.loadCollection(resource.resourceId),
      );
      return;
    }
    if (!canOpenPublications) {
      return showError(context, FailureKind.unsupported);
    }
    if (!await navigation.guard.valid()) return;
    final book = await navigation.workspace.loadBook(
      resource.resourceId,
      isCurrent: () => navigation.guard.current,
    );
    if (!await navigation.guard.valid() || !context.mounted) return;
    if (book.id != resource.resourceId) {
      throw StateError('The recent resource no longer identifies this book');
    }
    await _openMember(context, ref, navigation, book);
  },
  canActivate: canActivate,
  validateActivation: validateActivation,
);

Future<void> createCollection(BuildContext context, WidgetRef ref) async {
  final name = await textPrompt(
    context,
    context.l10n.createCollection,
    help: isIPad ? null : context.l10n.createCollectionHelp,
  );
  if (name == null || name.trim().isEmpty || !context.mounted) return;
  await _withNavigation(context, (navigation) async {
    await navigation.open(
      () => navigation.workspace.prepareCollection(name.trim()),
    );
  });
}

Future<void> renameCollection(BuildContext context, WidgetRef ref) async {
  final workspace = ref.read(workspaceControllerProvider).workspace;
  if (workspace == null) return;
  final name = await textPrompt(
    context,
    context.l10n.renameCollection,
    value: workspace.name,
  );
  if (name != null && name.trim().isNotEmpty && context.mounted) {
    await runAppAction(
      context,
      () => ref
          .read(workspaceControllerProvider.notifier)
          .renameCollection(workspace.id, name.trim()),
    );
  }
}

Future<void> deleteCollection(BuildContext context, WidgetRef ref) async {
  final workspace = ref.read(workspaceControllerProvider).workspace;
  if (workspace == null) return;
  if (await confirm(
        context,
        context.l10n.deleteCollection,
        context.l10n.deleteCollectionHelp,
        destructive: true,
      ) &&
      context.mounted) {
    final router = ref.read(appRouterProvider);
    await runAppAction(
      context,
      () => ref
          .read(workspaceControllerProvider.notifier)
          .deleteCollection(
            workspace.id,
            onDeleted: () {
              if (context.mounted &&
                  router.routeInformationProvider.value.uri.path ==
                      '/workspace') {
                router.go('/');
              }
            },
          ),
    );
  }
}

Future<void> addExistingBooks(BuildContext context, WidgetRef ref) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final collectionId = container.read(workspaceControllerProvider).collectionId;
  if (collectionId == null) return;
  if (!canOpenPublications) return showError(context, FailureKind.unsupported);
  try {
    final grants = isIPad
        ? await IPadDocuments.instance.pick(multiple: true)
        : const <DocumentGrant>[];
    final paths = isIPad
        ? grants.map((g) => g.path).toList()
        : (await openFiles(acceptedTypeGroups: [bookFileTypes]))
              .map((f) => f.path)
              .toList();
    if (paths.isEmpty || !context.mounted) return;
    final results = await container
        .read(workspaceControllerProvider.notifier)
        .addBooks(
          paths,
          documents: {for (final grant in grants) grant.path: grant},
          collectionId: collectionId,
        );
    final failures = results.where((r) => r.status == ImportStatus.failed);
    if (failures.isNotEmpty && context.mounted) {
      await showErrorMessage(
        context,
        failures
            .map(
              (r) =>
                  '${isIPad ? p.basename(r.path) : r.path}\n${failureMessage(context.l10n, r.failure ?? FailureKind.unexpected)}',
            )
            .join('\n\n'),
      );
    }
  } catch (error) {
    if (context.mounted) await showError(context, error);
  }
}

Future<void> openBook(
  BuildContext context,
  WidgetRef ref,
  Book book, {
  bool Function()? canActivate,
  Future<bool> Function()? validateActivation,
}) => _withNavigation(
  context,
  (navigation) => _openMember(context, ref, navigation, book),
  canActivate: canActivate,
  validateActivation: validateActivation,
);

Future<void> _openMember(
  BuildContext context,
  WidgetRef ref,
  WorkspaceNavigation navigation,
  Book book,
) async {
  if (!canOpenPublications) return showError(context, FailureKind.unsupported);
  await _openWithRecovery(
    context,
    ref,
    navigation.guard,
    () => navigation.openBook(book),
    entry: book,
  );
}

Future<void> locateBook(
  BuildContext context,
  WidgetRef ref,
  String id, {
  Book? entry,
  bool Function()? canActivate,
  Future<bool> Function()? validateActivation,
}) => _withNavigation(
  context,
  (navigation) async {
    final guard = navigation.guard;
    if (!await guard.valid() || !context.mounted) return;
    if (!canOpenPublications) {
      return showError(context, FailureKind.unsupported);
    }
    final confirm = context.l10n.locateBook;
    final document = isIPad
        ? (await IPadDocuments.instance.pick()).firstOrNull
        : null;
    final path = isIPad
        ? document?.path
        : (await openFile(
            acceptedTypeGroups: [bookFileTypes],
            confirmButtonText: confirm,
          ))?.path;
    if (path == null || !await guard.valid()) return;
    await navigation.workspace.navigate(() async {
      if (!await guard.valid()) return;
      await navigation.workspace.relocate(
        id,
        path,
        entry: entry,
        document: document,
      );
      if (await guard.valid() && bookIdForRoute(guard.origin.path) == id) {
        await navigation.reader.close();
        if (await guard.valid()) await navigation.reader.open(id);
      }
      final target = rootNavigatorKey.currentState?.overlay?.context;
      if (guard.current && target != null && target.mounted) {
        BusyBooksToastOverlay.show(
          target,
          message: target.l10n.locationUpdated,
        );
      }
    });
  },
  canActivate: canActivate,
  validateActivation: validateActivation,
);

Future<void> moveBook(BuildContext context, WidgetRef ref, Book book) async {
  if (!hasDesktopHost) return showError(context, FailureKind.unsupported);
  final destination = await getDirectoryPath(
    confirmButtonText: context.l10n.moveBook,
  );
  if (destination == null || !context.mounted) return;
  final target = p.join(destination, p.basename(book.path));
  if (!await confirm(
    context,
    context.l10n.moveBook,
    '${context.l10n.moveBookHelp}\n\n${book.path} → $target',
    acceptLabel: context.l10n.moveBook,
  )) {
    return;
  }
  if (context.mounted) await _performMove(context, ref, book, target);
}

Future<void> resumeMove(
  BuildContext context,
  WidgetRef ref,
  PendingMove operation,
) async {
  if (!hasDesktopHost) return showError(context, FailureKind.unsupported);
  await runAppAction(context, () async {
    final choice = await showBusyBooksModalDialog<String>(
      context,
      builder: (c) => BusyBooksDialogShell(
        title: c.l10n.pendingMove,
        actions: [
          BusyBooksDialogButton(
            label: c.l10n.cancel,
            onPressed: () => Navigator.pop(c),
          ),
          BusyBooksDialogButton(
            label: c.l10n.keepFiles,
            onPressed: () => Navigator.pop(c, 'keep'),
          ),
          BusyBooksDialogButton(
            label: c.l10n.retry,
            suggested: true,
            onPressed: () => Navigator.pop(c, 'retry'),
          ),
        ],
        children: [
          Text(c.l10n.moveRecoveryHelp),
          SelectableText(
            contextMenuBuilder: busyBooksTextContextMenu,
            '${operation.source} → ${operation.destination}${operation.quarantine == null ? '' : '\n${operation.quarantine}'}',
          ),
        ],
      ),
    );
    if (choice == null || !context.mounted) return;
    if (choice == 'keep') {
      await ref
          .read(workspaceControllerProvider.notifier)
          .dismissMove(operation.id);
      return;
    }
    final book = await ref
        .read(workspaceControllerProvider.notifier)
        .loadBook(operation.bookId);
    if (context.mounted) {
      await _performMove(
        context,
        ref,
        book.withSource(BookSource(operation.source)),
        operation.destination,
      );
    }
  });
}

Future<void> _performMove(
  BuildContext context,
  WidgetRef ref,
  Book book,
  String target,
) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final owner = NavigationGuard(container.read(appRouterProvider));
  final reader = container.read(readerControllerProvider.notifier);
  final capturedSession = reader.sessionId;
  String? releasedSession;
  bool ownsReader() =>
      owner.current &&
      reader.stateBookId == book.id &&
      reader.sessionId == capturedSession;
  try {
    await container.read(workspaceControllerProvider.notifier).navigate(
      () async {
        await container.read(annotationDraftsProvider.notifier).flush();
        if (ownsReader()) {
          await reader.close();
          if (owner.current && reader.stateBookId == null) {
            releasedSession = reader.sessionId;
          }
        }
        try {
          final moved = await container
              .read(workspaceControllerProvider.notifier)
              .moveBook(book, target);
          final feedback = rootNavigatorKey.currentState?.overlay?.context;
          if (feedback != null && feedback.mounted) {
            BusyBooksToastOverlay.show(
              feedback,
              message: moved == MoveStatus.unchanged
                  ? feedback.l10n.moveUnchanged
                  : feedback.l10n.moveComplete,
            );
          }
        } finally {
          if (releasedSession != null &&
              reader.sessionId == releasedSession &&
              reader.stateBookId == null &&
              owner.current &&
              bookIdForRoute(owner.origin.path) == book.id) {
            await reader.open(book.id);
          }
        }
      },
    );
  } finally {
    owner.dispose();
  }
}

enum _FileAction { retry, locate, annotations, changed }

/// Keep the original request and identity checks across retries. An unavailable
/// collection snapshot can prompt once, but a retry must consult the disk.
Future<bool> _openWithRecovery(
  BuildContext context,
  WidgetRef ref,
  NavigationGuard guard,
  Future<bool> Function() open, {
  Book? entry,
}) async {
  final status = isIPad ? null : entry?.source.status;
  final unavailable = switch (status) {
    BookAvailability.missing => FailureKind.missing,
    BookAvailability.denied => FailureKind.denied,
    BookAvailability.changed => FailureKind.changed,
    BookAvailability.available || BookAvailability.unverified || null => null,
  };
  var snapshot = unavailable == null || entry == null
      ? null
      : WorkspaceException(
          unavailable,
          entry.path,
          entry.source.error ?? context.l10n.fileUnavailable,
          bookId: RegExp(r'^[a-f0-9]{64}$').hasMatch(entry.id)
              ? entry.id
              : null,
        );
  while (guard.current && context.mounted) {
    final WorkspaceException error;
    if (snapshot != null) {
      error = snapshot;
      snapshot = null;
    } else {
      try {
        return await open();
      } on WorkspaceException catch (failure) {
        if (failure.kind == FailureKind.cancelled) return false;
        error = failure;
      } catch (failure) {
        if (guard.current && context.mounted) await showError(context, failure);
        return guard.current &&
            FailureKind.classify(failure) != FailureKind.cancelled;
      }
    }
    if (!await guard.valid() || !context.mounted) return false;
    final choice = await showBusyBooksModalDialog<_FileAction>(
      context,
      builder: (c) => BusyBooksDialogShell(
        title: error.kind == FailureKind.changed
            ? c.l10n.fileChanged
            : c.l10n.fileUnavailable,
        actions: [
          BusyBooksDialogButton(
            label: c.l10n.cancel,
            onPressed: () => Navigator.pop(c),
          ),
          if (const {
            FailureKind.missing,
            FailureKind.denied,
            FailureKind.storage,
            FailureKind.diskFull,
          }.contains(error.kind))
            BusyBooksDialogButton(
              label: c.l10n.retry,
              onPressed: () => Navigator.pop(c, _FileAction.retry),
            ),
          if (error.bookId != null)
            BusyBooksDialogButton(
              label: c.l10n.locateBook,
              onPressed: () => Navigator.pop(c, _FileAction.locate),
            ),
          if (hasDesktopHost && error.bookId != null)
            BusyBooksDialogButton(
              label: c.l10n.annotations,
              onPressed: () => Navigator.pop(c, _FileAction.annotations),
            ),
          if (error.kind == FailureKind.changed && error.bookId != null)
            BusyBooksDialogButton(
              label: c.l10n.openChangedBook,
              onPressed: () => Navigator.pop(c, _FileAction.changed),
            ),
        ],
        children: [
          Text(failureMessage(c.l10n, error)),
          SelectableText(
            contextMenuBuilder: busyBooksTextContextMenu,
            isIPad ? p.basename(error.path) : error.path,
          ),
        ],
      ),
    );
    if (!await guard.valid() || !context.mounted) return false;
    if (choice == _FileAction.retry) continue;
    if (choice == _FileAction.locate) {
      await locateBook(
        context,
        ref,
        error.bookId!,
        entry: entry,
        canActivate: guard.canActivate,
        validateActivation: guard.validateActivation,
      );
    }
    if (choice == _FileAction.annotations &&
        error.bookId != null &&
        context.mounted) {
      await showAnnotations(
        context,
        ref,
        error.bookId!,
        canActivate: guard.canActivate,
        validateActivation: guard.validateActivation,
      );
    }
    if (choice == _FileAction.changed && context.mounted) {
      await openPaths(
        context,
        ref,
        paths: isIPad ? null : [error.path],
        acceptChanged: true,
        canActivate: guard.canActivate,
        validateActivation: guard.validateActivation,
      );
    }
    return guard.current;
  }
  return false;
}

Future<void> returnToWorkspace(BuildContext context, WidgetRef ref) =>
    _withNavigation(context, (navigation) {
      final workspace = ref.read(workspaceControllerProvider).workspace;
      return navigation.leaveReader(
        Uri(path: workspace != null && !workspace.isBook ? '/workspace' : '/'),
      );
    });

Future<void> openSettings(
  BuildContext context,
  WidgetRef ref, {
  SettingsPage page = SettingsPage.general,
  bool bookPreferences = false,
}) => _withNavigation(context, (navigation) async {
  final origin = navigation.guard.origin;
  if (origin.path == '/settings') return;
  await navigation.leaveReader(
    Uri(
      path: '/settings',
      queryParameters: {
        'returnTo': safeSettingsReturnTarget(origin.path),
        'page': page.name,
        if (bookPreferences) 'scope': 'book',
      },
    ),
  );
});

Future<void> _flushDrafts(ProviderContainer container) async {
  try {
    await container.read(annotationDraftsProvider.notifier).flush();
  } catch (error) {
    throw OperationFailure(
      'saveDrafts',
      FailureKind.unsavedDraft,
      error.toString(),
    );
  }
}

// Called inside the navigation queue. A restore keeps that same queue until
// its database and settings work has completed.
Future<void> _closeWorkspace(ProviderContainer container) async {
  if (hasDesktopHost || container.exists(readerControllerProvider)) {
    await _flushDrafts(container);
    await container.read(readerControllerProvider.notifier).close();
  }
  await container.read(workspaceControllerProvider.notifier).closeWorkspace();
  container.read(appRouterProvider).go('/');
}

Future<void> closeWorkspace(BuildContext context, WidgetRef ref) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final navigation = ref.read(workspaceControllerProvider.notifier);
  try {
    await navigation.navigate(() => _closeWorkspace(container));
  } catch (error) {
    if (context.mounted) await showError(context, error);
  }
}

Future<void> exportBook(
  BuildContext context,
  WidgetRef ref,
  Book book, {
  bool original = false,
}) async {
  if (original && !hasDesktopHost) {
    return showError(context, FailureKind.unsupported);
  }
  final navigator = Navigator.of(context, rootNavigator: true);
  final container = ProviderScope.containerOf(context, listen: false);
  final store = container.read(readingDataStoreProvider);
  BuildContext? feedbackContext() =>
      navigator.mounted ? navigator.overlay?.context : null;
  final title = isIPad
      ? String.fromCharCodes(
          book.title.replaceAll(RegExp(r'[/\\:\x00-\x1f]'), '_').runes.take(60),
        ).trim()
      : book.title;
  final name = original
      ? '$title.${book.originalSuffix}'
      : '${title.isEmpty ? 'BusyBooks' : title}.md';
  try {
    final exported = await _exportReadingFile(
      name,
      XTypeGroup(
        label: original ? book.format : 'Markdown',
        extensions: [original ? book.originalSuffix : 'md'],
      ),
      (path) async {
        await _flushReadingData(container);
        await store.exportBook(
          book,
          path,
          original: original,
          overwrite: !isIPad,
        );
      },
    );
    final target = feedbackContext();
    if (exported && target != null && target.mounted) {
      BusyBooksToastOverlay.show(target, message: target.l10n.exportComplete);
    }
  } catch (e) {
    final target = feedbackContext();
    if (target != null && target.mounted) await showError(target, e);
  }
}

Future<void> _flushReadingData(ProviderContainer container) async {
  // A final renderer acknowledgement can deliver a note draft or setting.
  if (hasDesktopHost || container.exists(readerControllerProvider)) {
    await container.read(readerControllerProvider.notifier).flush();
  }
  await _flushDrafts(container);
}

Future<bool> _exportReadingFile(
  String name,
  XTypeGroup type,
  Future<void> Function(String path) generate,
) async {
  if (isIPad) {
    final files = IPadDocuments.instance;
    return files.transfer((directory) async {
      final path = p.join(directory, name);
      await generate(path);
      return files.exportReadingData(path);
    });
  }
  final file = await getSaveLocation(
    suggestedName: name,
    acceptedTypeGroups: [type],
  );
  if (file == null) return false;
  await generate(file.path);
  return true;
}

const _backupType = XTypeGroup(
  label: 'BusyBooks Backup',
  extensions: ['busybooks'],
);

Future<void> backupReadingData(
  BuildContext context, {
  bool restore = false,
}) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final navigator = Navigator.of(context, rootNavigator: true);
  // Restoring can replace Settings with Home before feedback is presented.
  BuildContext? feedbackContext() =>
      navigator.mounted ? navigator.overlay?.context : null;
  final database = container.read(readingDataStoreProvider);
  final settings = container.read(appSettingsControllerProvider.notifier);

  Future<bool> restoreFile(String? path) async {
    if (path == null || !context.mounted) return false;
    if (isIPad) await database.validateBackup(path);
    if (!context.mounted ||
        !await confirm(
          context,
          context.l10n.restore,
          context.l10n.restoreWarning,
          acceptLabel: context.l10n.restore,
        )) {
      return false;
    }
    await container.read(workspaceControllerProvider.notifier).navigate(
      () async {
        await settings.flush();
        await _closeWorkspace(container);
        await database.restore(path);
        try {
          await settings.applyRestoredPreferences(database);
        } catch (error) {
          throw OperationFailure(
            'applyRestoredPreferences',
            FailureKind.restorePreferencesPending,
            error.toString(),
          );
        } finally {
          await container
              .read(workspaceControllerProvider.notifier)
              .afterRestore();
        }
      },
    );
    return true;
  }

  try {
    final bool saved;
    if (restore) {
      if (isIPad) {
        final files = IPadDocuments.instance;
        saved = await files.transfer((directory) async {
          final path = await files.importBackup(directory);
          return restoreFile(path);
        });
      } else {
        final file = await openFile(acceptedTypeGroups: [_backupType]);
        saved = await restoreFile(file?.path);
      }
    } else {
      saved = await _exportReadingFile('BusyBooks.busybooks', _backupType, (
        path,
      ) async {
        await _flushReadingData(container);
        await settings.flush();
        await database.backup(
          path,
          preferences: container.read(appSettingsControllerProvider).data,
          overwrite: !isIPad,
        );
      });
    }
    final target = feedbackContext();
    if (saved && target != null && target.mounted) {
      BusyBooksToastOverlay.show(
        target,
        message: restore
            ? target.l10n.restoreComplete
            : target.l10n.backupComplete,
      );
    }
  } catch (e) {
    final target = feedbackContext();
    if (target != null && target.mounted) await showError(target, e);
  }
}

Future<void> externalLink(BuildContext context, String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null || !['https', 'http', 'mailto'].contains(uri.scheme)) return;
  if (await confirm(
    context,
    context.l10n.externalLink,
    '${context.l10n.externalWarning}\n\n$url',
  )) {
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }
}

Future<void> dictionary(
  BuildContext context,
  WidgetRef ref, {
  ReaderSelectionTarget? target,
}) async {
  final reader = ref.read(readerControllerProvider.notifier);
  final selection = target ?? await reader.controls.prepareLookup();
  if (!context.mounted) return;
  if (selection == null) {
    BusyBooksToastOverlay.show(context, message: context.l10n.selectText);
    return;
  }
  if (await confirm(
    context,
    context.l10n.lookUp,
    '${selection.text}\n\n${context.l10n.dictionarySource}',
    acceptLabel: context.l10n.lookUp,
  )) {
    if (context.mounted) await reader.controls.lookup(selection);
  }
}

Future<void> openDictionaryEntry(String url) async {
  await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
}

Future<void> bookProperties(
  BuildContext context,
  WidgetRef ref,
  Book book,
) async {
  final fields = {
    'title': TextEditingController(text: book.title),
    'author': TextEditingController(text: book.author),
    'series': TextEditingController(text: book.series),
    'seriesOrder': TextEditingController(
      text: book.seriesOrder == 0 ? '' : book.seriesOrder.toString(),
    ),
  };
  String? cover = book.cover;
  try {
    final result = await showBusyBooksModalDialog<bool>(
      context,
      builder: (c) => StatefulBuilder(
        builder: (c, setState) => BusyBooksDialogShell(
          title: c.l10n.properties,
          actions: [
            BusyBooksDialogButton(
              label: c.l10n.cancel,
              onPressed: () => Navigator.pop(c, false),
            ),
            BusyBooksDialogButton(
              label: c.l10n.save,
              suggested: true,
              onPressed: () => Navigator.pop(c, true),
            ),
          ],
          children: [
            BusyBooksGroupedList(
              children: [
                for (final key in fields.keys)
                  BusyBooksGroupedTextEntry(
                    label: switch (key) {
                      'title' => c.l10n.title,
                      'author' => c.l10n.author,
                      'series' => c.l10n.series,
                      _ => c.l10n.seriesOrder,
                    },
                    controller: fields[key],
                  ),
                BusyBooksActionRow(
                  title: c.l10n.chooseCover,
                  onTap: () async {
                    final file = await openFile(
                      acceptedTypeGroups: [
                        const XTypeGroup(
                          label: 'Image',
                          extensions: ['png', 'jpg', 'jpeg', 'webp', 'svg'],
                        ),
                      ],
                    );
                    if (file == null) return;
                    try {
                      final value = await ref
                          .read(readingDataStoreProvider)
                          .coverFromFile(file.path);
                      if (!c.mounted) return;
                      if (value == null) {
                        throw FormatException(c.l10n.invalidCover);
                      }
                      if (c.mounted) setState(() => cover = value);
                    } catch (error) {
                      if (c.mounted) await showError(c, error);
                    }
                  },
                ),
                BusyBooksActionRow(
                  title: c.l10n.removeCover,
                  onTap: () => setState(() => cover = null),
                ),
                BusyBooksActionRow(
                  title: c.l10n.language,
                  subtitle: book.language,
                ),
                BusyBooksActionRow(
                  title: c.l10n.format,
                  subtitle: book.format.toUpperCase(),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    if (result == true) {
      await ref
          .read(workspaceControllerProvider.notifier)
          .updateBook(
            book.id,
            BookProperties(
              title: fields['title']!.text.trim(),
              author: fields['author']!.text.trim(),
              series: fields['series']!.text.trim(),
              seriesOrder: num.tryParse(fields['seriesOrder']!.text) ?? 0,
              cover: cover,
              coverEdited: cover != book.cover || book.details.coverEdited,
            ),
          );
    }
  } finally {
    for (final field in fields.values) {
      field.dispose();
    }
  }
}
