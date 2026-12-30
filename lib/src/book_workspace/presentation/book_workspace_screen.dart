import 'package:yaru/yaru.dart';

import 'dart:async';
import 'dart:math' as math;

import '../../annotations/presentation/annotation_presentation.dart';
import '../../library/domain/book.dart';
import '../../app/command_menu.dart';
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
  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (mounted) unawaited(_load());
    });
  }

  @override
  void didUpdateWidget(covariant BookWorkspaceScreen old) {
    super.didUpdateWidget(old);
    if (old.id != widget.id) {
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
    final workspace = ref.watch(workspaceControllerProvider);
    final book = workspace.bookById(widget.id);
    final l = context.l10n;
    final state = ref.watch(readerControllerProvider);
    final reader = ref.read(readerControllerProvider.notifier);
    final sidebar = ref.watch(
      bookSidebarProvider(widget.id).select((s) => (s.open, s.temporaryOpen)),
    );
    final search = ref.watch(bookSearchSessionProvider);
    final commands = BusyBooksCommandRegistryScope.maybeOf(context)!;
    final colors = BusyBooksSurfaceColors.of(context);
    final compact =
        MediaQuery.sizeOf(context).width <
        BusyBooksSizes.workspaceSidebarBreakpoint;
    final open = search.active || (compact ? sidebar.$2 : sidebar.$1);
    final covered = compact && open;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;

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
                book?.title ?? l.reader,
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
              : ReadingContent(
                  key: ValueKey('reading-${widget.id}'),
                  id: widget.id,
                  active: true,
                  visible: true,
                  focusOnOpen: false,
                ),
        ),
        const Divider(height: 1),
        SizedBox(
          height: 48,
          child:
              active &&
                  !search.active &&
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
            if (workspace.loading)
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
                              child: Padding(
                                padding: EdgeInsets.only(
                                  bottom: search.active ? keyboard : 0,
                                ),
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
    if (isIPad) return _ipadWorkspace(context);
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
    return Center(
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          spacing: 6,
          children: [
            for (final id in [
              BusyBooksCommandIds.highlight,
              BusyBooksCommandIds.copySelection,
              BusyBooksCommandIds.searchSelection,
              BusyBooksCommandIds.dictionary,
            ])
              if (commands[id]!.visible())
                BusyBooksPushButton.standard(
                  onPressed: commands[id]!.canExecute
                      ? () => commands.execute(id)
                      : null,
                  child: Text(commands[id]!.label(context)),
                ),
            for (final color in AnnotationColor.values)
              BusyBooksHeaderIconButton(
                tooltip: '${l.highlight} · ${annotationColorLabel(l, color)}',
                icon: BusyBooksGlyphs.checkedBox,
                foregroundColor: annotationHighlightColor(color),
                onPressed: highlight.canExecute
                    ? () => runAppAction(context, () async {
                        if (highlight.canExecute) {
                          await reader.highlight(color: color.name);
                        }
                      })
                    : null,
              ),
          ],
        ),
      ),
    );
  }
}
