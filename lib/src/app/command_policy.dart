import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../book_workspace/application/book_presentation.dart';
import '../book_workspace/application/book_sidebar_controller.dart';
import '../reading/application/reader_controller.dart';
import '../search/book_search_session.dart';
import '../workspace/workspace_controller.dart';
import 'app_navigation.dart';
import 'command_registry.dart';

extension SidebarPanelCommand on BookSidebarPanel {
  String get commandId => switch (this) {
    BookSidebarPanel.outline => BusyBooksCommandIds.outline,
    BookSidebarPanel.thumbnails => BusyBooksCommandIds.thumbnails,
    BookSidebarPanel.annotations => BusyBooksCommandIds.annotations,
    BookSidebarPanel.books => BusyBooksCommandIds.readerBooks,
  };
}

final sidebarCommands = Map<String, BookSidebarPanel>.unmodifiable({
  for (final panel in BookSidebarPanel.values) panel.commandId: panel,
});

bool canStepSearch(BookSearchState state) =>
    state.active &&
    state.category == BookSearchCategory.bookText &&
    state.query.isNotEmpty;

/// Menus, shortcuts and action search consult the same live policy. A command
/// can stay visible while it waits for a reader, selection or location.
final class AppCommandPolicy {
  const AppCommandPolicy(this.ref);
  final WidgetRef ref;
  String get path =>
      ref.read(appRouterProvider).routeInformationProvider.value.uri.path;
  String? get bookId => bookIdForRoute(path);

  CommandAvailability availability(String id, BusyBooksCommandScope scope) {
    if (!ref.context.mounted) return CommandAvailability.hidden;
    final route = path;
    final active = bookIdForRoute(route);
    if (scope == BusyBooksCommandScope.application) {
      return _application(id, route, active);
    }
    if (active == null) return CommandAvailability.hidden;
    final hasBook =
        ref.read(workspaceControllerProvider).bookById(active) != null;
    if (sidebarCommands[id] case final panel?) {
      if (panel == BookSidebarPanel.outline ||
          panel == BookSidebarPanel.annotations) {
        return CommandAvailability.enableIf(hasBook);
      }
      return CommandAvailability.showIf(
        hasBook &&
            ref.read(bookSidebarProvider(active).notifier).available(panel),
      );
    }
    return switch (id) {
      BusyBooksCommandIds.search => CommandAvailability.showIf(hasBook),
      BusyBooksCommandIds.bookProperties ||
      BusyBooksCommandIds.moveBook ||
      BusyBooksCommandIds.locateBook ||
      BusyBooksCommandIds.export => CommandAvailability.enableIf(hasBook),
      BusyBooksCommandIds.nextResult ||
      BusyBooksCommandIds.previousResult => CommandAvailability.enableIf(
        hasBook && canStepSearch(ref.read(bookSearchSessionProvider)),
      ),
      _ => _reader(id, active),
    };
  }

  CommandAvailability _application(String id, String route, String? active) {
    if (searchCategoryCommands[id] case final category?) {
      return CommandAvailability.showIf(
        ref
            .read(bookSearchSessionProvider.notifier)
            .categories
            .contains(category),
      );
    }
    final workspace = ref.read(workspaceControllerProvider);
    final collection = workspace.workspace?.editable == true;
    return switch (id) {
      BusyBooksCommandIds.searchHome => CommandAvailability.showIf(
        route == '/',
      ),
      BusyBooksCommandIds.searchCollection => CommandAvailability.showIf(
        route == '/workspace',
      ),
      BusyBooksCommandIds.settings => CommandAvailability.enableIf(
        route != '/settings',
      ),
      BusyBooksCommandIds.sidebar => CommandAvailability.showIf(
        route == '/' ||
            route == '/workspace' && workspace.workspace != null ||
            active != null && workspace.bookById(active) != null,
      ),
      BusyBooksCommandIds.backToCollection => CommandAvailability.showIf(
        active != null && collection,
      ),
      BusyBooksCommandIds.addBooks =>
        !collection
            ? CommandAvailability.hidden
            : CommandAvailability.enableIf(!workspace.loading),
      BusyBooksCommandIds.closeWorkspace => CommandAvailability.enableIf(
        workspace.workspace != null,
      ),
      BusyBooksCommandIds.refreshWorkspace => CommandAvailability.enableIf(
        collection && !workspace.loading,
      ),
      _ => CommandAvailability.enabled,
    };
  }

  CommandAvailability _reader(String id, String active) {
    final state = ref.read(readerControllerProvider);
    final reader = ref.read(readerControllerProvider.notifier);
    final reading =
        state.bookId == active &&
        state.surfaceVisible &&
        state.ready &&
        state.error == null;
    switch (id) {
      case BusyBooksCommandIds.readAloud:
        if (!reading || !reader.capabilities.narration) {
          return CommandAvailability.hidden;
        }
        if (state.selection != null) return CommandAvailability.enabled;
        final noText = state.location['noText'];
        return CommandAvailability.showIf(
          reader.book?.format == 'pdf' ? noText == false : noText != true,
        );
      case BusyBooksCommandIds.searchSelection:
      case BusyBooksCommandIds.copySelection:
      case BusyBooksCommandIds.dictionary:
      case BusyBooksCommandIds.highlight:
        if (!reading || !reader.textInteraction) {
          return CommandAvailability.hidden;
        }
        return CommandAvailability.enableIf(state.selection != null);
      case BusyBooksCommandIds.addRegion:
        if (!reading ||
            !(reader.capabilities.pageRegions ||
                reader.capabilities.illustrationRegions)) {
          return CommandAvailability.hidden;
        }
        return CommandAvailability.enableIf(reader.canBeginRegion);
    }
    return CommandAvailability.enableIf(
      reading &&
          switch (id) {
            BusyBooksCommandIds.back ||
            BusyBooksCommandIds.returnToPassage => state.canBack,
            BusyBooksCommandIds.forward => state.canForward,
            BusyBooksCommandIds.next => state.canNext,
            BusyBooksCommandIds.previous => state.canPrevious,
            BusyBooksCommandIds.bookmark => reader.canBookmark,
            _ => true,
          },
    );
  }
}
