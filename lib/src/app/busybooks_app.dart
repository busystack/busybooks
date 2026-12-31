import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ubuntu_localizations/ubuntu_localizations.dart';

import '../../l10n/generated/app_localizations.dart';
import '../annotations/application/annotation_drafts.dart';
import '../annotations/presentation/annotation_actions.dart';
import '../book_workspace/application/book_presentation.dart';
import '../book_workspace/presentation/workspace_navigation.dart';
import '../core/operation_failure.dart';
import '../library/application/collection_view_controller.dart';
import '../platform/app_platform.dart';
import '../platform/gtk_animation_settings_service.dart';
import '../platform/gtk_header_icon_service.dart';
import '../platform/ipad_documents.dart';
import '../platform/speech_service.dart';
import '../reading/application/reader_controller.dart';
import '../reading/presentation/appearance_menu.dart';
import '../search/book_search_session.dart';
import '../search/book_search_widgets.dart';
import '../workspace/workspace_controller.dart';
import 'app_locale.dart';
import 'app_navigation.dart';
import 'app_settings.dart';
import 'app_theme.dart';
import 'busybooks_design.dart';
import 'busybooks_modal_surface.dart';
import 'busybooks_search_field.dart';
import 'busybooks_shortcuts.dart';
import 'busybooks_toast.dart';
import 'command_policy.dart';
import 'command_registry.dart';
import 'command_shortcuts.dart';
import 'desktop_frame.dart';
import 'keymap_controller.dart';
import 'localization.dart';
import 'product_actions.dart';
import 'settings_page.dart';
import 'shortcut_binding.dart';
import 'shortcut_capture.dart';
import 'startup_path.dart';
import 'system_accent.dart';
import 'window_control_service.dart';

class BusyBooksApp extends ConsumerStatefulWidget {
  const BusyBooksApp({super.key});
  @override
  ConsumerState<BusyBooksApp> createState() => _BusyBooksAppState();
}

class _BusyBooksAppState extends ConsumerState<BusyBooksApp> {
  final _input = const MethodChannel('com.busybooks.app/asset_input');
  StreamSubscription<Map<String, dynamic>>? _events;
  bool startup = false;
  bool _goingHome = false;

  Future<void> _goHome(BuildContext context) async {
    if (_goingHome) return;
    _goingHome = true;
    try {
      await closeWorkspace(context, ref);
    } finally {
      _goingHome = false;
    }
  }

  WindowControlService? _windowControls;
  AppLifecycleListener? _lifecycle;
  StreamSubscription<void>? _documentEvents;
  bool _receiving = false, _pending = false;

  Future<void> _receiveDocuments() async {
    _pending = true;
    if (_receiving) return;
    _receiving = true;
    try {
      while (mounted && _pending) {
        _pending = false;
        final target = rootNavigatorKey.currentState?.overlay?.context;
        if (target == null || !target.mounted) return;
        // Authorization can wait on a provider. A route excursion while
        // waiting invalidates even a request that returns to the same URI.
        final owner = NavigationGuard(ref.read(appRouterProvider));
        try {
          final grant = await IPadDocuments.instance.next();
          if (grant == null) continue;
          _pending = true;
          if (target.mounted && mounted && owner.current) {
            await openPaths(target, ref, document: grant);
          }
        } on OperationFailure catch (error) {
          // The failed URL was consumed. Continue with any later requests.
          _pending = true;
          if (target.mounted && owner.current) await showError(target, error);
        } finally {
          owner.dispose();
        }
      }
    } finally {
      _receiving = false;
    }
  }

  Future<void> _flushSettings() async {
    final settings = ref.read(appSettingsControllerProvider.notifier);
    try {
      await Future.wait([
        settings.flush(),
        if (ref.exists(annotationDraftsProvider))
          ref.read(annotationDraftsProvider.notifier).flush(),
        if (ref.exists(readerControllerProvider) &&
            ref.read(readerControllerProvider).ready)
          ref.read(readerControllerProvider.notifier).flush(),
      ]);
    } catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(exception: error, stack: stack),
      );
      final context = rootNavigatorKey.currentContext;
      if (context != null && context.mounted) await showError(context, error);
    }
  }

  @override
  void initState() {
    super.initState();
    if (!hasDesktopHost) {
      // Writes start at the edit. Never wait for a final close notification
      // or reopen the worker when the scene becomes active again.
      if (Platform.isIOS) {
        _documentEvents = IPadDocuments.instance.incoming.listen(
          (_) => unawaited(_receiveDocuments()),
        );
      }
      _lifecycle = AppLifecycleListener(
        onInactive: () => unawaited(_flushSettings()),
      );
      return;
    }
    final window = ref.read(windowControlServiceProvider);
    _windowControls = window;
    unawaited(window.initialize());
    window.registerCloseHandler(() async {
      try {
        await ref.read(workspaceControllerProvider.notifier).navigate(() async {
          await ref.read(narrationControllerProvider.notifier).stop();
          await ref.read(annotationDraftsProvider.notifier).flush();
          await ref.read(readerControllerProvider.notifier).close();
          await ref.read(appSettingsControllerProvider.notifier).flush();
          await ref.read(speechServiceProvider).dispose();
          await ref.read(readingDataStoreProvider).close();
          await window.closeWindow();
        });
      } catch (e) {
        final context = rootNavigatorKey.currentContext;
        if (context != null && context.mounted) await showError(context, e);
      }
    });
    _input.setMethodCallHandler((call) async {
      if (call.method == 'assetFilesDropped' || call.method == 'filesOpened') {
        final paths = (call.arguments as List).cast<String>();
        final context = rootNavigatorKey.currentContext;
        if (context != null && context.mounted) {
          await openPaths(context, ref, paths: paths);
        }
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_input.invokeMethod<void>('ready'));
    });
    _events = ref.read(readerControllerProvider.notifier).events.stream.listen((
      event,
    ) {
      if (event['type'] == 'key') unawaited(_nativeKey(event));
      if (event['type'] == 'readingSettings') {
        final context = rootNavigatorKey.currentContext;
        if (context != null && context.mounted) {
          unawaited(
            openSettings(
              context,
              ref,
              page: SettingsPage.reading,
              bookPreferences: true,
            ),
          );
        }
      }
    });
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    unawaited(_documentEvents?.cancel());
    if (_windowControls != null) _input.setMethodCallHandler(null);
    unawaited(_events?.cancel());
    _windowControls?.unregisterCloseHandler();
    super.dispose();
  }

  BusyBooksCommandRegistry _registry(BuildContext context) {
    context = rootNavigatorKey.currentState?.overlay?.context ?? context;
    late final reader = ref.read(readerControllerProvider.notifier);
    final origin = ref
        .read(appRouterProvider)
        .routeInformationProvider
        .value
        .uri;
    final workspaceId = ref.read(workspaceControllerProvider).workspace?.id;
    final session =
        isIPad &&
            ref.exists(readerControllerProvider) &&
            ref.read(readerControllerProvider).ready
        ? reader.sessionId
        : null;
    bool ownsContext() =>
        mounted &&
        (session == null || reader.sessionId == session) &&
        ref.read(appRouterProvider).routeInformationProvider.value.uri ==
            origin &&
        ref.read(workspaceControllerProvider).workspace?.id == workspaceId;
    final policy = AppCommandPolicy(ref);
    bool temporary() =>
        isIPad &&
        MediaQuery.sizeOf(context).width <
            BusyBooksSizes.workspaceSidebarBreakpoint;
    Future<void> openSearch([BookSearchCategory? category]) {
      final first = isIPad && !ref.exists(bookSearchSessionProvider);
      final search = ref.read(bookSearchSessionProvider.notifier);
      if (first) setState(() {});
      return search.open(
        category: category,
        scope: category == null || category == BookSearchCategory.actions
            ? null
            : search.defaultScope(category),
        actions: bookSearchActions(context, _registry(context)),
      );
    }

    final actions = <String, BusyBooksCommandCallback>{
      BusyBooksCommandIds.bookProperties: () async {
        final book = ref
            .read(workspaceControllerProvider)
            .bookById(policy.bookId);
        if (book != null) await bookProperties(context, ref, book);
      },
      BusyBooksCommandIds.moveBook: () async {
        final book = ref
            .read(workspaceControllerProvider)
            .bookById(policy.bookId);
        if (book != null) await moveBook(context, ref, book);
      },
      BusyBooksCommandIds.locateBook: () =>
          locateBook(context, ref, policy.bookId!),
      BusyBooksCommandIds.open: () => openPaths(context, ref),
      BusyBooksCommandIds.openCollection: () => openCollection(context, ref),
      BusyBooksCommandIds.createCollection: () =>
          createCollection(context, ref),
      BusyBooksCommandIds.addBooks: () => addExistingBooks(context, ref),
      BusyBooksCommandIds.closeWorkspace: () => _goHome(context),
      BusyBooksCommandIds.refreshWorkspace: () =>
          ref.read(workspaceControllerProvider.notifier).refreshWorkspace(),
      BusyBooksCommandIds.welcome: () => _goHome(context),
      BusyBooksCommandIds.settings: () => openSettings(context, ref),
      BusyBooksCommandIds.fullScreen: () =>
          ref.read(windowControlServiceProvider).toggleFullScreen(),
      for (final entry in sidebarCommands.entries)
        entry.key: () async {
          ref
              .read(bookSearchSessionProvider.notifier)
              .close(restoreFocus: false);
          await ref
              .read(bookSidebarProvider(policy.bookId!).notifier)
              .selectPanel(entry.value, temporary: temporary());
        },
      BusyBooksCommandIds.searchHome: openSearch,
      BusyBooksCommandIds.search: openSearch,
      BusyBooksCommandIds.searchCollection: () =>
          openSearch(BookSearchCategory.books),
      for (final entry in searchCategoryCommands.entries)
        entry.key: () => openSearch(entry.value),
      BusyBooksCommandIds.sidebar: () async {
        late final search = ref.read(bookSearchSessionProvider.notifier);
        final searchState =
            hasDesktopHost || ref.exists(bookSearchSessionProvider)
            ? ref.read(bookSearchSessionProvider)
            : const BookSearchState();
        bool ownsSearch() {
          if (!mounted || !ownsContext()) return false;
          final current = ref.read(bookSearchSessionProvider);
          return current.active == searchState.active &&
              current.focusRequest == searchState.focusRequest;
        }

        final bookId = policy.bookId;
        if (bookId != null) {
          final provider = bookSidebarProvider(bookId);
          if (isIPad && searchState.active) {
            search.close();
            return;
          }
          final compact = temporary();
          final browsingOpen = ref.read(provider).visible(compact);
          if (browsingOpen || !searchState.active) {
            await ref
                .read(provider.notifier)
                .setOpen(
                  !browsingOpen,
                  isCurrent: ownsSearch,
                  temporary: compact,
                );
          }
          if (searchState.active && ownsSearch() && !ref.read(provider).open) {
            search.close();
          }
          return;
        }

        final narrow =
            MediaQuery.sizeOf(context).width <
            BusyBooksSizes.workspaceSidebarBreakpoint;
        Future<void>? save;
        if (!narrow) {
          final browsingOpen = ref
              .read(appSettingsControllerProvider)
              .workspaceSidebarOpen;
          final show = !(browsingOpen || searchState.active);
          if (show != browsingOpen) {
            save = ref.read(appSettingsControllerProvider.notifier).update({
              'sidebar': show,
            });
          }
        } else if (policy.path == '/') {
          final provider = welcomeSidebarOverlayProvider;
          ref
              .read(provider.notifier)
              .setOpen(!(ref.read(provider) || searchState.active));
        } else if (workspaceId != null) {
          final provider = collectionViewProvider(workspaceId);
          ref
              .read(provider.notifier)
              .update(
                sidebarOverlayOpen:
                    !(ref.read(provider).sidebarOverlayOpen ||
                        searchState.active),
              );
        }
        if (searchState.active) {
          search.close();
        }
        await save;
      },
      BusyBooksCommandIds.backToCollection: () =>
          returnToWorkspace(context, ref),
      BusyBooksCommandIds.returnToPassage: () => reader.send('back'),
      BusyBooksCommandIds.nextResult: () =>
          _activateSearchStep(context, policy.bookId!, 1),
      BusyBooksCommandIds.previousResult: () =>
          _activateSearchStep(context, policy.bookId!, -1),
      BusyBooksCommandIds.addRegion: () => reader.beginRegion(),
      BusyBooksCommandIds.appearance: () =>
          showReadingAppearanceMenu(context, reader, isCurrent: ownsContext),
      BusyBooksCommandIds.bookmark: () => reader.toggleBookmark(
        confirmRemoval: () => confirmAnnotationRemoval(context),
      ),
      BusyBooksCommandIds.highlight: () => reader.highlight(),
      BusyBooksCommandIds.searchSelection: () =>
          reader.controls.searchSelection(),
      BusyBooksCommandIds.copySelection: () async {
        final target = reader.controls.captureSelection(
          preserveWhitespace: true,
        );
        if (target != null) {
          await Clipboard.setData(ClipboardData(text: target.text));
        }
      },
      BusyBooksCommandIds.dictionary: () => dictionary(context, ref),
      BusyBooksCommandIds.readAloud: () => ref
          .read(narrationControllerProvider.notifier)
          .start(passage: reader.controls.captureSelection()?.passage),
      BusyBooksCommandIds.next: () => reader.send('next'),
      BusyBooksCommandIds.previous: () => reader.send('previous'),
      BusyBooksCommandIds.back: () => reader.send('back'),
      BusyBooksCommandIds.forward: () => reader.send('forward'),
      BusyBooksCommandIds.export: () => exportBook(
        context,
        ref,
        ref.read(workspaceControllerProvider).bookById(policy.bookId)!,
      ),
    };
    final defaults = BusyBooksCommandCatalog.create(
      labels: {
        if (isIPad) BusyBooksCommandIds.dictionary: (c) => c.l10n.lookUp,
        BusyBooksCommandIds.bookmark: (c) =>
            reader.bookmarked ? c.l10n.removeBookmark : c.l10n.bookmark,
        BusyBooksCommandIds.appearance: (c) =>
            ref.read(readerControllerProvider).fixed
            ? c.l10n.viewOptions
            : c.l10n.appearance,
      },
      executions: {
        for (final entry in actions.entries)
          entry.key: () async {
            if (!ownsContext()) return;
            await runAppAction(context, entry.value);
          },
      },
      policy: policy.availability,
    );
    if (!hasDesktopHost) {
      final supported = {
        ...sidebarCommands.keys,
        ...searchCategoryCommands.keys,
        BusyBooksCommandIds.searchHome,
        BusyBooksCommandIds.searchCollection,
        BusyBooksCommandIds.search,
        BusyBooksCommandIds.nextResult,
        BusyBooksCommandIds.previousResult,
        BusyBooksCommandIds.bookmark,
        BusyBooksCommandIds.highlight,
        BusyBooksCommandIds.readAloud,
        BusyBooksCommandIds.export,
        BusyBooksCommandIds.addRegion,
        BusyBooksCommandIds.dictionary,
        BusyBooksCommandIds.appearance,
        BusyBooksCommandIds.returnToPassage,
        BusyBooksCommandIds.forward,
        BusyBooksCommandIds.back,
        BusyBooksCommandIds.open,
        BusyBooksCommandIds.addBooks,
        BusyBooksCommandIds.locateBook,
        BusyBooksCommandIds.backToCollection,
        BusyBooksCommandIds.next,
        BusyBooksCommandIds.previous,
        BusyBooksCommandIds.openCollection,
        BusyBooksCommandIds.createCollection,
        BusyBooksCommandIds.settings,
        BusyBooksCommandIds.welcome,
        BusyBooksCommandIds.closeWorkspace,
        BusyBooksCommandIds.sidebar,
      };
      final shortcuts = <String, BusyBooksKeyBinding>{
        BusyBooksCommandIds.open: const BusyBooksKeyBinding(
          LogicalKeyboardKey.keyO,
          meta: true,
        ),
        for (final id in [
          BusyBooksCommandIds.search,
          BusyBooksCommandIds.searchHome,
          BusyBooksCommandIds.searchCollection,
        ])
          id: const BusyBooksKeyBinding(LogicalKeyboardKey.keyF, meta: true),
        BusyBooksCommandIds.copySelection: const BusyBooksKeyBinding(
          LogicalKeyboardKey.keyC,
          meta: true,
        ),
        BusyBooksCommandIds.next: const BusyBooksKeyBinding(
          LogicalKeyboardKey.pageDown,
        ),
        BusyBooksCommandIds.previous: const BusyBooksKeyBinding(
          LogicalKeyboardKey.pageUp,
        ),
        BusyBooksCommandIds.addRegion: const BusyBooksKeyBinding(
          LogicalKeyboardKey.keyR,
          shift: true,
          meta: true,
        ),
        BusyBooksCommandIds.bookmark: const BusyBooksKeyBinding(
          LogicalKeyboardKey.keyB,
          meta: true,
        ),
      };
      return BusyBooksCommandRegistry([
        for (final command in [
          ...defaults.commands.where(
            (command) => supported.contains(command.id),
          ),
          for (final id in [
            BusyBooksCommandIds.copySelection,
            BusyBooksCommandIds.searchSelection,
          ])
            BusyBooksCommand(
              id: id,
              label: (c) => id == BusyBooksCommandIds.copySelection
                  ? c.l10n.copyShort
                  : c.l10n.searchThisBook,
              category: (c) => c.l10n.reader,
              scope: BusyBooksCommandScope.documentView,
              policy: policy.availability,
              execute: () async {
                if (ownsContext()) await runAppAction(context, actions[id]!);
              },
            ),
        ])
          command.withShortcut(switch (shortcuts[command.id]) {
            final binding? => BusyBooksShortcutDefinition(
              label: binding.label.replaceFirst('Super+', '⌘'),
              activator: binding.activator,
            ),
            _ => null,
          }),
      ]);
    }
    return effectiveCommandRegistry(
      defaults,
      ref.read(appSettingsControllerProvider).shortcutOverrides,
    );
  }

  Future<void> _activateSearchStep(
    BuildContext context,
    String bookId,
    int delta,
  ) async {
    final controller = ref.read(bookSearchSessionProvider.notifier);
    if (!await controller.selectOccurrence(delta) || !context.mounted) return;
    final result = controller.selectedResult;
    if (result != null) {
      await activateBookSearchResult(
        context,
        ref,
        result,
        ref.read(bookSearchSessionProvider).generation,
      );
    }
  }

  Future<void> _nativeKey(Map<String, dynamic> e) async {
    final context = rootNavigatorKey.currentContext;
    if (context == null || !context.mounted) return;
    if (BusyBooksShortcutCapture.suppressing || busyBooksTextInputComposing()) {
      return;
    }
    final binding = BusyBooksKeyBinding.fromNativeEvent(e);
    if (binding == null) return;
    final repeat = e['repeat'] == true;
    if (binding.key == LogicalKeyboardKey.escape) {
      if (!repeat && ref.read(bookSearchSessionProvider).active) {
        ref.read(bookSearchSessionProvider.notifier).close();
      }
      return;
    }
    final registry = _registry(context);
    final command = registry.commandForNativeBinding(binding, repeat: repeat);
    if (command != null) {
      await runAppAction(context, () => registry.execute(command.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(appSettingsControllerProvider),
        router = ref.watch(appRouterProvider);
    final accent = hasDesktopHost
        ? ref.watch(systemAccentColorProvider).asData?.value ??
              ref.watch(initialSystemAccentColorProvider) ??
              busyBooksDefaultAccentColor
        : busyBooksDefaultAccentColor;
    final animations = hasDesktopHost
        ? ref.watch(gtkAnimationsEnabledProvider).asData?.value
        : null;
    return MaterialApp.router(
      title: 'BusyBooks',
      debugShowCheckedModeBanner: false,
      routerConfig: router,
      theme: buildBusyBooksTheme(
        brightness: Brightness.light,
        accentColor: accent,
      ),
      darkTheme: buildBusyBooksTheme(
        brightness: Brightness.dark,
        accentColor: accent,
      ),
      themeMode: settings.themeMode,
      locale: settings.data['locale'] is String
          ? Locale(settings.data['locale'] as String)
          : null,
      supportedLocales: AppLocalizations.supportedLocales,
      localeListResolutionCallback: resolveBusyBooksLocales,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        UbuntuLocalizations.delegate,
      ],
      builder: (context, child) {
        if (!startup) {
          startup = true;
          WidgetsBinding.instance.addPostFrameCallback((_) async {
            if (!mounted) return;
            if (Platform.isIOS) await _receiveDocuments();
            if (!mounted) return;
            final paths = ref.read(startupPathsProvider);
            if (hasDesktopHost && paths.isNotEmpty) {
              await ref.read(workspaceControllerProvider.notifier).refresh();
              final target = rootNavigatorKey.currentState?.overlay?.context;
              if (target != null && target.mounted) {
                await openPaths(target, ref, paths: paths);
              }
            }
            if (ref.read(startupAppSettingsProvider).error != null &&
                context.mounted) {
              await showErrorMessage(
                rootNavigatorKey.currentContext!,
                context.l10n.appDataError,
              );
            }
          });
        }
        return Consumer(
          builder: (context, ref, _) {
            ref.watch(appLocationProvider);
            if (!hasDesktopHost) {
              final path = router.routeInformationProvider.value.uri.path;
              final id = RegExp(r'^/read/[a-f0-9]{64}$').hasMatch(path)
                  ? bookIdForRoute(path)
                  : null;
              if (id != null) {
                ref.watch(
                  readerControllerProvider.select(
                    (s) => (
                      s.bookId,
                      s.ready,
                      s.error == null,
                      s.surfaceVisible,
                      s.selection != null,
                    ),
                  ),
                );
                ref.watch(bookSearchSessionProvider.select(canStepSearch));
              }
              ref.watch(
                workspaceControllerProvider.select((s) => s.workspace?.id),
              );
              final registry = _registry(context);
              return BusyBooksCommandRegistryScope(
                registry: registry,
                child: BusyBooksCommandShortcuts(
                  shortcuts: registry.shortcutIntents(
                    scopes: {
                      BusyBooksCommandScope.application,
                      if (id != null) BusyBooksCommandScope.documentView,
                    },
                    intentFor: BusyBooksCommandIntent.new,
                  ),
                  child: Actions(
                    actions: {
                      BusyBooksCommandIntent:
                          CallbackAction<BusyBooksCommandIntent>(
                            onInvoke: (intent) {
                              final nav = rootNavigatorKey.currentState;
                              if (nav != null && !nav.canPop()) {
                                unawaited(registry.execute(intent.commandId));
                              }
                              return null;
                            },
                          ),
                    },
                    child: BusyBooksModalSurfaceScope(
                      cover: () async {
                        if (!ref.exists(readerControllerProvider)) {
                          return () async {};
                        }
                        return ref
                            .read(readerControllerProvider.notifier)
                            .coverForModal();
                      },
                      child: applicationFrame(
                        BusyBooksToastOverlay(child: child!),
                      ),
                    ),
                  ),
                ),
              );
            }
            final id = bookIdForRoute(
              router.routeInformationProvider.value.uri.path,
            );
            ref.watch(
              readerControllerProvider.select(
                (s) => (
                  s.bookId,
                  s.ready,
                  s.surfaceVisible,
                  s.error == null,
                  s.canBack,
                  s.canForward,
                  s.canNext,
                  s.canPrevious,
                  s.selection != null,
                  s.location['noText'] == true,
                  s.canBookmark,
                  s.regionAvailable,
                ),
              ),
            );
            ref.watch(
              workspaceControllerProvider.select(
                (s) => (
                  s.workspace?.id,
                  s.workspace?.kind,
                  s.loading,
                  s.bookById(id)?.format,
                ),
              ),
            );
            ref.watch(bookSearchSessionProvider.select(canStepSearch));
            final registry = _registry(context);
            return MediaQuery(
              data: MediaQuery.of(context).copyWith(
                disableAnimations:
                    MediaQuery.disableAnimationsOf(context) ||
                    animations == false,
              ),
              child: BusyBooksCommandRegistryScope(
                registry: registry,
                child: Focus(
                  onKeyEvent: (_, event) {
                    if (event is KeyDownEvent &&
                        event.logicalKey == LogicalKeyboardKey.escape &&
                        !busyBooksTextInputComposing() &&
                        ref.read(bookSearchSessionProvider).active) {
                      ref.read(bookSearchSessionProvider.notifier).close();
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  child: BusyBooksCommandShortcuts(
                    shortcuts: registry.shortcutIntents(
                      scopes: {
                        BusyBooksCommandScope.application,
                        if (bookIdForRoute(
                              router.routeInformationProvider.value.uri.path,
                            ) !=
                            null)
                          BusyBooksCommandScope.documentView,
                      },
                      intentFor: BusyBooksCommandIntent.new,
                    ),
                    child: Actions(
                      actions: {
                        BusyBooksCommandIntent:
                            CallbackAction<BusyBooksCommandIntent>(
                              onInvoke: (intent) {
                                unawaited(
                                  runAppAction(
                                    context,
                                    () => registry.execute(intent.commandId),
                                  ),
                                );
                                return null;
                              },
                            ),
                      },
                      child: GtkHeaderIconScope(
                        service: ref.watch(gtkHeaderIconServiceProvider),
                        child: BusyBooksModalSurfaceScope(
                          cover: ref
                              .read(readerControllerProvider.notifier)
                              .coverForModal,
                          child: BusyBooksToastOverlay(
                            child: applicationFrame(
                              child ?? const SizedBox.shrink(),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}
