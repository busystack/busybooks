import 'package:yaru/yaru.dart';

import 'dart:async';
import 'dart:math' as math;

import '../../annotations/presentation/annotation_presentation.dart';
import '../../annotations/presentation/annotation_swatch.dart';
import '../../library/domain/book.dart';
import '../../app/command_menu.dart';
import '../../app/ipad_menu.dart';
import '../../app/command_policy.dart';
import 'reading_location_control.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/busybooks_design.dart';
import '../../app/busybooks_glyphs.dart';
import '../../app/product_actions.dart';
import '../../platform/app_platform.dart';
import '../../app/busybooks_search_field.dart';
import '../../app/command_registry.dart';
import '../../app/linux/linux_page_frame.dart';
import '../../app/localization.dart';
import '../../app/failure_messages.dart';
import '../../reading/application/reader_controller.dart';
import '../../reading/domain/reading_navigation.dart';
import '../../reading/presentation/reader_screen.dart';
import '../../reading/presentation/reader_sidebar.dart';
import '../../search/book_search_session.dart';
import '../../search/book_search_widgets.dart';
import '../../workspace/workspace_controller.dart';
import '../application/book_sidebar_controller.dart';
import 'book_header.dart';

/// The same book element retains the reader while its sidebar changes.
class BookWorkspaceScreen extends ConsumerStatefulWidget {
  const BookWorkspaceScreen({
    super.key,
    required this.id,
    this.showAnnotations = false,
  });
  final String id;
  final bool showAnnotations;
  @override
  ConsumerState<BookWorkspaceScreen> createState() =>
      _BookWorkspaceScreenState();
}

class _BookWorkspaceScreenState extends ConsumerState<BookWorkspaceScreen> {
  Object? _error;
  bool _loading = true;
  int _loadRevision = 0;
  bool? _readerVisible;
  // Keep the publication child stable when toolbar state changes. It watches
  // its own session, geometry and failure state.
  late ReadingContent _publication = _content();
  ReadingContent _content() => ReadingContent(
    key: ValueKey('reading-${widget.id}'),
    id: widget.id,
    active: true,
    visible: true,
    focusOnOpen: false,
  );

  final _menuRevision = ValueNotifier(0);

  @override
  void dispose() {
    _menuRevision.value++;
    _menuRevision.dispose();
    FocusManager.instance.removeEarlyKeyEventHandler(_regionKey);
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    if (isIPad) FocusManager.instance.addEarlyKeyEventHandler(_regionKey);
    Future.microtask(() {
      if (mounted) unawaited(_load());
    });
  }

  KeyEventResult _regionKey(KeyEvent event) {
    final keys = HardwareKeyboard.instance;
    if (!mounted ||
        event is KeyUpEvent ||
        keys.isMetaPressed ||
        keys.isAltPressed ||
        ModalRoute.of(context)?.isCurrent != true ||
        busyBooksTextInputComposing() ||
        ref.read(bookSearchSessionProvider).active ||
        ref.read(readerControllerProvider).bookId != widget.id) {
      return KeyEventResult.ignored;
    }
    return ref
            .read(readerControllerProvider.notifier)
            .handleRegionKey(
              event,
              shift: keys.isShiftPressed,
              control: keys.isControlPressed,
            )
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  @override
  void didUpdateWidget(covariant BookWorkspaceScreen old) {
    super.didUpdateWidget(old);
    if (old.id != widget.id) {
      _publication = _content();
      _menuRevision.value++;
      unawaited(
        ref.read(readerControllerProvider.notifier).setWorkspaceVisible(false),
      );
      _readerVisible = null;
      _loading = true;
      Future.microtask(() {
        if (mounted) unawaited(_load());
      });
    }
    if (old.id == widget.id && !old.showAnnotations && widget.showAnnotations) {
      Future.microtask(_openRequestedSidebar);
    }
  }

  Future<void> _openRequestedSidebar() async {
    if (!mounted || !widget.showAnnotations) return;
    await ref
        .read(bookSidebarProvider(widget.id).notifier)
        .selectPanel(
          BookSidebarPanel.annotations,
          temporary:
              isIPad &&
              MediaQuery.sizeOf(context).width <
                  BusyBooksSizes.workspaceSidebarBreakpoint,
        );
  }

  Future<void> _load() async {
    final revision = ++_loadRevision, id = widget.id;
    _loading = true;
    _error = null;
    try {
      final workspace = ref.read(workspaceControllerProvider.notifier);
      if (ref.read(workspaceControllerProvider).openedBook?.id != id) {
        await workspace.loadBook(
          id,
          activate: true,
          isCurrent: () =>
              mounted && revision == _loadRevision && widget.id == id,
        );
      }
      if (!mounted || revision != _loadRevision) return;
      await _openRequestedSidebar();
    } catch (error) {
      if (mounted && revision == _loadRevision) _error = error;
    }
    if (mounted && revision == _loadRevision) setState(() => _loading = false);
  }

  static const _loadingIndicator = Center(
    child: YaruCircularProgressIndicator(),
  );

  Widget _ipadWorkspace(BuildContext context) {
    final (title, loading) = ref.watch(
      workspaceControllerProvider.select(
        (s) => (s.bookById(widget.id)?.title, s.loading),
      ),
    );
    final l = context.l10n;
    ref.watch(
      readerControllerProvider.select(
        (s) => (
          s.bookId,
          s.ready,
          s.error,
          s.failures[ReaderOperation.open]?.destination,
          s.location,
          s.pages,
          s.labels,
          s.navigation,
          s.fixed,
          s.selection != null,
          s.selection?['programmatic'],
          s.canBookmark,
          s.regionAvailable,
          s.surfaceVisible,
        ),
      ),
    );
    final state = ref.read(readerControllerProvider);
    final reader = ref.read(readerControllerProvider.notifier);
    final sidebar = ref.watch(
      bookSidebarProvider(widget.id).select((s) => (s.open, s.temporaryOpen)),
    );
    final anchor = state.location['anchor'];
    if (anchor is Map) {
      final location = anchor.cast<String, dynamic>();
      ref.watch(
        workspaceControllerProvider.select(
          (workspace) => workspace.annotations.any(
            (a) =>
                a.kind == AnnotationKind.bookmark &&
                a.bookId == widget.id &&
                sameBookmarkLocation(a.anchor, location),
          ),
        ),
      );
    }
    final search = ref.watch(
      bookSearchSessionProvider.select(
        (s) => (active: s.active, category: s.category),
      ),
    );
    final commands = BusyBooksCommandRegistryScope.maybeOf(context)!;
    final colors = BusyBooksSurfaceColors.of(context);
    final compact =
        MediaQuery.sizeOf(context).width <
        BusyBooksSizes.workspaceSidebarBreakpoint;
    final open = search.active || (compact ? sidebar.$2 : sidebar.$1);
    final covered = compact && open;

    void dismiss() {
      if (search.active) {
        ref.read(bookSearchSessionProvider.notifier).close();
      } else {
        unawaited(commands.execute(BusyBooksCommandIds.sidebar));
      }
    }

    Widget action(
      String id,
      IconData icon, {
      Key? key,
      String? label,
      bool selected = false,
    }) {
      final command = commands[id]!;
      return BusyBooksHeaderIconButton(
        key: key,
        tooltip: label ?? command.label(context),
        shortcut: command.shortcut?.label,
        icon: icon,
        selected: selected,
        transparent: true,
        onPressed: command.canExecute ? () => commands.execute(id) : null,
      );
    }

    final canStep =
        search.category == BookSearchCategory.bookText && search.active;
    final active =
        state.bookId == widget.id && state.ready && state.error == null;
    // Reader capabilities arrive after the toolbar. Opening a menu in that
    // gap would show the old commands and immediately dismiss on readiness.
    // Keep Open and Locate available when loading actually fails.
    final awaitingReader =
        !active &&
        _error == null &&
        state.failures[ReaderOperation.open]?.destination != widget.id &&
        (state.bookId != widget.id || state.error == null);
    final backToCollection = commands[BusyBooksCommandIds.backToCollection]!
        .visible();
    final narrow = MediaQuery.sizeOf(context).width < 560;
    final header = Row(
      children: [
        if (!search.active) ...[
          if (!narrow || !backToCollection)
            action(
              BusyBooksCommandIds.welcome,
              BusyBooksGlyphs.home,
              key: const ValueKey('book-home'),
            ),
          if (backToCollection)
            action(
              BusyBooksCommandIds.backToCollection,
              BusyBooksGlyphs.folder,
            ),
          action(
            BusyBooksCommandIds.sidebar,
            BusyBooksGlyphs.sidebar,
            label: open ? l.hideSidebar : l.showSidebar,
            selected: open,
          ),
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                title ?? l.reader,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          ),
          action(
            BusyBooksCommandIds.search,
            BusyBooksGlyphs.search,
            label: l.search,
          ),
          action(
            BusyBooksCommandIds.bookmark,
            BusyBooksGlyphs.bookmark,
            selected: active && reader.bookmarked,
          ),
          if (!narrow)
            action(
              BusyBooksCommandIds.appearance,
              state.fixed ? BusyBooksGlyphs.fitWidth : BusyBooksGlyphs.font,
            ),
          if (awaitingReader)
            BusyBooksHeaderIconButton(
              tooltip: l.moreActions,
              icon: BusyBooksGlyphs.menuHorizontal,
              onPressed: null,
            )
          else
            BusyBooksHeaderPopupMenuButton<String>(
              key: ValueKey((widget.id, reader.sessionId)),
              tooltip: l.moreActions,
              icon: BusyBooksGlyphs.menuHorizontal,
              itemBuilder: (c) => [
                if (narrow)
                  commands.menuItem(
                    c,
                    BusyBooksCommandIds.appearance,
                    icon: BusyBooksGlyphs.font,
                  ),
                if (commands[BusyBooksCommandIds.addRegion]!.visible())
                  commands.menuItem(
                    c,
                    BusyBooksCommandIds.addRegion,
                    icon: BusyBooksGlyphs.selectAll,
                  ),
                if (commands[BusyBooksCommandIds.readAloud]?.visible() == true)
                  commands.menuItem(
                    c,
                    BusyBooksCommandIds.readAloud,
                    icon: BusyBooksGlyphs.play,
                  ),
                for (final id in sidebarCommands.keys)
                  if (commands[id]!.visible()) commands.menuItem(c, id),
                const PopupMenuDivider(),
                if (narrow && backToCollection)
                  commands.menuItem(
                    c,
                    BusyBooksCommandIds.welcome,
                    icon: BusyBooksGlyphs.home,
                  ),
                commands.menuItem(
                  c,
                  BusyBooksCommandIds.open,
                  icon: BusyBooksGlyphs.documentOpen,
                ),
                if (commands[BusyBooksCommandIds.export]?.visible() == true)
                  commands.menuItem(
                    c,
                    BusyBooksCommandIds.export,
                    icon: BusyBooksGlyphs.save,
                  ),
                commands.menuItem(c, BusyBooksCommandIds.locateBook),
              ],
              onSelected: commands.execute,
            ),
        ] else ...[
          const Expanded(child: BookSearchHeaderField()),
          if (canStep) ...[
            action(BusyBooksCommandIds.previousResult, BusyBooksGlyphs.upArrow),
            action(BusyBooksCommandIds.nextResult, BusyBooksGlyphs.downArrow),
          ],
          BusyBooksHeaderIconButton(
            tooltip: l.closeSearch,
            icon: BusyBooksGlyphs.close,
            onPressed: dismiss,
          ),
        ],
      ],
    );
    final footer = Row(
      children: [
        action(
          BusyBooksCommandIds.previous,
          BusyBooksGlyphs.headerBackFor(Directionality.of(context)),
          key: const ValueKey('reader-previous'),
        ),
        if (state.canBack)
          action(BusyBooksCommandIds.returnToPassage, BusyBooksGlyphs.back),
        Expanded(
          child: Center(
            child: active
                ? ReadingLocationControl.forReader(context, state, reader)
                : const SizedBox.shrink(),
          ),
        ),
        if (state.canForward)
          action(BusyBooksCommandIds.forward, BusyBooksGlyphs.forward),
        action(
          BusyBooksCommandIds.next,
          BusyBooksGlyphs.forwardFor(Directionality.of(context)),
          key: const ValueKey('reader-next'),
        ),
      ],
    );
    // Stable first child, even when crossing the breakpoint or typing. UIKit
    // receives the entire document rectangle unless a visible panel covers it.
    final document = Column(
      children: [
        Expanded(
          child: _loading
              ? _loadingIndicator
              : _error != null
              ? Center(
                  child: BusyBooksBanner(
                    title: failureMessage(l, _error!),
                    actionLabel: l.retry,
                    onAction: () => setState(() => unawaited(_load())),
                  ),
                )
              : _publication,
        ),
        const Divider(height: 1),
        SizedBox(
          height: math.max(
            48.0,
            MediaQuery.textScalerOf(context).scale(
                      Theme.of(context).textTheme.bodyMedium?.fontSize ?? 14,
                    ) *
                    1.55 +
                6,
          ),
          child:
              // A wide search pane can stay open during a native selection.
              // Only the renderer knows whether a match owns this range.
              active &&
                  state.selection != null &&
                  state.selection?['programmatic'] != true
              ? Row(
                  children: [
                    Expanded(
                      child: _SelectionBar(commands: commands, reader: reader),
                    ),
                    BusyBooksHeaderIconButton(
                      tooltip: l.close,
                      icon: BusyBooksGlyphs.close,
                      onPressed: () => reader.send('clearSelection'),
                    ),
                  ],
                )
              : footer,
        ),
      ],
    );
    return Scaffold(
      resizeToAvoidBottomInset: false,
      backgroundColor: colors.view,
      body: Focus(
        onKeyEvent: (_, e) {
          if (e is KeyDownEvent &&
              e.logicalKey == LogicalKeyboardKey.escape &&
              !busyBooksTextInputComposing() &&
              (covered || search.active)) {
            dismiss();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: header,
            ),
            const Divider(height: 1),
            if (loading)
              BusyBooksBanner(
                title: l.loadingBook,
                actionLabel: l.cancel,
                onAction: () =>
                    ref.read(workspaceControllerProvider.notifier).cancel(),
              ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) {
                  final width = compact
                      ? (box.maxWidth < 430 ? box.maxWidth : 370.0)
                      : math.min(348.0, box.maxWidth - 480);
                  return Stack(
                    children: [
                      Positioned.fill(
                        left: open && !compact ? width : 0,
                        child: ExcludeSemantics(
                          excluding: covered,
                          child: ExcludeFocus(
                            excluding: covered,
                            child: document,
                          ),
                        ),
                      ),
                      if (covered)
                        Positioned.fill(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            excludeFromSemantics: true,
                            onTap: dismiss,
                            child: const ColoredBox(color: Colors.black26),
                          ),
                        ),
                      if (open)
                        Positioned(
                          left: 0,
                          top: 0,
                          bottom: 0,
                          width: width,
                          child: Material(
                            color: colors.sidebar,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                border: Border(
                                  right: BorderSide(
                                    color: colors.sidebarBorder,
                                  ),
                                ),
                              ),
                              child: _SearchInset(
                                active: search.active,
                                child: BookSearchSidebarHost(
                                  child: Column(
                                    children: [
                                      ReadingSidebarHeader(bookId: widget.id),
                                      Expanded(
                                        child: ReadingSidebarBody(
                                          bookId: widget.id,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _setReaderVisible(bool visible) {
    if (_readerVisible == visible) return;
    _readerVisible = visible;
    if (visible) return; // Measured bounds own every positive native reveal.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || _readerVisible != false) return;
      await ref
          .read(readerControllerProvider.notifier)
          .setWorkspaceVisible(false);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (isIPad) {
      final reader = ref.read(readerControllerProvider.notifier);
      ref.listen(
        readerControllerProvider.select(
          (s) => (s.bookId, s.ready, s.error, reader.sessionId),
        ),
        (_, _) => _menuRevision.value++,
      );
      return IPadMenuOwner(
        revision: _menuRevision,
        child: _ipadWorkspace(context),
      );
    }
    final sidebar = ref.watch(bookSidebarProvider(widget.id)),
        search = ref.watch(bookSearchSessionProvider),
        l = context.l10n;
    final narrow =
        MediaQuery.sizeOf(context).width <
        BusyBooksSizes.workspaceSidebarBreakpoint;
    final open = search.active || sidebar.open;
    final viewColor = BusyBooksSurfaceColors.of(context).view;
    final nativeReaderBehindFlutter =
        Theme.of(context).platform == TargetPlatform.linux;
    Widget content;
    if (_loading) {
      _setReaderVisible(false);
      content = _loadingIndicator;
    } else if (_error != null) {
      _setReaderVisible(false);
      content = Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            BusyBooksStatusBox(
              message: failureMessage(l, _error!),
              kind: BusyBooksStatusKind.error,
            ),
            BusyBooksPushButton.standard(
              onPressed: () => setState(() => unawaited(_load())),
              child: Text(l.retry),
            ),
          ],
        ),
      );
    } else {
      final visible = !(narrow && open);
      _setReaderVisible(visible);
      content = ReadingContent(
        key: ValueKey('reading-${widget.id}'),
        id: widget.id,
        active: true,
        visible: visible,
      );
    }
    return Scaffold(
      backgroundColor: nativeReaderBehindFlutter ? Colors.transparent : null,
      body: Focus(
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
        child: LinuxPageFrame(
          sidebarOverlay: narrow,
          sidebarAvailable: true,
          sidebarExpanded: open,
          sidebarTransitionGeneration: open ? 1 : 0,
          onSidebarDismiss: () =>
              BusyBooksCommandRegistryScope.read(context)
                  ?.execute(BusyBooksCommandIds.sidebar),
          sidebarHeader: const BusyBooksLinuxBrandHeader(),
          sidebarBody: BookSearchSidebarHost(
            child: Column(
              children: [
                ReadingSidebarHeader(bookId: widget.id),
                Expanded(child: ReadingSidebarBody(bookId: widget.id)),
              ],
            ),
          ),
          header: BookHeader(bookId: widget.id),
          body: ColoredBox(
            color: nativeReaderBehindFlutter && !_loading && _error == null
                ? Colors.transparent
                : viewColor,
            child: content,
          ),
        ),
      ),
    );
  }
}

// Only search results have to move with the software keyboard. In particular
// note editing must not relayout the reader on every keyboard animation frame.
class _SearchInset extends StatelessWidget {
  const _SearchInset({required this.active, required this.child});
  final bool active;
  final Widget child;
  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(
      bottom: active ? MediaQuery.viewInsetsOf(context).bottom : 0,
    ),
    child: child,
  );
}

/// WebKit owns the text handles and its edit menu. The fixed-height strip
/// leaves the DOM range and viewport intact while the user adjusts either end.
class _SelectionBar extends StatelessWidget {
  const _SelectionBar({required this.commands, required this.reader});
  final BusyBooksCommandRegistry commands;
  final ReaderController reader;
  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final highlight = commands[BusyBooksCommandIds.highlight]!;
    final search = commands[BusyBooksCommandIds.searchSelection]!;
    final lookup = commands[BusyBooksCommandIds.dictionary]!;
    final speech = commands[BusyBooksCommandIds.readAloud];
    // WebKit owns Copy and Look Up. Keep our online dictionary distinct.
    return LayoutBuilder(
      builder: (context, constraints) {
        final expanded =
            constraints.maxWidth >= 560 &&
            MediaQuery.textScalerOf(context).scale(14) <= 18;
        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (expanded)
              BusyBooksPushButton.standard(
                onPressed: highlight.canExecute
                    ? () => commands.execute(BusyBooksCommandIds.highlight)
                    : null,
                child: Text(highlight.label(context)),
              ),
            for (final color in AnnotationColor.values)
              AnnotationSwatch(
                color: color,
                label: '${l.highlight} · ${annotationColorLabel(l, color)}',
                selected: color.name == reader.highlightColor,
                onTap: highlight.canExecute
                    ? () => runAppAction(context, () async {
                        if (highlight.canExecute) {
                          await reader.highlight(color: color.name);
                        }
                      })
                    : null,
              ),
            if (search.visible())
              BusyBooksHeaderIconButton(
                tooltip: search.label(context),
                icon: BusyBooksGlyphs.search,
                onPressed: search.canExecute
                    ? () =>
                          commands.execute(BusyBooksCommandIds.searchSelection)
                    : null,
              ),
            if (speech?.visible() == true)
              BusyBooksHeaderIconButton(
                tooltip: speech!.label(context),
                icon: BusyBooksGlyphs.play,
                onPressed: speech.canExecute
                    ? () => commands.execute(BusyBooksCommandIds.readAloud)
                    : null,
              ),
            if (lookup.visible())
              BusyBooksHeaderIconButton(
                tooltip: l.lookupSource,
                icon: BusyBooksGlyphs.bookActions,
                onPressed: lookup.canExecute
                    ? () => commands.execute(BusyBooksCommandIds.dictionary)
                    : null,
              ),
          ],
        );
      },
    );
  }
}
