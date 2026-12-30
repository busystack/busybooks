import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

import '../book_workspace/presentation/book_workspace_screen.dart';
import '../library/presentation/collection_screen.dart';
import '../platform/app_platform.dart';
import '../reading/application/reader_controller.dart';
import '../workspace/presentation/welcome_screen.dart';
import 'app_navigation.dart';
import 'settings_page.dart';
import 'settings_screen.dart';

export 'app_navigation.dart';

class _ReaderRouteObserver extends NavigatorObserver {
  _ReaderRouteObserver(this.reader);
  final ReaderController reader;
  int _revision = 0;

  Future<void> _showTop(bool visible, int revision) async {
    if (!visible) {
      await reader.show(false);
      return;
    }
    // Retained geometry belongs to the previous allocation. ReadingContent
    // measures the current visible pane after show requests a fresh viewport.
    final hidden = reader.setWorkspaceVisible(false);
    if (revision != _revision) {
      await hidden;
      return;
    }
    // Restore route intent before a dismissed dialog's continuation runs.
    // Native pixels remain fenced by the invalidated viewport acknowledgement.
    final shown = reader.show(true);
    await Future.wait<void>([hidden, shown]);
  }

  final _routes = <Route<dynamic>>[];
  bool? _pageVisible;
  void _sync() {
    final page = _routes.whereType<PageRoute<dynamic>>().lastOrNull;
    final visible = page?.settings.name == 'reader';
    if (visible == _pageVisible) return;
    _pageVisible = visible;
    unawaited(_showTop(visible, ++_revision));
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.add(route);
    _sync();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.remove(route);
    _sync();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.remove(route);
    _sync();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final index = oldRoute == null ? -1 : _routes.indexOf(oldRoute);
    if (index >= 0) {
      if (newRoute == null) {
        _routes.removeAt(index);
      } else {
        _routes[index] = newRoute;
      }
    }
    _sync();
  }

  @override
  void didChangeTop(
    Route<dynamic> topRoute,
    Route<dynamic>? previousTopRoute,
  ) => _sync();
}

final busyBooksRouting = appRouterProvider.overrideWith((ref) {
  final router = GoRouter(
    navigatorKey: rootNavigatorKey,
    initialLocation: '/',
    overridePlatformDefaultLocation: isIPad,
    observers: [
      if (hasDesktopHost)
        _ReaderRouteObserver(ref.read(readerControllerProvider.notifier)),
    ],
    redirect: (_, state) {
      if (hasDesktopHost) return null;
      final path = state.uri.path;
      if (isIPad &&
          RegExp(r'^/(read|notebook|split)/[a-f0-9]{64}$').hasMatch(path)) {
        return null;
      }
      // The navigation guard changes the route immediately before publishing
      // the new collection, so the previous workspace may still be null here.
      return const {'/', '/settings', '/workspace'}.contains(path) ? null : '/';
    },
    routes: [
      GoRoute(
        path: '/',
        pageBuilder: (c, s) => NoTransitionPage<void>(
          key: s.pageKey,
          name: 'welcome',
          child: const WelcomeScreen(),
        ),
      ),
      GoRoute(
        path: '/workspace',
        pageBuilder: (c, s) => NoTransitionPage<void>(
          key: s.pageKey,
          name: 'workspace',
          child: const CollectionScreen(),
        ),
      ),
      GoRoute(
        path: '/read/:id',
        pageBuilder: (c, s) => NoTransitionPage<void>(
          key: const ValueKey('book-workspace'),
          name: 'reader',
          child: BookWorkspaceScreen(
            id: s.pathParameters['id']!,
            showAnnotations: s.uri.queryParameters['panel'] == 'annotations',
          ),
        ),
      ),
      GoRoute(
        path: '/notebook/:id',
        redirect: (_, state) =>
            '/read/${state.pathParameters['id']}?panel=annotations',
      ),
      GoRoute(
        path: '/split/:id',
        redirect: (_, state) => '/read/${state.pathParameters['id']}',
      ),
      GoRoute(
        path: '/settings',
        pageBuilder: (c, s) => NoTransitionPage<void>(
          key: s.pageKey,
          name: 'settings',
          child: SettingsScreen(
            bookPreferences: s.uri.queryParameters['scope'] == 'book',
            initialPage:
                SettingsPage.values
                    .where((page) => page.name == s.uri.queryParameters['page'])
                    .firstOrNull ??
                SettingsPage.general,
          ),
        ),
      ),
    ],
  );
  ref.onDispose(router.dispose);
  return router;
});
